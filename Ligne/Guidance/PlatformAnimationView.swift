import LigneCore
import MapKit
import Observation
import SwiftUI

/// Change à chaque mouvement de la carte, pour que le quai suive le zoom et la rotation.
@Observable
final class MapCameraTick {
    var version = 0
}

/// Le quai vu du ciel, posé sur la carte le long de la voie, à la bonne échelle :
/// la dalle qui respire doucement et qu'un reflet parcourt, la bande d'éveil jaune,
/// puis la rame aux couleurs de la ligne qui entre en freinant, s'arrête, ouvre ses portes
/// (les voyageurs montent), les referme et repart en accélérant.
struct PlatformAnimationView: View {
    let scene: GuidanceSession.PlatformScene
    /// Où un point de la carte est à l'écran (seuls les écarts comptent : la longueur et l'angle du quai).
    let project: (Coordinate) -> CGPoint?
    let tick: MapCameraTick
    let clock: TripClock
    @Environment(\.accessibilityReduceMotion) private var systemReduceMotion
    private var reduceMotion: Bool { systemReduceMotion || Effects.shared.reduced }

    var body: some View {
        let _ = tick.version
        if let layout = layout() {
            TimelineView(.animation(minimumInterval: reduceMotion ? 1.0 / 8 : 1.0 / 30, paused: false)) { context in
                Canvas { ctx, size in
                    draw(&ctx, size: size, length: layout.length, now: clock.now(context.date))
                }
            }
            .frame(width: layout.length * 3, height: 72)
            .rotationEffect(layout.angle)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
        }
    }

    /// Longueur du quai à l'écran et angle de la voie, d'après la carte telle qu'elle est affichée.
    private func layout() -> (length: CGFloat, angle: Angle)? {
        guard let first = scene.points.first, let last = scene.points.last,
              let a = project(first), let b = project(last) else { return nil }
        let dx = b.x - a.x, dy = b.y - a.y
        let length = (dx * dx + dy * dy).squareRoot()
        guard length >= 2 else { return nil }
        return (min(700, max(34, length)), .radians(atan2(dy, dx)))
    }

