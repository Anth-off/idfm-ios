import Foundation
import LigneCore
import Observation
import UIKit

/// Un trajet suivi en direct.
///
/// Toutes les quelques secondes : recalcule la position, suit les retards en temps réel,
/// vérifie que les correspondances tiennent (sinon propose un nouvel itinéraire),
/// tient à jour la Live Activity, les alertes « Prochain arrêt » et la page partagée.
@Observable
@MainActor
final class GuidanceSession: Identifiable {
    struct Suggestion: Equatable {
        let journey: Journey
        let reason: String
        /// Une information (le trajet actuel reste le meilleur), pas une alerte.
        var isInfo = false
        /// Une solution plus rapide pendant une longue attente : une chance, pas un problème.
        var isBetter = false
    }

    /// Un proche prévenu par SMS à chaque moment clé du trajet.
    struct Follower: Codable, Equatable, Identifiable {
        var id: String { phone }
        let name: String
        let phone: String

        var firstName: String { name.split(separator: " ").first.map(String.init) ?? name }
    }

    /// Le quai animé sur la carte : la dalle le long de la voie, et la rame qui y entre et en repart.
    struct PlatformScene: Equatable {
        let id: String
        /// Le quai le long de la voie, de l'arrière vers l'avant (sens de marche de la rame).
        let points: [Coordinate]
        let center: Coordinate
        let line: LineInfo
        /// Arrivée et départ de la rame à ce quai ; nil : pas de rame attendue d'ici peu.
        let arrival: Date?
        let departure: Date?
    }

    /// SMS prêt à envoyer (iOS demande toujours de toucher « Envoyer »).
    struct PendingMessage: Identifiable, Equatable {
        let id = UUID()
        let recipients: [String]
        let body: String
    }

    let id = UUID()
    let isDemo: Bool
    let clock: TripClock

    private(set) var journey: Journey {
        didSet { prepareVoice() }
    }
    /// Heure d'arrivée prévue au départ du guidage, pour mesurer le retard.
    private(set) var plannedArrival: Date
    private(set) var progress: TripProgress
    private(set) var departures: [Departure] = []
    private(set) var departuresError: String?
    private(set) var boarding: BoardingInfo?
    private(set) var suggestion: Suggestion?
    private(set) var isReplanning = false
    private(set) var notice: String?
    /// Le bandeau confirme (c'est noté, itinéraire recalculé) au lieu d'alerter.
    private(set) var noticeIsInfo = false

    /// Accès au serveur des comptes pour les signalements des voyageurs et les conseils de placement.
    struct CommunityHooks {
        var reports: @MainActor ([LineInfo]) async -> [CommunityReport]
        var vote: @MainActor (CommunityReport, Bool) async -> CommunityReport?
        var tip: @MainActor (LineInfo, String, String, String) async -> BoardingTip?
        var sendTip: @MainActor (LineInfo, String, String, String, BoardingPosition) async -> Void
        var canContribute: @MainActor () -> Bool
    }

    /// Après une descente : où valait-il mieux être dans la rame (pour la sortie ou la correspondance) ?
    struct TipPrompt: Equatable {
        let line: LineInfo
        let stop: String
        let direction: String
        let purpose: String
        /// « la sortie », « la correspondance Métro 10 »
        let label: String
    }

    @ObservationIgnored var community: CommunityHooks?
    /// L'info trafic de toutes les lignes (bus compris) : complète l'état officiel des lignes pendant le trajet.
    @ObservationIgnored var trafficFeed: (@MainActor () async -> TrafficFeed?)?
    /// Partage à bord : la position de la rame part au serveur (sans identifiant), sauf si le voyageur l'a désactivé.
    @ObservationIgnored var crowd: CrowdClient?
    @ObservationIgnored private var crowdRecorder = CrowdRecorder()
    /// Réponse donnée pendant ce trajet (la carte de la question disparaît tout de suite).
    private(set) var crowdAnswered = false
    /// Sections où l'affluence a été demandée (une fois par section).
    private(set) var crowdingAskedLegs: Set<String> = []
    /// Sections où le rappel de la descente à la demande (bus le soir) a été lu.
    private(set) var nightBusTipDismissed: Set<String> = []
    /// Signalements des voyageurs sur les lignes qui restent à prendre.
    private(set) var communityReports: [CommunityReport] = []
    /// Conseil de placement pour la prochaine ligne à prendre.
    private(set) var boardingTip: BoardingTip?
    private(set) var tipPrompt: TipPrompt?
    @ObservationIgnored private var communityFetchedAt = Date.distantPast
    @ObservationIgnored private var dismissedReports: Set<String> = []
    @ObservationIgnored private var tipLegID: String?
    @ObservationIgnored private var lastRideLegIndex: Int?
    @ObservationIgnored private var askedTips: Set<String> = []
    private(set) var share: TripShareClient.Created?
    private(set) var isStartingShare = false
    private(set) var shareError: String?
    private(set) var tick = 0
    /// Position affichée sur la carte, recalculée 5 fois par seconde pour un déplacement fluide.
    private(set) var livePosition: Coordinate?
    private(set) var liveIsEstimated = true
    /// Vitesse affichée (m/s) : celle du GPS sur la voie, sinon estimée entre deux arrêts.
    private(set) var liveSpeed: Double?
    /// À quai, départ, arrivée : recalculé 5 fois par seconde pour animer la rame.
    private(set) var stopState: StopState = .moving
    /// La vue de la carte à bord (3D de côté, vue du dessus à l'approche de l'arrêt où descendre), nil hors d'une
    /// rame ; gardée d'une mesure à l'autre pour ne pas basculer sans cesse au seuil de la vue du dessus.
    private(set) var rideView: RideMapPolicy.View?
    /// Dernier repère sous terre (« Wi-Fi de la station République », « portes à Bonne Nouvelle »…).
    private(set) var undergroundFix: (text: String, at: Date)?
    private(set) var followers: [Follower] = []
    /// Message préparé à un moment clé ; la vue l'ouvre dans l'écran d'envoi de SMS.
    var pendingMessage: PendingMessage?

    private let service: TransitService
    private let location: LocationService
    let motion: MotionService
    /// Annonces vocales (nil : muet, par exemple en aperçu).
    let voice: VoiceGuide?
    private let shareClient: TripShareClient?
    private let activity = LiveActivityController()
    @ObservationIgnored private var loop: Task<Void, Never>?
    @ObservationIgnored private var motionLoop: Task<Void, Never>?
    @ObservationIgnored private var lastMilestone = ""
    @ObservationIgnored private var departuresKey: String?
    @ObservationIgnored private var departuresFetchedAt = Date.distantPast
    @ObservationIgnored private var realtimeFetchedAt = Date.distantPast
    @ObservationIgnored private var statusesFetchedAt = Date.distantPast
    @ObservationIgnored private var lastReplanAt = Date.distantPast
    @ObservationIgnored private var ignoredReason: String?
    @ObservationIgnored private var sharePushedAt = Date.distantPast
    @ObservationIgnored private var sharedMilestone = ""
    @ObservationIgnored private var shareNeedsLegs = false
    @ObservationIgnored private var finished = false
    @ObservationIgnored private var onBoardCheckedAt = Date.distantPast
    @ObservationIgnored private var missedCheckedAt = Date.distantPast
    @ObservationIgnored private var riskSuggestedFor: String?
    /// Recherches d'une solution plus tôt pendant une longue attente : par ligne à prendre et heure de départ.
    @ObservationIgnored private var earlierChecks: [String: Int] = [:]
    @ObservationIgnored private var earlierCheckedAt = Date.distantPast
    @ObservationIgnored private var lastSentArrival: Date?
    @ObservationIgnored private var sentArrived = false
    /// Arrêts et départs de la rame d'après les capteurs, rapprochés des horaires.
    @ObservationIgnored private var observer = RideObserver()
    /// Stations repérées par le Wi-Fi et les antennes (positions iOS sous terre).
    @ObservationIgnored private var stationFixes = StationFixTracker()
    /// Dernière vitesse d'un vrai GPS (précise, position non figée), avec la position et l'heure de la mesure : un arrêt
    /// senti peu après, sans station à portée, est une rame qui file sans secousses.
    @ObservationIgnored private var gpsSpeedFix: (coordinate: Coordinate, accuracy: Double, speed: Double, at: Date)?
    /// Dernier arrêt senti par les capteurs, retenu ou écarté.
    @ObservationIgnored private var sensorStopAt: Date?
    /// Sur le quai sans GPS : les capteurs écoutaient-ils quand la rame devait partir, sans la sentir partir ?
    @ObservationIgnored private var platform = PlatformListening()
    /// Heure de départ de chaque section quand l'horaire l'a dite partie, avant qu'on la retienne au quai.
    @ObservationIgnored private var departureBeforeHold: [String: Date] = [:]
    /// « À quai » sans clignoter : vue à quai, la rame y reste jusqu'à preuve du départ.
    @ObservationIgnored private var dockHold = DockHold()
    /// Heure de la dernière vitesse GPS passée au détecteur de mouvement.
    @ObservationIgnored private var motionFixAt: Date?
    /// Arrivée à l'arrêt de descente retenue tant que les capteurs sentent la rame rouler : section et début.
    @ObservationIgnored private var arrivalHold: (legID: String, since: Date)?
    /// Dernier repère sûr de la rame dans la section : bouton « Je suis à », Wi-Fi d'une station, GPS à quai, portes.
    @ObservationIgnored private var anchor: RideAnchor?
    /// Le trajet d'avant le dernier « Je suis à » : un deuxième geste juste après (mauvais arrêt touché) repart de lui.
    @ObservationIgnored private var manualStationUndo: (journey: Journey, legID: String, at: Date)?
    /// Validation du passe Navigo déjà prise en compte, et heure de validation à l'entrée de chaque section.
    @ObservationIgnored private var handledValidation: Date?
    @ObservationIgnored private var validatedAt: [String: Date] = [:]
    /// Validations de sortie (gare de RER), par section qu'elles finissent.
    @ObservationIgnored private var exitValidations: [String: Date] = [:]
    /// Les trajets que ce guidage a mis dans « Mes trajets » (un par passage au portique), pour les mettre à jour.
    @ObservationIgnored private var recordedTripIDs: Set<String> = []
    /// Ce trajet guidé dans « Mes trajets » (ses passages suivants sont des correspondances), même après un recalcul.
    @ObservationIgnored private var recordKey = ""
    /// Les lignes déjà prises qu'un nouvel itinéraire ne reprend pas : elles restent dans « Mes trajets ».
    @ObservationIgnored private var pastLegs: [Leg] = []
    /// Départ prévu de chaque section au début du suivi : on n'avance jamais une rame de plus de 2 min 30.
    @ObservationIgnored private var plannedDepartures: [String: Date] = [:]
    /// Journal : dernière position notée, dernier état noté.
    @ObservationIgnored private var journalFixAt: Date?
    @ObservationIgnored private var journalStateAt = Date.distantPast
    @ObservationIgnored private var needsSync = false
    @ObservationIgnored private var alightedLegs: Set<String> = []
    /// Sections dont on a rejoint la correspondance (GPS près de l'arrêt de descente ou de la montée suivante) : on ne
    /// les rouvre plus.
    @ObservationIgnored private var transferReached: Set<String> = []
    /// Section crue finie où le GPS nous voit encore rouler : première observation (il en faut deux), reprises faites.
    @ObservationIgnored private var resumeSeen: (legID: String, at: Date)?
    @ObservationIgnored private var resumedCount: [String: Int] = [:]
    /// Sections dont la rame a déjà été retrouvée dans le temps réel (preuve que la correspondance marche).
    @ObservationIgnored private var realtimeTracked: Set<String> = []
    @ObservationIgnored private var missedSuggestedFor: String?
    /// Garde-fous contre les rafales (recalculs, alertes, SMS, partage).
    @ObservationIgnored private var scheduledAlerts: [String: Date] = [:]
    @ObservationIgnored private var lastFollowerProposal = Date.distantPast
    @ObservationIgnored private var shareRetryAt = Date.distantPast
    @ObservationIgnored private var onBoardLegID: String?
    @ObservationIgnored private var missedHandled: Set<String> = []
    /// Annonces déjà faites (une seule fois chacune) et dernières valeurs annoncées.
    @ObservationIgnored private var spokenKeys: Set<String> = []
    /// Les annonces déjà préparées en ligne pour ce trajet (voix naturelle).
    @ObservationIgnored private var preparedPhrases: [String] = []
    @ObservationIgnored private var spokenArrival: Date?
    @ObservationIgnored private var spokenNotice: String?
    @ObservationIgnored private var isStepping = false
    /// Sections dont la montée est confirmée (GPS, capteurs ou bouton).
    @ObservationIgnored private var boardedLegs: Set<String> = []
    /// Localisation et capteurs en marche : au plus tôt 20 minutes avant le départ (`GuidanceLifetime`).
    @ObservationIgnored private(set) var sensorsStarted = false
    /// Trains ratés d'affilée depuis le dernier signe que le voyageur suit le trajet.
    @ObservationIgnored private var missedInARow = 0
    /// Arrivée attendue au dernier signe de suivi (début du guidage, montée constatée, itinéraire choisi).
    @ObservationIgnored private var expectedArrival = Date.distantFuture
    @ObservationIgnored private var countedBoardings = 0
    /// Message « le suivi démarrera 20 minutes avant », et rappel programmé pour ouvrir l'app à l'heure.
    @ObservationIgnored private var waitingNotice: String?
    @ObservationIgnored private var startReminderID: String?
    /// Appelé quand le guidage s'arrête de lui-même (trajet non suivi) : l'app retire la barre du trajet.
    @ObservationIgnored var onEnded: (() -> Void)?
    /// Depuis quand on retient le départ faute de preuve qu'on est à bord.
    @ObservationIgnored private var boardingHeldSince: [String: Date] = [:]
    /// Dernière retenue au quai par section : une retenue reprise après une pause (départ recalé plus tard entre-temps)
    /// recommence son compte au lieu d'hériter de l'ancien (en bus : plus de retenue du tout).
    @ObservationIgnored private var boardingHeldAt: [String: Date] = [:]
    /// Les positions de la dernière minute, pour savoir si l'on attend sans bouger quand iOS ne donne pas de vitesse.
    @ObservationIgnored private var recentFixes: [Stillness.Fix] = []
    /// Dernière fois qu'un vrai GPS nous a vus rouler à la vitesse d'un véhicule (heure du trajet).
    @ObservationIgnored private var vehicleSpeedAt: Date?
    /// Section où le voyageur a dit lui-même être à bord (« Je suis dans… ») : « Je ne suis pas dans… » n'y est plus proposé.
    @ObservationIgnored private var userBoardedLegID: String?
    /// Le dernier arrêt où le GPS a vu passer la rame : le compte des arrêts restants n'y revient plus.
    @ObservationIgnored private var passedStop: PassedStop?
    /// Les arrêts où l'on a vu la rame à quai (section|arrêt) : on ne dit « départ de » que de ceux-là.
    @ObservationIgnored private var dockedStops: Set<String> = []
    @ObservationIgnored private var holdSyncedAt = Date.distantPast
    @ObservationIgnored private var wrongWayWarned: Set<String> = []
    /// Depuis quand chaque mesure dit « mauvais sens » (l'alerte attend 20 s d'affilée).
    @ObservationIgnored private var wrongWaySince: [String: Date] = [:]
    @ObservationIgnored private var wrongWayNotice: String?
    /// Messages masqués d'un geste : ils ne reviennent pas tant qu'ils ne changent pas.
    @ObservationIgnored private var dismissedNotices: Set<String> = []
    @ObservationIgnored private var boardingRealtimeAt = Date.distantPast
    @ObservationIgnored private var platformCache: [String: (points: [Coordinate], center: Coordinate)] = [:]
    /// La voie réelle des sections ferrées, demandée en cours de route quand la recherche ne l'a pas eue.
    @ObservationIgnored private var railTrackTask: Task<Void, Never>?
    /// Guidage arrêté : un passage encore en cours (réseau) ne doit plus rien sauvegarder, envoyer ni dire.
    @ObservationIgnored private var isStopped = false
    /// Message posé par l'état des lignes (le seul que cet état a le droit d'effacer).
    @ObservationIgnored private var statusNotice: String?

    /// En démo, le temps passe 8 fois plus vite pour voir le trajet avancer.
    nonisolated static let demoSpeed = 8.0
    /// Prénom affiché sur la page partagée (réglable dans Réglages).
    nonisolated static let senderKey = "share.senderName"

    init(journey: Journey, service: TransitService, location: LocationService, motion: MotionService, voice: VoiceGuide? = nil,
         shareClient: TripShareClient?,
         plannedArrival: Date? = nil, share: TripShareClient.Created? = nil,
         followers: [Follower] = [], lastSentArrival: Date? = nil, recordKey: String? = nil) {
        let demo = service.isDemo
        // Les captures positionnent déjà le trajet à l'instant voulu. Le redémarrer au départ
        // masquerait l'approche du dernier arrêt et remettrait toutes les scènes sur le premier quai.
        let clock = demo && ScreenshotMode.scene == nil
            ? TripClock(realStart: Date(), tripStart: journey.departure.addingTimeInterval(-45), speed: GuidanceSession.demoSpeed)
            : TripClock(realStart: Date(), tripStart: Date(), speed: 1)
        self.journey = journey
        self.recordKey = recordKey ?? journey.id
        self.plannedArrival = plannedArrival ?? journey.arrival
        self.share = share
        self.followers = followers
        self.lastSentArrival = lastSentArrival
        self.service = service
        self.location = location
        self.motion = motion
        self.voice = voice
        self.shareClient = shareClient
        self.isDemo = demo
        self.clock = clock
        self.progress = TripTracker.progress(for: journey, at: clock.now())
    }

    var now: Date { clock.now() }

    /// Position GPS fiable (jamais en démo).
    var gpsCoordinate: Coordinate? { isDemo ? nil : location.coordinate }
    /// Dans une rame, un GPS imprécis (± 150 m) sert encore une fois recalé sur la voie.
    private var gpsFix: (coordinate: Coordinate, accuracy: Double)? { isDemo ? nil : location.vehicleFix }
    /// Le GPS est perdu depuis 20 s au moins (tunnel, gare souterraine).
    var gpsSignalLost: Bool { !isDemo && location.hasLostSignal(for: 20) }
    /// Les capteurs de mouvement suivent la rame.
    var sensorsActive: Bool { !isDemo && motion.isRunning && motion.phase != .unknown }
    var heading: Double? { isDemo ? nil : location.heading }
    var gpsAccuracy: Double? { isDemo ? nil : location.accuracy }
    /// Un vrai GPS précis en ce moment (avec une vitesse mesurée), qu'il colle ou non au tracé de la ligne.
    var hasLiveGPS: Bool { !isDemo && location.hasGPSSpeed && (location.accuracy ?? .infinity) <= LocationService.maxAccuracy }
    /// Faux si « Position exacte » est désactivée pour Ligne dans Réglages iOS.
    var hasPreciseLocation: Bool { isDemo || location.isPrecise || !location.isAuthorized }

    /// Le quai où monter dans la prochaine ligne, tant qu'on n'est pas à bord.
    var boardingQuay: (coordinate: Coordinate, label: String, line: LineInfo?)? {
        guard progress.phase != .riding, progress.phase != .arrived,
              let leg = upcomingTransit, let coordinate = leg.boardingStop?.coordinate else { return nil }
        // Court : « Voie 2 », « Arrêt C4 » (le repère du poteau dans une gare routière), « Arrêt », « Quai ». La direction
        // est déjà sous la ligne, dans la carte du haut.
        let code = leg.boardingStop.flatMap { LigneFormat.stopCode($0.name) }
        let label = boarding?.platform.map { String(localized: "Voie \($0)") }
            ?? (leg.line?.mode ?? .other).stopLabel(code: code)
        return (coordinate, label, leg.line)
    }

