import Foundation
import LigneCore
import Observation

/// Un trajet suivi en direct : recalcule la progression régulièrement,
/// tient la Live Activity à jour et charge les prochains passages à la correspondance.
@Observable
@MainActor
final class GuidanceSession: Identifiable {
    let id = UUID()
    let journey: Journey
    let isDemo: Bool
    let clock: TripClock

    private(set) var progress: TripProgress
    private(set) var departures: [Departure] = []
    private(set) var departuresError: String?
    private(set) var tick = 0

    private let service: TransitService
    private let location: LocationService
    private let activity = LiveActivityController()
    @ObservationIgnored private var loop: Task<Void, Never>?
    @ObservationIgnored private var lastMilestone = ""
    @ObservationIgnored private var departuresKey: String?
    @ObservationIgnored private var departuresFetchedAt = Date.distantPast

    /// En démo, le temps passe 8 fois plus vite pour voir le trajet avancer.
    static let demoSpeed = 8.0

    init(journey: Journey, service: TransitService, location: LocationService) {
        let demo = service.isDemo
        let clock = demo
            ? TripClock(realStart: Date(), tripStart: journey.departure.addingTimeInterval(-45), speed: GuidanceSession.demoSpeed)
            : TripClock(realStart: Date(), tripStart: Date(), speed: 1)
        self.journey = journey
        self.service = service
        self.location = location
        self.isDemo = demo
        self.clock = clock
        self.progress = TripTracker.progress(for: journey, at: clock.now())
    }

    var now: Date { clock.now() }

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

    func start() {
        if !isDemo { location.startGuidance() }
        update()
        activity.start(
            destination: journey.destination.map { LigneFormat.shortName($0.name) } ?? "Destination",
            state: TripActivityAttributes.ContentState(progress: progress, journey: journey, now: now, clock: clock),
            staleDate: clock.real(progress.legEnd.addingTimeInterval(120))
        )
        lastMilestone = progress.milestone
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
        if !isDemo { location.stopGuidance() }
        let finalState = TripActivityAttributes.ContentState(progress: progress, journey: journey, now: now, clock: clock)
        let arrived = progress.phase == .arrived
        let activity = self.activity
        Task { await activity.end(state: finalState, dismissAfter: arrived ? 300 : 0) }
    }

    private func update() {
        let userLocation = isDemo ? nil : location.coordinate
        progress = TripTracker.progress(for: journey, at: now, userLocation: userLocation)
        tick += 1
    }

    private func step() async {
        update()
        if progress.milestone != lastMilestone {
            lastMilestone = progress.milestone
            await activity.update(
                state: TripActivityAttributes.ContentState(progress: progress, journey: journey, now: now, clock: clock),
                staleDate: clock.real(progress.legEnd.addingTimeInterval(120))
            )
        }
        await refreshDeparturesIfNeeded()
        if progress.phase == .arrived {
            loop?.cancel()
            if !isDemo { location.stopGuidance() }
            let finalState = TripActivityAttributes.ContentState(progress: progress, journey: journey, now: now, clock: clock)
            await activity.end(state: finalState, dismissAfter: 300)
        }
    }

    /// Prochains passages au quai de la prochaine ligne, rafraîchis toutes les 30 s.
    func refreshDeparturesIfNeeded(force: Bool = false) async {
        guard let leg = upcomingTransit, let stop = leg.boardingStop else {
            if !departures.isEmpty { departures = [] }
            departuresKey = nil
            return
        }
        let key = "\(stop.id)|\(leg.line?.id ?? "")"
        if !force, key == departuresKey, Date().timeIntervalSince(departuresFetchedAt) < 30 { return }
        departuresKey = key
        departuresFetchedAt = Date()

        if isDemo {
            departures = Self.demoDepartures(for: leg)
            return
        }
        do {
            let found = try await service.departures(stopPointID: stop.id, lineID: leg.line?.id, count: 4)
            departures = found.filter { $0.time >= now.addingTimeInterval(-60) }
            departuresError = nil
        } catch {
            departuresError = error.localizedDescription
        }
    }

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
