import ActivityKit
import AppIntents
import SwiftUI
import WidgetKit

/// Le poste sur l'écran verrouillé et dans la Dynamic Island, avec ses boutons.
struct ShiftLiveActivity: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: ShiftActivityAttributes.self) { context in
            ShiftLockScreenView(state: context.state)
                .activityBackgroundTint(Color(hex: "0C0F13"))
                .activitySystemActionForegroundColor(Palette.text)
        } dynamicIsland: { context in
            let state = context.state
            return DynamicIsland {
                DynamicIslandExpandedRegion(.leading) {
                    ShiftClock(state: state)
                        .padding(.leading, 6)
                }
                DynamicIslandExpandedRegion(.trailing) {
                    StatusBadge(state: state)
                        .padding(.trailing, 6)
                }
                DynamicIslandExpandedRegion(.bottom) {
                    VStack(spacing: 6) {
                        MachineButtonsRow(state: state, compact: true)
                        QuickButtonsRow(state: state, compact: true)
                    }
                    .padding(.top, 4)
                }
            } compactLeading: {
                CompactLeading(state: state)
            } compactTrailing: {
                CompactTrailing(state: state)
            } minimal: {
                CompactLeading(state: state)
            }
            .keylineTint(state.prodStoppedSince != nil ? Palette.stop : (state.downCount > 0 ? Palette.down : Palette.running))
        }
    }
}

struct ShiftLockScreenView: View {
    let state: ShiftActivityAttributes.ContentState

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                ShiftClock(state: state)
                Spacer(minLength: 6)
                StatusBadge(state: state)
            }
            MachineButtonsRow(state: state, compact: false)
            QuickButtonsRow(state: state, compact: false)
        }
        .padding(14)
    }
}

struct ShiftClock: View {
    let state: ShiftActivityAttributes.ContentState

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: "shippingbox.fill")
                .font(.system(size: 13, weight: .bold))
                .foregroundStyle(Palette.running)
            Text("Poste")
                .font(.system(size: 13, weight: .bold))
                .foregroundStyle(Palette.text)
            Text(state.shiftStart, style: .timer)
                .font(.system(size: 13, weight: .semibold))
                .monospacedDigit()
                .foregroundStyle(Palette.muted)
                .frame(maxWidth: 64, alignment: .leading)
        }
    }
}

struct StatusBadge: View {
    let state: ShiftActivityAttributes.ContentState

    var body: some View {
        if let since = state.prodStoppedSince {
            HStack(spacing: 4) {
                Text("Prod stoppée")
                Text(since, style: .timer)
                    .monospacedDigit()
                    .frame(maxWidth: 52)
            }
            .font(.system(size: 12, weight: .heavy))
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .background(Palette.stop, in: Capsule())
            .foregroundStyle(Color.white)
        } else {
            let down = state.downCount
            let tint = down == 0 ? (state.cleaningCount > 0 ? Palette.cleaning : Palette.running) : Palette.down
            Text(down == 0 ? (state.cleaningCount > 0 ? "Nettoyage en cours" : "Tout tourne") : (down == 1 ? "1 en panne" : "\(down) en panne"))
                .font(.system(size: 12, weight: .heavy))
                .padding(.horizontal, 8)
                .padding(.vertical, 4)
                .background(tint.opacity(0.2), in: Capsule())
                .foregroundStyle(tint)
        }
    }
}

/// Une pastille par machine : un appui = panne ou remise en route.
struct MachineButtonsRow: View {
    let state: ShiftActivityAttributes.ContentState
    let compact: Bool

    var body: some View {
        HStack(spacing: 6) {
            ForEach(state.machines, id: \.id) { machine in
                Button(intent: ToggleBreakdownIntent(machineID: machine.id)) {
                    MachinePill(machine: machine, compact: compact)
                }
                .buttonStyle(.plain)
            }
        }
    }
}

struct MachinePill: View {
    let machine: ShiftActivityAttributes.MachineState
    let compact: Bool

