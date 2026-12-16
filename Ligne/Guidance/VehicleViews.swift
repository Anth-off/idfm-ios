import LigneCore
import SwiftUI

/// La rame sur la carte : pastille aux couleurs de la ligne avec l'icône du mode.
/// À l'approche d'un arrêt elle freine (se tasse), à quai des ondes l'entourent,
/// au départ elle reprend son élan avec des traits de vitesse.
struct VehicleMarker: View {
    let line: LineInfo
    let state: StopState
    /// Sens de marche à l'écran (0 = vers la droite) : les traits de vitesse restent derrière la rame.
    var travelAngle: Angle? = nil
    @State private var wave = false
    @State private var bob = false
    @Environment(\.accessibilityReduceMotion) private var systemReduceMotion
    private var reduceMotion: Bool { systemReduceMotion || Effects.shared.reduced }

    private var color: Color { Color(hex: line.colorHex) }

    private var isDocked: Bool { if case .docked = state { return true }; return false }
    private var isArriving: Bool { if case .arriving = state { return true }; return false }
    private var isDeparting: Bool { if case .departing = state { return true }; return false }

    var body: some View {
        ZStack {
            // Ondes à quai.
            if isDocked && !reduceMotion {
                ForEach(0..<2) { i in
                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                        .stroke(color, lineWidth: 2)
                        .frame(width: 40, height: 40)
                        .scaleEffect(wave ? 2.2 : 1)
                        .opacity(wave ? 0 : 0.8)
                        .animation(.easeOut(duration: 1.6).repeatForever(autoreverses: false).delay(Double(i) * 0.8), value: wave)
                }
                .transition(.opacity)
            }

            // Traits de vitesse en roulant.
            if !isDocked && !reduceMotion {
                SpeedLines(color: color, intense: isDeparting)
                    .offset(x: -30)
                    .rotationEffect(travelAngle ?? .zero)
                    .transition(.opacity)
            }

            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(color)
                .frame(width: 40, height: 40)
                .overlay(
                    Image(systemName: line.mode.symbolName)
                        .font(.system(size: 18, weight: .bold))
                        .foregroundStyle(Color(hex: line.textColorHex))
                        .symbolEffect(.bounce, value: state.key)
                )
                .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).stroke(Theme.text, lineWidth: 3))
                .shadow(color: color.opacity(0.6), radius: isDocked ? 12 : 6)
                // Freinage : la rame se tasse ; départ : petit élan.
                .scaleEffect(x: isArriving ? 0.92 : (isDeparting ? 1.08 : 1), y: isArriving ? 1.04 : (isDeparting ? 0.96 : 1))
                .offset(y: !isDocked && bob && !reduceMotion ? -1.5 : 0)
        }
        .frame(width: 96, height: 96)
        .animation(.spring(response: 0.5, dampingFraction: 0.6), value: state.key)
        .onAppear {
            wave = true
            guard !reduceMotion else { return }
            withAnimation(.easeInOut(duration: 0.35).repeatForever(autoreverses: true)) { bob = true }
        }
        .accessibilityLabel("\(line.displayName), \(accessibilityState)")
    }

    private var accessibilityState: String {
        switch state {
        case .moving: return String(localized: "en route")
        case .arriving(let s): return String(localized: "arrive à \(LigneFormat.shortName(s.name))")
        case .docked(let s): return String(localized: "\(line.mode.dockedLabelInSentence) à \(LigneFormat.shortName(s.name))")
        case .departing(let s): return String(localized: "repart de \(LigneFormat.shortName(s.name))")
        }
    }
}

/// Trois traits horizontaux qui défilent derrière la rame.
struct SpeedLines: View {
    let color: Color
    var intense = false
    @State private var phase = false

    var body: some View {
        VStack(alignment: .trailing, spacing: 5) {
            ForEach(0..<3) { i in
                Capsule()
                    .fill(color.opacity(i == 1 ? 0.9 : 0.55))
                    .frame(width: (i == 1 ? 18 : 12) * (intense ? 1.4 : 1), height: 3)
                    .offset(x: phase ? -6 : 4)
                    .opacity(phase ? 0.2 : 1)
                    .animation(.linear(duration: intense ? 0.25 : 0.45).repeatForever(autoreverses: false).delay(Double(i) * 0.08), value: phase)
            }
        }
        .onAppear { phase = true }
    }
}

/// Portes qui s'ouvrent à quai et se ferment au départ.
struct DoorsGlyph: View {
    let open: Bool
    let color: Color

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 4, style: .continuous)
                .stroke(color, lineWidth: 2)
                .frame(width: 26, height: 22)
            HStack(spacing: open ? 8 : 1) {
                RoundedRectangle(cornerRadius: 1.5).fill(color).frame(width: open ? 5 : 10.5, height: 16)
                RoundedRectangle(cornerRadius: 1.5).fill(color).frame(width: open ? 5 : 10.5, height: 16)
            }
            .animation(.spring(response: 0.45, dampingFraction: 0.75), value: open)
        }
        .frame(width: 28, height: 24)
        .accessibilityHidden(true)
    }
}

/// Ligne d'état sous la consigne : « Arrivée à … », « À quai · … », « Départ de … ».
struct StationStatusRow: View {
    let state: StopState
    let line: LineInfo?
    let now: Date
    @State private var doorsOpen = false

    var body: some View {
        let color = Color(hex: line?.colorHex ?? "F2F4F7")
        HStack(spacing: 10) {
            switch state {
            case .docked(let stop):
                DoorsGlyph(open: doorsOpen, color: color)
                    .onAppear { withAnimation(.spring(response: 0.5, dampingFraction: 0.7).delay(0.2)) { doorsOpen = true } }
                (Text("\((line?.mode ?? .other).dockedLabel) · ").foregroundStyle(Theme.muted) + Text(LigneFormat.shortName(stop.name)).bold())
                    .font(.system(size: 13))
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 4)
                let left = TripTracker.dwellEnd(stop).timeIntervalSince(now)
                if left > 0 {
                    Text("départ \(Int(left.rounded())) s")
                        .font(.system(size: 12, weight: .semibold))
                        .fixedSize()
                        .monospacedDigit()
                        .foregroundStyle(Theme.live)
                        .contentTransition(.numericText(countsDown: true))
                }
            case .departing(let stop):
                DoorsGlyph(open: doorsOpen, color: color)
                    .onAppear {
                        doorsOpen = true
                        withAnimation(.spring(response: 0.45, dampingFraction: 0.8).delay(0.1)) { doorsOpen = false }
                    }
                (Text("Départ de ").foregroundStyle(Theme.muted) + Text(LigneFormat.shortName(stop.name)).bold())
                    .font(.system(size: 13))
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
            case .arriving(let stop):
                Image(systemName: "chevron.forward.2")
                    .font(.system(size: 13, weight: .bold))
                    .foregroundStyle(color)
                    .symbolEffect(.pulse)
                (Text("Arrivée à ").foregroundStyle(Theme.muted) + Text(LigneFormat.shortName(stop.name)).bold())
                    .font(.system(size: 13))
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
            case .moving:
                EmptyView()
            }
        }
        .frame(minHeight: 24)
    }
}
