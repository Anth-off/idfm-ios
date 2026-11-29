import SwiftUI

/// Bouton qui s'enfonce légèrement au toucher.
struct PressableStyle: ButtonStyle {
    var scale: CGFloat = 0.96

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? scale : 1)
            .brightness(configuration.isPressed ? -0.04 : 0)
            .animation(.spring(response: 0.28, dampingFraction: 0.65), value: configuration.isPressed)
    }
}

/// Apparition en cascade : chaque élément arrive un peu après le précédent.
struct StaggeredAppear: ViewModifier {
    let index: Int
    var step: Double = 0.05
    @State private var shown = false
    @Environment(\.accessibilityReduceMotion) private var systemReduceMotion
    private var reduceMotion: Bool { systemReduceMotion || Effects.shared.reduced }

    func body(content: Content) -> some View {
        content
            .opacity(shown || reduceMotion ? 1 : 0)
            .offset(y: shown || reduceMotion ? 0 : 16)
            .scaleEffect(shown || reduceMotion ? 1 : 0.98, anchor: .top)
            .onAppear {
                guard !shown else { return }
                withAnimation(.spring(response: 0.55, dampingFraction: 0.82).delay(Double(min(index, 12)) * step)) {
                    shown = true
                }
            }
    }
}

/// Petit « pop » pour les pastilles (lignes, badges).
struct PopIn: ViewModifier {
    let index: Int
    @State private var shown = false
    @Environment(\.accessibilityReduceMotion) private var systemReduceMotion
    private var reduceMotion: Bool { systemReduceMotion || Effects.shared.reduced }

    func body(content: Content) -> some View {
        content
            .scaleEffect(shown || reduceMotion ? 1 : 0.4)
            .opacity(shown || reduceMotion ? 1 : 0)
            .onAppear {
                guard !shown else { return }
                withAnimation(.spring(response: 0.4, dampingFraction: 0.6).delay(Double(min(index, 24)) * 0.025)) {
                    shown = true
                }
            }
    }
}

extension View {
    func staggeredAppear(_ index: Int, step: Double = 0.05) -> some View {
        modifier(StaggeredAppear(index: index, step: step))
    }

    func popIn(_ index: Int) -> some View {
        modifier(PopIn(index: index))
    }
}

/// À l'arrivée : des confettis aux couleurs des lignes du trajet.
struct ArrivalCelebration: View {
    let colors: [Color]
    @State private var start = Date()
    @Environment(\.accessibilityReduceMotion) private var systemReduceMotion
    private var reduceMotion: Bool { systemReduceMotion || Effects.shared.reduced }

    private struct Piece {
        let x: Double
        let delay: Double
        let speed: Double
        let drift: Double
        let spin: Double
        let size: Double
        let color: Int
    }

    private let pieces: [Piece] = (0..<70).map { i in
        var g = SeededRandom(seed: UInt64(i + 1))
        return Piece(
            x: g.next(), delay: g.next() * 0.5, speed: 0.55 + g.next() * 0.6,
            drift: (g.next() - 0.5) * 0.25, spin: (g.next() - 0.5) * 12,
            size: 6 + g.next() * 7, color: Int(g.next() * 100)
        )
    }

    var body: some View {
        if reduceMotion {
            EmptyView()
        } else {
            TimelineView(.animation) { timeline in
                Canvas { context, size in
                    let t = timeline.date.timeIntervalSince(start)
                    let palette = colors.isEmpty ? [Theme.live, Theme.text, Theme.warning] : colors + [Theme.text, Theme.live]
                    for piece in pieces {
                        let local = t - piece.delay
                        guard local > 0 else { continue }
                        let y = -20 + local * piece.speed * size.height
                        guard y < size.height + 20 else { continue }
                        let x = (piece.x + sin(local * 3 + piece.x * 10) * 0.03 + piece.drift * local) * size.width
                        var c = context
                        c.translateBy(x: x, y: y)
                        c.rotate(by: .radians(local * piece.spin))
                        c.opacity = max(0, min(1, 3.2 - local))
                        let rect = CGRect(x: -piece.size / 2, y: -piece.size / 4, width: piece.size, height: piece.size / 2)
                        c.fill(Path(roundedRect: rect, cornerRadius: 1.5), with: .color(palette[piece.color % palette.count]))
                    }
                }
            }
            .onAppear { start = Date() }
        }
    }
}

/// Générateur pseudo-aléatoire reproductible (les confettis sont les mêmes à chaque arrivée).
struct SeededRandom {
    private var state: UInt64

    init(seed: UInt64) { state = seed &* 0x9E3779B97F4A7C15 }

    mutating func next() -> Double {
        state = state &* 6364136223846793005 &+ 1442695040888963407
        return Double(state >> 11) / Double(1 << 53)
    }
}
