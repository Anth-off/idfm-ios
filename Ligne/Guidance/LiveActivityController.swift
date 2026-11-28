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
        let texts = TripTexts.make(progress: p, journey: journey, now: now)
        self.init(
            phase: texts.phase,
            lineCode: texts.line?.code,
            lineColorHex: texts.line?.colorHex,
            lineTextColorHex: texts.line?.textColorHex,
            lineIsRound: texts.line?.mode == .metro,
            caption: p.phase == .arrived ? "Vous êtes arrivé" : texts.caption,
            headline: texts.headline,
            bigValue: texts.bigValue,
            bigUnit: texts.bigUnit,
            next: texts.next,
            legStart: clock.real(p.legStart),
            legEnd: clock.real(max(p.legEnd, p.legStart.addingTimeInterval(1))),
            arrival: clock.real(journey.arrival),
            arrivalText: LigneFormat.time(journey.arrival)
        )
    }
}