    /// Le quai sur toute sa longueur, le long de la voie (un RER fait jusqu'à 225 m).
    var boardingPlatform: [Coordinate]? {
        guard boardingQuay != nil, let leg = upcomingTransit, let stop = leg.boardingStop?.coordinate,
              let mode = leg.line?.mode, mode != .bus, leg.path.count >= 2 else { return nil }
        // Centré sur la gare, le long de la voie, des deux côtés (le tracé commence au quai de départ).
        let platform = PolylineMath.platform(around: stop, on: leg.path, length: mode.platformLength)
        return platform.count >= 2 ? platform : nil
    }

    /// Le quai à animer : celui où la rame s'arrête (à bord), sinon celui où l'on va monter.
    var platformScene: PlatformScene? {
        let p = progress
        if p.phase == .riding {
            guard let leg = p.leg, let line = leg.line, let stop = stopState.stop,
                  let geometry = platformGeometry(leg: leg, stop: stop) else { return nil }
            let dwellEnd = TripTracker.dwellEnd(stop)
            let arrival: Date, departure: Date
            switch stopState {
            case .docked:
                arrival = min(stop.arrival, now.addingTimeInterval(-1))
                departure = max(dwellEnd, now.addingTimeInterval(2))
            case .departing:
                arrival = stop.arrival
                departure = min(dwellEnd, now)
            default:
                arrival = stop.arrival
                departure = dwellEnd
            }
            return PlatformScene(id: "\(leg.id)-\(stop.id)", points: geometry.points, center: geometry.center,
                                 line: line, arrival: arrival, departure: departure)
        }
        guard p.phase != .arrived, let leg = upcomingTransit, let line = leg.line, let stop = leg.boardingStop,
              let geometry = platformGeometry(leg: leg, stop: stop) else { return nil }
        // La rame entre en station 25 s avant son départ (temps réel compris).
        let soon = leg.departure.timeIntervalSince(now) < 120
        return PlatformScene(id: "\(leg.id)-\(stop.id)", points: geometry.points, center: geometry.center, line: line,
                             arrival: soon ? leg.departure.addingTimeInterval(-25) : nil, departure: soon ? leg.departure : nil)
    }

    private func platformGeometry(leg: Leg, stop: StopTime) -> (points: [Coordinate], center: Coordinate)? {
        let key = "\(leg.id)-\(stop.id)"
        if let cached = platformCache[key] { return cached }
        guard let coordinate = stop.coordinate, let mode = leg.line?.mode, leg.path.count >= 2 else { return nil }
        let points = PolylineMath.platform(around: coordinate, on: leg.path, length: mode.platformLength)
        guard points.count >= 2, let center = PolylineMath.point(on: points, fraction: 0.5) else { return nil }
        platformCache[key] = (points, center)
        return (points, center)
    }

    /// Retard sur l'heure d'arrivée annoncée au départ (positif = en retard).
    var delay: TimeInterval { journey.arrival.timeIntervalSince(plannedArrival) }

    var canShareLive: Bool { shareClient != nil }

    var shareMessage: String {
        ShareText.message(journey: journey, url: share?.url, sender: senderName)
    }

    private var senderName: String? {
        UserDefaults.standard.string(forKey: Self.senderKey)
    }

    /// Prochaine ligne à prendre (après celle en cours si on est déjà à bord).
    var upcomingTransit: Leg? {
        if progress.phase == .riding, let index = progress.legIndex {
            return journey.legs[(index + 1)...].first { $0.kind == .transit }
        }
        return progress.phase == .arrived ? nil : progress.nextTransitLeg
    }

    /// Marche ou correspondance qui mène au quai de `upcomingTransit`.
    var connectionLeg: Leg? {
        guard let target = upcomingTransit,
              let targetIndex = journey.legs.firstIndex(where: { $0.id == target.id }) else { return nil }
        return journey.legs[..<targetIndex].last { $0.kind == .transfer || ($0.kind == .walk && $0.duration > 0) }
    }

    /// Heure à laquelle le voyageur sera sur le quai de la prochaine ligne.
    var readyAt: Date {
        max(now, connectionLeg?.arrival ?? now)
    }

    // MARK: Cycle de vie

