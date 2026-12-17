import ActivityKit
import Foundation
import LigneCore
import Observation
import UIKit
import UserNotifications

enum LoadState: Equatable {
    case idle, loading, loaded, failed(String)

    var isLoading: Bool { self == .loading }

    var errorMessage: String? {
        if case .failed(let message) = self { return message }
        return nil
    }
}

enum JourneySort: String, CaseIterable, Identifiable {
    case fastest = "Plus rapide"
    case lessWalking = "Moins de marche"
    case fewerTransfers = "Moins de changements"

    var id: String { rawValue }
}

/// État partagé de l'app : recherche, résultats, favoris, trafic et guidage en cours.
@Observable
@MainActor
final class AppModel {
    let config: AppConfig
    let location = LocationService()
    let motion = MotionService()
    let voice = VoiceGuide()
    let networkPass = PassStore()

    private(set) var service: TransitService

    var forceDemo: Bool {
        didSet {
            UserDefaults.standard.set(forceDemo, forKey: Keys.forceDemo)
            service = Self.makeService(config: config, forceDemo: forceDemo)
            serviceID = UUID()
            resetSearch()
            statuses = []
            trafficLoad = .idle
            trafficUpdated = nil
            trafficFeed = nil
            trafficFeedFetchedAt = nil
            Task { await refreshTraffic() }
        }
    }

    // Recherche
    var origin: Place?          // nil : position actuelle
    var destination: Place? {
        // Nouvelle destination : on repart sans ligne évitée.
        didSet { if destination?.id != oldValue?.id { avoidedLines = [] } }
    }
    var date: Date?             // nil : maintenant
    var timeMode: JourneyRequest.TimeMode = .departure
    /// Itinéraires sans escaliers (fauteuil, poussette, valise) : mémorisé, respecté dans tous les calculs.
    var wheelchair = UserDefaults.standard.bool(forKey: "search.wheelchair") {
        didSet { UserDefaults.standard.set(wheelchair, forKey: "search.wheelchair") }
    }
    /// Plan B : lignes évitées dans la recherche en cours (interrompues ou perturbées).
    var avoidedLines: [LineInfo] = []
    /// Demande d'ouvrir l'onglet Trajet sur ses résultats (plan B depuis une notification).
    private(set) var resultsRequest = 0
    /// Le véhicule à retrouver sur la carte (Live Activity touchée) ; la carte le prend en charge et l'efface.
    var mapFocus: String?

    // Résultats
    private(set) var journeys: [Journey] = []
    private(set) var journeyLoad: LoadState = .idle
    /// « Plus tard » en cours, et le départ de la dernière recherche (le même pour les solutions ajoutées).
    private(set) var isLoadingMore = false
    @ObservationIgnored private var serviceID = UUID()
    @ObservationIgnored private var searchID = UUID()
    @ObservationIgnored private var lastSearchOrigin: Place?
    /// Pourquoi la dernière recherche a échoué (pas de réseau, aucun itinéraire, service en panne…), pour proposer
    /// la bonne solution ; nil si elle a abouti ou si l'échec vient d'un réglage (destination, position).
    private(set) var journeyError: TransitError?
    var sort: JourneySort = .fastest
    var selectedJourneyID: Journey.ID?

    // Trafic
    private(set) var statuses: [LineStatus] = []
    private(set) var trafficLoad: LoadState = .idle
    private(set) var trafficUpdated: Date?
    /// L'info trafic de toutes les lignes, bus compris (serveur) : complète l'état officiel des lignes.
    private(set) var trafficFeed: TrafficFeed?
    @ObservationIgnored private var trafficFeedFetchedAt: Date?

    // Favoris et lieux récents
    var home: Place? {
        didSet {
            Self.save(home, key: Keys.home)
            account.noteChange(.place, "home")
        }
    }
    var work: Place? {
        didSet {
            Self.save(work, key: Keys.work)
            account.noteChange(.place, "work")
        }
    }
    /// Lieux favoris nommés (« Salle de sport », « Chez Maman »).
    private(set) var favorites: [FavoritePlace] = []
    private(set) var recents: [Place] = []