    private func draw(_ ctx: inout GraphicsContext, size: CGSize, length L: CGFloat, now: Date) {
        let color = Color(hex: scene.line.colorHex)
        let midY = size.height / 2
        let slabH = min(16, max(7, L * 0.07))
        let trainH = min(12, max(6, L * 0.055))
        let x0 = L
        let t = Date().timeIntervalSinceReferenceDate
        let slab = CGRect(x: x0, y: midY - trainH / 2 - 3 - slabH, width: L, height: slabH)

        // Halo qui respire autour du quai.
        let pulse = reduceMotion ? 0.5 : 0.5 + 0.5 * sin(t * 2 * .pi / 2.2)
        ctx.fill(Path(roundedRect: slab.insetBy(dx: -4 - 3 * pulse, dy: -3 - 2 * pulse), cornerRadius: slabH / 2 + 5),
                 with: .color(color.opacity(0.16 + 0.14 * pulse)))
        // La dalle du quai.
        ctx.fill(Path(roundedRect: slab, cornerRadius: 3), with: .color(Color(hex: "E3E7EE")))
        // Bande d'éveil au bord du quai, côté voie.
        var edge = Path()
        edge.move(to: CGPoint(x: slab.minX + 2, y: slab.maxY - 1.5))
        edge.addLine(to: CGPoint(x: slab.maxX - 2, y: slab.maxY - 1.5))
        ctx.stroke(edge, with: .color(Color(hex: "FFD43B")), style: StrokeStyle(lineWidth: 2, dash: [4, 3]))
        // Reflet qui parcourt le quai.
        if !reduceMotion {
            let sweep = CGFloat((t / 2.4).truncatingRemainder(dividingBy: 1))
            let sx = slab.minX - 30 + sweep * (L + 60)
            var light = ctx
            light.clip(to: Path(roundedRect: slab, cornerRadius: 3))
            light.fill(Path(CGRect(x: sx - 28, y: slab.minY, width: 56, height: slabH)),
                       with: .linearGradient(Gradient(colors: [.clear, .white, .clear]),
                                             startPoint: CGPoint(x: sx - 28, y: 0), endPoint: CGPoint(x: sx + 28, y: 0)))
        }

        // La rame : position en longueurs de quai (0 = à quai) et ouverture des portes (0 à 1).
        guard let arrival = scene.arrival, let departure = scene.departure else { return }
        let toArrival = arrival.timeIntervalSince(now)
        let sinceDeparture = now.timeIntervalSince(departure)
        let offset: CGFloat
        var doors: CGFloat = 0
        if toArrival > 30 {
            return
        } else if toArrival > 0 {
            // Freinage : vite au début, tout doucement à la fin.
            let f = toArrival / 30
            offset = -CGFloat(f * f) * 1.6
        } else if sinceDeparture < 0 {
            offset = 0
            let opening = min(1, max(0, (-toArrival - 0.8) / 1.0))
            let closing = min(1, max(0, (-sinceDeparture - 0.6) / 1.0))
            doors = CGFloat(min(opening, closing))
        } else if sinceDeparture < 15 {
            // Démarrage : doucement puis de plus en plus vite.
            let f = sinceDeparture / 15
            offset = CGFloat(f * f) * 1.6
        } else {
            return
        }

        let train = CGRect(x: x0 + offset * L, y: midY - trainH / 2, width: L, height: trainH)
        var layer = ctx
        layer.opacity = Double(max(0, 1 - max(0, abs(offset) - 0.9) / 0.7))
        layer.fill(Path(roundedRect: train.insetBy(dx: -2.5, dy: -2.5), cornerRadius: trainH / 2 + 2.5), with: .color(color.opacity(0.35)))
        layer.fill(Path(roundedRect: train, cornerRadius: trainH / 2.3), with: .color(color))
        layer.stroke(Path(roundedRect: train, cornerRadius: trainH / 2.3), with: .color(.white.opacity(0.85)), lineWidth: 1)

        let cars = max(1, min(8, Int(L / 24)))
        let carW = L / CGFloat(cars)
        for i in 0..<cars {
            let cx = train.minX + CGFloat(i) * carW
            if i > 0 {
                layer.fill(Path(CGRect(x: cx - 0.5, y: train.minY + 1, width: 1, height: trainH - 2)), with: .color(.black.opacity(0.35)))
            }
            let window = CGRect(x: cx + carW * 0.14, y: train.minY + trainH * 0.28, width: carW * 0.72, height: trainH * 0.26)
            layer.fill(Path(roundedRect: window, cornerRadius: 1), with: .color(.white.opacity(0.6)))
            guard doors > 0.01 else { continue }
            // Portes ouvertes côté quai, et des voyageurs qui montent.
            let doorW = max(2, carW * 0.24 * doors)
            let door = CGRect(x: cx + carW / 2 - doorW / 2, y: train.minY - 1.5, width: doorW, height: 3)
            layer.fill(Path(roundedRect: door, cornerRadius: 1), with: .color(Color(hex: "FFD43B")))
            if !reduceMotion {
                for k in 0..<2 {
                    let phase = CGFloat(((t + Double(i) * 0.37 + Double(k) * 0.75) / 1.5).truncatingRemainder(dividingBy: 1))
                    let from = CGPoint(x: cx + carW / 2 + CGFloat(k == 0 ? -1 : 1) * carW * 0.18, y: slab.midY)
                    let to = CGPoint(x: cx + carW / 2, y: train.minY + 1)
                    let p = CGPoint(x: from.x + (to.x - from.x) * phase, y: from.y + (to.y - from.y) * phase)
                    var dot = layer
                    dot.opacity = Double(doors) * Double(1 - phase) * layer.opacity
                    dot.fill(Path(ellipseIn: CGRect(x: p.x - 1.6, y: p.y - 1.6, width: 3.2, height: 3.2)), with: .color(Color(hex: "2F6BFF")))
                }
            }
        }
        // Les phares, à l'avant de la rame.
        layer.fill(Path(ellipseIn: CGRect(x: train.maxX - 4, y: midY - 2, width: 3, height: 4)), with: .color(.white))
    }
}