    /// `resumed` : trajet repris au lancement de l'app (pas de « C'est parti » une seconde fois).
    func start(resumed: Bool = false) {
        expectedArrival = journey.arrival
        // Trajet retiré de l'écran verrouillé (ou Live Activity fermée par iOS) : on ne le suit plus,
        // la localisation s'arrête avec lui.
        activity.onDismissed = { [weak self] in self?.dismissedFromLockScreen() }
        if !isDemo {
            // Les fonds de carte des lignes souterraines, tant que le réseau est bon.
            MapTilePrefetcher.shared.prefetch(journey)
            TripJournal.shared.start(journey, resumed: resumed)
            startSensorsIfNeeded()
        }
        update()
        upgradeRailTracks()
        activity.start(
            resumed: resumed,
            destination: journey.destination.map { LigneFormat.shortName($0.name) } ?? String(localized: "Destination"),
            state: activityState,
            staleDate: clock.real(progress.legEnd.addingTimeInterval(120))
        )
        lastMilestone = progress.milestone
        save()
        spokenArrival = journey.arrival
        if !resumed { voice?.newTrip() }
        prepareVoice()
        if progress.phase != .arrived && !resumed { voice?.say(VoiceScript.start(journey: journey, now: now)) }
        updateMotion()
        motionLoop = Task { [weak self] in
            while !Task.isCancelled {
                // 5 fois par seconde à l'écran ; une fois par seconde en arrière-plan (capteurs, annonces),
                // assez pour suivre la rame sans vider la batterie.
                // Effets réduits (économie d'énergie) : 2,5 fois par seconde à l'écran.
                let background = UIApplication.shared.applicationState == .background
                try? await Task.sleep(nanoseconds: background ? 1_000_000_000 : (Effects.shared.reduced ? 400_000_000 : 200_000_000))
                guard let self, !Task.isCancelled else { return }
                self.updateMotion()
            }
        }
        // En démo (et pour les captures d'écran), pas de demande d'autorisation des notifications.
        if !isDemo {
            Task {
                if await NotificationService.shared.requestAuthorization() {
                    await rescheduleAlerts()
                    await scheduleStartReminderIfNeeded()
                }
            }
        }
        loop = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: (self?.isDemo ?? false) ? 1_000_000_000 : 3_000_000_000)
                guard let self, !Task.isCancelled else { return }
                await self.step()
            }
        }
    }

    /// `record` : garder dans « Mes trajets » ce qui a été prouvé (validations, montées constatées). `strict` : trajet
    /// abandonné (trains ratés) ; une section validée ne compte que si la montée a aussi été constatée.
    func stop(record: Bool = true, strict: Bool = false) {
        guard !isStopped else { return }
        isStopped = true
        voice?.tripEnded()
        TripJournal.shared.log("fin du guidage")
        #if OUTILS || DEBUG
        RideRecorder.shared.guidanceEnded()
        #endif
        if record && !finished { recordTrip(strict: strict) }
        TripJournal.shared.stop()
        cancelStartReminder()
        loop?.cancel()
        loop = nil
        motionLoop?.cancel()
        motionLoop = nil
        if !isDemo {
            location.stopGuidance()
            motion.stop()
        }
        let arrived = progress.phase == .arrived
        let finalState = activityState
        let activity = self.activity
        NotificationService.shared.enqueueCancellation(prefix: TripAlerts.alightPrefix)
        Task {
            await activity.end(state: finalState, dismissAfter: arrived ? 300 : 0)
        }
        if share != nil {
            Task { await self.pushShare(status: arrived ? .arrived : .stopped) }
        }
        ActiveTripStore.clear()
    }

    /// Localisation et capteurs : seulement à partir de 20 minutes avant le départ. Lancé plus tôt, le guidage
    /// attend sans rien faire tourner en arrière-plan, et un rappel invite à rouvrir l'app le moment venu.
    private func startSensorsIfNeeded() {
        guard !isDemo, !sensorsStarted, !isStopped, !finished else { return }
        guard GuidanceLifetime.sensorsNeeded(now: now, departure: journey.departure) else {
            if notice == nil {
                let text = String(localized: "Départ à \(LigneFormat.time(journey.departure)) : le suivi de votre position démarrera 20 minutes avant.")
                waitingNotice = text
                notice = text
                noticeIsInfo = true
            }
            return
        }
        sensorsStarted = true
        if let waitingNotice, notice == waitingNotice { notice = nil }
        waitingNotice = nil
        TripJournal.shared.log("localisation et capteurs démarrés")
        location.startGuidance()
        motion.start()
        updateMotion()
        cancelStartReminder()
    }

    /// Guidage lancé longtemps à l'avance : « C'est bientôt l'heure de partir » 5 minutes avant le départ.
    private func scheduleStartReminderIfNeeded() async {
        guard !sensorsStarted, !isStopped, var reminder = TripAlerts.leaveNow(for: journey, lead: 300) else { return }
        reminder.title = String(localized: "C'est bientôt l'heure de partir")
        reminder.body += String(localized: " Touchez pour lancer le guidage.")
        startReminderID = reminder.id
        await NotificationService.shared.schedule([reminder], prefix: reminder.id)
    }

    private func cancelStartReminder() {
        guard let id = startReminderID else { return }
        startReminderID = nil
        NotificationService.shared.enqueueCancellation(prefix: id)
    }

    /// Le voyageur ne suit plus ce trajet (trains ratés à répétition, arrivée dépassée depuis longtemps) :
    /// le guidage s'arrête de lui-même, la localisation avec, et une notification le dit. Avant, un trajet
    /// abandonné se décalait sans fin sur le train suivant et gardait la localisation (flèche bleue).
    private func checkAbandoned() -> Bool {
        if boardedLegs.count != countedBoardings {
            countedBoardings = boardedLegs.count
            noteFollowing()
        }
        guard progress.phase != .arrived else { return false }
        let verdict = GuidanceLifetime.verdict(now: now, expectedArrival: expectedArrival,
                                               isRiding: progress.phase == .riding, missedInARow: missedInARow)
        guard verdict != .keep else { return false }
        let destination = journey.destination.map { LigneFormat.shortName($0.name) } ?? String(localized: "votre destination")
        TripJournal.shared.log(verdict == .notFollowed
            ? "guidage arrêté de lui-même : trains ratés à répétition"
            : "guidage arrêté de lui-même : arrivée dépassée depuis longtemps")
        stop(record: true, strict: verdict == .notFollowed)
        let body = verdict == .notFollowed
            ? String(localized: "Vous ne semblez pas suivre le trajet vers \(destination) : le guidage et la localisation sont coupés.")
            : String(localized: "Le trajet vers \(destination) est terminé depuis longtemps : le guidage et la localisation sont coupés.")
        Task { await NotificationService.shared.notifyNow(id: "ligne.guidance.ended", title: String(localized: "Guidage arrêté"), body: body, minimumInterval: 0) }
        onEnded?()
        return true
    }

    private func dismissedFromLockScreen() {
        guard !isStopped, !finished else { return }
        TripJournal.shared.log("trajet retiré de l'écran verrouillé : guidage arrêté")
        stop(record: true)
        onEnded?()
    }

    /// Le voyageur suit le trajet (montée constatée, itinéraire choisi par lui) : les compteurs repartent de zéro.
    private func noteFollowing() {
        missedInARow = 0
        expectedArrival = journey.arrival
    }

    private var activityState: TripActivityAttributes.ContentState {
        TripActivityAttributes.ContentState(progress: progress, journey: journey, now: now, clock: clock)
    }

    private func update() {
        progress = trackedProgress()
        tick += 1
    }

    /// Calcul léger, 5 fois par seconde : capteurs, position et état de la rame affichés.
    private func updateMotion() {
        updateLiveState()
        #if OUTILS || DEBUG
        // Enregistreur de trajets (version de test) : ce que croit l'app, une fois par seconde ou à chaque changement.
        recordState()
        #endif
    }

    private func updateLiveState() {
        noteFix()
        processSensors()
        processStationFix()
        processDoors()
        holdArrivalOnGPS()
        resumeRideOnGPS()
        holdArrivalOnSensors()
        shareRidePosition()
        if !isDemo { journal() }
        let gps = gpsCoordinate
        if let gps, progress.phase != .riding {
            livePosition = gps
            liveIsEstimated = false
            liveSpeed = nil
            if stopState != .moving { stopState = .moving }
            if rideView != nil { rideView = nil }
            return
        }
        let p = trackedProgress()
        livePosition = p.position
        liveIsEstimated = p.positionIsEstimated
        liveSpeed = p.phase == .riding ? (p.positionIsEstimated ? p.speed : location.speed) : nil
        let speed = !isDemo && location.hasGPSSpeed ? location.speed : nil
        var state = TripTracker.stopState(for: p, now: now, position: gps, speed: speed,
                                          speedAccuracy: speed == nil ? nil : location.speedAccuracy)
        if let leg = p.leg, let k = longPlatformStop(in: p) {
            state = .docked(leg.stops[k])
            liveSpeed = 0
        }
        // « À quai » seulement sur un arrêt vu (l'horaire seul dit « arrive à ») : le GPS (ci-dessus), les capteurs qui
        // sentent la rame arrêtée à une station, ou le bouton « Je suis à » touché à l'instant.
        if p.phase == .riding, let leg = p.leg, let docked = observer.dockedStop(in: leg),
           motion.phase == .stopped || (motion.phase != .moving && stationJustConfirmed(on: leg)) {
            state = .docked(docked)
            liveSpeed = 0
        }
        holdDocked(&state, progress: p)
        if let leg = p.leg, p.phase == .riding {
            switch state {
            case .docked(let stop):
                dockedStops.insert("\(leg.id)|\(stop.id)")
            case .departing(let stop) where gps != nil && !dockedStops.contains("\(leg.id)|\(stop.id)"):
                // « Départ de » seulement d'un arrêt où l'on a vu la rame à quai : un bus passait
                // un arrêt sans s'y arrêter, et l'écran disait qu'il en repartait.
                state = .moving
            case .arriving(let stop) where dockedStops.contains("\(leg.id)|\(stop.id)"):
                // Vu à quai à cet arrêt, il en repart au pas : ce n'est pas une arrivée.
                state = .departing(stop)
            default:
                break
            }
        }
        if state != stopState {
            stopState = state
            announceStop(state, in: p)
        }
        // L'avant-dernier arrêt passé sans s'y arrêter (pas de « départ de ») : « prochain arrêt, le vôtre » quand même,
        // une fois la rame bien repartie.
        if state == .moving, gps != nil, (location.speed ?? 0) > 3, p.phase == .riding, p.stopsRemaining == 1,
           let leg = p.leg, let alighting = leg.alightingStop {
            say(VoiceScript.nextIsAlighting(alighting), key: "next-\(leg.id)")
        }
        let view = RideMapPolicy.view(for: p, stopState: stopState, position: p.position,
                                      positionIsEstimated: p.positionIsEstimated, now: now, current: rideView)
        if view != rideView { rideView = view }
    }

    /// Vue à quai, la rame y reste jusqu'à preuve du départ (vitesse GPS nette, position sortie de l'arrêt, capteurs qui la
    /// sentent repartir) ; partie d'après les capteurs, une vitesse dans le bruit ne l'y remet pas. Dans une station
    /// couverte, une vitesse bruitée faisait alterner « à quai » et « repart ».
    private func holdDocked(_ state: inout StopState, progress p: TripProgress) {
        guard !isDemo, p.phase == .riding, let leg = p.leg else {
            dockHold = DockHold()
            return
        }
        let gpsSpeed = location.hasGPSSpeed ? location.speed : nil
        let held = dockHold.apply(state, leg: leg, now: now, position: gpsCoordinate, accuracy: location.accuracy,
                                  speed: gpsSpeed, speedAccuracy: gpsSpeed == nil ? nil : location.speedAccuracy,
                                  sensors: motion.isRunning ? motion.phase : .unknown, sensorsSince: motion.phaseSince)
        if held != state, case .docked = held { liveSpeed = 0 }
        state = held
    }

    /// La progression d'après l'horaire et le GPS, sans que le compte des arrêts d'une section ne remonte
    /// avant un arrêt où le GPS a vu passer la rame.
    private func trackedProgress() -> TripProgress {
        let fix = gpsFix
        var p = TripTracker.progress(for: journey, at: now, userLocation: fix?.coordinate, userAccuracy: fix?.accuracy)
        TripTracker.keepPassed(&p, passed: passedStop)
        if let seen = TripTracker.passedStop(in: p, position: fix?.coordinate, accuracy: fix?.accuracy, current: passedStop) {
            passedStop = seen
        }
        return p
    }

    // MARK: Annonces vocales

    /// Les annonces prévisibles du trajet (rame qui arrive, derniers arrêts, descente, arrivée), préparées en ligne
    /// pour la voix naturelle dès le départ, puis à chaque changement de lignes ou d'arrêts (recalcul) : elles
    /// marchent ainsi sous terre.
    private func prepareVoice() {
        guard let voice, !isStopped, progress.phase != .arrived else { return }
        let phrases = VoiceScript.predictable(for: journey)
        guard phrases != preparedPhrases else { return }
        preparedPhrases = phrases
        voice.prepare(phrases)
    }

    private func say(_ text: String?, key: String, interrupt: Bool = false) {
        guard let text, !text.isEmpty, let voice, voice.isEnabled, !spokenKeys.contains(key) else { return }
        spokenKeys.insert(key)
        voice.say(text, interrupt: interrupt)
    }

    /// La rame arrive à une station, ou repart vers celle où l'on descend.
    private func announceStop(_ state: StopState, in p: TripProgress) {
        guard p.phase == .riding, let leg = p.leg, let alighting = leg.alightingStop else { return }
        switch state {
        case .docked(let stop):
            guard let k = leg.stops.firstIndex(where: { $0.id == stop.id }) else { return }
            let remaining = leg.stops.count - 1 - k
            say(VoiceScript.docked(at: stop, remaining: remaining, isAlighting: stop.id == alighting.id),
                key: "docked-\(leg.id)-\(stop.id)", interrupt: stop.id == alighting.id)
        case .departing(let stop):
            guard let k = leg.stops.firstIndex(where: { $0.id == stop.id }), k == leg.stops.count - 2 else { return }
            say(VoiceScript.nextIsAlighting(alighting), key: "next-\(leg.id)")
        default:
            break
        }
    }

    /// Les autres moments clés : nouvelle étape, sur le quai, la rame arrive, retard, info trafic, arrivée.
    private func announce() {
        guard let voice, voice.isEnabled else { return }
        let p = progress
        if p.phase == .arrived {
            say(VoiceScript.arrived(journey), key: "arrived")
            return
        }
        say(VoiceScript.step(progress: p, journey: journey, boarding: boarding, now: now),
            key: "step-\(p.phase.rawValue)-\(p.legIndex ?? -1)")

        if p.phase != .riding, let leg = upcomingTransit {
            if let here = gpsCoordinate, let quay = leg.boardingStop?.coordinate,
               here.distance(to: quay) <= (leg.line?.mode.atStopTolerance ?? 60) {
                say(VoiceScript.onPlatform(leg: leg, info: boarding, now: now), key: "platform-\(leg.id)")
            }
            let wait = leg.departure.timeIntervalSince(now)
            if wait >= 0 && wait <= 40 {
                say(VoiceScript.trainArriving(leg), key: "train-\(leg.id)", interrupt: true)
            }
        }

        if let previous = spokenArrival, abs(journey.arrival.timeIntervalSince(previous)) >= 180 {
            spokenArrival = journey.arrival
            voice.say(VoiceScript.arrivalChanged(journey, by: journey.arrival.timeIntervalSince(previous)))
        }
        if let suggestion {
            say(String(localized: "\(VoiceScript.spoken(suggestion.reason)). Un nouvel itinéraire vous est proposé."), key: "suggestion-\(suggestion.reason)")
        } else if let notice, notice != spokenNotice {
            spokenNotice = notice
            voice.say(VoiceScript.spoken(notice))
        }
    }

    // MARK: Capteurs (sous terre)

    /// Arrêts et départs de la rame détectés par l'accéléromètre, rapprochés des horaires ;
    /// descente détectée quand on se met à marcher, rame à quai.
    private func processSensors() {
        guard !isDemo, motion.isRunning else { return }
        feedMotionDetector()
        let events = motion.drainEvents()
        listenOnPlatform(events)
        // Un vrai GPS est là : c'est lui qui recale la rame. Les capteurs ne servent que sans lui
        // (sous terre), et repartent alors de zéro, sur un horaire que le GPS a gardé juste.
        if gpsCoordinate != nil, location.hasGPSSpeed {
            if observer.legID != nil { observer = RideObserver() }
            return
        }
        let riding = progress.phase == .riding
        let followed: Int?
        if riding {
            followed = progress.legIndex
        } else if progress.phase != .arrived, gpsCoordinate == nil || !location.hasGPSSpeed, let leg = upcomingTransit {
            // Avant de monter, seulement sans GPS (sous terre) : en surface, le GPS dit mieux si la rame
            // est partie avec nous ; un tapis roulant ou un escalator vibre comme une rame.
            followed = journey.legs.firstIndex { $0.id == leg.id }
        } else {
            followed = nil
        }
        guard let index = followed else { return }
        let leg = journey.legs[index]
        for event in events {
            let gap = event.gapStart.map { " (après coupure depuis \(TripJournal.time($0)))" } ?? ""
            // Règle qui a conclu (baromètre, poussée…), pour relire le trajet ensuite.
            let cause = event.cause.map { " [\($0.rawValue)]" } ?? ""
            if gpsContradicts(event, leg: leg) {
                TripJournal.shared.log("capteurs \(event.kind.rawValue) depuis \(TripJournal.time(event.at))\(gap)\(cause) ignoré : le GPS voyait la rame rouler")
                // À bord : le départ qui suit (ou celui-ci) n'est pas celui d'une station. Sur le quai : rien.
                guard riding else { continue }
                observer.noteIgnoredStop(in: leg)
                if event.kind == .stopped { continue }
            } else {
                TripJournal.shared.log("capteurs \(event.kind.rawValue) depuis \(TripJournal.time(event.at))\(gap)\(cause)")
            }
            if let observation = observer.handle(event, journey: journey, legIndex: index, riding: riding) {
                observe(observation, boarding: !riding)
            }
        }
        let ridingNow = progress.phase == .riding
        // Pendant qu'on marche ou qu'on manipule l'iPhone, l'état de la rame n'est plus mesuré : on ne la retient pas.
        let measuring = !motion.isUserActive && !motion.isWalking()
        let measured: TrainMotionPhase = measuring ? motion.phase : .unknown
        // La rame accélère ou freine encore (poussée au seuil de départ) : elle roule, son arrivée peut attendre.
        let pushing: Bool? = measuring ? motion.push >= motion.threshold : nil
        if let observation = observer.tick(now: now, journey: journey, legIndex: index, riding: ridingNow, phase: measured,
                                           pushing: pushing) {
            observe(observation, boarding: !ridingNow)
        }

        // On marche alors que la rame est à quai à l'arrêt de descente : on est descendu.
        if progress.phase == .riding, let i = progress.legIndex, motion.isWalking() {
            let leg = journey.legs[i]
            let docked = observer.legID == leg.id && observer.dockedSince != nil ? observer.station : nil
            if Alighting.byWalking(leg: leg, dockedStop: docked, motion: motion.phase, walkingFor: motion.walkingDuration(), now: now) {
                alight(legIndex: i, at: docked == leg.stops.count - 1 ? (observer.dockedSince ?? now) : now)
            }
        }
    }

    /// Le détecteur de mouvement : les réglages de la ligne suivie (le RER pousse et freine plus doucement que le
    /// métro), et chaque nouvelle vitesse GPS assez précise (une rame lancée n'est pas arrêtée ; une position figée,
    /// resservie par iOS, ne dit rien).
    private func feedMotionDetector() {
        let leg = progress.phase == .riding ? progress.leg : upcomingTransit
        motion.use(mode: leg?.line?.mode)
        guard let fix = location.speedFix, fix.at != motionFixAt, fix.accuracy <= 65 else { return }
        motionFixAt = fix.at
        motion.noteGPS(speed: fix.speed, speedAccuracy: fix.speedAccuracy, frozen: fix.frozen, at: fix.at)
        if !fix.frozen { gpsSpeedFix = (fix.coordinate, fix.accuracy, fix.speed, fix.at) }
    }

    /// Le GPS voyait la rame lancée peu avant (pont, tranchée, gare couverte) : un arrêt senti sans station à portée est
    /// une rame qui file sans secousses (« à quai » en pleine vitesse, loin de la gare) ; un départ senti dans les 30 s,
    /// sans arrêt senti depuis la mesure, n'en est pas un (elle roulait déjà). Avant : 30 s de refus comptées à partir du
    /// moment où l'app lisait une vitesse déjà vieille ; l'arrêt à la station suivante passait inaperçu.
    private func gpsContradicts(_ event: TrainMotionEvent, leg: Leg) -> Bool {
        defer { if event.kind == .stopped { sensorStopAt = event.at } }
        guard let fix = gpsSpeedFix, fix.speed >= 3 else { return false }
        switch event.kind {
        case .stopped:
            return !SensorStopCheck.gpsAllowsStop(leg: leg, position: fix.coordinate, accuracy: fix.accuracy, speed: fix.speed,
                                                  fixAt: fix.at, stopAt: event.at)
        case .moving:
            let docked = observer.legID == leg.id && observer.dockedSince != nil
            return !docked && event.at < fix.at.addingTimeInterval(30) && (sensorStopAt ?? .distantPast) <= fix.at
        }
    }

    /// Sur le quai sans GPS : les capteurs écoutent (ni geste, ni marche), et sentent ou non une rame partir.
    private func listenOnPlatform(_ events: [TrainMotionEvent]) {
        for event in events where event.kind == .moving { platform.noteDeparture(at: event.at) }
        platform.note(listening: !motion.isUserActive && !motion.isWalking(), at: Date())
    }

    /// Un vrai GPS voit la rame immobile : vitesse sous 0,8 m/s, à sa précision près (dans une station couverte, une rame
    /// à quai « roule » à 1 ou 2 m/s, à ± 2 m/s).
    private var gpsSeesTrainStill: Bool {
        guard location.hasGPSSpeed, let speed = location.speed else { return false }
        return GPSSpeed.isStill(speed, accuracy: location.speedAccuracy)
    }

    /// La même confirmation sert à l'affichage et au recalage. Un feu après le départ ne rouvre pas l'arrêt.
    private func longPlatformStop(in p: TripProgress) -> Int? {
        guard !isDemo, motion.isRunning, motion.phase == .stopped, let since = motion.phaseSince,
              !motion.isUserActive, !motion.isWalking(), location.hasGPSSpeed, let speed = location.speed,
              let leg = p.leg, let k = TripTracker.longPlatformStop(in: p, now: now, fixes: recentFixes,
                                                                    speed: speed, stoppedSince: since) else { return nil }
        let stop = leg.stops[k]
        if dockedStops.contains("\(leg.id)|\(stop.id)") {
            guard case .docked(let current) = stopState, current.id == stop.id else { return nil }
        }
        return k
    }

    /// Le bouton « Je suis à » vient d'être touché pour cette section (moins d'une minute).
    private func stationJustConfirmed(on leg: Leg) -> Bool {
        guard let undo = manualStationUndo, undo.legID == leg.id else { return false }
        return Date().timeIntervalSince(undo.at) < 60
    }

    /// L'arrêt de descente n'est jamais décrété par l'horaire seul quand les capteurs sentent la rame rouler : son
    /// arrivée recule par pas de 10 s, 90 s au plus, jusqu'à l'arrêt vu (capteurs, GPS), aux pas après l'arrêt, au
    /// passe ou au bouton. En métro : trajet clos 8 s avant la station, la rame freinait encore.
    private func holdArrivalOnSensors() {
        guard !isDemo, progress.phase == .riding, let index = progress.legIndex else { return }
        let leg = journey.legs[index]
        let last = leg.stops.count - 1
        guard leg.kind == .transit, last >= 1, now >= leg.arrival.addingTimeInterval(-2),
              motion.isRunning, motion.phase == .moving, !motion.isWalking(),
              !gpsSeesTrainStill else { return }
        if arrivalHold?.legID != leg.id {
            arrivalHold = (leg.id, now)
            TripJournal.shared.log("capteurs : la rame roule encore, arrivée retenue")
        }
        guard let hold = arrivalHold, now.timeIntervalSince(hold.since) < 90 else { return }
        journey = journey.arrived(legIndex: index, stopIndex: last, at: now.addingTimeInterval(10))
        update()
    }

    /// Partage à bord : à bord d'une ligne, avec un vrai GPS (en surface), les positions de la rame partent par lots
    /// toutes les 20 s, sous un identifiant tiré au hasard pour la section ; rien à pied, rien sous terre.
    private func shareRidePosition() {
        guard !isDemo, let crowd, CrowdSharing.isEnabled else { return }
        let leg = progress.phase == .riding ? progress.leg : nil
        guard let probe = crowdRecorder.record(leg: leg, fix: location.lastFix, hasGPS: location.hasGPSSpeed, now: Date()) else { return }
        Task.detached(priority: .utility) { try? await crowd.send(probe) }
    }

    /// À bord, la première fois : dire que la position est partagée (activé par défaut), avec « Ne pas partager » ;
    /// une seule fois, le réglage se change ensuite dans Réglages.
    var asksCrowdSharing: Bool {
        crowd != nil && !isDemo && !crowdAnswered && !CrowdSharing.wasAsked && progress.phase == .riding
    }

    /// « Il y a du monde ? » : une fois par section, une minute après le départ, jusqu'à 30 s avant la descente.
    /// PRIM ne donne pas l'affluence : ce sont les voyageurs qui la disent à ceux qui attendent ce véhicule.
    var asksCrowding: Bool {
        guard crowd != nil, !isDemo, !asksCrowdSharing, progress.phase == .riding, let leg = progress.leg,
              leg.kind == .transit, !crowdingAskedLegs.contains(leg.id) else { return false }
        return now >= leg.departure.addingTimeInterval(60) && now <= leg.arrival.addingTimeInterval(-30)
    }

    /// À l'arrivée, si le trajet a eu au moins 5 min de retard : de quoi demander un justificatif au transporteur.
    var delayedTrip: TripRecord? {
        guard !isDemo, let record = TripRecord.make(from: journey, endedAt: now), (record.arrivalDelay ?? 0) >= 300 else { return nil }
        return record
    }

    /// La sortie à prendre en descendant de la section en cours (ou de la prochaine), et où monter dans la rame pour en
    /// être au plus près (d'après la position de la sortie le long du quai).
    var exitAdvice: (exit: StationAccess, position: BoardingPosition?)? {
        let index: Int?
        if progress.phase == .riding {
            index = progress.legIndex
        } else if let next = progress.nextTransitLeg {
            index = journey.legs.firstIndex { $0.id == next.id }
        } else {
            index = nil
        }
        guard let index, let exit = StationExits.exit(after: index, in: journey) else { return nil }
        return (exit, StationExits.boardingPosition(for: journey.legs[index], toward: exit))
    }

    /// Bus le soir (22 h – 6 h) : la descente à la demande entre deux arrêts, rappelée une fois par section.
    private var nightBusLeg: Leg? {
        let leg = progress.phase == .riding ? progress.leg : progress.nextTransitLeg
        guard let leg, NightBus.offersStopOnRequest(leg) else { return nil }
        return leg
    }

    var showsNightBusTip: Bool {
        guard !isDemo, let leg = nightBusLeg else { return false }
        return !nightBusTipDismissed.contains(leg.id) && !asksCrowdSharing && !asksCrowding
    }

    func dismissNightBusTip() {
        if let leg = nightBusLeg { nightBusTipDismissed.insert(leg.id) }
    }

    /// L'affluence d'un toucher (nil : pas de réponse), rattachée par le serveur au véhicule où l'on est.
    func reportCrowding(_ level: CrowdLevel?) {
        guard let leg = progress.leg else { return }
        crowdingAskedLegs.insert(leg.id)
        guard let level, let crowd,
              let report = CrowdingReport.make(leg: leg, level: level, ride: CrowdSharing.isEnabled ? crowdRecorder.ride : nil) else { return }
        TripJournal.shared.log("affluence signalée : \(level.title)")
        Statistiques.action("affluence")
        Task.detached(priority: .utility) { try? await crowd.report(report) }
    }

    func answerCrowdSharing(_ share: Bool) {
        CrowdSharing.answer(share)
        crowdAnswered = true
        TripJournal.shared.log("partage à bord : \(share ? "accepté" : "refusé")")
    }

    /// Ce qui s'est vraiment passé va dans l'historique des trajets et des dépenses : un trajet par passage au portique
    /// (validation Navigo), avec la ligne prise depuis ; sans validation, les lignes où la montée a été constatée. Jamais
    /// une section d'après l'heure seule : un funiculaire, pas pris, avait été ajouté à un
    /// guidage arrêté à la station d'avant. Appelé à chaque passage au portique (la ligne s'affiche tout de suite) et à la fin.
    private func recordTrip(strict: Bool = false) {
        guard !isDemo else { return }
        let history = TripHistory.shared
        var ride = journey
        ride.id = recordKey
        ride.legs = pastLegs + journey.legs
        let since = min(journey.departure, ride.transitLegs.first?.departure ?? journey.departure).addingTimeInterval(-45 * 60)
        // Les passages déjà rattachés à un autre trajet guidé (guidage d'avant une reprise) ne servent pas deux fois.
        let claimed = history.trips.filter { $0.source == .guidance && $0.journey != recordKey }.flatMap { $0.validations ?? [] }
        let stored = history.validations.filter { validation in
            validation.date >= since && validation.date <= now.addingTimeInterval(5)
                && !claimed.contains { abs($0.timeIntervalSince(validation.date)) < 2 }
        }
        var passes = RidePasses(entries: validatedAt, exits: exitValidations).completed(with: stored, in: ride, until: now)
        if strict { passes = passes.keeping(boarded: boardedLegs) }
        let records = TripRecord.records(from: ride, endedAt: now, passes: passes, boarded: boardedLegs)
        history.record(records, replacing: recordedTripIDs)
        recordedTripIDs = Set(records.map(\.id))
        let summary = records.map { "\($0.origin) → \($0.destination) [\($0.lines.map(\.code).joined(separator: " "))]" }
        TripJournal.shared.log("mes trajets : \(summary.isEmpty ? "rien de prouvé" : summary.joined(separator: " ; "))")
    }

    /// Le passe Navigo vient d'être validé (automatisation Raccourcis « Transaction ») : on entre dans la
    /// station de la prochaine ligne (le quai est à une minute), ou, en fin de section, on sort de la gare.
    private func processValidation() {
        guard let at = NavigoValidations.last, now.timeIntervalSince(at) < 300, at <= now.addingTimeInterval(5),
              handledValidation.map({ at > $0 }) ?? true else { return }
        handledValidation = at
        TripJournal.shared.log("validation du passe Navigo à \(TripJournal.time(at))")
        if progress.phase == .riding, let index = progress.legIndex {
            let leg = journey.legs[index]
            // Bus, tram : on valide en montant, jamais en descendant. Pas encore vu à bord, au début de la section :
            // c'est la montée. Bus en retard : la validation en montant avait clos le trajet (« descendu »).
            if leg.line?.mode.sharesTheRoad == true, !isAboard(leg), isBoardingWindow(leg, at: at) {
                if leg.line?.mode == .bus {
                    boardOnValidation(legIndex: index, at: at)
                } else {
                    // Tram : on valide sur le quai, avant que la rame n'arrive.
                    validatedAt[leg.id] = at
                    if let stop = leg.boardingStop { TripHistory.shared.name(validationAt: at, station: stop.name) }
                    recordTrip()
                }
                return
            }
            // Bus, tram : loin de l'arrêt de descente d'après le GPS (ou en roulant), la validation s'est faite à bord.
            // C'est la montée si on ne l'avait pas vue (monté à un autre arrêt que prévu, validé bus reparti), jamais
            // la descente suivie de la montée dans le bus d'après.
            if leg.line?.mode.sharesTheRoad == true {
                let next = journey.legs[(index + 1)...].first(where: { $0.kind == .transit })
                let fix = gpsFix
                let leaves = Alighting.validationLeavesRide(leg: leg, next: next, position: fix?.coordinate, accuracy: fix?.accuracy,
                                                            speed: location.hasGPSSpeed ? location.speed : nil,
                                                            stopsRemaining: progress.stopsRemaining, now: now)
                if !leaves {
                    if !isAboard(leg), leg.line?.mode == .bus {
                        boardOnValidation(legIndex: index, at: at)
                    } else {
                        TripJournal.shared.log("validation à bord, loin de l'arrêt de descente : pas une descente")
                        if validatedAt[leg.id] == nil { validatedAt[leg.id] = at }
                        recordTrip()
                    }
                    return
                }
            }
            // En fin de section : validation de sortie (RER hors de Paris) ou de correspondance.
            guard isNearEndOfRide else { return }
            alight(legIndex: index, at: at.addingTimeInterval(-30))
            let next = journey.legs[(index + 1)...].first(where: { $0.kind == .transit })
            if let next, leg.line?.mode.sharesTheRoad == true {
                // Descendu du bus : personne ne valide en sortant, c'est l'entrée de la ligne suivante (et, pour un
                // autre bus, la montée dedans).
                if next.line?.mode == .bus, let nextIndex = journey.legs.firstIndex(where: { $0.id == next.id }) {
                    boardOnValidation(legIndex: nextIndex, at: at)
                    return
                }
                validatedAt[next.id] = at
                if let stop = next.boardingStop { TripHistory.shared.name(validationAt: at, station: stop.name) }
                departuresKey = nil
                if let line = next.line { showBriefly(String(localized: "Passe validé : direction le quai du \(line.displayName).")) }
            } else if let next,
               next.line?.mode.staysInRailNetwork == true, leg.line?.mode.staysInRailNetwork == true,
               let from = leg.alightingStop, let to = next.boardingStop, Self.sameStation(from, to) {
                // Portique de correspondance (RER → métro) : l'entrée de la ligne suivante, pas une sortie.
                validatedAt[next.id] = at
                TripHistory.shared.name(validationAt: at, station: to.name)
                departuresKey = nil
                if let line = next.line { showBriefly(String(localized: "Passe validé : direction le quai du \(line.displayName).")) }
            } else {
                exitValidations[leg.id] = at
                TripHistory.shared.markExit(validationAt: at, station: leg.alightingStop?.name)
                showBriefly(String(localized: "Passe validé : vous êtes descendu."))
            }
            recordTrip()
        } else if progress.phase != .arrived, let resumed = resumeRideOnGPS(validated: true) {
            // Encore dans le bus d'avant (GPS : à sa vitesse, sur sa ligne) : la validation s'est faite à bord, pas à
            // l'arrêt suivant.
            let leg = journey.legs[resumed]
            if validatedAt[leg.id] == nil { validatedAt[leg.id] = at }
            TripJournal.shared.log("validation à bord de la section \(resumed) reprise")
            recordTrip()
        } else if progress.phase != .arrived, let leg = upcomingTransit {
            // Descendu du RER ou du train, en correspondance : la première validation est la sortie de la gare (hors de
            // Paris), pas la montée dans le bus. Elle était comptée comme montée : « vous êtes dans le bus » dans le
            // hall de la gare, puis un bus qui « roulait » sans nous. La montée viendra d'une autre validation, du
            // GPS ou des capteurs.
            if progress.phase == .transfer, leg.line?.mode.sharesTheRoad == true, let index = progress.legIndex,
               let previous = journey.legs[..<index].last(where: { $0.kind == .transit }),
               previous.line?.mode == .rer || previous.line?.mode == .train,
               exitValidations[previous.id] == nil, at.timeIntervalSince(previous.arrival) < 6 * 60 {
                exitValidations[previous.id] = at
                TripHistory.shared.markExit(validationAt: at, station: previous.alightingStop?.name)
                showBriefly(String(localized: "Passe validé : vous êtes sorti de la gare."))
                recordTrip()
                return
            }
            // À l'arrêt, le bus arrive : on valide en y montant.
            if leg.line?.mode == .bus, isBoardingWindow(leg, at: at), let index = journey.legs.firstIndex(where: { $0.id == leg.id }) {
                boardOnValidation(legIndex: index, at: at)
                return
            }
            validatedAt[leg.id] = at
            if let stop = leg.boardingStop { TripHistory.shared.name(validationAt: at, station: stop.name) }
            departuresKey = nil   // la rame qu'on prendra se recalcule tout de suite
            if let line = leg.line { showBriefly(String(localized: "Passe validé : direction le quai du \(line.displayName).")) }
            // « Mes trajets » montre tout de suite ce passage avec sa ligne.
            recordTrip()
        }
    }

    /// Vu à bord de cette section : montée détectée (GPS, capteurs, Wi-Fi d'une station), bouton ou validation.
    private func isAboard(_ leg: Leg) -> Bool {
        boardedLegs.contains(leg.id) || onBoardLegID == leg.id || (observer.legID == leg.id && observer.departedAt != nil)
    }

    /// Au moment de monter : près de l'arrêt de montée d'après le GPS, ou, sans GPS, avant le deuxième arrêt (3 min
    /// de marge pour un bus en retard). Sans arrêt entre la montée et la descente, 3 min après l'heure de départ : plus
    /// tard, c'est plutôt l'entrée de la ligne suivante.
    private func isBoardingWindow(_ leg: Leg, at: Date) -> Bool {
        guard leg.stops.count >= 2 else { return false }
        if let here = gpsCoordinate, let stop = leg.boardingStop?.coordinate, let mode = leg.line?.mode {
            return here.distance(to: stop) <= mode.atStopTolerance + 120
        }
        let limit = leg.stops.count >= 3 ? leg.stops[1].arrival : leg.departure
        return at < limit.addingTimeInterval(180)
    }

    /// Validation en montant dans un bus (ou un tram) : on est à bord. Il part maintenant s'il est en retard sur
    /// l'horaire (il était encore à l'arrêt), sinon à l'heure prévue.
    private func boardOnValidation(legIndex index: Int, at: Date) {
        let leg = journey.legs[index]
        TripJournal.shared.log("montée détectée (validation) section \(index)")
        validatedAt[leg.id] = at
        onBoardLegID = leg.id
        boardedLegs.insert(leg.id)
        boardingHeldSince[leg.id] = nil
        missedHandled.insert(leg.id)
        if let stop = leg.boardingStop { TripHistory.shared.name(validationAt: at, station: stop.name) }
        // Bus pas encore parti (terminus) : il part à son heure, le voyageur l'attend à bord.
        let updated = leg.departure < at
            ? journey.departed(legIndex: index, stopIndex: 0, at: at.addingTimeInterval(10))
            : journey.boardedBeforeDeparture(legIndex: index, at: at)
        if updated != journey {
            journey = updated
            update()
        }
        refreshSuggestionAfterBoarding(leg)
        if let line = leg.line { showBriefly(String(localized: "Passe validé : vous êtes dans le \(line.displayName).")) }
        needsSync = true
        recordTrip()
    }

    /// Deux arrêts de la même gare (descente puis montée) : même nom, ou à 300 m l'un de l'autre.
    private static func sameStation(_ a: StopTime, _ b: StopTime) -> Bool {
        if let x = a.coordinate, let y = b.coordinate, x.distance(to: y) <= 300 { return true }
        return StationName.same(a.name, b.name)
    }

    /// Le GPS voit la rame encore lancée avant l'arrêt de descente (viaduc, surface) : la section ne se
    /// termine pas avant qu'elle y soit. Sinon l'app passe à la correspondance 30 s trop tôt, comme sur le
    /// viaduc d'un métro aérien.
    private func holdArrivalOnGPS() {
        guard !isDemo, location.hasGPSSpeed, let fix = gpsFix else { return }
        let speed = location.speed ?? 0
        let index: Int
        if progress.phase == .riding, let i = progress.legIndex {
            index = i
        } else if let i = journey.legs.lastIndex(where: { $0.kind == .transit && $0.arrival <= now }),
                  !alightedLegs.contains(journey.legs[i].id),
                  // Fin de section décrétée par l'horaire il y a peu : la rame roule peut-être encore. Lancé à la
                  // vitesse d'un véhicule sur sa ligne, on y est encore même bien plus tard (bus très en retard),
                  // tant que la suite du trajet n'a pas commencé.
                  now.timeIntervalSince(journey.legs[i].arrival) < (speed >= 3 ? 900 : 120),
                  !nextRideStarted(after: i) {
            index = i
        } else {
            return
        }
        let leg = journey.legs[index]
        guard leg.stops.count >= 2, leg.arrival <= now.addingTimeInterval(20),
              let eta = gpsEarliestArrival(leg, fix: fix, speed: speed), eta > leg.arrival.addingTimeInterval(5) else { return }
        // Section déjà finie par l'horaire : on ne la rouvre que pour un vrai bout de route. Pour quelques secondes,
        // l'écran revenait au bus puis repartait à la correspondance.
        if progress.phase != .riding || progress.legIndex != index, eta < now.addingTimeInterval(20) { return }
        TripJournal.shared.log("GPS : la rame roule encore, arrivée au plus tôt \(TripJournal.time(eta))")
        journey = journey.arrived(legIndex: index, stopIndex: leg.stops.count - 1, at: eta)
        update()
        needsSync = true
    }

    /// D'après un GPS précis, la rame n'arrivera pas à l'arrêt où descendre avant cette heure : encore lancée avant
    /// lui, ou arrêtée (feu, arrêt intermédiaire, bouchon) nettement avant. nil près de l'arrêt, ou en marchant.
    private func gpsEarliestArrival(_ leg: Leg, fix: (coordinate: Coordinate, accuracy: Double), speed: Double) -> Date? {
        if let eta = Alighting.earliestArrival(leg: leg, position: fix.coordinate, accuracy: fix.accuracy, speed: speed, now: now) {
            return eta
        }
        guard speed < 3, !motion.isWalking() else { return nil }
        return Alighting.stillBefore(leg: leg, position: fix.coordinate, accuracy: fix.accuracy, now: now)
    }

    /// La section d'avant (bus, tram, train) qu'on croyait finie, alors que le GPS montre qu'on y est encore : à la vitesse
    /// d'un véhicule, sur sa ligne, dans son sens, nettement avant l'arrêt de descente, sans être passé par la
    /// correspondance. Elle reprend jusqu'à cet arrêt. Validation dans le bus prise pour la montée dans le suivant, bus
    /// très en retard fini par l'horaire : l'app envoyait à pied vers un arrêt à 2,5 km, en plein trajet dans le bus.
    /// Renvoie la section reprise.
    @discardableResult
    private func resumeRideOnGPS(validated: Bool = false) -> Int? {
        guard let found = previousRideStillAboard() else { return nil }
        let index = found.index, eta = found.eta
        let leg = journey.legs[index]
        // Deux observations à 8 s d'écart au moins (une vitesse isolée peut tromper), sauf passe validé à bord.
        if !validated {
            guard let seen = resumeSeen, seen.legID == leg.id, Date().timeIntervalSince(seen.at) <= 30 else {
                resumeSeen = (leg.id, Date())
                return nil
            }
            guard Date().timeIntervalSince(seen.at) >= 8 else { return nil }
        }
        resumeSeen = nil
        resumedCount[leg.id, default: 0] += 1
        alightedLegs.remove(leg.id)
        boardedLegs.insert(leg.id)
        if let next = journey.legs[(index + 1)...].first(where: { $0.kind == .transit }) {
            // La montée dans la ligne suivante venait de la même erreur : la correspondance n'a pas été rejointe.
            boardedLegs.remove(next.id)
            missedHandled.remove(next.id)
            if let entry = validatedAt.removeValue(forKey: next.id), validatedAt[leg.id] == nil { validatedAt[leg.id] = entry }
            if onBoardLegID == next.id { onBoardLegID = leg.id }
        }
        let speed = Int(((location.speed ?? 0) * 3.6).rounded())
        TripJournal.shared.log("GPS : encore dans la section \(index) (\(speed) km/h sur sa ligne), reprise jusqu'à l'arrivée au plus tôt \(TripJournal.time(eta))")
        journey = journey.arrived(legIndex: index, stopIndex: leg.stops.count - 1, at: eta)
        update()
        if let line = leg.line, let stop = leg.alightingStop {
            showBriefly(String(localized: "Toujours dans le \(line.displayName) : guidage jusqu'à \(LigneFormat.shortName(stop.name))."))
        }
        needsSync = true
        recordTrip()
        return index
    }

    /// La dernière section en transport finie (par l'horaire, une descente ou une validation crue telles), si le GPS
    /// montre qu'on y roule encore et qu'on n'est pas passé par sa correspondance, avec l'arrivée au plus tôt.
    private func previousRideStillAboard() -> (index: Int, eta: Date)? {
        guard !isDemo, location.hasGPSSpeed, let fix = gpsFix, progress.phase != .riding, progress.phase != .arrived,
              let index = journey.legs.lastIndex(where: { $0.kind == .transit && $0.arrival <= now }) else { return nil }
        let leg = journey.legs[index]
        noteTransferReached(legIndex: index, fix: fix)
        guard !transferReached.contains(leg.id), now.timeIntervalSince(leg.arrival) < 30 * 60,
              (resumedCount[leg.id] ?? 0) < 3,
              let eta = OnBoard.stillAboard(leg: leg, position: fix.coordinate, accuracy: fix.accuracy,
                                            course: location.course, speed: location.speed, now: now) else { return nil }
        // En train ou en métro, la correspondance se fait souvent sous terre, hors de vue du GPS : si la position
        // convient aussi à la ligne suivante, c'est plutôt elle. Un bus, lui, ne se prend qu'à son arrêt, en surface.
        if leg.line?.mode.sharesTheRoad != true,
           let match = OnBoard.detect(in: journey, at: fix.coordinate, course: location.course, speed: location.speed, now: now,
                                      fromLeg: index + 1, maxDistance: max(80, fix.accuracy + 30)), match.legIndex > index {
            return nil
        }
        return (index, eta)
    }

    /// Passé par la correspondance de la section `legIndex` (près de son arrêt de descente, ou de la montée suivante) :
    /// cette section ne se rouvre plus, même si l'on roule ensuite sur sa ligne (bus suivant sur la même route).
    private func noteTransferReached(legIndex index: Int, fix: (coordinate: Coordinate, accuracy: Double)) {
        let leg = journey.legs[index]
        guard !transferReached.contains(leg.id), fix.accuracy <= 65 else { return }
        let next = journey.legs[(index + 1)...].first(where: { $0.kind == .transit })
        let points: [(Coordinate?, TransitMode)] = [
            (leg.alightingStop?.coordinate, leg.line?.mode ?? .bus),
            (next?.boardingStop?.coordinate, next?.line?.mode ?? .bus),
        ]
        let reached = points.contains { point, mode in
            point.map { fix.coordinate.distance(to: $0) <= max(150, mode.atStopTolerance + 100) } ?? false
        }
        if reached { transferReached.insert(leg.id) }
    }

    /// La section en transport d'après a commencé : on y est monté, ou son heure de départ est passée.
    private func nextRideStarted(after index: Int) -> Bool {
        guard let next = journey.legs[(index + 1)...].first(where: { $0.kind == .transit }) else { return false }
        return boardedLegs.contains(next.id) || onBoardLegID == next.id || now >= next.departure
    }

    /// Garde les positions de la dernière minute (pas celles qu'iOS ressert, figées).
    private func noteFix() {
        guard !isDemo, !location.isFrozen, let fix = location.lastFix, fix.at != recentFixes.last?.at else { return }
        recentFixes.append(Stillness.Fix(coordinate: fix.coordinate, accuracy: fix.accuracy, at: fix.at))
        let horizon = Date().addingTimeInterval(-60)
        recentFixes.removeAll { $0.at < horizon }
        if location.hasGPSSpeed, let speed = location.speed, speed >= 4, fix.accuracy <= 65 { vehicleSpeedAt = now }
    }

    /// Bus, tram : un GPS précis nous voit immobile, et ne nous a pas vus rouler depuis `start`. Où que l'on soit :
    /// l'arrêt donné par PRIM est parfois à 200 m de celui où l'on attend vraiment le bus. On n'est pas dedans.
    private func standingWithoutRide(since start: Date) -> Bool {
        guard !isDemo, !location.isFrozen, let fix = location.lastFix, fix.accuracy <= 40,
              Date().timeIntervalSince(fix.at) < 15 else { return false }
        if let rode = vehicleSpeedAt, rode >= start { return false }
        if location.hasGPSSpeed, let speed = location.speed { return speed < 1 }
        return Stillness.isStill(recentFixes, now: Date())
    }

    /// Immobile près de l'arrêt de montée d'après les positions seules (sans vitesse GPS, à l'abri).
    private func isStillNear(_ stop: StopTime, mode: TransitMode) -> Bool {
        guard let here = gpsCoordinate, let coordinate = stop.coordinate,
              here.distance(to: coordinate) <= mode.atStopTolerance + 60 else { return false }
        return Stillness.isStill(recentFixes, now: Date())
    }

    /// Le journal du trajet : chaque position iOS, et l'état du guidage toutes les 2 s.
    private func journal() {
        if let fix = location.lastFix, fix.at != journalFixAt {
            journalFixAt = fix.at
            TripJournal.shared.log(String(format: "position %.5f,%.5f ±%.0f m vitesse %.1f %@", fix.coordinate.latitude, fix.coordinate.longitude,
                                          fix.accuracy, location.speed ?? -1, location.hasGPSSpeed ? "GPS" : "Wi-Fi/antennes"))
        }
        guard Date().timeIntervalSince(journalStateAt) >= 2 else { return }
        journalStateAt = Date()
        let p = progress
        let next = p.nextStop.map { "\($0.name) \(TripJournal.time($0.arrival))" } ?? "-"
        let pos = livePosition.map { String(format: "%.5f,%.5f", $0.latitude, $0.longitude) } ?? "-"
        TripJournal.shared.log("état \(p.phase) section \(p.legIndex.map(String.init) ?? "-") reste \(p.stopsRemaining.map(String.init) ?? "-") prochain \(next) pos \(pos)\(liveIsEstimated ? " estimée" : "") · capteurs \(motion.phase.rawValue) niveau \(String(format: "%.3f", motion.level)) seuil \(String(format: "%.3f", motion.threshold))\(motion.isUserActive ? " en-main" : "")\(motion.isWalking() ? " marche" : "") · pression \(motion.pressure.map { String(format: "%.2f", $0) } ?? "-") hPa · arrivée \(TripJournal.time(journey.arrival))")
    }

    /// Sous terre, iOS situe encore l'iPhone grâce au Wi-Fi et aux antennes des stations : quand la position
    /// saute sur une nouvelle station de la ligne, la rame y est (à bord, ou partie avec nous du quai).
    private func processStationFix() {
        guard !isDemo, !location.hasGPSSpeed, let fix = location.lastFix else { return }
        let index: Int
        if progress.phase == .riding, let i = progress.legIndex {
            index = i
        } else if progress.phase == .waiting || progress.phase == .transfer, !motion.isWalking(), let leg = upcomingTransit,
                  let i = journey.legs.firstIndex(where: { $0.id == leg.id }) {
            // Sur le quai, immobile : une position sur une station plus loin veut dire qu'on est parti avec
            // la rame. En marchant, on est peut-être dans un long couloir de correspondance (Châtelet).
            index = i
        } else {
            return
        }
        let leg = journey.legs[index]
        let known = stationFixes.station
        let anchor = stationFixes.observe(fix: fix.coordinate, accuracy: fix.accuracy, at: fix.at,
                                          journey: journey, legIndex: index, now: now)
        guard let k = stationFixes.station, k != known, leg.stops.indices.contains(k) else { return }
        noteAnchor(legID: leg.id, stop: k, at: fix.at)
        undergroundFix = (String(localized: "Wi-Fi de la station \(LigneFormat.shortName(leg.stops[k].name))"), Date())
        TripJournal.shared.log("station repérée (Wi-Fi/antennes) \(k) \(leg.stops[k].name)\(anchor == nil ? " · à l'heure" : " · recalage")")
        // Une station plus loin sur la ligne : on est dans la rame.
        boardedLegs.insert(leg.id)
        onBoardLegID = leg.id
        boardingHeldSince[leg.id] = nil
        guard let anchor else { return }
        // Le Wi-Fi d'une station se capte à l'approche, rame encore en marche : il dit « arrive à », pas « à quai ».
        // L'arrêt viendra des capteurs ou du bouton ; un arrêt qu'ils sentent déjà est rattaché à cette station.
        if motion.phase == .stopped, observer.legID == leg.id, let since = observer.dockedSince {
            observer.sync(legID: leg.id, stopIndex: k, departedAt: nil, dockedAt: since)
        } else {
            observer = RideObserver()
        }
        let updated = journey.applying(anchor)
        guard updated != journey else { return }
        journey = updated
        update()
        needsSync = true
        realtimeFetchedAt = .distantPast
    }

    /// Portes ouvertes puis refermées (baromètre) : seulement écrites au journal. En métro, 4 « portes » sur 23
    /// tombaient à quai (d'après des enregistrements) : elles ne recalent plus la rame et ne disent jamais « à quai ».
    private func processDoors() {
        let events = motion.drainDoorEvents()
        guard !isDemo, !events.isEmpty, progress.phase == .riding else { return }
        for event in events {
            switch event {
            case .opened(let at): TripJournal.shared.log("portes ouvertes ? (baromètre, pas utilisé) \(TripJournal.time(at))")
            case .cycle(let open, let close):
                TripJournal.shared.log("portes \(TripJournal.time(open))→\(TripJournal.time(close)) (baromètre, pas utilisé)")
            }
        }
    }

    /// Un repère sûr de la rame (Wi-Fi d'une station, GPS à quai, portes) : il ne recule jamais dans la section.
    private func noteAnchor(legID: String, stop k: Int, at time: Date) {
        anchor = anchor?.noting(stop: k, legID: legID, at: time) ?? RideAnchor(legID: legID, stop: k, at: time)
    }

    private func observe(_ observation: RideObserver.Update, boarding: Bool) {
        let updated = journey.applying(observation)
        // Une rame partie à l'heure est aussi une montée constatée, même si le trajet ne change pas.
        if case .departed(let legIndex, 0, _) = observation, updated.legs.indices.contains(legIndex) {
            boardedLegs.insert(updated.legs[legIndex].id)
            refreshSuggestionAfterBoarding(updated.legs[legIndex])
        }
        guard updated != journey else { return }
        TripJournal.shared.log("capteurs → \(observation)")
        if boarding, case .departed(let legIndex, 0, _) = observation, let line = updated.legs[legIndex].line {
            showBriefly(String(localized: "Départ détecté : vous êtes dans le \(line.displayName), le trajet suit votre rame."))
        }
        journey = updated
        update()
        // Une simple retenue (rame encore à quai ou encore en marche) ne reprogramme rien.
        if case .notBefore = observation { return }
        needsSync = true
    }

    /// Fin de la section en transport : on est descendu (capteurs, GPS ou temps réel).
    private func alight(legIndex: Int, at time: Date) {
        guard journey.legs.indices.contains(legIndex) else { return }
        let leg = journey.legs[legIndex]
        guard leg.kind == .transit, leg.stops.count >= 2, !alightedLegs.contains(leg.id) else { return }
        alightedLegs.insert(leg.id)
        TripJournal.shared.log("descente détectée section \(legIndex) à \(TripJournal.time(time))")
        journey = journey.arrived(legIndex: legIndex, stopIndex: leg.stops.count - 1, at: min(time, now))
        update()
        needsSync = true
    }

    // MARK: Boutons de secours

    /// « Je suis dans le RER B » : quand la détection se trompe, un geste suffit pour recaler le trajet.
    func confirmBoarded() {
        guard let leg = upcomingTransit, let index = journey.legs.firstIndex(where: { $0.id == leg.id }) else { return }
        TripJournal.shared.log("bouton « Je suis dans » section \(index)")
        // Toujours noter la montée, même si l'horaire n'a pas à bouger (départ à l'heure) :
        // sinon la retenue au quai pourrait reprendre la main.
        userBoardedLegID = leg.id
        onBoardLegID = leg.id
        boardedLegs.insert(leg.id)
        boardingHeldSince[leg.id] = nil
        var updated = journey.boardedManually(legIndex: index, at: now)
        // Les capteurs sentent la rame rouler depuis peu : elle est partie à ce moment-là, avec nous
        // (l'app l'attendait encore 13 s après son départ).
        if motion.phase == .moving, let since = motion.phaseSince, now.timeIntervalSince(since) < 120,
           since < updated.legs[index].departure {
            updated = updated.departed(legIndex: index, stopIndex: 0, at: since)
        }
        if updated != journey {
            journey = updated
            update()
        }
        refreshSuggestionAfterBoarding(leg)
        if let line = leg.line { showBriefly(String(localized: "C'est noté : le trajet suit votre \(line.displayName).")) }
        needsSync = true
        voice?.say(VoiceScript.step(progress: progress, journey: journey, boarding: nil, now: now) ?? "")
    }

    /// « Je suis descendu » : fin de la section en cours, place à la suite.
    func confirmAlighted() {
        guard progress.phase == .riding, let index = progress.legIndex else { return }
        TripJournal.shared.log("bouton « Je suis descendu » section \(index)")
        let updated = journey.alightedManually(legIndex: index, at: now)
        guard updated != journey else { return }
        alightedLegs.insert(journey.legs[index].id)
        journey = updated
        update()
        needsSync = true
    }

    /// « Je suis à Odéon » : sous terre, quand l'estimation se trompe, un geste recale la rame sur la station
    /// où l'on est (à quai maintenant). Le temps réel suit ensuite la bonne rame.
    func confirmStation(stopIndex k: Int) {
        guard progress.phase == .riding, let index = progress.legIndex else { return }
        let leg = journey.legs[index]
        guard leg.stops.indices.contains(k) else { return }
        // L'arrêt de montée : on y est encore (on attend le bus, ou la rame n'en est pas partie). Le toucher ne dit pas
        // qu'on est à bord : sur le trottoir, chaque « Je suis à » le disait, et le bus repartait sans nous.
        if k == 0 {
            TripJournal.shared.log("bouton « Je suis à » 0 \(leg.stops[0].name) : encore à l'arrêt de montée")
            waitAtBoardingStop(legIndex: index)
            return
        }
        onBoardLegID = leg.id
        boardedLegs.insert(leg.id)
        boardingHeldSince[leg.id] = nil
        // Deuxième geste juste après le premier (mauvais arrêt touché) : on repart du trajet d'avant le premier. Un arrêt
        // touché par erreur, puis le bon, laissait le premier à 2 min du second au lieu de 10.
        if let undo = manualStationUndo, undo.legID == leg.id, Date().timeIntervalSince(undo.at) < 60,
           undo.journey.legs.indices.contains(index), undo.journey.legs[index].id == leg.id {
            journey = undo.journey
        } else {
            manualStationUndo = (journey, leg.id, Date())
        }
        observer.sync(legID: leg.id, stopIndex: k, departedAt: nil, dockedAt: now)
        // À quai maintenant : les capteurs guettent le départ à partir de là.
        motion.assume(.stopped, since: Date())
        stationFixes.set(station: k, legID: leg.id, at: now)
        // Le voyageur sait où il est : ce repère remplace les autres, même en arrière.
        anchor = RideAnchor(legID: leg.id, stop: k, at: now)
        let stop = leg.stops[k]
        TripJournal.shared.log("bouton « Je suis à » \(k) \(stop.name)")
        let updated = k == 0
            ? journey.departed(legIndex: index, stopIndex: 0, at: max(now, leg.departure))
            : journey.arrived(legIndex: index, stopIndex: k, at: now)
        if updated != journey {
            journey = updated
            update()
        }
        undergroundFix = (String(localized: "recalé à \(LigneFormat.shortName(stop.name))"), Date())
        showBriefly(String(localized: "C'est noté : vous êtes à \(LigneFormat.shortName(stop.name))."))
        needsSync = true
        realtimeFetchedAt = .distantPast
    }

    /// « Je ne suis pas dans le bus » : l'horaire (ou une détection) nous croyait à bord, on attend encore à l'arrêt.
    func confirmNotBoarded() {
        guard progress.phase == .riding, let index = progress.legIndex else { return }
        TripJournal.shared.log("bouton « Je ne suis pas dans » section \(index)")
        waitAtBoardingStop(legIndex: index)
    }

    /// Encore à l'arrêt de montée : la section repart de là, montée à redétecter (GPS, capteurs, validation). Le départ
    /// est retenu comme quand le GPS nous voit attendre ; la rame, si on y est déjà, partira avec nous (capteurs).
    private func waitAtBoardingStop(legIndex index: Int) {
        guard journey.legs.indices.contains(index) else { return }
        let leg = journey.legs[index]
        guard leg.kind == .transit, let first = leg.stops.first else { return }
        if onBoardLegID == leg.id { onBoardLegID = nil }
        if userBoardedLegID == leg.id { userBoardedLegID = nil }
        boardedLegs.remove(leg.id)
        if passedStop?.legID == leg.id { passedStop = nil }
        if anchor?.legID == leg.id { anchor = nil }
        manualStationUndo = nil
        undergroundFix = nil
        // Ce qu'on a vu rouler avant (le trajet jusqu'ici) ne dit plus qu'on est dans ce bus-là.
        vehicleSpeedAt = nil
        stationFixes = StationFixTracker()
        observer = RideObserver()
        observer.sync(legID: leg.id, stopIndex: 0, departedAt: nil, dockedAt: now)
        departureBeforeHold[leg.id] = departureBeforeHold[leg.id] ?? leg.departure
        boardingHeldSince[leg.id] = Date()
        boardingHeldAt[leg.id] = Date()
        TripJournal.shared.log("retenue à l'arrêt de montée (voyageur) : départ au plus tôt \(TripJournal.time(now.addingTimeInterval(60)))")
        journey = journey.departed(legIndex: index, stopIndex: 0, at: now.addingTimeInterval(60))
        update()
        needsSync = true
        realtimeFetchedAt = .distantPast
        let stop = LigneFormat.shortName(first.name)
        if let line = leg.line {
            showBriefly(String(localized: "C'est noté : vous attendez le \(line.displayName) à \(stop)."))
        } else {
            showBriefly(String(localized: "C'est noté : vous attendez à \(stop)."))
        }
    }

    /// « Je ne suis pas dans… » : en bus ou en tram, au début de la section, sauf si l'on a dit soi-même être à bord.
    var canDenyBoarding: Bool {
        guard !isDemo, progress.phase == .riding, let leg = progress.leg, leg.kind == .transit,
              leg.line?.mode.sharesTheRoad ?? false, userBoardedLegID != leg.id else { return false }
        let planned = departureBeforeHold[leg.id] ?? leg.departure
        return now.timeIntervalSince(planned) < 15 * 60 && (progress.stopsRemaining ?? 0) >= 2
    }

    /// Le menu « Je suis à… » : à bord, sans GPS (sous terre), sur une ligne à plusieurs arrêts.
    var canCorrectStation: Bool {
        !isDemo && progress.phase == .riding && liveIsEstimated && (progress.leg?.stops.count ?? 0) >= 3
    }

    /// Les stations proposées : deux avant celle que l'horaire croit la prochaine, et toutes les suivantes.
    var stationChoices: [(index: Int, stop: StopTime)] {
        guard let leg = progress.leg else { return [] }
        let next = leg.stops.firstIndex { $0.arrival > now } ?? leg.stops.count - 1
        let from = max(0, next - 2)
        return (from..<leg.stops.count).map { (index: $0, stop: leg.stops[$0]) }
    }

    /// Le bouton « Je suis dans … » a du sens : à bord d'une autre rame, ou bientôt l'heure de monter.
    var canConfirmBoarding: Bool {
        guard !isDemo, let leg = upcomingTransit else { return false }
        // Déjà dit (ou vu par le GPS) : le bouton disparaît, plutôt que d'être touché 15 fois sans effet.
        guard onBoardLegID != leg.id else { return false }
        // À bord : « Déjà dans le … » seulement vers la fin de la section en cours, pas à 15 arrêts.
        if progress.phase == .riding { return isNearEndOfRide }
        // Sous terre, au métro : on peut prendre une rame bien plus tôt que prévu ; le bouton le dit.
        if (leg.line?.mode.isFrequent ?? false) && !location.hasGPSSpeed { return true }
        return leg.departure.timeIntervalSince(now) < 15 * 60
    }

    /// « Je suis descendu » : à l'approche de l'arrêt de descente seulement.
    var canConfirmAlighting: Bool {
        !isDemo && progress.phase == .riding && isNearEndOfRide
    }

    /// Les deux derniers arrêts, ou moins de 5 min avant l'arrivée prévue.
    private var isNearEndOfRide: Bool {
        guard progress.phase == .riding, let leg = progress.leg else { return false }
        return (progress.stopsRemaining ?? 99) <= 2 || leg.arrival.timeIntervalSince(now) < 300
    }

    // MARK: Montée et arrêts d'après le GPS

    /// L'horaire dit la rame partie, mais rien ne montre qu'on est dedans (encore sur le quai, ou en
    /// chemin) : on attend la suivante au lieu de faire avancer une rame fantôme. Métro, tram, navettes
    /// (CDGVAL) : on attend aussi longtemps qu'il faut, une rame passe toutes les quelques minutes.
    /// RER, train, bus : 2 minutes, puis « train raté » et nouvel itinéraire.
    private func holdBoardingIfNotAboard() {
        let index: Int
        if progress.phase == .riding, let i = progress.legIndex {
            index = i
        } else if progress.phase == .waiting, let next = upcomingTransit, let held = boardingHeldAt[next.id],
                  Date().timeIntervalSince(held) < 60, next.departure < now.addingTimeInterval(6),
                  let i = journey.legs.firstIndex(where: { $0.id == next.id }) {
            // Retenue en cours : reprise juste avant que l'heure retenue ne passe. Sinon l'écran passait « à bord »
            // quelques secondes toutes les 15 s, sur le trottoir (« Départ de… », « Arrive à… »).
            index = i
        } else {
            return
        }
        let leg = journey.legs[index]
        guard leg.stops.count >= 2, let first = leg.stops.first, !boardedLegs.contains(leg.id),
              onBoardLegID != leg.id, !(observer.legID == leg.id && observer.departedAt != nil) else { return }
        // L'heure où la rame devait partir, avant qu'on la retienne (chaque retenue repousse le départ).
        let planned = departureBeforeHold[leg.id] ?? leg.departure
        let mode = leg.line?.mode ?? .other
        // Bus, tram : immobile d'après un GPS précis, sans avoir roulé depuis une minute avant le départ prévu.
        let standing = mode.sharesTheRoad && standingWithoutRide(since: planned.addingTimeInterval(-60))
        // Déjà au deuxième arrêt d'après l'horaire : trop tard pour en douter. Mais en bus, les deux premiers arrêts ont
        // souvent la même minute, et la retenue ne commençait jamais : une minute au moins après le départ prévu, et
        // tant qu'on est immobile sans avoir roulé.
        guard now < max(leg.stops[1].arrival, planned.addingTimeInterval(60)) || standing else { return }
        departureBeforeHold[leg.id] = planned

        // Trois réponses : à bord (on lâche la retenue), pas à bord (on retient), on ne sait pas
        // (on ne retient pas, mais on ne remet pas non plus le compteur à zéro).
        var notAboard: Bool?
        let sensorsReliable = sensorsActive && !motion.isUserActive
        // Sans vitesse GPS (à l'abri d'un arrêt de bus), des positions précises qui ne bougent pas près de l'arrêt.
        let stillAtStop = !location.hasGPSSpeed && isStillNear(first, mode: mode)
        let gpsSpeed = location.hasGPSSpeed ? location.speed : nil
        let nearBoardingStop = gpsCoordinate.flatMap { here in first.coordinate.map { here.distance(to: $0) <= mode.atStopTolerance + 60 } } ?? false
        if motion.walkingDuration() >= 6 {
            // On marche (podomètre, fiable même iPhone en main) : encore dans les couloirs ou sur le quai.
            notAboard = true
        } else if let speed = gpsSpeed, speed < 1, nearBoardingStop {
            // Le GPS, précis et immobile à l'arrêt de montée, passe avant les capteurs : iPhone en main ou en poche, ils
            // sentaient « en marche » sur le trottoir, la retenue tombait et le bus « partait » sans nous.
            notAboard = true
        } else if stillAtStop {
            // Immobile à l'arrêt : les capteurs (iPhone en main) peuvent dire « en marche » à tort. En bus : pas de
            // retenue, « Départ de… » puis « Arrive à… » affichés sur le trottoir, puis « bus raté ».
            notAboard = true
        } else if standing {
            // Debout à un arrêt à 200 m de celui de PRIM, loin du tracé : rien ne retenait le bus, l'app le faisait
            // partir à l'heure et comptait les arrêts restants sur le trottoir.
            notAboard = true
        } else if sensorsReliable, motion.phase == .moving, !motion.isWalking() {
            // Les capteurs sentent une rame qui roule : on ne retient rien, quoi que dise une position figée.
            notAboard = false
        } else if let here = gpsCoordinate, location.hasGPSSpeed, let speed = location.speed {
            let nearQuay = first.coordinate.map { here.distance(to: $0) <= mode.atStopTolerance + 60 } ?? false
            // Seulement « encore à l'arrêt de montée » : loin de la ligne, le tracé peut mentir (bus au feu rouge).
            if speed >= 2.5 { notAboard = false } else if nearQuay { notAboard = true }
        } else if sensorsReliable {
            notAboard = motion.phase == .stopped || motion.isWalking()
        } else if motion.isRunning, motion.phase == .unknown, platform.stayedOnPlatform(departure: planned, now: Date()) {
            // Sous terre, après la marche jusqu'au quai, les capteurs ne savent pas si une rame roule ; mais ils écoutaient
            // quand elle devait partir, sans la sentir partir : on est resté sur le quai. Une rame bondée laissée passer :
            // l'app suivait celle partie sans nous, et la nôtre, partie quelques minutes plus tard, passait inaperçue.
            notAboard = true
        }
        guard let notAboard else { return }
        guard notAboard else {
            boardingHeldSince[leg.id] = nil
            return
        }
        // Une retenue reprise après une pause (départ recalé plus tard entre-temps) recommence son compte.
        let resumed = boardingHeldAt[leg.id].map { Date().timeIntervalSince($0) > 90 } ?? true
        let since = resumed ? Date() : (boardingHeldSince[leg.id] ?? Date())
        boardingHeldSince[leg.id] = since
        boardingHeldAt[leg.id] = Date()
        let frequent = leg.line?.mode.isFrequent ?? true
        // Jamais plus de 6 min (métro, navettes) ou 2 min (RER, train) : ensuite, l'horaire reprend la main (et
        // « train raté » si on est vraiment resté sur le quai). Bus, tram : un retard de 5 à 10 min sans temps réel est
        // courant ; tant qu'on attend à l'arrêt (GPS), on attend le bus jusqu'à 15 min.
        let atStop = stillAtStop || nearBoardingStop || standing
        let cap: TimeInterval = frequent ? 360 : (mode.sharesTheRoad && atStop ? 900 : 120)
        guard Date().timeIntervalSince(since) < cap else { return }
        // On attend la prochaine rame annoncée sur ce quai (même ligne, même sens), y compris celle qui
        // entre en station ou y est encore : c'est elle qu'on prend, pas la suivante (sinon le trajet suit
        // une rame de retard). On revérifie 15 s plus tard ; sans annonce, 15 s de plus aussi.
        let announced = departuresKey != nil && departuresKey == Self.quayKey(for: leg) ? departures : []
        // Bus, tram : seulement les passages suivis en temps réel. L'horaire théorique de la course suivante faisait
        // sauter le départ de 5 min d'un coup, alors que notre bus, en retard sans suivi, arrivait.
        let nextTrain = announced
            .filter { $0.time >= now.addingTimeInterval(-30) && Realtime.sameDirection(leg.line, $0) && ($0.isRealtime || !mode.sharesTheRoad) }
            .map(\.time).min()
        let hold = min(max(nextTrain ?? now, now.addingTimeInterval(15)), now.addingTimeInterval(frequent ? 600 : 300))
        TripJournal.shared.log("retenue au quai : départ au plus tôt \(TripJournal.time(hold))")
        journey = journey.departed(legIndex: index, stopIndex: 0, at: hold)
        update()
        // Alertes et Live Activity recalées de temps en temps, pas à chaque passage.
        if Date().timeIntervalSince(holdSyncedAt) >= 30 {
            holdSyncedAt = Date()
            needsSync = true
        }
    }

    /// D'après les arrêts de la ligne (le tracé d'un bus ne colle pas toujours aux rues) :
    /// dans le bon bus et le bon sens, même arrêté au feu ; ou dans le mauvais sens, et on prévient.
    private func checkRoadState() async {
        guard let here = gpsCoordinate, location.hasGPSSpeed else { return }
        let index: Int
        if progress.phase == .riding, let i = progress.legIndex {
            index = i
        } else if progress.phase != .arrived, let leg = upcomingTransit,
                  let i = journey.legs.firstIndex(where: { $0.id == leg.id }),
                  leg.departure.timeIntervalSince(now) < 180 {
            index = i
        } else {
            return
        }
        let leg = journey.legs[index]
        // La ligne suivante, avant d'y être monté : si la précédente n'est pas finie (retard), on est
        // peut-être encore dedans, et elle part dans un autre sens : pas d'alerte de mauvais sens.
        let previousDone = journey.legs[..<index].last(where: { $0.kind == .transit }).map {
            alightedLegs.contains($0.id) || $0.arrival < now.addingTimeInterval(-60)
        } ?? true
        let mayWarn = progress.phase == .riding || previousDone
        let onRails: Bool
        switch leg.line?.mode {
        case .bus, .tram, .none: onRails = false
        default: onRails = true
        }
        if onRails {
            // Métro, RER, train : le sens se juge le long de la vraie voie ; la montée, par OnBoard.detect.
            switch OnBoard.headingAgainst(leg: leg, position: here, course: location.course, speed: location.speed) {
            case .some(true): if mayWarn { await suspectWrongWay(leg) }
            case .some(false): clearWrongWay(leg)
            case .none: break
            }
            return
        }
        // Roulé à la vitesse d'un véhicule depuis l'heure de monter : arrêté au feu, on reste « à bord ». Debout à un
        // arrêt près de la ligne sans avoir roulé : on attend le bus, on n'est pas dedans.
        let planned = departureBeforeHold[leg.id] ?? leg.departure
        let rodeRecently = vehicleSpeedAt.map { $0 >= planned.addingTimeInterval(-60) && now.timeIntervalSince($0) < 240 } ?? false
        guard let state = OnBoard.roadState(leg: leg, position: here, speed: location.speed, course: location.course,
                                            walking: motion.isWalking(), rodeRecently: rodeRecently) else { return }
        if case .wrongWay = state {} else { clearWrongWay(leg) }
        switch state {
        case .aboard(let near):
            guard !boardedLegs.contains(leg.id), now >= leg.departure.addingTimeInterval(-60) else { return }
            boardedLegs.insert(leg.id)
            onBoardLegID = leg.id
            boardingHeldSince[leg.id] = nil
            refreshSuggestionAfterBoarding(leg)
            guard progress.phase != .riding, let start = leg.stops.first?.coordinate else { return }
            if let k = near, k > 0 {
                journey = journey.arrived(legIndex: index, stopIndex: k, at: now)
            } else {
                journey = journey.departed(legIndex: index, stopIndex: 0, at: now.addingTimeInterval(-here.distance(to: start) / 7))
            }
            update()
            needsSync = true
            if let line = leg.line {
                showBriefly(line.mode == .bus
                            ? String(localized: "Vous êtes dans le \(line.displayName) : le trajet suit votre bus.")
                            : String(localized: "Vous êtes dans le \(line.displayName) : le trajet suit votre rame."))
            }
        case .wrongWay:
            if mayWarn { await suspectWrongWay(leg) }
        case .atStop, .elsewhere:
            break
        }
    }

    /// Une mesure dit « mauvais sens » : on prévient seulement si ça dure 20 s d'affilée.
    private func suspectWrongWay(_ leg: Leg) async {
        let since = wrongWaySince[leg.id] ?? Date()
        wrongWaySince[leg.id] = since
        guard Date().timeIntervalSince(since) >= 20, !wrongWayWarned.contains(leg.id), let line = leg.line else { return }
        wrongWayWarned.insert(leg.id)
        let text = String(localized: "Vous semblez aller dans le mauvais sens, ou dans une autre ligne : le \(line.displayName) à prendre va vers \(LigneFormat.shortName(line.shortDirection)). Descendez au prochain arrêt.")
        notice = text
        noticeIsInfo = false
        wrongWayNotice = text
        voice?.say(String(localized: "Attention. Vous semblez aller dans le mauvais sens. Descendez au prochain arrêt."), interrupt: true)
        await NotificationService.shared.notifyNow(id: "ligne.wrongway", title: String(localized: "Mauvais sens ?"), body: text, minimumInterval: 60)
        await replan(reason: String(localized: "Mauvais sens : nouvel itinéraire depuis votre position"), fromHere: true)
    }

    /// Une mesure dit « bon sens » : on oublie le doute, et on retire une alerte donnée à tort.
    private func clearWrongWay(_ leg: Leg) {
        wrongWaySince[leg.id] = nil
        guard wrongWayWarned.contains(leg.id) else { return }
        wrongWayWarned.remove(leg.id)
        if let text = wrongWayNotice, notice == text { notice = nil }
        if suggestion?.reason == String(localized: "Mauvais sens : nouvel itinéraire depuis votre position") { suggestion = nil }
        wrongWayNotice = nil
    }

    /// GPS immobile à une station : la rame y est. On recale l'horaire si elle est en avance
    /// (« 1 arrêt » alors qu'il en reste plusieurs) ou si elle est encore à quai en retard.
    private func alignOnGPSDocking() {
        guard progress.phase == .riding, let index = progress.legIndex, let here = gpsCoordinate, gpsSeesTrainStill else { return }
        let leg = journey.legs[index]
        guard let mode = leg.line?.mode,
              let k = leg.stops.indices.min(by: { gap(here, leg.stops[$0]) < gap(here, leg.stops[$1]) }),
              k > 0, gap(here, leg.stops[k]) <= mode.atStopTolerance || longPlatformStop(in: progress) == k else { return }
        noteAnchor(legID: leg.id, stop: k, at: now)
        let stop = leg.stops[k]
        if now < stop.arrival.addingTimeInterval(-30) {
            // La rame est déjà à cette station : on était en retard sur elle.
            journey = journey.arrived(legIndex: index, stopIndex: k, at: now)
            update()
            needsSync = true
        } else if k < leg.stops.count - 1, now > TripTracker.dwellEnd(stop).addingTimeInterval(20) {
            // Encore à quai alors que l'horaire la voit repartie.
            journey = journey.departed(legIndex: index, stopIndex: k, at: now.addingTimeInterval(10))
            update()
        }
    }

    private func gap(_ position: Coordinate, _ stop: StopTime) -> Double {
        stop.coordinate.map { position.distance(to: $0) } ?? .infinity
    }

    /// L'utilisateur a fermé l'app (balayée) : tout s'arrête vraiment, rien ne se relance.
    func terminate() {
        stop()
    }

    /// Le GPS revient en sortant de la gare : descendu si on est au quai d'arrivée ou déjà sur le chemin à pied.
    private func detectAlightingByGPS() {
        guard progress.phase == .riding, let index = progress.legIndex, let here = gpsCoordinate else { return }
        let leg = journey.legs[index]
        let next = journey.legs.indices.contains(index + 1) ? journey.legs[index + 1] : nil
        if Alighting.byGPS(leg: leg, next: next, position: here, speed: location.speed, now: now) {
            alight(legIndex: index, at: now)
        }
    }

    /// Où l'on est d'après le trajet, quand le GPS manque : la gare où la rame est à quai ou arrive,
    /// le quai à rejoindre, la destination une fois arrivé. Sert de point de départ à une nouvelle recherche.
    var estimatedPlace: Place? {
        let p = progress
        func place(_ stop: StopTime) -> Place { Journey.replanStart(for: stop) }
        switch p.phase {
        case .riding:
            if let docked = stopState.stop { return place(docked) }
            return p.nextStop.map(place) ?? p.leg?.alightingStop.map(place)
        case .walking, .transfer:
            if let next = upcomingTransit?.boardingStop, p.legFraction > 0.5 || p.phase == .transfer { return place(next) }
            return p.leg?.from
        case .waiting:
            return upcomingTransit?.boardingStop.map(place)
        case .notStarted:
            return journey.origin
        case .arrived:
            return journey.destination
        }
    }

    /// Retour au premier plan : tout est remis à jour sans attendre le prochain passage.
    func refreshNow() {
        guard !finished, !isStopped else { return }
        updateMotion()
        Task { await step() }
    }

    private func step() async {
        guard !isStepping, !isStopped else { return }
        isStepping = true
        defer { isStepping = false }
        update()
        if !isDemo {
            startSensorsIfNeeded()
            if checkAbandoned() { return }
            checkTipPrompt()
            managePower()
        }
        if needsSync {
            needsSync = false
            lastMilestone = ""
            await rescheduleAlerts()
            save()
        }
        // Guidage lancé longtemps à l'avance : rien d'autre que l'état des lignes avant 20 min du départ.
        if !isDemo, sensorsStarted {
            processValidation()
            detectAlightingByGPS()
            await checkRoadState()
            holdBoardingIfNotAboard()
            alignOnGPSDocking()
            await detectOnBoard()
            await detectMissedDeparture()
            await checkWalkingRisk()
            await refreshBoardingRealtime()
            await refreshRideRealtime()
        }
        if !isDemo {
            await refreshLineStatuses()
        }
        if !isDemo, sensorsStarted {
            await refreshCommunity()
            await refreshBoardingTip()
        }
        if isDemo || sensorsStarted {
            await refreshDeparturesIfNeeded()
            await checkConnections()
        }
        if !isDemo, sensorsStarted {
            await checkEarlierOption()
        }
        // Arrêté pendant un appel réseau : on n'envoie ni ne dit plus rien.
        guard !isStopped else { return }
        if progress.milestone != lastMilestone {
            lastMilestone = progress.milestone
            await activity.update(state: activityState, staleDate: clock.real(progress.legEnd.addingTimeInterval(120)))
        }
        await pushShareIfNeeded()
        await checkFollowerUpdates()
        guard !isStopped else { return }
        announce()
        if progress.phase == .arrived && !finished {
            finished = true
            recordTrip()
            loop?.cancel()
            motionLoop?.cancel()
            if !isDemo { stopSensorsAtArrival() }
            // Une autre session peut démarrer pendant la fermeture de l'activité ou l'envoi du partage.
            ActiveTripStore.clear()
            NotificationService.shared.enqueueCancellation(prefix: TripAlerts.alightPrefix)
            await activity.end(state: activityState, dismissAfter: 300)
            await pushShare(status: .arrived)
        }
    }

    /// À l'arrivée : plus de localisation ni de capteurs. (Version de test : l'enregistreur de trajets les garde jusqu'à
    /// sa fin, 10 minutes au plus, pour noter la vraie arrivée si l'app l'annonce trop tôt.)
    private func stopSensorsAtArrival() {
        #if OUTILS || DEBUG
        if RideRecorder.shared.holdSensorsAtArrival(release: { [weak self] in self?.releaseSensors() }) { return }
        #endif
        releaseSensors()
    }

    private func releaseSensors() {
        guard !isDemo else { return }
        location.stopGuidance()
        motion.stop()
    }

    /// Remplace le trajet suivi (retard, nouvel itinéraire) et remet tout à jour.
    private func apply(_ updated: Journey, routeChanged: Bool = false) async {
        guard !isStopped, !finished else { return }
        keepPastLegs(replacedBy: updated)
        journey = updated
        update()
        lastMilestone = ""
        if routeChanged {
            shareNeedsLegs = true
            departuresKey = nil
            if !isDemo { MapTilePrefetcher.shared.prefetch(updated) }
        }
        upgradeRailTracks()
        await rescheduleAlerts(routeChanged: routeChanged)
        save()
    }

    /// La voie réelle des sections en métro, RER, train et tram (voir RailTrack) : déjà là quand la recherche l'a
    /// reçue, sinon demandée maintenant au serveur de l'app. La ligne dessinée suit alors les rails, la rame y glisse,
    /// et le GPS se recale sur la vraie voie au lieu d'une ligne droite d'une gare à l'autre.
    private func upgradeRailTracks() {
        guard !isDemo, railTrackTask == nil, journey.legs.contains(where: { RailTrack.section(for: $0) != nil }) else { return }
        let legs = journey.legs
        let service = self.service
        railTrackTask = Task { [weak self] in
            let tracks = await service.railTracks(for: legs)
            guard let self else { return }
            self.railTrackTask = nil
            guard !tracks.isEmpty, !self.isStopped, !self.finished else { return }
            let updated = RailTrack.applying(tracks, to: self.journey)
            guard updated != self.journey else { return }
            TripJournal.shared.log("voies réelles reçues pour \(tracks.count) section(s)")
            self.journey = updated
            self.platformCache.removeAll()
            self.update()
            self.save()
        }
    }

    /// Sauvegarde le trajet suivi pour le reprendre après une mise à jour ou un redémarrage.
    private func save() {
        guard !isDemo, !finished, !isStopped else { return }
        ActiveTripStore.save(ActiveTripStore.Trip(
            journey: journey, plannedArrival: plannedArrival, share: share,
            followers: followers, lastSentArrival: lastSentArrival, recordKey: recordKey
        ))
    }

    /// Un nouvel itinéraire (recalcul, plan B) ne reprend pas les lignes déjà prises : elles restent pour « Mes
    /// trajets », avec leur passage au portique et leur montée, sous un autre identifiant (ceux de PRIM se répètent d'un
    /// itinéraire à l'autre). Une ligne ratée (ni montée, ni arrivée) laisse son passage à la ligne qui la remplace.
    private func keepPastLegs(replacedBy updated: Journey) {
        let next = updated.transitLegs
        for leg in journey.transitLegs where leg.departure <= now {
            let stays = next.contains { other in
                other.line?.mode == leg.line?.mode && other.line?.code == leg.line?.code
                    && StationName.same(other.boardingStop?.name ?? "", leg.boardingStop?.name ?? "")
            }
            guard !stays else { continue }
            let entry = validatedAt.removeValue(forKey: leg.id)
            let exit = exitValidations.removeValue(forKey: leg.id)
            let boarded = boardedLegs.remove(leg.id) != nil
            guard boarded || leg.arrival <= now else { continue }
            var past = leg
            past.id = "\(leg.id)@\(Int(leg.departure.timeIntervalSince1970))"
            if let entry { validatedAt[past.id] = entry }
            if let exit { exitValidations[past.id] = exit }
            if boarded { boardedLegs.insert(past.id) }
            pastLegs.append(past)
        }
    }

    // MARK: À bord

    /// Le GPS montre-t-il qu'on est déjà dans une rame du trajet (même plus tôt ou plus tard que prévu) ?
    /// Si oui, le trajet est recalé sur ce train. En surface, cela suit aussi les retards au GPS.
    private func detectOnBoard() async {
        guard Date().timeIntervalSince(onBoardCheckedAt) >= 10, let fix = gpsFix, fix.accuracy <= 65 else { return }
        onBoardCheckedAt = Date()
        // Encore dans le bus d'avant, sa correspondance pas rejointe : pas déjà dans le suivant, même s'il emprunte la
        // même route dans le même sens (boucles d'une gare routière). La section d'avant reprend (resumeRideOnGPS).
        if let previous = previousRideStillAboard(), journey.legs[previous.index].line?.mode.sharesTheRoad == true { return }
        guard let match = OnBoard.detect(in: journey, at: fix.coordinate, course: location.course, speed: location.speed,
                                         now: now, fromLeg: progress.legIndex ?? 0,
                                         maxDistance: max(80, fix.accuracy + 30)) else { return }
        let alreadyThere = progress.phase == .riding && progress.legIndex == match.legIndex
        let legID = journey.legs[match.legIndex].id
        boardedLegs.insert(legID)
        let newlyDetected = onBoardLegID != legID
        onBoardLegID = legID
        // Déjà recalé sur ce train : seulement un écart d'au moins 30 s (le GPS voit la rame rouler).
        guard abs(match.delta) >= 30 || (!alreadyThere && newlyDetected) else { return }
        if !alreadyThere, newlyDetected, let line = journey.legs[match.legIndex].line {
            showBriefly(String(localized: "Vous êtes dans le \(line.displayName) : le trajet suit votre train."))
        }
        realtimeFetchedAt = Date()
        if !alreadyThere { refreshSuggestionAfterBoarding(journey.legs[match.legIndex]) }
        await apply(journey.boarding(legIndex: match.legIndex, shiftedBy: match.delta))
    }

    /// Reprogramme les alertes « Prochain arrêt » seulement si leur heure bouge d'au moins 30 s,
    /// et jamais celles qui sonnent d'ici 30 s (sinon une alerte reprogrammée sans cesse sonne en boucle).
    private func rescheduleAlerts(routeChanged: Bool = false) async {
        guard !isDemo, !isStopped, !finished else { return }
        let alerts = TripAlerts.alighting(for: journey)
        let current = now
        // Les identifiants sont des indices de section. Le même indice peut désigner une autre ligne après un recalcul.
        let keeping: Set<String> = routeChanged ? [] : Set(scheduledAlerts.filter { $0.value <= current.addingTimeInterval(30) }.keys)
        let wanted = alerts.filter { !keeping.contains($0.id) }
        let unchanged = wanted.count == scheduledAlerts.count - keeping.count && wanted.allSatisfy { alert in
            scheduledAlerts[alert.id].map { abs($0.timeIntervalSince(alert.date)) < 30 } ?? false
        }
        guard routeChanged || !unchanged else { return }
        let clock = self.clock
        await NotificationService.shared.schedule(alerts, prefix: TripAlerts.alightPrefix, keeping: keeping, realDate: { clock.real($0) })
        for alert in wanted { scheduledAlerts[alert.id] = alert.date }
        for id in Array(scheduledAlerts.keys) where !keeping.contains(id) && !alerts.contains(where: { $0.id == id }) {
            scheduledAlerts[id] = nil
        }
    }

    // MARK: Temps réel

    /// Dans la rame : l'heure d'arrivée réelle de **notre** rame au point de descente,
    /// toutes les 30 s (20 s au dernier arrêt). RER, train, bus : si elle n'est plus annoncée, elle est
    /// arrivée. Métro, tram, navettes : la rame annoncée la plus proche de notre estimation.
    private func refreshRideRealtime() async {
        // Au dernier arrêt toutes les 20 s, à l'approche toutes les 30 s, sinon chaque minute (le quota PRIM
        // est partagé par tous les voyageurs).
        let remaining = progress.stopsRemaining ?? 9
        let interval: TimeInterval = remaining <= 1 ? 20 : (remaining <= 3 ? 30 : 60)
        guard progress.phase == .riding, let index = progress.legIndex,
              Date().timeIntervalSince(realtimeFetchedAt) >= interval else { return }
        let leg = journey.legs[index]
        let frequent = leg.line?.mode.isFrequent ?? true
        guard let line = leg.line, line.id != nil, let alightStop = leg.alightingStop,
              frequent || alightStop.baseArrival != nil || leg.vehicleJourneyID != nil else { return }
        realtimeFetchedAt = Date()
        // Métro, tram, navettes : « Prochains passages » (quota large) ; RER, train, bus : le Calculateur.
        guard let arrivals = try? await service.passages(stopPointID: alightStop.id, line: line, arrivals: true, count: 8),
              progress.phase == .riding, progress.legIndex == index, journey.legs[index].id == leg.id else { return }
        let current = journey.legs[index]
        let last = current.stops.count - 1
        let correction: TimeInterval?
        if frequent {
            // Métro, tram, navettes : on est monté dans la rame qui venait, pas forcément celle de
            // l'itinéraire. On suit l'arrivée annoncée la plus proche de notre estimation, sans sauter
            // d'une rame à l'autre. Une rame qui disparaît de la liste ne prouve pas qu'on est arrivé :
            // c'était peut-être celle d'avant.
            let estimate = current.stops[last].arrival
            correction = Realtime.nearestPassage(to: estimate, line: current.line, in: arrivals)
                .map { $0.time.timeIntervalSince(estimate) }
        } else {
            if Realtime.passage(of: current, at: last, in: arrivals) != nil {
                realtimeTracked.insert(current.id)
            } else if realtimeTracked.contains(current.id), Realtime.hasPassed(current, stopIndex: last, in: arrivals, now: now) {
                // Notre rame n'est plus annoncée : ce n'est pas une preuve qu'on est arrivé (c'était peut-être une autre
                // rame, ou une annonce retirée). La fin de la section vient d'un arrêt vu, des pas après l'arrêt, du GPS,
                // du passe ou du bouton.
                TripJournal.shared.log("temps réel : rame plus annoncée à la descente (rien d'autre ne l'a vue arriver)")
                return
            }
            correction = Realtime.delta(of: current, at: last, in: arrivals, realtimeOnly: true)
        }
        guard let delta = correction, abs(delta) >= 30 else { return }
        // Le temps réel ne clôt jamais la section : une avance qui la ferait arriver dans moins de 30 s (ou déjà) vient
        // souvent d'une autre rame. En métro : « −71 s, rame la plus proche », trajet clos une minute avant
        // la station.
        if delta < 0, current.stops[last].arrival.addingTimeInterval(delta) < now.addingTimeInterval(30) {
            TripJournal.shared.log("temps réel à la descente : \(Int(delta)) s ignoré (la rame arriverait dans moins de 30 s)")
            return
        }
        // Bus, tram : une annonce que la position GPS du véhicule dément (autre course, erreur du transporteur) est
        // écartée. En bus : +29 min sur un bus à l'heure, la correspondance déclarée compromise à tort.
        if let fix = gpsFix,
           !Realtime.isPlausibleOnTheRoad(arrival: current.stops[last].arrival.addingTimeInterval(delta), leg: current,
                                         position: fix.coordinate, accuracy: fix.accuracy, now: now) {
            TripJournal.shared.log("temps réel à la descente : \(Int(delta)) s ignoré (la position GPS du véhicule le dément)")
            return
        }
        TripJournal.shared.log("temps réel à la descente : \(Int(delta)) s\(frequent ? " (rame la plus proche)" : "")")
        let nextStop = current.stops.firstIndex { $0.arrival > now } ?? last
        // Avec les capteurs, l'arrêt suivant suit la rame elle-même ; le temps réel recale la suite.
        // De l'avance ne fait pas arriver plus tôt un arrêt tout proche, que la rame n'a pas encore atteint.
        let from = current.realtimeShiftStart(from: sensorsActive && !location.hasGPSSpeed ? nextStop + 1 : nextStop,
                                              delta: delta, now: now)
        guard from <= last else { return }
        await apply(journey.delayed(by: delta, fromLeg: index, stop: from))
    }

    /// Premier tronçon, départ pas encore confirmé par le GPS : le temps réel du quai de départ dit si
    /// notre rame y est encore (au terminus, un RER attend parfois plusieurs minutes de plus que prévu).
    /// Toujours annoncée au départ, plus tard : elle est à quai, on recale l'horaire sur son vrai départ.
    private func refreshBoardingRealtime() async {
        guard progress.phase == .riding, let index = progress.legIndex else { return }
        let leg = journey.legs[index]
        // Métro, tram, navettes : on monte dans la rame qui vient, pas forcément celle de l'itinéraire.
        // Recaler sur celle-ci mettrait le trajet une rame en retard sur celle où l'on est ; la retenue
        // au quai suit déjà les prochains passages tant qu'on y attend.
        guard !(leg.line?.mode.isFrequent ?? true) else { return }
        // RER, train, bus ne partent pas en avance : le temps réel du quai l'emporte.
        guard leg.stops.count >= 2, now < leg.stops[1].arrival, onBoardLegID != leg.id,
              now.timeIntervalSince(leg.departure) < 900,
              Date().timeIntervalSince(boardingRealtimeAt) >= 30,
              let line = leg.line, let stop = leg.boardingStop else { return }
        boardingRealtimeAt = Date()
        // RER, trains : « Prochains passages » (rame reconnue à son numéro) ; bus : le Calculateur.
        guard let passages = try? await service.passages(stopPointID: stop.id, line: line, arrivals: false, count: 6),
              !isStopped, !finished, progress.phase == .riding, progress.legIndex == index,
              journey.legs.indices.contains(index), journey.legs[index] == leg, onBoardLegID != leg.id,
              now < leg.stops[1].arrival else { return }
        let current = journey.legs[index]
        // Seulement une heure suivie en temps réel : l'horaire théorique d'une autre course n'est pas notre rame à quai.
        guard let ours = Realtime.passage(of: current, at: 0, arrival: false, in: passages), ours.isRealtime,
              ours.time > now.addingTimeInterval(10) else { return }
        journey = journey.departed(legIndex: index, stopIndex: 0, at: ours.time)
        // Un départ « senti » par les capteurs était faux : on repart de zéro pour cette rame.
        observer = RideObserver()
        boardedLegs.remove(leg.id)
        update()
        needsSync = true
    }

    /// Clé des prochains passages au quai de montée d'une section (arrêt et ligne).
    static func quayKey(for leg: Leg) -> String? {
        leg.boardingStop.map { "\($0.id)|\(leg.line?.id ?? "")" }
    }

    /// Avant de monter : de combien décaler le départ de la section `index` d'après les prochains passages.
    /// RER, train, bus : l'heure réelle de la rame de l'itinéraire. Métro, tram, navettes : la première
    /// rame qui part une fois qu'on est sur le quai, quelle que soit celle de l'itinéraire ; pendant une
    /// retenue au quai (rame partie sans nous), c'est la retenue qui choisit.
    private func departureCorrection(legIndex index: Int, passages: [Departure]) -> TimeInterval? {
        let leg = journey.legs[index]
        guard leg.line?.mode.isFrequent ?? true else {
            return Realtime.delta(of: leg, at: 0, arrival: false, in: passages, realtimeOnly: true)
        }
        guard boardingHeldSince[leg.id] == nil else { return nil }
        let planned = plannedDepartures[leg.id] ?? leg.departure
        plannedDepartures[leg.id] = planned
        // La première rame une fois sur le quai, mais pas plus de 2 min 30 avant celle de l'itinéraire.
        if let train = Realtime.catchableTrain(planned: planned, readyAt: readyToBoard(legIndex: index), line: leg.line, in: passages) {
            return train.time.timeIntervalSince(leg.departure)
        }
        // Les passages annoncés ne vont pas jusque-là : l'heure réelle de la rame de l'itinéraire.
        return Realtime.delta(of: leg, at: 0, arrival: false, in: passages, realtimeOnly: true)
    }

    /// Heure à partir de laquelle on peut monter dans la section `index` : fin de la section d'avant
    /// d'après l'horaire, ou plus tard si, à pied, le GPS montre qu'on n'y sera pas avant.
    private func readyToBoard(legIndex index: Int) -> Date {
        var ready = journey.readyTime(forLeg: index, now: now)
        let leg = journey.legs[index]
        // Passe validé au portique de cette station : sur le quai une petite minute plus tard.
        if let validated = validatedAt[leg.id] {
            return max(now, validated.addingTimeInterval(45))
        }
        if progress.phase == .walking || progress.phase == .transfer || progress.phase == .notStarted,
           let here = gpsCoordinate, location.hasGPSSpeed,
           let quay = leg.boardingStop?.coordinate, let mode = leg.line?.mode {
            ready = max(ready, now.addingTimeInterval(Missed.walkingTime(from: here, to: quay, tolerance: mode.atStopTolerance)))
        }
        return ready
    }

    /// Prochains passages et voie au quai de la prochaine ligne, rafraîchis toutes les 30 s.
    func refreshDeparturesIfNeeded(force: Bool = false) async {
        guard !isStopped, !finished else { return }
        guard let leg = upcomingTransit, let stop = leg.boardingStop else {
            if !departures.isEmpty { departures = [] }
            departuresError = nil
            boarding = nil
            departuresKey = nil
            return
        }
        let key = Self.quayKey(for: leg) ?? stop.id
        if key != departuresKey {
            departures = []
            departuresError = nil
            boarding = nil
        }
        if boarding == nil { boarding = BoardingInfo.make(leg: leg, realtime: departures) }
        if !force, key == departuresKey, Date().timeIntervalSince(departuresFetchedAt) < 30 { return }
        departuresKey = key
        let requestedAt = Date()
        departuresFetchedAt = requestedAt
        // Une montée, une correspondance ou une autre requête peuvent avoir eu lieu pendant l'appel réseau.
        func stillWaiting() -> Bool {
            !isStopped && !finished && !Task.isCancelled && departuresFetchedAt == requestedAt
                && departuresKey == key && upcomingTransit?.id == leg.id && upcomingTransit?.boardingStop?.id == stop.id
        }

        if isDemo {
            departures = Self.demoDepartures(for: leg)
            boarding = BoardingInfo.make(leg: leg, realtime: departures)
            return
        }
        do {
            var found: [Departure]
            if let line = leg.line {
                found = try await service.passages(stopPointID: stop.id, line: line, arrivals: false, count: 4)
            } else {
                found = try await service.departures(stopPointID: stop.id, lineID: nil, count: 4)
            }
            if leg.line?.mode == .rer || leg.line?.mode == .train,
               let hints = try? await service.platformHints(stopPointID: stop.id) {
                found = Platforms.enrich(found, with: hints)
            }
            guard stillWaiting(), let current = upcomingTransit else { return }
            departures = found.filter { $0.time >= now.addingTimeInterval(-60) }
            departuresError = nil
            boarding = BoardingInfo.make(leg: current, realtime: found)
            guard current.departure == leg.departure else { return }
            if let index = journey.legs.firstIndex(where: { $0.id == leg.id }),
               let delta = departureCorrection(legIndex: index, passages: found),
               abs(delta) >= 30 {
                // Notre rame prévue est déjà partie sans nous (on attend la suivante) : ne pas la
                // remettre « partie », l'écran basculerait sans cesse entre « à bord » et « en attente ».
                let departs = journey.legs[index].departure.addingTimeInterval(delta)
                if isAboard(leg), delta > 300 {
                    // À bord avant le départ (terminus) : notre bus part à son heure, à quelques minutes près. PRIM a
                    // déjà annoncé le bus où l'on était assis 30 min plus tard, à l'instant même où il partait.
                    TripJournal.shared.log("départ annoncé \(Int(delta)) s plus tard ignoré (à bord)")
                } else if departs >= now.addingTimeInterval(-30) || boardedLegs.contains(leg.id) {
                    TripJournal.shared.log("départ recalé (temps réel) : \(TripJournal.time(departs))")
                    await apply(journey.boardingRetimed(legIndex: index, departingAt: departs))
                }
            }
        } catch {
            guard stillWaiting() else { return }
            departuresError = error.localizedDescription
        }
    }

    /// État des lignes du trajet, toutes les 5 minutes.
    private func refreshLineStatuses() async {
        guard progress.phase != .arrived, Date().timeIntervalSince(statusesFetchedAt) >= 600 else { return }
        statusesFetchedAt = Date()
        let official = try? await service.lineStatuses()
        let feed = await trafficFeed?()
        guard official != nil || feed != nil else { return }
        // L'info trafic d'abord (un incident avant de vieux travaux), l'état officiel s'il est seul à signaler quelque
        // chose ; l'info trafic ajoute les autres lignes (bus…).
        let statuses = TrafficRow.journeyStatuses(official: official ?? [], feed: feed)
        let remaining = journey.legs.filter { $0.kind == .transit && $0.arrival > now }.compactMap(\.line)
        let affected: [(LineInfo, LineStatus)] = remaining.compactMap { line in
            // Les bus seulement par leur identifiant : plusieurs réseaux ont leur ligne 1.
            let status = statuses.first { s in
                (s.line.id != nil && s.line.id == line.id) || (s.line.mode != .bus && s.line.mode == line.mode && s.line.code == line.code)
            }
            guard let status, status.level != .normal else { return nil }
            return (line, status)
        }
        var text: String?
        if let blocked = affected.first(where: { $0.1.level == .blocked }) {
            text = "\(blocked.0.displayName) : \(blocked.1.messages.first ?? "trafic interrompu")"
        } else if let disrupted = affected.first {
            text = String(localized: "\(disrupted.0.displayName) perturbé\(disrupted.1.messages.first.map { " : \($0)" } ?? "")")
        }
        if let text, !dismissedNotices.contains(text) {
            // Ne pas recouvrir une alerte plus urgente (mauvais sens, recalcul).
            if notice == nil || notice == statusNotice {
                notice = text
                noticeIsInfo = false
            }
            statusNotice = text
        } else if text == nil, let previous = statusNotice {
            // Plus de perturbation : on retire seulement le message posé ici.
            if notice == previous { notice = nil }
            statusNotice = nil
        }
        if let blocked = affected.first(where: { $0.1.level == .blocked }) {
            await replan(reason: String(localized: "\(blocked.0.displayName) : trafic interrompu"))
        }
    }

    // MARK: Batterie

    @ObservationIgnored private var powerSavingSince: Date?

    /// Sans rien retirer : la boussole seulement à pied, et le GPS en veille dans les tunnels (il y cherche
    /// sans rien capter), avec un essai de 20 s toutes les 2 min pour voir revenir le ciel (métro aérien,
    /// sortie du tunnel). À l'approche de la descente, GPS plein pot.
    private func managePower() {
        let riding = progress.phase == .riding
        location.setHeadingNeeded(!riding)
        let nearEnd = (progress.stopsRemaining ?? 99) <= 1
        // Jamais à l'air libre (RER en banlieue, tram, bus) : un GPS qui peine y revient vite, et la veille
        // (précision à 100 m) l'aurait fait attendre 2 min de plus. Un RER restait ainsi « sans GPS ».
        let underground = Underground.isLikely(mode: progress.leg?.line?.mode, at: livePosition ?? progress.position)
        guard riding, !nearEnd, underground, location.hasLostSignal(for: 90) else {
            powerSavingSince = nil
            location.setPowerSaving(false)
            return
        }
        guard let since = powerSavingSince else {
            powerSavingSince = Date()
            location.setPowerSaving(true)
            return
        }
        let elapsed = Date().timeIntervalSince(since)
        if elapsed >= 120 {
            powerSavingSince = Date()
            location.setPowerSaving(false)
        } else if elapsed >= 20 {
            location.setPowerSaving(true)
        }
    }

    // MARK: Voyageurs (signalements, où monter)

    /// La ligne à signaler depuis le guidage : celle où l'on est, sinon la prochaine à prendre.
    var reportTarget: ReportTarget? {
        if progress.phase == .riding, let line = progress.leg?.line {
            return ReportTarget(line: line, direction: line.direction, stop: progress.nextStop?.name)
        }
        if let leg = progress.nextTransitLeg, let line = leg.line {
            return ReportTarget(line: line, direction: line.direction, stop: leg.boardingStop?.name)
        }
        return nil
    }

    /// Signalements des voyageurs sur les lignes du trajet qui restent à prendre (toutes les 2 minutes).
    private func refreshCommunity(force: Bool = false) async {
        guard let community, force || Date().timeIntervalSince(communityFetchedAt) >= 120 else { return }
        communityFetchedAt = Date()
        let legs = journey.legs.filter { $0.kind == .transit && $0.arrival > now }
        let lines = legs.compactMap(\.line)
        guard !lines.isEmpty else {
            communityReports = []
            return
        }
        let found = await community.reports(lines)
        communityReports = found.filter { report in
            !dismissedReports.contains(report.key) && lines.contains { report.concerns($0, direction: $0.direction) }
        }
    }

    func dismissCommunityReport(_ report: CommunityReport) {
        dismissedReports.insert(report.key)
        communityReports.removeAll { $0.key == report.key }
    }

    /// « Moi aussi » (confirme) ou « C'est reparti » (conteste, et le bandeau disparaît).
    func voteCommunity(_ report: CommunityReport, confirm: Bool) async {
        guard let community else { return }
        let updated = await community.vote(report, confirm)
        if confirm, let updated, let index = communityReports.firstIndex(where: { $0.key == report.key }) {
            communityReports[index] = updated
        } else if !confirm {
            dismissCommunityReport(report)
        }
    }

    /// Un signalement fait depuis le guidage apparaît tout de suite.
    func reportSent(_ report: CommunityReport?) {
        guard let report else { return }
        communityReports.removeAll { $0.key == report.key }
        communityReports.insert(report, at: 0)
    }

    /// Où monter pour la prochaine ligne : l'avis des voyageurs pour la station où l'on descendra.
    private func refreshBoardingTip() async {
        guard let community, progress.phase != .riding, let leg = progress.nextTransitLeg,
              let line = leg.line, let stop = leg.alightingStop?.name else {
            if progress.phase == .riding { boardingTip = nil }
            return
        }
        guard tipLegID != leg.id else { return }
        tipLegID = leg.id
        boardingTip = await community.tip(line, stop, line.direction, BoardingTip.purpose(next: nextTransitLine(after: leg)))
    }

    private func nextTransitLine(after leg: Leg) -> LineInfo? {
        guard let index = journey.legs.firstIndex(where: { $0.id == leg.id }) else { return nil }
        return journey.legs[(index + 1)...].first { $0.kind == .transit }?.line
    }

    /// Juste après une descente (voyageur connecté) : demander où valait-il mieux être dans la rame.
    private func checkTipPrompt() {
        let riding = progress.phase == .riding ? progress.legIndex : nil
        defer { lastRideLegIndex = riding }
        guard let previous = lastRideLegIndex, previous != riding, previous < journey.legs.count,
              let community, community.canContribute() else { return }
        let leg = journey.legs[previous]
        guard let line = leg.line, let stop = leg.alightingStop?.name, leg.stops.count >= 3, !askedTips.contains(leg.id) else { return }
        askedTips.insert(leg.id)
        let next = nextTransitLine(after: leg)
        tipPrompt = TipPrompt(line: line, stop: stop, direction: line.direction,
                              purpose: BoardingTip.purpose(next: next),
                              label: next.map { String(localized: "la correspondance \($0.displayName)") } ?? String(localized: "la sortie"))
    }

    func answerTip(_ position: BoardingPosition) {
        guard let prompt = tipPrompt, let community else { return }
        tipPrompt = nil
        Task { await community.sendTip(prompt.line, prompt.stop, prompt.direction, prompt.purpose, position) }
    }

    func dismissTipPrompt() {
        tipPrompt = nil
    }

    // MARK: Recalcul

    private func checkConnections() async {
        guard !isDemo, suggestion == nil, !isReplanning, progress.phase != .arrived,
              let broken = journey.firstBrokenConnection(after: now), let line = journey.legs[broken].line else { return }
        let stop = journey.legs[broken].boardingStop.map { String(localized: " à \(LigneFormat.shortName($0.name))") } ?? ""
        // Qui est en retard : la ligne d'avant, quand il y en a une.
        let late = journey.legs[..<broken].last { $0.kind == .transit }?.line
        let reason = late.map { String(localized: "\($0.displayName) en retard : correspondance avec le \(line.displayName)\(stop) compromise") }
            ?? String(localized: "Correspondance avec le \(line.displayName)\(stop) compromise")
        await replan(reason: reason, automatic: true)
    }

    /// Cherche un nouvel itinéraire depuis le prochain arrêt (dans la rame) ou depuis la position actuelle.
    /// `automatic` : l'ancien plan est impossible (train raté), on bascule tout de suite, comme un GPS.
    /// `force` : demandé par l'utilisateur (bouton « Recalculer »).
    func replan(reason: String, automatic: Bool = false, force: Bool = false, fromHere: Bool = false) async {
        guard !isDemo, !isReplanning, force || reason != ignoredReason,
              force || Date().timeIntervalSince(lastReplanAt) > 120,
              let destination = journey.destination else { return }
        // Après les gardes : le même motif s'écrivait toutes les 3 s dans le journal sans rien recalculer.
        TripJournal.shared.log("recalcul : \(reason)\(force ? " (demandé)" : "")")
        isReplanning = true
        lastReplanAt = Date()
        defer { isReplanning = false }

        var ride: (leg: Leg, stop: Int)?
        let from: Place
        let date: Date
        if !fromHere, progress.phase == .riding, let index = progress.legIndex, let next = progress.nextStop,
           let stopIndex = journey.legs[index].stops.firstIndex(where: { $0.id == next.id }) {
            from = Journey.replanStart(for: next)
            // 5 min de marge : notre rame doit faire partie des réponses, même si l'horaire recalé la fait
            // arriver un peu après l'heure de départ que connaît IDFM.
            date = next.arrival.addingTimeInterval(-300)
            ride = (journey.legs[index], stopIndex)
        } else if let here = location.coordinate {
            from = .currentLocation(here)
            date = now
        } else if progress.phase == .waiting || progress.phase == .transfer,
                  let stop = estimatedPlace, stop.kind == .stopPoint {
            // Sans GPS, sur le quai ou en correspondance : on repart de l'arrêt où monter. Depuis une position
            // estimée, le nouveau trajet commençait par une marche fictive plus tard.
            from = stop
            date = now
        } else if let position = progress.position {
            from = Place(id: position.navitiaValue, name: String(localized: "Position estimée"), kind: .address, coordinate: position)
            date = now
        } else {
            return
        }

        do {
            // Recalcul : toujours sans escaliers si le voyageur l'a choisi.
            let options = try await service.journeys(JourneyRequest(from: from, to: destination, date: date,
                                                                    wheelchair: UserDefaults.standard.bool(forKey: "search.wheelchair")))
            let chosen = ride.flatMap { Journey.bestContinuation(options, ride: $0.leg, nextStop: $0.stop) }
                ?? options.min(by: { $0.arrival < $1.arrival })
            guard let best = chosen else { return }
            var proposal = ride.map { journey.splicing(ride: $0.leg, upToStop: $0.stop, then: best) } ?? best
            // Trajet déjà commencé : le nouveau l'est aussi. Un départ dans le futur (IDFM fait partir la marche
            // au plus tard) le remettait « pas commencé » sur le quai : la rame arrivait sans que l'app la suive.
            if progress.phase != .notStarted { proposal.departure = min(proposal.departure, now) }
            // Même itinéraire, à peine décalé : on ne dérange personne.
            if !force, proposal.isSameRoute(as: journey) {
                if abs(proposal.arrival.timeIntervalSince(journey.arrival)) >= 60 { await apply(proposal) }
                return
            }
            // « Recalculer » qui trouve pire qu'un trajet encore valable : on le propose sans rien changer.
            let worse = proposal.arrival > journey.arrival.addingTimeInterval(120)
                && journey.firstBrokenConnection(after: now) == nil
            // Jamais de changement d'itinéraire sans accord : on propose, le guidage continue sur le
            // trajet en cours tant qu'on n'a pas touché « Suivre ». Seul « Recalculer » change tout de suite.
            if force && worse {
                suggestion = Suggestion(journey: proposal, reason: String(localized: "Votre trajet actuel reste le plus rapide (arrivée à \(LigneFormat.time(journey.arrival)))"), isInfo: true)
            } else if force {
                let same = proposal.isSameRoute(as: journey)
                suggestion = nil
                ignoredReason = nil
                await apply(proposal, routeChanged: true)
                noteFollowing()
                notice = same
                    ? String(localized: "Itinéraire à jour : arrivée à \(LigneFormat.time(proposal.arrival)).")
                    : String(localized: "Nouvel itinéraire depuis votre position : arrivée à \(LigneFormat.time(proposal.arrival)).")
                noticeIsInfo = true
                await pushShare(status: .active)
                await proposeFollowerMessage(.rerouted)
                await NotificationService.shared.notifyNow(
                    id: "ligne.replan",
                    title: String(localized: "Itinéraire recalculé"),
                    body: String(localized: "\(reason). Arrivée à \(LigneFormat.time(proposal.arrival)).")
                )
            } else {
                suggestion = Suggestion(journey: proposal, reason: reason)
                await NotificationService.shared.notifyNow(
                    id: "ligne.replan",
                    title: automatic ? String(localized: "Votre trajet est compromis") : String(localized: "Nouvel itinéraire proposé"),
                    body: String(localized: "\(reason). Autre itinéraire : arrivée à \(LigneFormat.time(proposal.arrival)). Ouvrez Mon Réseau IDF pour choisir.")
                )
            }
        } catch {
            notice = String(localized: "Recalcul impossible : \(error.localizedDescription)")
            noticeIsInfo = false
        }
    }

    // MARK: Train raté

    /// Le train est parti et le GPS montre qu'on est resté sur le quai (ou ailleurs) :
    /// on vérifie d'abord qu'il n'est pas simplement en retard, puis on recalcule.
    private func detectMissedDeparture() async {
        guard progress.phase == .riding, let index = progress.legIndex,
              Date().timeIntervalSince(missedCheckedAt) >= 15 else { return }
        let leg = journey.legs[index]
        // Seulement un vrai GPS : sous terre, une position Wi-Fi figée à la gare de départ ferait croire
        // qu'on y est resté alors que la rame roule.
        var missed = Missed.departure(of: leg, now: now, position: location.hasGPSSpeed ? gpsCoordinate : nil, speed: location.speed)
        var certain = true
        // Sous terre, sans GPS : les capteurs n'ont senti aucun départ, la rame aurait dû partir il y a 1 min 30.
        let elapsed = now.timeIntervalSince(leg.departure)
        if !missed, gpsCoordinate == nil, sensorsActive, missedSuggestedFor != leg.id,
           observer.legID != leg.id || observer.departedAt == nil,
           motion.phase == .stopped, let since = motion.phaseSince, since < leg.departure.addingTimeInterval(-10),
           elapsed >= 90, elapsed <= 600 {
            missed = true
            certain = false
        }
        // Bus, tram : la retenue épuisée, toujours immobile d'après un GPS précis, sans avoir roulé depuis le départ
        // prévu, où que soit l'arrêt où l'on attend : on propose une autre solution (le temps réel dit d'abord si le
        // bus est seulement en retard).
        if !missed, leg.line?.mode.sharesTheRoad ?? false, missedSuggestedFor != leg.id, !isAboard(leg),
           elapsed >= 90, elapsed <= 1800,
           standingWithoutRide(since: (departureBeforeHold[leg.id] ?? leg.departure).addingTimeInterval(-60)) {
            missed = true
            certain = false
        }
        guard missed, let line = leg.line, let stop = leg.boardingStop, !missedHandled.contains(leg.id) else { return }
        missedCheckedAt = Date()
        // RER, trains : « Prochains passages », où la rame se reconnaît à son numéro ; métro, tram, bus : le
        // Calculateur, qui donne l'heure prévue nécessaire pour savoir si notre rame est seulement en retard.
        let found: [Departure]?
        if line.mode == .rer || line.mode == .train {
            found = try? await service.passages(stopPointID: stop.id, line: line, arrivals: false, count: 4)
        } else {
            found = try? await service.departures(stopPointID: stop.id, lineID: line.id, count: 4)
        }
        if let passages = found,
           let delta = Realtime.delta(of: leg, at: 0, arrival: false, in: passages, realtimeOnly: true),
           stop.departure.addingTimeInterval(delta) > now.addingTimeInterval(-20) {
            // Le train n'est pas encore parti : simple retard.
            await apply(journey.delayed(by: delta, fromLeg: index))
            missedCheckedAt = Date().addingTimeInterval(45)
            return
        }
        // Bus, tram : en retard sans suivi, il ressemble à un bus raté (« raté » 21 s avant qu'il arrive).
        // Sans preuve du temps réel qu'il est passé, on propose une autre solution sans changer de trajet tout seul.
        if certain, line.mode.sharesTheRoad, !Realtime.hasLeft(leg, in: found ?? [], now: now) {
            certain = false
            TripJournal.shared.log("bus peut-être raté : le temps réel ne le montre pas parti")
        }
        // Une seule alerte « train raté » par section : sur le quai, un train en retard sans temps réel
        // ressemblerait sinon à un train raté toutes les 15 secondes.
        missedHandled.insert(leg.id)
        if certain {
            missedInARow += 1
            // Au troisième train raté d'affilée sans monter, le trajet n'est plus suivi : le guidage s'arrête
            // au passage suivant (`checkAbandoned`) au lieu de se décaler encore sur le train d'après.
            guard missedInARow < GuidanceLifetime.maxMissedInARow else { return }
            await replan(reason: String(localized: "Vous avez raté le \(line.displayName)"), automatic: true)
        } else {
            // Les capteurs peuvent se tromper : on propose, sans changer d'itinéraire tout seul.
            missedSuggestedFor = leg.id
            await replan(reason: String(localized: "Vous avez peut-être raté le \(line.displayName)"))
        }
    }

    /// À pied vers le quai : si on n'arrivera pas à temps, on propose déjà une autre solution.
    private func checkWalkingRisk() async {
        guard progress.phase == .walking || progress.phase == .transfer || progress.phase == .notStarted,
              suggestion == nil, let here = gpsCoordinate, let leg = upcomingTransit,
              let quay = leg.boardingStop?.coordinate, let mode = leg.line?.mode, let line = leg.line,
              riskSuggestedFor != leg.id,
              leg.departure.timeIntervalSince(now) < 15 * 60,
              Missed.walkingRisk(from: here, to: quay, tolerance: mode.atStopTolerance, departure: leg.departure, now: now)
        else { return }
        riskSuggestedFor = leg.id
        await replan(reason: String(localized: "Vous risquez de rater le \(line.displayName) de \(LigneFormat.time(leg.departure))"))
    }

    /// Longue attente avant la prochaine ligne (bus suivant dans 30 min, rame prise plus tôt que prévu) : un autre bus
    /// ou une autre ligne, souvent d'un arrêt voisin, arrive peut-être plus tôt au même endroit. On le propose, sans rien
    /// changer tout seul. Une recherche dès que l'attente apparaît, puis toutes les 4 min, 3 au plus par départ.
    private func checkEarlierOption() async {
        guard suggestion == nil, !isReplanning, progress.phase != .arrived, progress.phase != .notStarted,
              let destination = journey.destination else { return }
        let riding = progress.phase == .riding ? progress.legIndex : nil
        guard let next = EarlierOption.nextWait(in: journey, now: now, riding: riding), next.wait >= EarlierOption.longWait else { return }
        let leg = journey.legs[next.legIndex]
        // Déjà dans ce bus (monté avant son départ) ou entré dans sa gare : rien à chercher.
        guard !isAboard(leg), validatedAt[leg.id] == nil else { return }
        let key = "\(leg.id)@\(Int(leg.departure.timeIntervalSince1970 / 60))"
        let count = earlierChecks[key] ?? 0
        guard count < 3, Date().timeIntervalSince(earlierCheckedAt) >= (count == 0 ? 20 : 240) else { return }
        earlierChecks[key] = count + 1
        earlierCheckedAt = Date()

        var ride: (leg: Leg, stop: Int)?
        let from: Place
        let date: Date
        if let index = riding, let alighting = journey.legs[index].alightingStop {
            // Dans la rame d'avant : depuis l'arrêt où l'on descendra, à l'heure où l'on y sera.
            from = Journey.replanStart(for: alighting)
            date = max(now, alighting.arrival)
            ride = (journey.legs[index], journey.legs[index].stops.count - 1)
        } else if let here = location.coordinate {
            from = .currentLocation(here)
            date = now
        } else if let place = estimatedPlace {
            from = place
            date = now
        } else {
            return
        }
        isReplanning = true
        defer { isReplanning = false }
        let options = (try? await service.journeys(JourneyRequest(from: from, to: destination, date: date,
                                                                   wheelchair: UserDefaults.standard.bool(forKey: "search.wheelchair")))) ?? []
        guard !isStopped, suggestion == nil else { return }
        guard let best = EarlierOption.pick(options, current: journey, from: date) else {
            TripJournal.shared.log("attente de \(Int(next.wait / 60)) min avant la section \(next.legIndex) : rien de plus tôt (\(options.count) solutions)")
            return
        }
        var proposal = ride.map { journey.splicing(ride: $0.leg, upToStop: $0.stop, then: best) } ?? best
        proposal.departure = min(proposal.departure, now)
        let reason = EarlierOption.reason(for: best, current: journey)
        TripJournal.shared.log("attente de \(Int(next.wait / 60)) min avant la section \(next.legIndex) : solution plus tôt proposée")
        suggestion = Suggestion(journey: proposal, reason: reason, isBetter: true)
        await NotificationService.shared.notifyNow(
            id: "ligne.earlier",
            title: String(localized: "Une solution plus rapide"),
            body: String(localized: "\(reason). Ouvrez Mon Réseau IDF pour choisir.")
        )
    }

    func acceptSuggestion() async {
        guard let suggestion else { return }
        self.suggestion = nil
        ignoredReason = nil
        notice = nil
        await apply(suggestion.journey, routeChanged: true)
        noteFollowing()
        await pushShare(status: .active)
        await proposeFollowerMessage(.rerouted)
    }

    /// Un message de confirmation, affiché quelques secondes puis retiré.
    private func showBriefly(_ text: String) {
        notice = text
        noticeIsInfo = true
        Task { [weak self] in
            try? await Task.sleep(nanoseconds: 8_000_000_000)
            guard let self, self.notice == text else { return }
            self.notice = nil
        }
    }

    /// Masquer le bandeau d'information (il revient seulement si le message change).
    func dismissNotice() {
        if let notice { dismissedNotices.insert(notice) }
        notice = nil
    }

    func dismissSuggestion() {
        ignoredReason = suggestion?.reason
        suggestion = nil
    }

    /// On vient de monter dans une rame du trajet : une proposition calculée avant (depuis le quai)
    /// ne tient plus compte de cette rame. On l'enlève ; si la correspondance reste compromise,
    /// une nouvelle proposition sera calculée depuis la rame, avec l'arrêt où descendre.
    private func refreshSuggestionAfterBoarding(_ leg: Leg) {
        guard let current = suggestion else { return }
        let keepsRide = current.journey.transitLegs.contains { $0.line?.id == leg.line?.id && $0.line?.code == leg.line?.code }
        guard !keepsRide else { return }
        suggestion = nil
        ignoredReason = nil
        lastReplanAt = .distantPast
    }

    // MARK: Partage

    func startSharing() async {
        guard !isStopped, !finished, share == nil, !isStartingShare, let client = shareClient else { return }
        Statistiques.action("partage_trajet")
        isStartingShare = true
        shareError = nil
        defer { isStartingShare = false }
        do {
            let created = try await client.create(snapshot(status: .active, includeLegs: true))
            guard !isStopped, !finished, progress.phase != .arrived, !Task.isCancelled else {
                Task { try? await client.stop(created) }
                return
            }
            share = created
            save()
            sharePushedAt = Date()
            sharedMilestone = progress.milestone
            shareNeedsLegs = false
        } catch {
            shareError = error.localizedDescription
        }
    }

    func stopSharing() async {
        guard let current = share, let client = shareClient else { return }
        share = nil
        save()
        try? await client.stop(current)
    }

    private func pushShareIfNeeded() async {
        guard share != nil, !isStopped, progress.phase != .arrived, Date() >= shareRetryAt else { return }
        let due = Date().timeIntervalSince(sharePushedAt) >= 30 || progress.milestone != sharedMilestone || shareNeedsLegs
        if due { await pushShare(status: .active) }
    }

    private func pushShare(status: TripShareSnapshot.Status) async {
        guard let current = share, let client = shareClient else { return }
        let includeLegs = shareNeedsLegs
        sharePushedAt = Date()
        do {
            try await client.update(current, with: snapshot(status: status, includeLegs: includeLegs))
            sharedMilestone = progress.milestone
            if includeLegs { shareNeedsLegs = false }
            shareRetryAt = .distantPast
        } catch {
            // Réseau coupé sous terre, par exemple : nouvel essai dans 30 s, pas à chaque passage.
            shareRetryAt = Date().addingTimeInterval(30)
        }
    }

    private func snapshot(status: TripShareSnapshot.Status, includeLegs: Bool) -> TripShareSnapshot {
        let snapshot = TripShareSnapshot.make(
            journey: journey,
            progress: progress,
            now: now,
            status: status,
            delay: delay,
            sender: senderName,
            notice: suggestion?.reason ?? notice,
            demo: isDemo,
            includeLegs: includeLegs
        )
        let clock = self.clock
        return isDemo ? snapshot.mappingDates { clock.real($0) } : snapshot
    }

    // MARK: Proches prévenus par SMS

    /// Ajoute un proche et prépare tout de suite le message de départ.
    func addFollower(name: String, phone: String) async {
        let follower = Follower(name: name, phone: phone)
        guard !followers.contains(follower) else { return }
        if canShareLive && share == nil { await startSharing() }
        followers.append(follower)
        save()
        let body = FollowPolicy.message(for: .started, journey: journey, url: share?.url, sender: senderName)
        pendingMessage = PendingMessage(recipients: [follower.phone], body: body)
        if lastSentArrival == nil { lastSentArrival = journey.arrival }
    }

    func removeFollower(_ follower: Follower) {
        followers.removeAll { $0 == follower }
        save()
    }

    /// Comme Plans : un message si l'arrivée bouge d'au moins 5 minutes, et à l'arrivée.
    private func checkFollowerUpdates() async {
        guard !followers.isEmpty, pendingMessage == nil,
              let update = FollowPolicy.due(lastSentArrival: lastSentArrival, currentArrival: journey.arrival,
                                            arrived: progress.phase == .arrived, sentArrived: sentArrived),
              update != .started else { return }
        await proposeFollowerMessage(update)
    }

    private func proposeFollowerMessage(_ update: FollowUpdate) async {
        guard !followers.isEmpty else { return }
        guard update == .arrived || Date().timeIntervalSince(lastFollowerProposal) >= 300 else { return }
        lastFollowerProposal = Date()
        let body = FollowPolicy.message(for: update, journey: journey, url: share?.url, sender: senderName)
        pendingMessage = PendingMessage(recipients: followers.map(\.phone), body: body)
        lastSentArrival = journey.arrival
        if update == .arrived { sentArrived = true }
        save()
        let names = followers.map(\.firstName).joined(separator: ", ")
        await NotificationService.shared.notifyNow(
            id: "ligne.follow",
            title: String(localized: "Prévenir \(names)"),
            body: String(localized: "\(FollowPolicy.summary(for: update, journey: journey)). Touchez pour envoyer le SMS.")
        )
    }

    // MARK: Démo

    /// En démo, des passages autour de l'horaire prévu : un trop juste, le bon, un suivant.
    private static func demoDepartures(for leg: Leg) -> [Departure] {
        guard let line = leg.line else { return [] }
        let branches = line.mode == .rer
            ? ["Saint-Germain-en-Laye", "Cergy-le-Haut", "Poissy"]
            : [line.shortDirection]
        return [-150.0, 0, 300].enumerated().map { index, offset in
            Departure(
                time: leg.departure.addingTimeInterval(offset),
                baseTime: nil,
                direction: branches[index % branches.count],
                line: line,
                stopPointID: leg.boardingStop?.id,
                isRealtime: true
            )
        }
    }
}

