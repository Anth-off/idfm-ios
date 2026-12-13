import ActivityKit
import SwiftUI
import WidgetKit

@main
struct LigneWidgetsBundle: WidgetBundle {
    var body: some Widget {
        TripLiveActivity()
        VehicleLiveActivity()
    }
}

/// Suivi du trajet sur l'écran verrouillé et dans la Dynamic Island.
struct TripLiveActivity: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: TripActivityAttributes.self) { context in
            LockScreenTripView(state: context.state, destination: context.attributes.destinationName)
                .activityBackgroundTint(Color(hex: "1A1E26"))
                .activitySystemActionForegroundColor(Color(hex: "F2F4F7"))
                .widgetURL(TripLiveActivity.openGuidance)
        } dynamicIsland: { context in
            let state = context.state
            return DynamicIsland {
                DynamicIslandExpandedRegion(.leading) {
                    ActivityLineBadge(state: state, size: 34)
                        .padding(.leading, 4)
                }
                DynamicIslandExpandedRegion(.trailing) {
                    BigValue(state: state, size: 34)
                        .padding(.trailing, 4)
                }
                DynamicIslandExpandedRegion(.center) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(state.caption)
                            .font(.system(size: 12))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                        Text(state.headline)
                            .font(.system(size: 16, weight: .bold))
                            .lineLimit(1)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                DynamicIslandExpandedRegion(.bottom) {
                    VStack(spacing: 8) {
                        LegProgress(state: state)
                        HStack {
                            Text(state.next ?? " ")
                                .lineLimit(1)
                            Spacer()
                            Text("Arrivée \(state.arrivalText)").bold()
                        }
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                    }
                    .padding(.horizontal, 4)
                }
            } compactLeading: {
                ActivityLineBadge(state: state, size: 22)
            } compactTrailing: {
                Text(state.bigValue.isEmpty ? "✓" : "\(state.bigValue)\(state.bigUnit == "min" ? " min" : "")")
                    .font(.system(size: 14, weight: .heavy).width(.condensed))
                    .monospacedDigit()
                    .foregroundStyle(Color(hex: state.lineColorHex ?? "F2F4F7"))
            } minimal: {
                ActivityLineBadge(state: state, size: 22)
            }
            .keylineTint(Color(hex: state.lineColorHex ?? "F2F4F7"))
            .widgetURL(TripLiveActivity.openGuidance)
        }
    }

    /// Ouvre l'app directement sur le guidage, même réduit.
    static let openGuidance = URL(string: "ligne://guidance")
}

struct LockScreenTripView: View {
    let state: TripActivityAttributes.ContentState
    let destination: String

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 12) {
                ActivityLineBadge(state: state, size: 34)
                VStack(alignment: .leading, spacing: 2) {
                    Text(state.caption)
                        .font(.system(size: 12))
                        .foregroundStyle(Color(hex: "A3ACB9"))
                        .lineLimit(1)
                    Text(state.headline)
                        .font(.system(size: 17, weight: .bold))
                        .foregroundStyle(Color(hex: "F2F4F7"))
                        .lineLimit(1)
                }
                Spacer(minLength: 8)
                BigValue(state: state, size: 38)
            }
            LegProgress(state: state)
            HStack {
                Text(state.next ?? String(localized: "Vers \(destination)"))
                    .lineLimit(1)
                Spacer()
                (Text("Arrivée ") + Text(state.arrivalText).bold().foregroundStyle(Color(hex: "F2F4F7")))
            }
            .font(.system(size: 13))
            .foregroundStyle(Color(hex: "A3ACB9"))
        }
        .padding(18)
    }
}

/// Pastille de la ligne en cours ou à venir ; un marcheur quand on est à pied.
struct ActivityLineBadge: View {
    let state: TripActivityAttributes.ContentState
    let size: CGFloat

    var body: some View {
        if let code = state.lineCode, state.phase == "riding" || state.phase == "waiting" {
            Text(code)
                .font(.system(size: size * 0.5, weight: .heavy).width(.condensed))
                .foregroundStyle(Color(hex: state.lineTextColorHex ?? "FFFFFF"))
                .minimumScaleFactor(0.6)
                .frame(width: size, height: size)
                .background(
                    Color(hex: state.lineColorHex ?? "8A93A3"),
                    in: state.lineIsRound ? AnyShape(Circle()) : AnyShape(RoundedRectangle(cornerRadius: size * 0.28, style: .continuous))
                )
        } else {
            Image(systemName: state.phase == "arrived" ? "flag.checkered" : "figure.walk")
                .font(.system(size: size * 0.5, weight: .bold))
                .foregroundStyle(Color(hex: "0E1116"))
                .frame(width: size, height: size)
                .background(Color(hex: "F2F4F7"), in: Circle())
        }
    }
}

/// Le grand nombre : arrêts restants ou minutes.
struct BigValue: View {
    let state: TripActivityAttributes.ContentState
    let size: CGFloat

    var body: some View {
        if state.bigValue.isEmpty {
            Image(systemName: "checkmark.circle")
                .font(.system(size: size * 0.8))
                .foregroundStyle(Color(hex: "3DDC97"))
        } else {
            VStack(alignment: .trailing, spacing: 0) {
                Text(state.bigValue)
                    .font(.system(size: size, weight: .heavy).width(.condensed))
                    .monospacedDigit()
                    .foregroundStyle(Color(hex: "F2F4F7"))
                    .contentTransition(.numericText())
                Text(state.bigUnit)
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(Color(hex: "A3ACB9"))
            }
        }
    }
}

/// Barre qui avance toute seule entre le début et la fin de l'étape, même sans mise à jour.
struct LegProgress: View {
    let state: TripActivityAttributes.ContentState

    var body: some View {
        if state.legEnd > state.legStart {
            ProgressView(timerInterval: state.legStart...state.legEnd, countsDown: false) {
                EmptyView()
            } currentValueLabel: {
                EmptyView()
            }
            .progressViewStyle(.linear)
            .tint(Color(hex: state.lineColorHex ?? "F2F4F7"))
        }
    }
}