    /// Le compte et la synchronisation du profil (lieux, favoris, réglages, trajets).
    let account: AccountService
    /// Le prochain rendez-vous du Calendrier (si le voyageur l'a relié).
    let calendar = CalendarAssistant()

    // Guidage
    var guidance: GuidanceSession? {
        didSet {
            if let old = oldValue, old !== guidance, let place = old.estimatedPlace {
                lastTripPlace = (place, Date())
            }
            if guidance == nil || oldValue !== guidance { isGuidanceExpanded = true }
        }
    }
    /// Faux quand le guidage est réduit : le trajet continue, une barre en bas permet d'y revenir.
    var isGuidanceExpanded = true
    /// Où l'on était à la fin du dernier guidage (gare estimée), pour repartir de là sans GPS.
    private(set) var lastTripPlace: (place: Place, at: Date)?

    init(config: AppConfig = .load()) {
        self.config = config
        #if OUTILS || DEBUG
        let forceDemo = UserDefaults.standard.bool(forKey: Keys.forceDemo)
        #else
        // Version App Store : pas de mode démo forcé (outil de test) ; celui d'une ancienne version de test est oublié.
        let forceDemo = false
        UserDefaults.standard.removeObject(forKey: Keys.forceDemo)
        #endif
        self.forceDemo = forceDemo
        self.service = Self.makeService(config: config, forceDemo: forceDemo)
        self.account = AccountService(host: config.accountHost)
        #if OUTILS || DEBUG
        // Enregistreur de trajets (version de test) : les tranches laissées par un enregistrement interrompu partent.
        RecordingStore.shared.configure(host: config.accountHost, appToken: config.proxyToken)
        #endif
        self.home = Self.load(Place.self, key: Keys.home)
        self.work = Self.load(Place.self, key: Keys.work)
        self.favorites = Self.load([FavoritePlace].self, key: Keys.favorites) ?? []
        self.recents = Self.load([Place].self, key: Keys.recents) ?? []
        networkPass.access.account = account
        account.bridge = SyncBridge(
            data: { [weak self] kind, id in self?.syncData(kind, id) },
            apply: { [weak self] item in self?.applySync(item) },
            allKeys: { [weak self] in self?.syncKeys() ?? [] },
            settings: { SettingsSync.current() }
        )
        TripHistory.shared.onChange = { [weak self] kind, id in self?.account.noteChange(kind, id) }
        // Les anciens trajets guidés avec une ligne qu'aucun passage au portique ne justifie : remplacés par leurs passages
        // (une fois la synchronisation branchée, pour que le serveur suive).
        TripHistory.shared.migrateLegacy()
        // Notifications : jeton de l'iPhone pour le serveur, et relève des alertes en arrière-plan.
        AppDelegate.onDeviceToken = { [weak self] token in
            Task { await self?.account.registerDevice(token) }
        }
        AppDelegate.onBackgroundRefresh = { [weak self] in
            await self?.account.relayAlerts()
        }
        // Une alerte de perturbation touchée : son plan B s'ouvre, déjà calculé.
        NotificationService.shared.onPlanB = { [weak self] plan in
            Task { await self?.openPlanB(plan) }
        }
        ScreenshotMode.prepare(self)
        // Voix naturelles en ligne (annonces du guidage), servies par le serveur de l'app.
        if !ScreenshotMode.isActive, let host = config.accountHost, let url = URL(string: "https://\(host)"), config.proxyToken != nil {
            voice.configure(natural: NaturalVoiceClient(baseURL: url, token: config.proxyToken))
        }
        // Le trajet en cours ne reprend que quand on ouvre l'app (voir `resumeActiveTripIfNeeded`), jamais
        // quand iOS la lance en arrière-plan (automatisation Navigo, position) : fermée, elle reste fermée.
        NotificationCenter.default.addObserver(forName: UIApplication.willTerminateNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.applicationWillTerminate() }
        }
    }

    /// L'app est fermée (balayée) pendant un trajet : on arrête vraiment tout — GPS, capteurs,
    /// Live Activity, alertes — et le trajet ne reprendra pas tout seul. (Si c'est iOS qui ferme l'app
    /// faute de mémoire, ce message n'arrive pas : le trajet reprend au prochain lancement.)
    private func applicationWillTerminate() {
        guard let guidance else { return }
        guidance.terminate()
        self.guidance = nil
        // Laisser à iOS le temps de retirer la Live Activity et les alertes avant la fin de l'app.
        let done = DispatchSemaphore(value: 0)
        Task.detached {
            for activity in Activity<TripActivityAttributes>.activities {
                await activity.end(nil, dismissalPolicy: .immediate)
            }
            let center = UNUserNotificationCenter.current()
            let pending = await center.pendingNotificationRequests().map(\.identifier).filter { $0.hasPrefix(TripAlerts.alightPrefix) }
            center.removePendingNotificationRequests(withIdentifiers: pending)
            done.signal()
        }
        _ = done.wait(timeout: .now() + 2)
    }

    /// Reprend le guidage interrompu (mise à jour de l'app, redémarrage).
    /// App ouverte (au premier plan) : le trajet interrompu par iOS (mémoire, plantage) reprend.
    func resumeActiveTripIfNeeded() {
        // Jamais lors d'un lancement en arrière-plan (alertes, automatisation Navigo) : seulement app ouverte.
        guard !didTryResume, UIApplication.shared.applicationState != .background else { return }
        didTryResume = true
        guard guidance == nil else { return }
        resumeActiveTrip()
    }

    @ObservationIgnored private var didTryResume = false

    /// Aucun trajet guidé (ou trajet terminé) : plus de localisation en arrière-plan, plus de Live Activity
    /// orpheline. Appelé à chaque retour au premier plan et à chaque passage en arrière-plan.
    func releaseIfIdle() {
        if let guidance, guidance.progress.phase != .arrived { return }
        location.releaseAll()
        Task { [weak self] in
            guard self?.guidance == nil else { return }
            await LiveActivityController.endOrphans()
        }
    }

    private func resumeActiveTrip() {
        guard let trip = ActiveTripStore.load(), !service.isDemo else { return }
        let session = GuidanceSession(
            journey: trip.journey,
            service: service,
            location: location,
            motion: motion,
            voice: voice,
            shareClient: shareClient,
            plannedArrival: trip.plannedArrival,
            share: shareClient == nil ? nil : trip.share,
            followers: trip.followers ?? [],
            lastSentArrival: trip.lastSentArrival,
            recordKey: trip.recordKey
        )
        session.community = communityHooks()
        session.trafficFeed = { [weak self] in await self?.currentTrafficFeed() }
        session.crowd = crowdClient
        session.onEnded = endedHandler(for: session)
        guidance = session
        session.start(resumed: true)
    }

    var isDemo: Bool { service.isDemo }

    /// Partage en direct : seulement avec le relais, qui héberge la page web.
    var shareClient: TripShareClient? {
        guard case .proxy(let url, let token) = config.source else { return nil }
        return TripShareClient(baseURL: url, token: token)
    }

    /// Carte en temps réel : servie par le serveur de l'app, avec le même jeton que le relais PRIM.
    var vehicleClient: VehicleClient? {
        guard let host = config.accountHost, let url = URL(string: "https://\(host)") else { return nil }
        return VehicleClient(baseURL: url, token: config.proxyToken)
    }

    /// Partage à bord (positions de la rame) et horaires corrigés par les voyageurs : le serveur de l'app.
    var crowdClient: CrowdClient? { Self.makeCrowdClient(config: config) }

    private static func makeCrowdClient(config: AppConfig) -> CrowdClient? {
        guard let host = config.accountHost, let url = URL(string: "https://\(host)"), config.proxyToken != nil else { return nil }
        return CrowdClient(baseURL: url, token: config.proxyToken)
    }

    /// « Pars maintenant » : rappel 2 minutes avant l'heure de départ du trajet.
    func scheduleLeaveReminder(for journey: Journey) async -> String {
        guard let alert = TripAlerts.leaveNow(for: journey), alert.date.timeIntervalSinceNow > 30 else {
            return String(localized: "Départ trop proche pour un rappel.")
        }
        guard await NotificationService.shared.requestAuthorization() else {
            return String(localized: "Autorisez les notifications de Mon Réseau IDF dans Réglages iOS.")
        }
        await NotificationService.shared.schedule([alert], prefix: TripAlerts.leavePrefix)
        return String(localized: "Rappel à \(LigneFormat.time(alert.date))")
    }

    /// Le départ réel : le lieu choisi, sinon la position GPS ; sous terre, sans GPS, la gare
    /// où l'on est d'après le trajet en cours (ou tout juste terminé), puis une position approximative.
    var resolvedOrigin: Place? {
        if let origin { return origin }
        if let here = location.coordinate { return .currentLocation(here) }
        if let estimated = estimatedOrigin { return estimated }
        if let rough = location.approximateCoordinate { return .currentLocation(rough) }
        return isDemo ? DemoService.oberkampf : nil
    }

    /// La gare où l'on se trouve d'après le guidage (en cours, ou fini depuis moins de 20 min).
    private var estimatedOrigin: Place? {
        if let guidance, !guidance.isDemo, let place = guidance.estimatedPlace { return place }
        if let last = lastTripPlace, -last.at.timeIntervalSinceNow < 1200 { return last.place }
        return nil
    }

    var originLabel: String {
        if let origin { return origin.label }
        if isDemo && location.coordinate == nil { return String(localized: "Ma position · Oberkampf (démo)") }
        if location.coordinate == nil, let estimated = estimatedOrigin {
            return String(localized: "Ma position · \(LigneFormat.shortName(estimated.name))")
        }
        return location.isDenied ? String(localized: "Choisir un point de départ") : String(localized: "Ma position")
    }

    var sortedJourneys: [Journey] {
        switch sort {
        case .fastest:
            return journeys.sorted { $0.arrival < $1.arrival }
        case .lessWalking:
            return journeys.sorted { ($0.walkingDuration, $0.arrival) < ($1.walkingDuration, $1.arrival) }
        case .fewerTransfers:
            return journeys.sorted { ($0.transfers, $0.arrival) < ($1.transfers, $1.arrival) }
        }
    }

    var selectedJourney: Journey? {
        sortedJourneys.first { $0.id == selectedJourneyID } ?? sortedJourneys.first
    }

    /// L'état des lignes tel qu'affiché : l'info trafic d'abord (plus fraîche, un incident avant de vieux travaux),
    /// l'état officiel sinon (voir TrafficRow).
    var shownStatuses: [LineStatus] {
        TrafficRow.merged(statuses, feed: trafficFeed)
    }

    var worstStatuses: [LineStatus] {
        shownStatuses.filter { $0.level != .normal }.sorted { $0.level > $1.level }
    }

    // MARK: Actions

    func swapPlaces() {
        let currentOrigin = origin ?? location.coordinate.map(Place.currentLocation)
        origin = destination
        destination = currentOrigin
    }

    /// Les réponses d'une recherche précédente (y compris « Plus tard ») ne peuvent plus modifier la liste.
    private func resetSearch() {
        searchID = UUID()
        isLoadingMore = false
        lastSearchOrigin = nil
        selectedJourneyID = nil
        journeys = []
        journeyLoad = .idle
        journeyError = nil
    }

    func searchJourneys() async {
        resetSearch()
        let id = searchID
        guard let destination else {
            journeyLoad = .failed(String(localized: "Choisissez une destination."))
            return
        }
        Statistiques.action("recherche")
        journeyLoad = .loading
        var start = resolvedOrigin
        if start == nil, location.isAuthorized, let here = await location.waitForCoordinate() {
            // Pas encore de position : on la demande et on l'attend quelques secondes.
            start = .currentLocation(here)
        }
        guard id == searchID else { return }
        guard let from = start else {
            journeyLoad = .failed(location.isAuthorized
                ? String(localized: "Position introuvable pour l'instant (sous terre ?). Choisissez un point de départ, par exemple votre station.")
                : String(localized: "Activez la localisation ou choisissez un point de départ."))
            return
        }
        do {
            // Recherche du voyageur : plus de solutions (d'autres lignes, d'autres arrêts), sans doublon.
            let request = JourneyRequest(from: from, to: destination, date: date, timeMode: timeMode, wheelchair: wheelchair,
                                         avoidLines: avoidedLines.compactMap(\.id), variety: true)
            // L'info trafic sert au plan B (« éviter cette ligne ») : relue si elle date.
            if Date().timeIntervalSince(trafficUpdated ?? .distantPast) > 600 { Task { await refreshTraffic() } }
            // Un lieu de Plans (commerce, centre commercial…) garde son nom jusqu'au guidage.
            let found = try await service.journeys(request).map { $0.naming(origin: from, destination: destination) }
            guard id == searchID else { return }
            journeys = found
            lastSearchOrigin = from
            selectedJourneyID = sortedJourneys.first?.id
            journeyLoad = .loaded
            remember(destination)
        } catch {
            guard id == searchID else { return }
            journeys = []
            journeyError = error as? TransitError ?? (error is URLError ? .network : nil)
            journeyLoad = .failed(error.localizedDescription)
        }
    }

    /// « Plus tard » (« Plus tôt » pour une arrivée) : la même recherche juste après le dernier départ proposé (avant la
    /// première arrivée), ajoutée à la liste sans doublon.
    func searchMore() async {
        guard !isLoadingMore, journeyLoad == .loaded, let destination, let from = lastSearchOrigin ?? resolvedOrigin,
              !journeys.isEmpty else { return }
        let date: Date
        if timeMode == .arrival {
            guard let earliest = journeys.map(\.arrival).min() else { return }
            date = earliest.addingTimeInterval(-60)
        } else {
            guard let latest = journeys.map(\.departure).max() else { return }
            date = latest.addingTimeInterval(60)
        }
        let id = searchID
        isLoadingMore = true
        defer { if id == searchID { isLoadingMore = false } }
        let request = JourneyRequest(from: from, to: destination, date: date, timeMode: timeMode, wheelchair: wheelchair,
                                     avoidLines: avoidedLines.compactMap(\.id), variety: true)
        guard let found = try? await service.journeys(request), id == searchID else { return }
        let named = found.map { $0.naming(origin: from, destination: destination) }
        journeys = JourneyVariety.merge([journeys, named], limit: 48)
    }

    /// Le réseau revient : ce qui avait échoué faute de réseau repart tout seul.
    func networkCameBack() {
        if journeyError == .network, destination != nil, !journeyLoad.isLoading {
            Task { await searchJourneys() }
        }
        if case .failed = trafficLoad {
            Task { await refreshTraffic() }
        }
    }

    // MARK: Plan B

    static func sameLine(_ a: LineInfo, _ b: LineInfo) -> Bool {
        (a.id != nil && a.id == b.id) || (a.mode == b.mode && a.code == b.code && !a.code.isEmpty)
    }

    /// Les lignes des itinéraires proposés qui sont interrompues ou perturbées en ce moment, pas encore évitées.
    var disruptedLinesInResults: [LineStatus] {
        let lines = journeys.flatMap(\.lines)
        return worstStatuses.filter { status in
            lines.contains { Self.sameLine($0, status.line) } && !avoidedLines.contains { Self.sameLine($0, status.line) }
        }
    }

    func avoid(_ line: LineInfo) async {
        Statistiques.action("plan_b")
        if !avoidedLines.contains(where: { Self.sameLine($0, line) }) { avoidedLines.append(line) }
        await searchJourneys()
    }

    func stopAvoiding(_ line: LineInfo) async {
        avoidedLines.removeAll { Self.sameLine($0, line) }
        await searchJourneys()
    }

    /// Le plan B d'une alerte de perturbation : du trajet habituel (noms de gares) à l'itinéraire sans la ligne.
    func openPlanB(_ plan: NotificationService.PlanB) async {
        Statistiques.action("plan_b_alerte")
        guard !isDemo, let to = await resolvePlace(named: plan.destination) else { return }
        let from = await resolvePlace(named: plan.origin)
        origin = from
        destination = to
        date = nil
        timeMode = .departure
        avoidedLines = plan.avoid.map { id in
            statuses.first { $0.line.id == id }?.line
                ?? LineInfo(id: id, code: "", mode: .other, modeName: String(localized: "ligne perturbée"), colorHex: "8A93A3", textColorHex: "FFFFFF", direction: "")
        }
        resultsRequest &+= 1
        await searchJourneys()
    }

    /// Un lieu d'après son nom : un favori ou un lieu récent du même nom, sinon la première gare trouvée.
    private func resolvePlace(named name: String) async -> Place? {
        let key = LigneFormat.shortName(name).lowercased()
        guard !key.isEmpty else { return nil }
        let known = [home, work].compactMap { $0 } + favorites.map(\.place) + recents
        if let match = known.first(where: { LigneFormat.shortName($0.name).lowercased() == key }) { return match }
        let found = (try? await service.places(matching: name, near: nil)) ?? []
        return found.first { $0.kind == .stopArea } ?? found.first
    }

    /// L'info trafic de toutes les lignes : relue au plus une fois par minute (le serveur la relit toutes les 2 min).
    func refreshTrafficFeed(force: Bool = false) async {
        guard !isDemo else { return }
        if !force, let fetched = trafficFeedFetchedAt, Date().timeIntervalSince(fetched) < 60 { return }
        trafficFeedFetchedAt = Date()
        let id = serviceID
        if let feed = await account.trafficFeed(), id == serviceID { trafficFeed = feed }
    }

    /// Les lignes du voyageur : les plus prises lors de ses trajets des trois derniers mois.
    var myLines: [LineInfo] {
        MyLines.from(TripHistory.shared.allTrips, now: Date())
    }

    /// Pendant le guidage : l'info trafic de toutes les lignes, relue si elle date (rien en démo).
    func currentTrafficFeed() async -> TrafficFeed? {
        guard !isDemo else { return nil }
        await refreshTrafficFeed()
        return trafficFeed
    }

    func refreshTraffic() async {
        if trafficLoad.isLoading { return }
        let id = serviceID
        trafficLoad = .loading
        do {
            let result = try await service.lineStatuses()
            guard id == serviceID else { return }
            statuses = result
            trafficUpdated = Date()
            trafficLoad = .loaded
        } catch {
            guard id == serviceID else { return }
            trafficLoad = .failed(error.localizedDescription)
        }
        // L'info trafic de toutes les lignes passe avant l'état officiel (accueil, badge de l'onglet, plan B).
        await refreshTrafficFeed()
    }

    func startGuidance(_ journey: Journey) {
        Statistiques.action("guidage_debut")
        guidance?.stop()
        let session = GuidanceSession(journey: journey, service: service, location: location, motion: motion, voice: voice, shareClient: shareClient)
        session.community = communityHooks()
        session.trafficFeed = { [weak self] in await self?.currentTrafficFeed() }
        session.crowd = crowdClient
        session.onEnded = endedHandler(for: session)
        guidance = session
        session.start()
    }

    /// Guidage arrêté de lui-même (trajet non suivi) : la barre du trajet disparaît.
    private func endedHandler(for session: GuidanceSession) -> () -> Void {
        { [weak self, weak session] in
            guard let self, let session, self.guidance === session else { return }
            self.guidance = nil
        }
    }

    /// `undoable` : « Reprendre » pendant quelques secondes, au cas où (le même trajet repart, réduit comme avant).
    func stopGuidance(undoable: Bool = false) {
        guard let session = guidance else { return }
        let journey = session.journey
        let expanded = isGuidanceExpanded
        session.stop()
        guidance = nil
        guard undoable, session.progress.phase != .arrived else { return }
        Toasts.shared.show(String(localized: "Guidage arrêté"), systemImage: "stop.circle", actionTitle: String(localized: "Reprendre")) { [weak self] in
            guard let self, self.guidance == nil else { return }
            self.startGuidance(journey)
            if !expanded { self.minimizeGuidance() }
        }
    }

    /// Revenir à l'app sans arrêter le trajet : il continue (Live Activity, alertes, partage).
    func minimizeGuidance() {
        guard guidance != nil else { return }
        isGuidanceExpanded = false
    }

    func expandGuidance() {
        guard guidance != nil else { return }
        isGuidanceExpanded = true
    }

    func remember(_ place: Place) {
        guard place.kind != .currentLocation else { return }
        recents.removeAll { $0.id == place.id }
        recents.insert(place, at: 0)
        recents = Array(recents.prefix(8))
        Self.save(recents, key: Keys.recents)
    }

    // MARK: Voyageurs

    /// Le guidage passe par le compte pour les signalements et les conseils de placement.
    private func communityHooks() -> GuidanceSession.CommunityHooks {
        GuidanceSession.CommunityHooks(
            reports: { [weak self] lines in await self?.account.reports(for: lines) ?? [] },
            vote: { [weak self] report, confirm in
                guard let self else { return nil }
                return (try? await self.account.vote(report, confirm: confirm)) ?? nil
            },
            tip: { [weak self] line, stop, direction, purpose in
                await self?.account.tip(line: line, stop: stop, direction: direction, purpose: purpose)
            },
            sendTip: { [weak self] line, stop, direction, purpose, position in
                await self?.account.sendTip(line: line, stop: stop, direction: direction, purpose: purpose, position: position)
            },
            canContribute: { [weak self] in self?.account.isSignedIn ?? false }
        )
    }

    // MARK: Lieux favoris

    func addFavorite(_ place: Place, name: String? = nil) {
        guard place.kind != .currentLocation else { return }
        let favorite = FavoritePlace(name: name ?? LigneFormat.shortName(place.name), place: place)
        favorites.append(favorite)
        saveFavorites()
        account.noteChange(.favorite, favorite.id)
    }

    func renameFavorite(_ favorite: FavoritePlace, to name: String) {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, let index = favorites.firstIndex(where: { $0.id == favorite.id }) else { return }
        favorites[index].name = trimmed
        saveFavorites()
        account.noteChange(.favorite, favorite.id)
    }

    /// Retiré tout de suite, avec « Annuler » quelques secondes : il revient à sa place.
    func removeFavorite(_ favorite: FavoritePlace) {
        let index = favorites.firstIndex { $0.id == favorite.id }
        favorites.removeAll { $0.id == favorite.id }
        saveFavorites()
        account.noteChange(.favorite, favorite.id)
        Toasts.shared.show(String(localized: "« \(favorite.name) » retiré des favoris"), systemImage: "star.slash") { [weak self] in
            guard let self, !self.favorites.contains(where: { $0.id == favorite.id }) else { return }
            self.favorites.insert(favorite, at: min(index ?? self.favorites.count, self.favorites.count))
            self.saveFavorites()
            self.account.noteChange(.favorite, favorite.id)
        }
    }

    /// Maison ou Travail retiré, avec « Annuler » quelques secondes.
    func clearPlace(_ field: PlaceField) {
        switch field {
        case .home:
            guard let old = home else { return }
            home = nil
            Toasts.shared.show(String(localized: "Maison retirée"), systemImage: "house") { [weak self] in
                if self?.home == nil { self?.home = old }
            }
        case .work:
            guard let old = work else { return }
            work = nil
            Toasts.shared.show(String(localized: "Travail retiré"), systemImage: "briefcase") { [weak self] in
                if self?.work == nil { self?.work = old }
            }
        default:
            break
        }
    }

    private func saveFavorites() {
        Self.save(favorites, key: Keys.favorites)
    }

    // MARK: Synchronisation du profil

    /// Le contenu actuel d'un élément synchronisé (nil : il n'existe plus).
    private func syncData(_ kind: SyncKind, _ id: String) -> String? {
        switch kind {
        case .place:
            let place = id == "home" ? home : (id == "work" ? work : nil)
            return place.flatMap { SyncCoding.json($0) }
        case .favorite:
            return favorites.first { $0.id == id }.flatMap { SyncCoding.json($0) }
        case .trip:
            return TripHistory.shared.trips.first { $0.id == id }.flatMap { SyncCoding.json($0) }
        case .validation:
            // La station suffit : la position exacte du portique reste sur l'iPhone.
            guard var validation = TripHistory.shared.validations.first(where: { SyncCoding.validationID($0) == id }) else { return nil }
            validation.coordinate = nil
            validation.accuracy = nil
            return SyncCoding.json(validation)
        case .setting:
            return SettingsSync.current()[id]
        }
    }

    /// Un élément venu du serveur (plus récent que celui de l'iPhone).
    private func applySync(_ item: SyncItem) {
        switch item.kind {
        case .place:
            let place = item.deleted ? nil : SyncCoding.decode(Place.self, from: item.data)
            if item.id == "home" { home = place } else if item.id == "work" { work = place }
        case .favorite:
            let incoming = item.deleted ? nil : SyncCoding.decode(FavoritePlace.self, from: item.data)
            if let index = favorites.firstIndex(where: { $0.id == item.id }) {
                if let incoming { favorites[index] = incoming } else { favorites.remove(at: index) }
            } else if let incoming {
                favorites.append(incoming)
            }
            saveFavorites()
        case .trip:
            if item.deleted {
                TripHistory.shared.removeTrip(id: item.id)
            } else if let trip = SyncCoding.decode(TripRecord.self, from: item.data) {
                TripHistory.shared.add(trip)
            }
        case .validation:
            if item.deleted {
                TripHistory.shared.removeValidation(syncID: item.id)
            } else if let validation = SyncCoding.decode(NavigoValidation.self, from: item.data) {
                TripHistory.shared.merge(validation)
            }
        case .setting:
            SettingsSync.apply(id: item.id, json: item.deleted ? nil : item.data)
        }
    }

    /// Tout ce que l'iPhone a à envoyer à un nouveau compte.
    private func syncKeys() -> [(SyncKind, String)] {
        var keys: [(SyncKind, String)] = []
        if home != nil { keys.append((.place, "home")) }
        if work != nil { keys.append((.place, "work")) }
        keys += favorites.map { (.favorite, $0.id) }
        keys += TripHistory.shared.trips.map { (.trip, $0.id) }
        keys += TripHistory.shared.validations.map { (.validation, SyncCoding.validationID($0)) }
        return keys
    }

    // MARK: Persistance

    private enum Keys {
        static let forceDemo = "forceDemo"
        static let home = "favorite.home"
        static let work = "favorite.work"
        static let favorites = "favorites.places"
        static let recents = "recents"
    }

    private static func makeService(config: AppConfig, forceDemo: Bool) -> TransitService {
        if forceDemo {
            return ScreenshotMode.hidesDemoLabels ? DemoService(disruption: ScreenshotMode.disruption) : DemoService()
        }
        switch config.source {
        case .proxy(let url, let token):
            let prim = PrimClient(baseURL: url, token: token)
            // Les horaires corrigés par les véhicules que des voyageurs à bord ont recalés (GPS).
            guard let crowd = makeCrowdClient(config: config) else { return prim }
            return CrowdCorrectedService(base: prim, client: crowd)
        case .direct(let key):
            return PrimClient(baseURL: PrimClient.directBaseURL, token: key, authHeader: "apikey")
        case .demo:
            return DemoService()
        }
    }

    private static func save<T: Encodable>(_ value: T?, key: String) {
        guard let value, let data = try? JSONEncoder().encode(value) else {
            UserDefaults.standard.removeObject(forKey: key)
            return
        }
        UserDefaults.standard.set(data, forKey: key)
    }

    private static func load<T: Decodable>(_ type: T.Type, key: String) -> T? {
        guard let data = UserDefaults.standard.data(forKey: key) else { return nil }
        return try? JSONDecoder().decode(type, from: data)
    }
}
