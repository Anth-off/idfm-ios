import ActivityKit
import DBLCore
import Foundation

/// Démarre, met à jour et arrête la Live Activity du poste.
@MainActor
final class LiveActivityManager {
    private var lastState: ShiftActivityAttributes.ContentState?
    /// iOS arrête une Live Activity au bout de 8 h : on la relance avant, à la prochaine action.
    private let maxAge: TimeInterval = 7.5 * 3600

    func sync(state: ShiftActivityAttributes.ContentState?, enabled: Bool) async {
        let all = Activity<ShiftActivityAttributes>.activities
        guard enabled, let state, ActivityAuthorizationInfo().areActivitiesEnabled else {
            for activity in all {
                await activity.end(nil, dismissalPolicy: .immediate)
            }
            lastState = nil
            return
        }
        let running = all.filter { $0.activityState == .active || $0.activityState == .stale }
        if let current = running.first, Date().timeIntervalSince(current.attributes.startedAt) < maxAge {
            for extra in running.dropFirst() {
                await extra.end(nil, dismissalPolicy: .immediate)
            }
            guard state != lastState else { return }
            await current.update(ActivityContent(state: state, staleDate: nil))
            lastState = state
            return
        }
        for activity in all {
            await activity.end(nil, dismissalPolicy: .immediate)
        }
        do {
            _ = try Activity<ShiftActivityAttributes>.request(
                attributes: ShiftActivityAttributes(startedAt: Date()),
                content: ActivityContent(state: state, staleDate: nil),
                pushType: nil
            )
            lastState = state
        } catch {
            lastState = nil
        }
    }
}

extension ShiftActivityAttributes.ContentState {
    /// État de l'écran verrouillé ; nil quand aucun poste n'est en cours.
    @MainActor
    static func make(journal: Journal, calendar: Calendar, now: Date) -> ShiftActivityAttributes.ContentState? {
        guard let shift = journal.openShift else { return nil }
        let report = journal.dayReport(calendar.startOfDay(for: shift.start), now: now, calendar: calendar)
        let machines = journal.setup.activeMachines.prefix(6).map { machine -> ShiftActivityAttributes.MachineState in
            let open = journal.openBreakdown(machineID: machine.id)
            return ShiftActivityAttributes.MachineState(
                id: machine.id.uuidString,
                name: machine.displayShortName,
                isDown: open != nil,
                since: open?.start,
                cleaningSince: journal.openCleaning(machineID: machine.id)?.start
            )
        }
        let personal = journal.openPersonal
        return ShiftActivityAttributes.ContentState(
            shiftStart: shift.start,
            machines: Array(machines),
            personal: personal?.kind.rawValue,
            personalSince: personal?.start,
            conveyorCount: report.conveyorCount,
            breakdownCount: report.breakdownCount,
            prodStoppedSince: journal.openStop?.start
        )
    }
}
