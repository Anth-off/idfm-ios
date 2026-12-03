import SwiftUI
import UIKit
import VoiceCore

/// Vu-mètre : barres qui montent avec le niveau du micro.
struct LevelMeter: View {
    var level: Float
    var bars = 28
    var tint: Color = Theme.voice

    var body: some View {
        GeometryReader { proxy in
            let decibels = 20 * log10(max(Double(level), 0.000_01))
            let fraction = min(max((decibels + 60) / 60, 0), 1)
            HStack(spacing: 3) {
                ForEach(0..<bars, id: \.self) { index in
                    let position = Double(index) / Double(bars - 1)
                    let center = 1 - abs(position - 0.5) * 2
                    let height = max(0.08, fraction * (0.35 + 0.65 * center))
                    Capsule()
                        .fill(position <= fraction + 0.02 ? tint : Theme.stroke)
                        .frame(height: proxy.size.height * height)
                        .frame(maxHeight: .infinity)
                }
            }
            .animation(.easeOut(duration: 0.12), value: fraction)
        }
        .accessibilityLabel("Niveau du micro")
    }
}

/// Petite pastille d'état (« Prêt », « Traitement 40 % »…).
struct StatusChip: View {
    var text: String
    var systemImage: String
    var tint: Color

    var body: some View {
        Label(text, systemImage: systemImage)
            .font(.caption.weight(.semibold))
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .background(tint.opacity(0.16), in: Capsule())
            .foregroundStyle(tint)
    }
}

/// Une ligne « titre : valeur » des fiches.
struct InfoRow: View {
    var title: String
    var value: String
    var monospaced = false
    var copyable = false

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title)
                .font(.caption)
                .foregroundStyle(Theme.muted)
            Text(value)
                .font(monospaced ? .footnote.monospaced() : .body)
                .foregroundStyle(Theme.text)
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(Rectangle())
        .contextMenu {
            if copyable {
                Button {
                    UIPasteboard.general.string = value
                } label: {
                    Label("Copier", systemImage: "doc.on.doc")
                }
            }
        }
    }
}

/// Frise de l'enregistrement : les passages gardés en couleur sur toute la durée.
struct VoiceTimeline: View {
    var duration: Double
    var segments: [VoiceSegment]
    var highlighted: Int?
    var playhead: Double?
    var onSelect: ((Int) -> Void)?

    var body: some View {
        GeometryReader { proxy in
            let width = proxy.size.width
            ZStack(alignment: .leading) {
                RoundedRectangle(cornerRadius: 6).fill(Theme.raised)
                ForEach(Array(segments.enumerated()), id: \.offset) { index, segment in
                    let x = width * CGFloat(segment.start / max(duration, 0.001))
                    let w = max(3, width * CGFloat(segment.duration / max(duration, 0.001)))
                    RoundedRectangle(cornerRadius: 3)
                        .fill(index == highlighted ? Theme.voice : Theme.voice.opacity(0.55))
                        .frame(width: w)
                        .offset(x: x)
                        .onTapGesture { onSelect?(index) }
                }
                if let playhead, duration > 0 {
                    Rectangle()
                        .fill(Theme.text)
                        .frame(width: 2)
                        .offset(x: width * CGFloat(min(max(playhead / duration, 0), 1)) - 1)
                }
            }
        }
        .frame(height: 28)
        .accessibilityLabel("Frise des passages avec des voix")
    }
}

/// Feuille de partage iOS pour des fichiers.
struct ShareSheet: UIViewControllerRepresentable {
    var items: [Any]

    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: items, applicationActivities: nil)
    }

    func updateUIViewController(_ controller: UIActivityViewController, context: Context) {}
}

struct SharedFile: Identifiable {
    let id = UUID()
    let url: URL
}
