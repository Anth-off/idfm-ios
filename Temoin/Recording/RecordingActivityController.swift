import ActivityKit
import Foundation

/// Démarre, met à jour et arrête la Live Activity de l'enregistrement.
/// Obligatoire quand l'enregistrement démarre depuis l'écran verrouillé (AudioRecordingIntent).
@MainActor
final class RecordingActivityController {
    private var activity: Activity<RecordingActivityAttributes>?
    private var lastState: RecordingActivityAttributes.ContentState?
    /// iOS arrête une Live Activity au bout de 8 h : on la relance avant.
    private let maxAge: TimeInterval = 7.5 * 3600

    func start(state: RecordingActivityAttributes.ContentState) async {
        await endAll()
        request(state)
    }

    func update(_ state: RecordingActivityAttributes.ContentState, force: Bool = false) async {
        guard let activity else {
            request(state)
            return
        }
        if Date().timeIntervalSince(activity.attributes.startedAt) > maxAge {
            await activity.end(nil, dismissalPolicy: .immediate)
            self.activity = nil
            request(state)
            return
        }
        guard force || state != lastState else { return }
        await activity.update(ActivityContent(state: state, staleDate: nil))
        lastState = state
    }

    func endAll() async {
        for activity in Activity<RecordingActivityAttributes>.activities {
            await activity.end(nil, dismissalPolicy: .immediate)
        }
        activity = nil
        lastState = nil
    }

    /// Au lancement : ferme les Live Activities laissées par un enregistrement interrompu,
    /// sans toucher à celle d'un enregistrement qui vient de démarrer.
    func endStale() async {
        for stale in Activity<RecordingActivityAttributes>.activities where stale.id != activity?.id {
            await stale.end(nil, dismissalPolicy: .immediate)
        }
    }

    private func request(_ state: RecordingActivityAttributes.ContentState) {
        guard ActivityAuthorizationInfo().areActivitiesEnabled else { return }
        do {
            activity = try Activity<RecordingActivityAttributes>.request(
                attributes: RecordingActivityAttributes(startedAt: Date()),
                content: ActivityContent(state: state, staleDate: nil),
                pushType: nil
            )
            lastState = state
        } catch {
            activity = nil
        }
    }
}
