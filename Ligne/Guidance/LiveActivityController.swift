import ActivityKit
import Foundation
import LigneCore

/// Démarre, met à jour et termine la Live Activity du trajet (écran verrouillé et Dynamic Island).
@MainActor
final class LiveActivityController {
    private var activity: Activity<TripActivityAttributes>?

    func start(destination: String, state: TripActivityAttributes.ContentState, staleDate: Date?) {
        guard ActivityAuthorizationInfo().areActivitiesEnabled else { return }
        // Un seul trajet suivi à la fois.
        for existing in Activity<TripActivityAttributes>.activities {
            Task { await existing.end(nil, dismissalPolicy: .immediate) }
        }
        do {
            activity = try Activity.request(
                attributes: TripActivityAttributes(destinationName: destination),
                content: ActivityContent(state: state, staleDate: staleDate),
                pushType: nil
            )
        } catch {
            activity = nil
        }
    }

    func update(state: TripActivityAttributes.ContentState, staleDate: Date?) async {
        await activity?.update(ActivityContent(state: state, staleDate: staleDate))
    }

    func end(state: TripActivityAttributes.ContentState?, dismissAfter seconds: TimeInterval) async {
        guard let activity else { return }
        let content = state.map { ActivityContent(state: $0, staleDate: nil) }
        let policy: ActivityUIDismissalPolicy = seconds > 0 ? .after(Date().addingTimeInterval(seconds)) : .immediate
        await activity.end(content, dismissalPolicy: policy)
        self.activity = nil
    }
}

extension TripActivityAttributes.ContentState {
    /// Prépare les textes de la Live Activity à partir de la progression du trajet.
    init(progress p: TripProgress, journey: Journey, now: Date, clock: TripClock) {
        let line = p.phase == .riding ? p.leg?.line : p.nextTransitLeg?.line
        let target = LigneFormat.shortName(p.targetName)

        var caption: String
        var headline = target
        var bigValue: String
        var bigUnit = "min"

        switch p.phase {
        case .riding:
            let stops = p.stopsRemaining ?? 0
            caption = "Descendez à"
            bigValue = "\(stops)"
            bigUnit = stops <= 1 ? "arrêt" : "arrêts"
        case .walking:
            caption = "Marchez jusqu'à"
            bigValue = "\(max(1, LigneFormat.minutes(p.legEnd.timeIntervalSince(now))))"
        case .transfer:
            caption = "Correspondance · \(line?.displayName ?? "à pied")"
            bigValue = "\(max(1, LigneFormat.minutes(p.legEnd.timeIntervalSince(now))))"
        case .waiting:
            caption = "Prochain départ · \(line?.displayName ?? "")"
            let departure = p.nextTransitLeg?.departure ?? p.legEnd
            bigValue = "\(LigneFormat.minutes(departure.timeIntervalSince(now)))"
        case .notStarted:
            caption = "Départ dans"
            headline = target.isEmpty ? "Votre trajet" : target
            bigValue = "\(LigneFormat.minutes(journey.departure.timeIntervalSince(now)))"
        case .arrived:
            caption = "Vous êtes arrivé"
            headline = journey.destination.map { LigneFormat.shortName($0.name) } ?? "Destination"
            bigValue = ""
            bigUnit = ""
        }

        var next: String?
        if let nextLeg = p.nextLeg, p.phase != .arrived {
            if let nextLine = nextLeg.line {
                let stop = nextLeg.boardingStop.map { " · \(LigneFormat.shortName($0.name))" } ?? ""
                next = "Ensuite \(nextLine.displayName)\(stop)"
            } else {
                next = "Ensuite \(LigneFormat.duration(nextLeg.duration)) à pied"
            }
        }

        self.init(
            phase: p.phase.rawValue,
            lineCode: line?.code,
            lineColorHex: line?.colorHex,
            lineTextColorHex: line?.textColorHex,
            lineIsRound: line?.mode == .metro,
            caption: caption,
            headline: headline,
            bigValue: bigValue,
            bigUnit: bigUnit,
            next: next,
            legStart: clock.real(p.legStart),
            legEnd: clock.real(max(p.legEnd, p.legStart.addingTimeInterval(1))),
            arrival: clock.real(journey.arrival),
            arrivalText: LigneFormat.time(journey.arrival)
        )
    }
}
