import ActivityKit
import Foundation
import LigneCore

/// Démarre, met à jour et termine la Live Activity du trajet (écran verrouillé et Dynamic Island).
@MainActor
final class LiveActivityController {
    private var activity: Activity<TripActivityAttributes>? {
        didSet { if activity?.id != oldValue?.id { watch(activity) } }
    }
    /// Appelé quand la Live Activity disparaît sans que l'app l'ait terminée : balayée de l'écran
    /// verrouillé, ou fermée par iOS (au bout de 8 heures). Le trajet n'est alors plus suivi.
    var onDismissed: (() -> Void)?
    private var watcher: Task<Void, Never>?
    private var endingByApp = false

    private func watch(_ activity: Activity<TripActivityAttributes>?) {
        watcher?.cancel()
        guard let activity else { return }
        watcher = Task { [weak self] in
            for await state in activity.activityStateUpdates {
                guard !Task.isCancelled, let self else { return }
                guard state == .dismissed || state == .ended else { continue }
                guard !self.endingByApp, self.activity?.id == activity.id else { return }
                self.activity = nil
                self.onDismissed?()
                return
            }
        }
    }

    /// Les Live Activities d'un trajet qui n'est plus guidé (app fermée par iOS en plein trajet) :
    /// retirées tout de suite.
    static func endOrphans() async {
        for activity in Activity<TripActivityAttributes>.activities {
            await activity.end(nil, dismissalPolicy: .immediate)
        }
    }

    func start(resumed: Bool, destination: String, state: TripActivityAttributes.ContentState, staleDate: Date?) {
        endingByApp = false
        guard ActivityAuthorizationInfo().areActivitiesEnabled else { return }
        // Trajet repris (app relancée, parfois en arrière-plan où iOS interdit d'en créer une) :
        // on reprend la Live Activity déjà affichée au lieu de la fermer.
        let existing = Activity<TripActivityAttributes>.activities
        if resumed, let current = existing.first(where: { $0.attributes.destinationName == destination && $0.activityState == .active }) {
            activity = current
            for other in existing where other.id != current.id {
                Task { await other.end(nil, dismissalPolicy: .immediate) }
            }
            Task { await current.update(ActivityContent(state: state, staleDate: staleDate)) }
            return
        }
        // Un seul trajet suivi à la fois.
        for other in existing {
            Task { await other.end(nil, dismissalPolicy: .immediate) }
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
        endingByApp = true
        watcher?.cancel()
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
            caption: p.phase == .arrived ? String(localized: "Vous êtes arrivé") : texts.caption,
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
