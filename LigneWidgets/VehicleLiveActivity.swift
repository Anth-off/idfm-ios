import ActivityKit
import SwiftUI
import WidgetKit

/// Un véhicule suivi depuis la carte, sur l'écran verrouillé et dans la Dynamic Island : son prochain arrêt et le temps
/// qu'il reste (un compte à rebours qui tourne seul), la barre qui avance depuis l'arrêt précédent, son retard.
struct VehicleLiveActivity: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: VehicleActivityAttributes.self) { context in
            VehicleLockScreenView(attributes: context.attributes, state: context.state, stale: context.isStale)
                .activityBackgroundTint(Color(hex: "1A1E26"))
                .activitySystemActionForegroundColor(Color(hex: "F2F4F7"))
                .widgetURL(context.attributes.url)
        } dynamicIsland: { context in
            let attributes = context.attributes
            let state = context.state
            return DynamicIsland {
                DynamicIslandExpandedRegion(.leading) {
                    VehicleLineBadge(attributes: attributes, size: 34)
                        .padding(.leading, 4)
                }
                DynamicIslandExpandedRegion(.trailing) {
                    VehicleCountdown(state: state, size: 26)
                        .padding(.trailing, 4)
                }
                DynamicIslandExpandedRegion(.center) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("vers \(attributes.destination)")
                            .font(.system(size: 12))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                        VehicleHeadline(attributes: attributes, state: state, size: 16)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                DynamicIslandExpandedRegion(.bottom) {
                    VStack(spacing: 8) {
                        VehicleProgressBar(attributes: attributes, state: state)
                        HStack(spacing: 8) {
                            if let previous = state.previous {
                                Text("Depuis \(previous)")
                                    .lineLimit(1)
                            }
                            Spacer(minLength: 4)
                            VehicleDelayLabel(state: state)
                        }
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                    }
                    .padding(.horizontal, 4)
                }
            } compactLeading: {
                VehicleLineBadge(attributes: attributes, size: 22)
            } compactTrailing: {
                VehicleCountdown(state: state, size: 14, compact: true)
                    .foregroundStyle(Color(hex: attributes.lineColorHex))
            } minimal: {
                VehicleLineBadge(attributes: attributes, size: 22)
            }
            .keylineTint(Color(hex: attributes.lineColorHex))
            .widgetURL(attributes.url)
        }
    }
}

struct VehicleLockScreenView: View {
    let attributes: VehicleActivityAttributes
    let state: VehicleActivityAttributes.ContentState
    let stale: Bool

    private let muted = Color(hex: "A3ACB9")

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 12) {
                VehicleLineBadge(attributes: attributes, size: 34)
                VStack(alignment: .leading, spacing: 2) {
                    Group {
                        if state.done {
                            Text("Terminus")
                        } else {
                            Text("Prochain arrêt · vers \(attributes.destination)")
                        }
                    }
                    .font(.system(size: 12))
                    .foregroundStyle(muted)
                    .lineLimit(1)
                    VehicleHeadline(attributes: attributes, state: state, size: 17)
                        .foregroundStyle(Color(hex: "F2F4F7"))
                }
                Spacer(minLength: 8)
                VehicleCountdown(state: state, size: 30)
                    .foregroundStyle(Color(hex: "F2F4F7"))
            }
            VehicleProgressBar(attributes: attributes, state: state)
            HStack(spacing: 8) {
                if let previous = state.previous {
                    Text("Depuis \(previous)")
                        .lineLimit(1)
                }
                Spacer(minLength: 8)
                VehicleDelayLabel(state: state)
            }
            .font(.system(size: 13))
            .foregroundStyle(muted)
            if stale {
                Label("Pas de nouvelles du véhicule depuis quelques minutes", systemImage: "antenna.radiowaves.left.and.right.slash")
                    .font(.system(size: 11))
                    .foregroundStyle(muted)
                    .lineLimit(1)
            } else if !state.later.isEmpty, !state.done {
                Text("Puis \(state.later.joined(separator: " · "))")
                    .font(.system(size: 12))
                    .foregroundStyle(muted)
                    .lineLimit(1)
            }
        }
        .padding(18)
    }
}

/// Le prochain arrêt (ou le terminus, une fois arrivé).
struct VehicleHeadline: View {
    let attributes: VehicleActivityAttributes
    let state: VehicleActivityAttributes.ContentState
    let size: CGFloat

