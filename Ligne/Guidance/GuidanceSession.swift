import Foundation
import LigneCore
import Observation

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
    }

    /// Un proche prévenu par SMS à chaque moment clé du trajet.
    struct Follower: Codable, Equatable, Identifiable {
        var id: String { phone }
        let name: String
        let phone: String

        var firstName: String { name.split(separator: " ").first.map(String.init) ?? name }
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

    private(set) var journey: Journey
    /// Heure d'arrivée prévue au départ du guidage, pour mesurer le retard.
    private(set) var plannedArrival: Date
    private(set) var progress: TripProgress
    private(set) var departures: [Departure] = []
    private(set) var departuresError: String?
    private(set) var boarding: BoardingInfo?
    private(set) var suggestion: Suggestion?
    private(set) var isReplanning = false
    private(set) var notice: String?
    private(set) var share: TripShareClient.Created?
    private(set) var isStartingShare = false
    private(set) var shareError: String?
    private(set) var tick = 0
    /// Position affichée sur la carte, recalculée 5 fois par seconde pour un déplacement fluide.
    private(set) var livePosition: Coordinate?
    private(set) var liveIsEstimated = true
    /// À quai, départ, arrivée : recalculé 5 fois par seconde pour animer la rame.
    private(set) var stopState: StopState = .moving
    private(set) var followers: [Follower] = []
    /// Message préparé à un moment clé ; la vue l'ouvre dans l'écran d'envoi de SMS.
    var pendingMessage: PendingMessage?

    private let service: TransitService
    private let location: LocationService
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
    @ObservationIgnored private var lastSentArrival: Date?
    @ObservationIgnored private var sentArrived = false

    /// En démo, le temps passe 8 fois plus vite pour voir le trajet avancer.
    nonisolated static let demoSpeed = 8.0
    /// Prénom affiché sur la page partagée (réglable dans Réglages).
    nonisolated static let senderKey = "share.senderName"

    init(journey: Journey, service: TransitService, location: LocationService, shareClient: TripShareClient?,
         plannedArrival: Date? = nil, share: TripShareClient.Created? = nil,
         followers: [Follower] = [], lastSentArrival: Date? = nil) {
        let demo = service.isDemo
        let clock = demo
            ? TripClock(realStart: Date(), tripStart: journey.departure.addingTimeInterval(-45), speed: GuidanceSession.demoSpeed)
            : TripClock(realStart: Date(), tripStart: Date(), speed: 1)
        self.journey = journey
        self.plannedArrival = plannedArrival ?? journey.arrival
        self.share = share
        self.followers = followers
        self.lastSentArrival = lastSentArrival
        self.service = service
        self.location = location
        self.shareClient = shareClient
        self.isDemo = demo
        self.clock = clock
        self.progress = TripTracker.progress(for: journey, at: clock.now())
    }

    var now: Date { clock.now() }

    /// Position GPS fiable (jamais en démo).
    var gpsCoordinate: Coordinate? { isDemo ? nil : location.coordinate }
    var heading: Double? { isDemo ? nil : location.heading }
    var gpsAccuracy: Double? { isDemo ? nil : location.accuracy }
    /// Faux si « Position exacte » est désactivée pour Ligne dans Réglages iOS.
    var hasPreciseLocation: Bool { isDemo || location.isPrecise || !location.isAuthorized }

    /// Le quai où monter dans la prochaine ligne, tant qu'on n'est pas à bord.
    var boardingQuay: (coordinate: Coordinate, label: String, line: LineInfo?)? {
        guard progress.phase != .riding, progress.phase != .arrived,
              let leg = upcomingTransit, let coordinate = leg.boardingStop?.coordinate else { return nil }
        return (coordinate, boarding?.title ?? leg.line?.mode.stopNoun ?? "Quai", leg.line)
    }

    /// Le quai sur toute sa longueur, le long de la voie (un RER fait jusqu'à 225 m).
    var boardingPlatform: [Coordinate]? {
        guard boardingQuay != nil, let leg = upcomingTransit, let stop = leg.boardingStop?.coordinate,
              let mode = leg.line?.mode, mode != .bus, leg.path.count >= 2 else { return nil }
        let cum = PolylineMath.cumulative(leg.path)
        let center = PolylineMath.project(stop, onto: leg.path, cumulative: cum)
        // Le premier point du tracé est le quai de départ : le quai s'étend surtout dans le sens du train.
        let half = mode.platformLength / 2
        let slice = PolylineMath.slice(leg.path, from: center - half, to: center + half)
        return slice.count >= 2 ? slice : nil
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

    func start() {
        if !isDemo { location.startGuidance() }
        update()
        activity.start(
            destination: journey.destination.map { LigneFormat.shortName($0.name) } ?? "Destination",
            state: activityState,
            staleDate: clock.real(progress.legEnd.addingTimeInterval(120))
        )
        lastMilestone = progress.milestone
        save()
        updateMotion()
        motionLoop = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 200_000_000)
                guard let self, !Task.isCancelled else { return }
                self.updateMotion()
            }
        }
        Task {
            if await NotificationService.shared.requestAuthorization() {
                await rescheduleAlerts()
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

    func stop() {
        loop?.cancel()
        loop = nil
        motionLoop?.cancel()
        motionLoop = nil
        if !isDemo { location.stopGuidance() }
        let arrived = progress.phase == .arrived
        let finalState = activityState
        let activity = self.activity
        Task {
            await activity.end(state: finalState, dismissAfter: arrived ? 300 : 0)
            await NotificationService.shared.cancel(prefix: TripAlerts.alightPrefix)
        }
        if share != nil {
            Task { await self.pushShare(status: arrived ? .arrived : .stopped) }
        }
        ActiveTripStore.clear()
    }

    private var activityState: TripActivityAttributes.ContentState {
        TripActivityAttributes.ContentState(progress: progress, journey: journey, now: now, clock: clock)
    }

    private func update() {
        progress = TripTracker.progress(for: journey, at: now, userLocation: gpsCoordinate)
        tick += 1
    }

    /// Calcul léger, 5 fois par seconde : seulement la position affichée.
    private func updateMotion() {
        let gps = gpsCoordinate
        if let gps, progress.phase != .riding {
            livePosition = gps
            liveIsEstimated = false
            if stopState != .moving { stopState = .moving }
            return
        }
        let p = TripTracker.progress(for: journey, at: now, userLocation: gps)
        livePosition = p.position
        liveIsEstimated = p.positionIsEstimated
        let state = TripTracker.stopState(for: p, now: now, position: gps, speed: isDemo ? nil : location.speed)
        if state != stopState { stopState = state }
    }

    private func step() async {
        update()
        if !isDemo {
            await detectOnBoard()
            await detectMissedDeparture()
            await checkWalkingRisk()
            await refreshRideRealtime()
            await refreshLineStatuses()
        }
        await refreshDeparturesIfNeeded()
        await checkConnections()
        if progress.milestone != lastMilestone {
            lastMilestone = progress.milestone
            await activity.update(state: activityState, staleDate: clock.real(progress.legEnd.addingTimeInterval(120)))
        }
        await pushShareIfNeeded()
        await checkFollowerUpdates()
        if progress.phase == .arrived && !finished {
            finished = true
            loop?.cancel()
            motionLoop?.cancel()
            if !isDemo { location.stopGuidance() }
            await activity.end(state: activityState, dismissAfter: 300)
            await NotificationService.shared.cancel(prefix: TripAlerts.alightPrefix)
            await pushShare(status: .arrived)
            ActiveTripStore.clear()
        }
    }

    /// Remplace le trajet suivi (retard, nouvel itinéraire) et remet tout à jour.
    private func apply(_ updated: Journey, routeChanged: Bool = false) async {
        journey = updated
        update()
        lastMilestone = ""
        if routeChanged {
            shareNeedsLegs = true
            departuresKey = nil
        }
        await rescheduleAlerts()
        save()
    }

    /// Sauvegarde le trajet suivi pour le reprendre après une mise à jour ou un redémarrage.
    private func save() {
        guard !isDemo, !finished else { return }
        ActiveTripStore.save(ActiveTripStore.Trip(
            journey: journey, plannedArrival: plannedArrival, share: share,
            followers: followers, lastSentArrival: lastSentArrival
        ))
    }

    // MARK: À bord

    /// Le GPS montre-t-il qu'on est déjà dans une rame du trajet (même plus tôt ou plus tard que prévu) ?
    /// Si oui, le trajet est recalé sur ce train. En surface, cela suit aussi les retards au GPS.
    private func detectOnBoard() async {
        guard Date().timeIntervalSince(onBoardCheckedAt) >= 10, let here = gpsCoordinate else { return }
        onBoardCheckedAt = Date()
        guard let match = OnBoard.detect(in: journey, at: here, course: location.course, speed: location.speed,
                                         now: now, fromLeg: progress.legIndex ?? 0) else { return }
        let alreadyThere = progress.phase == .riding && progress.legIndex == match.legIndex
        guard !alreadyThere || abs(match.delta) >= 60 else { return }
        if !alreadyThere, let line = journey.legs[match.legIndex].line {
            notice = "Vous êtes dans le \(line.displayName) : le trajet suit votre train."
        }
        realtimeFetchedAt = Date()
        await apply(journey.boarding(legIndex: match.legIndex, shiftedBy: match.delta))
    }

    private func rescheduleAlerts() async {
        let clock = self.clock
        await NotificationService.shared.schedule(
            TripAlerts.alighting(for: journey),
            prefix: TripAlerts.alightPrefix,
            realDate: { clock.real($0) }
        )
    }

    // MARK: Temps réel

    /// Dans la rame : l'heure d'arrivée réelle au point de descente, toutes les 30 s.
    private func refreshRideRealtime() async {
        guard progress.phase == .riding, let index = progress.legIndex,
              Date().timeIntervalSince(realtimeFetchedAt) >= 30 else { return }
        let leg = journey.legs[index]
        guard let lineID = leg.line?.id, let alight = leg.alightingStop, alight.baseArrival != nil else { return }
        realtimeFetchedAt = Date()
        guard let arrivals = try? await service.arrivals(stopPointID: alight.id, lineID: lineID, count: 6),
              let delta = Realtime.delta(plannedBase: alight.baseArrival, current: alight.arrival, in: arrivals),
              abs(delta) >= 30 else { return }
        let nextStop = leg.stops.firstIndex { $0.arrival > now } ?? (leg.stops.count - 1)
        await apply(journey.delayed(by: delta, fromLeg: index, stop: nextStop))
    }

    /// Prochains passages et voie au quai de la prochaine ligne, rafraîchis toutes les 30 s.
    func refreshDeparturesIfNeeded(force: Bool = false) async {
        guard let leg = upcomingTransit, let stop = leg.boardingStop else {
            if !departures.isEmpty { departures = [] }
            boarding = nil
            departuresKey = nil
            return
        }
        if boarding == nil { boarding = BoardingInfo.make(leg: leg, realtime: departures) }
        let key = "\(stop.id)|\(leg.line?.id ?? "")"
        if !force, key == departuresKey, Date().timeIntervalSince(departuresFetchedAt) < 30 { return }
        departuresKey = key
        departuresFetchedAt = Date()

        if isDemo {
            departures = Self.demoDepartures(for: leg)
            boarding = BoardingInfo.make(leg: leg, realtime: departures)
            return
        }
        do {
            var found = try await service.departures(stopPointID: stop.id, lineID: leg.line?.id, count: 4)
            if leg.line?.mode == .rer || leg.line?.mode == .train,
               let hints = try? await service.platformHints(stopPointID: stop.id) {
                found = Platforms.enrich(found, with: hints)
            }
            departures = found.filter { $0.time >= now.addingTimeInterval(-60) }
            departuresError = nil
            boarding = BoardingInfo.make(leg: leg, realtime: found)
            if let index = journey.legs.firstIndex(where: { $0.id == leg.id }),
               let delta = Realtime.delta(plannedBase: stop.baseDeparture, current: stop.departure, in: found),
               abs(delta) >= 30 {
                await apply(journey.delayed(by: delta, fromLeg: index))
            }
        } catch {
            departuresError = error.localizedDescription
        }
    }

    /// État des lignes du trajet, toutes les 5 minutes.
    private func refreshLineStatuses() async {
        guard progress.phase != .arrived, Date().timeIntervalSince(statusesFetchedAt) >= 300 else { return }
        statusesFetchedAt = Date()
        guard let statuses = try? await service.lineStatuses() else { return }
        let remaining = journey.legs.filter { $0.kind == .transit && $0.arrival > now }.compactMap(\.line)
        let affected: [(LineInfo, LineStatus)] = remaining.compactMap { line in
            let status = statuses.first { s in
                (s.line.id != nil && s.line.id == line.id) || (s.line.mode == line.mode && s.line.code == line.code)
            }
            guard let status, status.level != .normal else { return nil }
            return (line, status)
        }
        if let blocked = affected.first(where: { $0.1.level == .blocked }) {
            notice = "\(blocked.0.displayName) : \(blocked.1.messages.first ?? "trafic interrompu")"
            await replan(reason: "\(blocked.0.displayName) : trafic interrompu")
        } else if let disrupted = affected.first {
            notice = "\(disrupted.0.displayName) perturbé\(disrupted.1.messages.first.map { " : \($0)" } ?? "")"
        } else {
            notice = nil
        }
    }

    // MARK: Recalcul

    private func checkConnections() async {
        guard !isDemo, suggestion == nil, !isReplanning, progress.phase != .arrived,
              let broken = journey.firstBrokenConnection(after: now), let line = journey.legs[broken].line else { return }
        let stop = journey.legs[broken].boardingStop.map { " à \(LigneFormat.shortName($0.name))" } ?? ""
        await replan(reason: "Correspondance ratée avec le \(line.displayName)\(stop)", automatic: true)
    }

    /// Cherche un nouvel itinéraire depuis le prochain arrêt (dans la rame) ou depuis la position actuelle.
    /// `automatic` : l'ancien plan est impossible (train raté), on bascule tout de suite, comme un GPS.
    /// `force` : demandé par l'utilisateur (bouton « Recalculer »).
    func replan(reason: String, automatic: Bool = false, force: Bool = false) async {
        guard !isDemo, !isReplanning, force || reason != ignoredReason,
              force || Date().timeIntervalSince(lastReplanAt) > 120,
              let destination = journey.destination else { return }
        isReplanning = true
        lastReplanAt = Date()
        defer { isReplanning = false }

        var ride: (leg: Leg, stop: Int)?
        let from: Place
        let date: Date
        if progress.phase == .riding, let index = progress.legIndex, let next = progress.nextStop,
           let stopIndex = journey.legs[index].stops.firstIndex(where: { $0.id == next.id }) {
            from = Journey.replanStart(for: next)
            date = next.arrival
            ride = (journey.legs[index], stopIndex)
        } else if let here = location.coordinate {
            from = .currentLocation(here)
            date = now
        } else if let position = progress.position {
            from = Place(id: position.navitiaValue, name: "Position estimée", kind: .address, coordinate: position)
            date = now
        } else {
            return
        }

        do {
            let options = try await service.journeys(JourneyRequest(from: from, to: destination, date: date))
            guard let best = options.min(by: { $0.arrival < $1.arrival }) else { return }
            let proposal = ride.map { journey.splicing(ride: $0.leg, upToStop: $0.stop, then: best) } ?? best
            if automatic || force {
                suggestion = nil
                ignoredReason = nil
                await apply(proposal, routeChanged: true)
                notice = "\(reason). Nouvel itinéraire : arrivée à \(LigneFormat.time(proposal.arrival))."
                await pushShare(status: .active)
                await proposeFollowerMessage(.rerouted)
                await NotificationService.shared.notifyNow(
                    id: "ligne.replan",
                    title: "Itinéraire recalculé",
                    body: "\(reason). Arrivée à \(LigneFormat.time(proposal.arrival))."
                )
            } else {
                suggestion = Suggestion(journey: proposal, reason: reason)
                await NotificationService.shared.notifyNow(
                    id: "ligne.replan",
                    title: "Nouvel itinéraire proposé",
                    body: "\(reason). Arrivée à \(LigneFormat.time(proposal.arrival)) en le suivant."
                )
            }
        } catch {
            notice = "Recalcul impossible : \(error.localizedDescription)"
        }
    }

    // MARK: Train raté

    /// Le train est parti et le GPS montre qu'on est resté sur le quai (ou ailleurs) :
    /// on vérifie d'abord qu'il n'est pas simplement en retard, puis on recalcule.
    private func detectMissedDeparture() async {
        guard progress.phase == .riding, let index = progress.legIndex,
              Date().timeIntervalSince(missedCheckedAt) >= 15 else { return }
        let leg = journey.legs[index]
        guard Missed.departure(of: leg, now: now, position: gpsCoordinate, speed: location.speed),
              let line = leg.line, let stop = leg.boardingStop else { return }
        missedCheckedAt = Date()
        if let passages = try? await service.departures(stopPointID: stop.id, lineID: line.id, count: 4),
           let delta = Realtime.delta(plannedBase: stop.baseDeparture, current: stop.departure, in: passages),
           stop.departure.addingTimeInterval(delta) > now.addingTimeInterval(-20) {
            // Le train n'est pas encore parti : simple retard.
            await apply(journey.delayed(by: delta, fromLeg: index))
            return
        }
        await replan(reason: "Vous avez raté le \(line.displayName)", automatic: true)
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
        await replan(reason: "Vous risquez de rater le \(line.displayName) de \(LigneFormat.time(leg.departure))")
    }

    func acceptSuggestion() async {
        guard let suggestion else { return }
        self.suggestion = nil
        ignoredReason = nil
        notice = nil
        await apply(suggestion.journey, routeChanged: true)
        await pushShare(status: .active)
        await proposeFollowerMessage(.rerouted)
    }

    func dismissSuggestion() {
        ignoredReason = suggestion?.reason
        suggestion = nil
    }

    // MARK: Partage

    func startSharing() async {
        guard share == nil, !isStartingShare, let client = shareClient else { return }
        isStartingShare = true
        shareError = nil
        defer { isStartingShare = false }
        do {
            share = try await client.create(snapshot(status: .active, includeLegs: true))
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
        guard share != nil, progress.phase != .arrived else { return }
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
        } catch {
            // Nouvel essai au prochain passage (réseau coupé sous terre, par exemple).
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
        let body = FollowPolicy.message(for: update, journey: journey, url: share?.url, sender: senderName)
        pendingMessage = PendingMessage(recipients: followers.map(\.phone), body: body)
        lastSentArrival = journey.arrival
        if update == .arrived { sentArrived = true }
        save()
        let names = followers.map(\.firstName).joined(separator: ", ")
        await NotificationService.shared.notifyNow(
            id: "ligne.follow",
            title: "Prévenir \(names)",
            body: "\(FollowPolicy.summary(for: update, journey: journey)). Touchez pour envoyer le SMS."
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
