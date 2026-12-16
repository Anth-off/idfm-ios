import LigneCore
import SwiftUI

/// Placé sur la carte avant de l'étendre sous la barre d'état, y compris autour de la Dynamic Island.
struct MapStatusBarShade: View {
    var body: some View {
        LinearGradient(stops: [
            .init(color: .black.opacity(0.58), location: 0),
            .init(color: .black.opacity(0.52), location: 0.52),
            .init(color: .clear, location: 1)
        ], startPoint: .top, endPoint: .bottom)
        .frame(height: 76)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

/// Pastille de ligne aux couleurs officielles : rond pour le métro, carré arrondi sinon.
struct LineBadge: View {
    let line: LineInfo
    var size: CGFloat = 24

    var body: some View {
        let shape = line.mode == .metro
            ? AnyShape(Circle())
            : AnyShape(RoundedRectangle(cornerRadius: size * 0.28, style: .continuous))
        Text(line.code)
            .font(.system(size: size * (line.code.count > 2 ? 0.4 : 0.5), weight: .heavy).width(.condensed))
            .foregroundStyle(Color(hex: line.textColorHex))
            .minimumScaleFactor(0.6)
            .lineLimit(1)
            .padding(.horizontal, line.mode == .bus ? size * 0.2 : 0)
            .frame(minWidth: size, minHeight: size)
            .frame(height: size)
            .background(Color(hex: line.colorHex), in: shape)
            .accessibilityLabel(line.displayName)
    }
}

/// Point vert qui pulse : la donnée est en temps réel.
struct LiveDot: View {
    var color: Color = Theme.live
    var size: CGFloat = 8
    @State private var animate = false
    @Environment(\.accessibilityReduceMotion) private var systemReduceMotion
    private var reduceMotion: Bool { systemReduceMotion || Effects.shared.reduced }

    var body: some View {
        ZStack {
            Circle().fill(color)
                .scaleEffect(animate ? 2.6 : 0.6)
                .opacity(animate ? 0 : 0.9)
            Circle().fill(color)
        }
        .frame(width: size, height: size)
        .onAppear {
            guard !reduceMotion else { return }
            withAnimation(.easeOut(duration: 1.8).repeatForever(autoreverses: false)) { animate = true }
        }
        .accessibilityHidden(true)
    }
}

/// Barre horizontale proportionnelle aux sections du trajet (marche en pointillés).
struct SegmentBar: View {
    let journey: Journey
    var height: CGFloat = 8
    @State private var revealed = false

    var body: some View {
        GeometryReader { proxy in
            let legs = journey.meaningfulLegs.filter { $0.kind != .wait }
            let total = max(1, legs.reduce(0) { $0 + $1.duration })
            let spacing: CGFloat = 3
            let usable = max(0, proxy.size.width - spacing * CGFloat(max(0, legs.count - 1)))
            HStack(spacing: spacing) {
                ForEach(legs) { leg in
                    segment(leg)
                        .frame(width: max(height, usable * CGFloat(leg.duration / total)))
                }
            }
            .scaleEffect(x: revealed ? 1 : 0.001, anchor: .leading)
        }
        .frame(height: height)
        .onAppear { withAnimation(.spring(response: 0.9, dampingFraction: 0.85)) { revealed = true } }
        .accessibilityHidden(true)
    }

    @ViewBuilder
    private func segment(_ leg: Leg) -> some View {
        if let line = leg.line {
            Capsule().fill(Color(hex: line.colorHex))
        } else {
            DashedLine()
                .stroke(Theme.walk.opacity(0.8), style: StrokeStyle(lineWidth: height, lineCap: .butt, dash: [3, 3]))
                .clipShape(Capsule())
        }
    }
}

/// Trait horizontal centré, pour la marche en pointillés.
struct DashedLine: Shape {
    func path(in rect: CGRect) -> Path {
        var path = Path()
        path.move(to: CGPoint(x: rect.minX, y: rect.midY))
        path.addLine(to: CGPoint(x: rect.maxX, y: rect.midY))
        return path
    }
}

/// Résumé compact : marche 3 min, métro 9, marche 5 min, RER A.
struct LegChain: View {
    let journey: Journey

    var body: some View {
        let legs = journey.meaningfulLegs.filter { $0.kind != .wait }
        HStack(spacing: 6) {
            ForEach(Array(legs.enumerated()), id: \.element.id) { index, leg in
                if index > 0 {
                    Image(systemName: "chevron.compact.right")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(Theme.faint)
                }
                if let line = leg.line {
                    LineBadge(line: line, size: 24)
                } else {
                    HStack(spacing: 2) {
                        Image(systemName: "figure.walk")
                        Text("\(max(1, LigneFormat.minutes(leg.duration))) min")
                            .monospacedDigit()
                    }
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(Theme.muted)
                }
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(journey.lines.map(\.displayName).joined(separator: String(localized: ", puis ")))
    }
}

/// Encadré d'information trafic, en orange.
struct TrafficAlert: View {
    let title: String
    let message: String

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: "exclamationmark.triangle")
                .foregroundStyle(Theme.warning)
            (Text(title).bold().foregroundStyle(Color(hex: "FFE2B0")) + Text(" · \(message)"))
                .font(.system(size: 13))
                .foregroundStyle(Theme.warningText)
                .lineSpacing(2)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
        .background(Theme.warningBackground, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
    }
}

/// Bandeau d'information : trois lignes au plus, touché pour le lire en entier, croix pour le masquer.
/// Orange pour une alerte (perturbation, mauvais sens), vert pour une confirmation (c'est noté, recalculé).
struct NoticeBanner: View {
    let message: String
    var isInfo = false
    let onDismiss: () -> Void
    @State private var expanded = false

    private var accent: Color { isInfo ? Theme.live : Theme.warning }

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: isInfo ? "checkmark.circle" : "exclamationmark.triangle")
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(accent)
                .padding(.top, 7)
                .contentTransition(.symbolEffect(.replace))
            Text(message)
                .font(.system(size: 14, weight: .medium))
                .foregroundStyle(isInfo ? Theme.text : Theme.warningText)
                .lineLimit(expanded ? nil : 3)
                .lineSpacing(1.5)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.vertical, 6)
                .contentShape(Rectangle())
                .onTapGesture { withAnimation(.snappy) { expanded.toggle() } }
            Button(action: onDismiss) {
                Image(systemName: "xmark")
                    .font(.system(size: 11, weight: .bold))
                    .foregroundStyle((isInfo ? Theme.muted : Theme.warningText).opacity(0.8))
                    .frame(width: 32, height: 32)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Masquer l'information")
        }
        .padding(.leading, 14)
        .padding(.trailing, 4)
        .padding(.vertical, 2)
        .background(
            (isInfo ? Theme.surfaceRaised : Theme.warningBackground).opacity(0.97),
            in: RoundedRectangle(cornerRadius: 16, style: .continuous)
        )
        .overlay(alignment: .leading) {
            RoundedRectangle(cornerRadius: 2).fill(accent).frame(width: 3).padding(.vertical, 10)
        }
        .shadow(color: .black.opacity(0.35), radius: 10, y: 4)
        .onChange(of: message) { _, _ in expanded = false }
        .accessibilityElement(children: .combine)
        .accessibilityHint("Touchez pour lire le message en entier")
    }
}

/// Petit badge « DÉMO » pour ne jamais confondre données d'exemple et réelles.
struct DemoBadge: View {
    var body: some View {
        // Les captures de l'App Store montrent l'app telle qu'on l'utilise : sans la mention.
        if !ScreenshotMode.hidesDemoLabels {
            Text("Démo")
                .eyebrowStyle(Theme.warning)
                .padding(.horizontal, 8)
                .padding(.vertical, 4)
                .background(Theme.warningBackground, in: Capsule())
        }
    }
}