extension TripClock {
    /// Convertit une heure du trajet en heure réelle (utile en démo accélérée).
    func real(_ tripDate: Date) -> Date {
        realStart.addingTimeInterval(tripDate.timeIntervalSince(tripStart) / speed)
    }
}

#if OUTILS || DEBUG
// MARK: - Enregistreur de trajets (version de test)

extension GuidanceSession {
    /// Une fois par seconde, ou dès que l'essentiel change (phase, section, prochain arrêt, à quai, capteurs, vue).
    fileprivate func recordState() {
        let recorder = RideRecorder.shared
        guard recorder.isRecording else { return }
        let p = progress
        let view = rideView.map { "\($0)" } ?? "-"
        let key = "\(p.phase.rawValue)|\(p.legIndex ?? -1)|\(p.nextStop?.id ?? "-")|\(stopState.key)|\(motion.phase.rawValue)|\(view)|\(liveIsEstimated)"
        recorder.noteState(key: key) { recordingState() }
    }

    /// Ce que croit l'app à cet instant : phase, section, prochain arrêt, position affichée, état à quai, capteurs, GPS.
    func recordingState() -> [String: Any] {
        let p = progress
        let current = now
        var state: [String: Any] = [
            "phase": p.phase.rawValue,
            "est": liveIsEstimated,
            "posEst": p.positionIsEstimated,
            "quai": stopState.key,
            "frac": RecordingJSON.number(p.legFraction, 4),
            "fracTrajet": RecordingJSON.number(p.journeyFraction, 4),
            "reste": RecordingJSON.number(p.remaining, 0),
            "capteurs": motion.phase.rawValue,
            "niveau": RecordingJSON.number(motion.level, 4),
            "seuil": RecordingJSON.number(motion.threshold, 4),
            "enMain": motion.isUserActive,
            "marche": motion.isWalking(),
            "gpsPerdu": gpsSignalLost,
            "gpsVeille": location.isSavingPower,
        ]
        if let index = p.legIndex { state["section"] = index }
        if let leg = p.leg, let line = leg.line { state["ligne"] = line.code }
        if let next = p.nextStop {
            state["prochain"] = next.id
            state["prochainNom"] = next.name
            state["prochainDans"] = RecordingJSON.number(next.arrival.timeIntervalSince(current), 0)
        }
        if let left = p.stopsRemaining { state["arretsRestants"] = left }
        if let position = livePosition {
            state["pos"] = [RecordingJSON.number(position.latitude, 6), RecordingJSON.number(position.longitude, 6)]
        }
        if let speed = liveSpeed { state["vitesse"] = RecordingJSON.number(speed, 1) }
        if let fix = gpsFix {
            state["gps"] = [RecordingJSON.number(fix.coordinate.latitude, 6), RecordingJSON.number(fix.coordinate.longitude, 6),
                            RecordingJSON.number(fix.accuracy, 0)]
        }
        if let accuracy = gpsAccuracy { state["gpsPrecision"] = RecordingJSON.number(accuracy, 0) }
        if let pressure = motion.pressure { state["hPa"] = RecordingJSON.number(pressure, 3) }
        if let view = rideView { state["vue"] = "\(view)" }
        if let fix = undergroundFix { state["sousTerre"] = fix.text }
        return state
    }
}
#endif