    var body: some View {
        VStack(spacing: 1) {
            Text(machine.name)
                .font(.system(size: compact ? 11 : 12, weight: .bold))
                .lineLimit(1)
                .minimumScaleFactor(0.6)
            if machine.isDown, let since = machine.since {
                Text(since, style: .timer)
                    .font(.system(size: compact ? 10 : 11, weight: .semibold))
                    .monospacedDigit()
                    .lineLimit(1)
                    .multilineTextAlignment(.center)
            } else if let since = machine.cleaningSince {
                Text(since, style: .timer)
                    .font(.system(size: compact ? 10 : 11, weight: .semibold))
                    .monospacedDigit()
                    .lineLimit(1)
                    .multilineTextAlignment(.center)
            } else {
                Text("OK")
                    .font(.system(size: compact ? 10 : 11, weight: .semibold))
            }
        }
        .padding(.horizontal, 2)
        .frame(maxWidth: .infinity, minHeight: compact ? 34 : 42)
        .background(background, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .foregroundStyle(machine.isDown ? Color.white : (machine.cleaningSince != nil ? Palette.ink : Palette.running))
    }

    private var background: Color {
        if machine.isDown { return Palette.down }
        if machine.cleaningSince != nil { return Palette.cleaning }
        return Palette.running.opacity(0.16)
    }
}

/// WC, Pause, Convoyeur.
struct QuickButtonsRow: View {
    let state: ShiftActivityAttributes.ContentState
    let compact: Bool

    var body: some View {
        HStack(spacing: 6) {
            Button(intent: ToggleProductionStopIntent()) {
                QuickPill(
                    symbol: "stop.circle.fill",
                    title: "Prod",
                    since: state.prodStoppedSince,
                    tint: Palette.stop,
                    compact: compact,
                    activeForeground: .white
                )
            }
            .buttonStyle(.plain)
            Button(intent: ToggleToiletIntent()) {
                QuickPill(
                    symbol: "toilet.fill",
                    title: "WC",
                    since: state.personal == "toilet" ? state.personalSince : nil,
                    tint: Palette.toilet,
                    compact: compact
                )
            }
            .buttonStyle(.plain)
            Button(intent: TogglePauseIntent()) {
                QuickPill(
                    symbol: "cup.and.saucer.fill",
                    title: "Pause",
                    since: state.personal == "pause" ? state.personalSince : nil,
                    tint: Palette.pause,
                    compact: compact
                )
            }
            .buttonStyle(.plain)
            Button(intent: LogConveyorIntent()) {
                QuickPill(
                    symbol: "hand.raised.fill",
                    title: "Conv. \(state.conveyorCount)",
                    since: nil,
                    tint: Palette.conveyor,
                    compact: compact
                )
            }
            .buttonStyle(.plain)
        }
    }
}

struct QuickPill: View {
    let symbol: String
    let title: String
    let since: Date?
    let tint: Color
    let compact: Bool
    var activeForeground: Color = Palette.ink

    var body: some View {
        HStack(spacing: 5) {
            Image(systemName: symbol)
            if let since {
                Text(since, style: .timer)
                    .monospacedDigit()
                    .lineLimit(1)
            } else {
                Text(title)
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
            }
        }
        .font(.system(size: compact ? 11 : 13, weight: .bold))
        .padding(.horizontal, 4)
        .frame(maxWidth: .infinity, minHeight: compact ? 30 : 36)
        .background(since == nil ? tint.opacity(0.16) : tint, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .foregroundStyle(since == nil ? tint : activeForeground)
    }
}

struct CompactLeading: View {
    let state: ShiftActivityAttributes.ContentState

    var body: some View {
        if state.prodStoppedSince != nil {
            Image(systemName: "stop.circle.fill")
                .foregroundStyle(Palette.stop)
        } else if state.downCount > 0 {
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(Palette.down)
        } else if state.personal == "toilet" {
            Image(systemName: "toilet.fill")
                .foregroundStyle(Palette.toilet)
        } else if state.personal == "pause" {
            Image(systemName: "cup.and.saucer.fill")
                .foregroundStyle(Palette.pause)
        } else {
            Image(systemName: "shippingbox.fill")
                .foregroundStyle(Palette.running)
        }
    }
}

struct CompactTrailing: View {
    let state: ShiftActivityAttributes.ContentState

    var body: some View {
        if let since = state.prodStoppedSince {
            Text(since, style: .timer)
                .monospacedDigit()
                .foregroundStyle(Palette.stop)
                .frame(maxWidth: 48)
        } else if let since = state.personalSince {
            Text(since, style: .timer)
                .monospacedDigit()
                .foregroundStyle(state.personal == "toilet" ? Palette.toilet : Palette.pause)
                .frame(maxWidth: 48)
        } else if let down = state.earliestDown {
            Text(down, style: .timer)
                .monospacedDigit()
                .foregroundStyle(Palette.down)
                .frame(maxWidth: 48)
        } else {
            HStack(spacing: 3) {
                Image(systemName: "hand.raised.fill")
                Text("\(state.conveyorCount)")
            }
            .foregroundStyle(Palette.conveyor)
        }
    }
}