    var body: some View {
        Text(verbatim: state.done ? attributes.destination : (state.next ?? attributes.destination))
            .font(.system(size: size, weight: .bold))
            .lineLimit(1)
            .minimumScaleFactor(0.8)
    }
}

/// La pastille de la ligne : ronde pour le métro, carré arrondi sinon.
struct VehicleLineBadge: View {
    let attributes: VehicleActivityAttributes
    let size: CGFloat

    var body: some View {
        let long = attributes.lineCode.count > 2
        Text(verbatim: attributes.lineCode)
            .font(.system(size: size * (long ? 0.38 : 0.5), weight: .heavy).width(.condensed))
            .foregroundStyle(Color(hex: attributes.lineTextColorHex))
            .lineLimit(1)
            .minimumScaleFactor(0.5)
            .padding(.horizontal, long ? 3 : 0)
            .frame(minWidth: size, minHeight: size, maxHeight: size)
            .background(
                Color(hex: attributes.lineColorHex),
                in: attributes.lineIsRound ? AnyShape(Circle()) : AnyShape(RoundedRectangle(cornerRadius: size * 0.28, style: .continuous))
            )
    }
}

/// Le temps jusqu'au prochain arrêt : un compte à rebours qui tourne tout seul entre deux mises à jour.
struct VehicleCountdown: View {
    let state: VehicleActivityAttributes.ContentState
    let size: CGFloat
    var compact = false

    var body: some View {
        if state.done {
            Image(systemName: "flag.checkered")
                .font(.system(size: size * 0.8, weight: .bold))
                .foregroundStyle(Color(hex: "3DDC97"))
        } else if let next = state.nextDate, next > Date() {
            Text(timerInterval: Date()...next, countsDown: true, showsHours: false)
                .font(.system(size: size, weight: .heavy).width(.condensed))
                .monospacedDigit()
                .multilineTextAlignment(.trailing)
                .frame(maxWidth: compact ? 44 : 96, alignment: .trailing)
        } else if state.nextDate == nil {
            // Prochain arrêt pas encore connu : la première mise à jour du serveur le dira.
            Image(systemName: "ellipsis")
                .font(.system(size: size * 0.7, weight: .bold))
        } else {
            VStack(alignment: .trailing, spacing: 1) {
                Text("À quai")
                    .font(.system(size: compact ? size : size * 0.6, weight: .heavy).width(.condensed))
                    .foregroundStyle(Color(hex: "3DDC97"))
                    .lineLimit(1)
                // En gare, ou au terminus d'où il part : l'heure de son départ.
                if !compact, let depart = state.departDate, depart > Date() {
                    Text("départ \(depart, style: .time)")
                        .font(.system(size: max(11, size * 0.4), weight: .semibold).monospacedDigit())
                        .lineLimit(1)
                }
            }
        }
    }
}

/// La barre qui avance toute seule de l'arrêt précédent au prochain, à l'heure prévue.
struct VehicleProgressBar: View {
    let attributes: VehicleActivityAttributes
    let state: VehicleActivityAttributes.ContentState

    var body: some View {
        let tint = Color(hex: attributes.lineColorHex)
        if !state.done, let start = state.previousDate, let end = state.nextDate, end > start {
            ProgressView(timerInterval: start...end, countsDown: false) {
                EmptyView()
            } currentValueLabel: {
                EmptyView()
            }
            .progressViewStyle(.linear)
            .tint(tint)
        } else {
            // Au terminus (ou à quai à celui d'où il part, sans arrêt avant) : barre pleine.
            ProgressView(value: state.done || state.docked(at: Date()) ? 1 : 0)
                .progressViewStyle(.linear)
                .tint(tint)
        }
    }
}

/// Le retard (orange, rouge au-delà de 5 minutes), l'avance ou « À l'heure ».
struct VehicleDelayLabel: View {
    let state: VehicleActivityAttributes.ContentState

    var body: some View {
        if let delay = state.delay {
            let minutes = Int((Double(delay) / 60).rounded())
            if minutes >= 1 {
                Text("+\(minutes) min")
                    .bold()
                    .foregroundStyle(Color(hex: minutes >= 5 ? "FF6B6B" : "FFB547"))
            } else if minutes <= -1 {
                Text("\(-minutes) min d'avance")
                    .foregroundStyle(Color(hex: "3DDC97"))
            } else {
                Text("À l'heure")
                    .foregroundStyle(Color(hex: "3DDC97"))
            }
        }
    }
}
