import ActivityKit
import AppIntents
import SwiftUI
import WidgetKit

private let recordRed = Color(hex: "FF453A")
private let voiceGreen = Color(hex: "30D158")
private let pauseOrange = Color(hex: "FF9F0A")

/// Écran verrouillé et Dynamic Island pendant un enregistrement.
struct RecordingLiveActivity: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: RecordingActivityAttributes.self) { context in
            LockScreenRecordingView(state: context.state)
                .activityBackgroundTint(Color.black.opacity(0.82))
                .activitySystemActionForegroundColor(.white)
        } dynamicIsland: { context in
            DynamicIsland {
                DynamicIslandExpandedRegion(.leading) {
                    HStack(spacing: 6) {
                        StatusDot(state: context.state)
                        Text(context.state.isPaused ? "En pause" : "Témoin")
                            .font(.headline)
                    }
                    .padding(.leading, 4)
                }
                DynamicIslandExpandedRegion(.trailing) {
                    ElapsedText(state: context.state)
                        .font(.title3.weight(.semibold))
                        .padding(.trailing, 4)
                }
                DynamicIslandExpandedRegion(.bottom) {
                    VStack(spacing: 10) {
                        Text(summary(context.state))
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity, alignment: .leading)
                        ActivityButtons(state: context.state)
                    }
                    .padding(.horizontal, 4)
                }
            } compactLeading: {
                StatusDot(state: context.state)
            } compactTrailing: {
                ElapsedText(state: context.state)
                    .font(.caption.weight(.semibold))
                    .frame(maxWidth: 56)
            } minimal: {
                StatusDot(state: context.state)
            }
            .keylineTint(recordRed)
        }
    }
}

private func summary(_ state: RecordingActivityAttributes.ContentState) -> String {
    if state.isPaused {
        return (state.pauseLabel ?? "Pause") + " · rien n'est enregistré"
    }
    let voice = state.voiceActive ? "Voix détectée" : "Écoute"
    return "\(voice) · \(state.passagesText) · \(state.voiceText)"
}

private struct LockScreenRecordingView: View {
    let state: RecordingActivityAttributes.ContentState

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .firstTextBaseline) {
                StatusDot(state: state)
                Text(state.isPaused ? "Témoin en pause" : "Témoin enregistre")
                    .font(.headline)
                Spacer()
                ElapsedText(state: state)
                    .font(.title2.weight(.bold))
            }
            Text(summary(state))
                .font(.subheadline)
                .foregroundStyle(.secondary)
            ActivityButtons(state: state)
        }
        .padding(16)
        .foregroundStyle(.white)
    }
}

private struct StatusDot: View {
    let state: RecordingActivityAttributes.ContentState

    var body: some View {
        Image(systemName: state.isPaused ? "pause.circle.fill" : (state.voiceActive ? "waveform.circle.fill" : "record.circle"))
            .foregroundStyle(state.isPaused ? pauseOrange : (state.voiceActive ? voiceGreen : recordRed))
            .font(.headline)
    }
}

private struct ElapsedText: View {
    let state: RecordingActivityAttributes.ContentState

    var body: some View {
        Group {
            if let start = state.timerStart, !state.isPaused {
                Text(timerInterval: start...Date.distantFuture, countsDown: false)
            } else {
                Text(ActivityFormat.timer(state.elapsed))
            }
        }
        .monospacedDigit()
        .multilineTextAlignment(.trailing)
    }
}

private struct ActivityButtons: View {
    let state: RecordingActivityAttributes.ContentState

    var body: some View {
        HStack(spacing: 10) {
            Button(intent: TogglePauseIntent()) {
                Label(state.isPaused ? "Reprendre" : "Pause", systemImage: state.isPaused ? "play.fill" : "pause.fill")
                    .frame(maxWidth: .infinity)
            }
            .tint(pauseOrange)
            Button(intent: StopRecordingIntent()) {
                Label("Arrêter", systemImage: "stop.fill")
                    .frame(maxWidth: .infinity)
            }
            .tint(recordRed)
        }
        .font(.subheadline.weight(.semibold))
        .buttonStyle(.borderedProminent)
    }
}

enum ActivityFormat {
    static func timer(_ seconds: TimeInterval) -> String {
        let total = Int(max(0, seconds))
        let hours = total / 3600
        let minutes = (total % 3600) / 60
        let secs = total % 60
        return hours > 0 ? String(format: "%d:%02d:%02d", hours, minutes, secs) : String(format: "%02d:%02d", minutes, secs)
    }
}
