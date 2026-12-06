import SwiftUI

/// La mascotte : la pastille bleue de l'icône (votre position sur la ligne), avec un visage. Elle habite les écrans
/// vides et les moments difficiles (rien trouvé, pas de réseau, service en panne) pour dire ce qui se passe avec le
/// sourire, et elle saute de joie à l'arrivée. Touchée, elle sursaute ; au bout de cinq fois, elle fait un tour sur
/// elle-même. Immobile quand « Réduire les animations » (iPhone) ou les effets réduits (app) sont activés.
struct Mascot: View {
    enum Mood: Equatable {
        /// Sourire tranquille : rien encore, mais tout va bien.
        case calm
        /// Fait coucou : premiers pas.
        case waving
        /// Cherche, loupe à la main : aucun résultat.
        case searching
        /// Perdue, un point d'interrogation : aucun itinéraire.
        case lost
        /// Triste : le service ne répond pas.
        case sad
        /// Endormie : pas de réseau.
        case sleeping
        /// Saute de joie : arrivée.
        case happy
    }

    var mood: Mood
    var size: CGFloat = 112
    /// Immobile (petits bandeaux qui restent longtemps à l'écran).
    var still = false

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var jumpedAt: Date?
    @State private var spunAt: Date?
    @State private var taps = 0
    @State private var cheering = false

    private var animated: Bool { !still && !reduceMotion && !Effects.shared.reduced }

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 30, paused: !animated)) { timeline in
            Canvas { context, canvas in
                draw(in: context, side: min(canvas.width, canvas.height), at: timeline.date)
            }
        }
        .frame(width: size, height: size)
        .contentShape(Circle().inset(by: size * 0.14))
        .onTapGesture(perform: tapped)
        .accessibilityHidden(true)
    }

    private func tapped() {
        taps += 1
        jumpedAt = Date()
        if taps % 5 == 0 {
            spunAt = jumpedAt
            Haptic.success.play()
        } else {
            Haptic.tap.play()
        }
        // Sans animation : le sourire, une seconde.
        if !animated {
            cheering = true
            Task {
                try? await Task.sleep(for: .seconds(1))
                cheering = false
            }
        }
    }

    // MARK: Dessin

    private static let navy = Color(hex: "0B1640")
    private static let bodyGradient = Gradient(stops: [
        .init(color: Color(hex: "6E97FF"), location: 0),
        .init(color: Theme.position, location: 0.5),
        .init(color: Color(hex: "2457D6"), location: 1),
    ])

    private func draw(in context: GraphicsContext, side S: CGFloat, at date: Date) {
        let t = animated ? date.timeIntervalSinceReferenceDate : 0.6
        var face = mood
        var bob = CGFloat(sin(t * 2 * .pi / 2.6)) * 0.018 * S
        var squash: CGFloat = 1
        var spin = 0.0

        switch mood {
        case .happy:
            // Saute, retombe en s'écrasant un peu, repart.
            let p = t.truncatingRemainder(dividingBy: 1.1) / 1.1
            bob = p < 0.7 ? CGFloat(sin(p / 0.7 * .pi)) * 0.16 * S : 0
            if p >= 0.7 && p < 0.8 { squash = 1.06 }
        case .sleeping:
            bob = CGFloat(sin(t * 2 * .pi / 3.6)) * 0.01 * S
        default:
            break
        }
        if !animated { bob = 0; squash = 1 }
        // Touchée : un sursaut joyeux, et parfois un tour sur elle-même.
        if animated, let jumpedAt {
            let p = date.timeIntervalSince(jumpedAt) / 0.9
            if p >= 0 && p < 1 {
                bob = CGFloat(sin(p * .pi)) * 0.14 * S
                face = .happy
            }
        }
        if animated, let spunAt {
            let p = date.timeIntervalSince(spunAt) / 0.9
            if p >= 0 && p < 1 { spin = MascotEase.inOut(p) * 2 * .pi }
        }
        if cheering { face = .happy }

        let R = 0.30 * S
        let center = CGPoint(x: S / 2, y: S * 0.52 - bob)

        // L'ombre au sol, plus petite quand elle saute.
        let ground = 1 - (bob / (0.2 * S)) * 0.5
        context.fill(Path(ellipseIn: CGRect(x: S / 2 - 0.26 * S * ground, y: S * 0.89 - 0.045 * S * ground,
                                            width: 0.52 * S * ground, height: 0.09 * S * ground)),
                     with: .color(.black.opacity(0.35)))

        // Le halo de la pastille de position (comme sur la carte).
        if [.calm, .searching, .waving].contains(face) {
            let p = animated ? t.truncatingRemainder(dividingBy: 2.4) / 2.4 : 0.3
            let radius = R + 0.05 * S + CGFloat(p) * 0.1 * S
            context.stroke(Path(ellipseIn: CGRect(x: center.x - radius, y: center.y - radius, width: radius * 2, height: radius * 2)),
                           with: .color(Theme.position.opacity(0.35 * (1 - p))), lineWidth: 0.025 * S)
        }

        // Le corps : anneau blanc, pastille bleue éclairée en haut à gauche.
        var disc = context
        disc.translateBy(x: center.x, y: center.y)
        if spin != 0 { disc.rotate(by: .radians(spin)) }
        disc.scaleBy(x: squash, y: 1 / squash)
        disc.fill(Self.circle(.zero, R + 0.055 * S), with: .color(.white))
        disc.fill(Self.circle(.zero, R), with: .radialGradient(Self.bodyGradient, center: CGPoint(x: -0.35 * R, y: -0.4 * R),
                                                               startRadius: 0, endRadius: 1.45 * R))
        drawFace(face, in: disc, R: R, t: t)

        drawAccessory(face, in: context, S: S, R: R, center: center, t: t)
    }

    private func drawFace(_ face: Mood, in context: GraphicsContext, R: CGFloat, t: Double) {
        let ex = 0.36 * R, ey = -0.12 * R, erx = 0.2 * R, ery = 0.25 * R
        let blink: CGFloat = animated && t.truncatingRemainder(dividingBy: 3.7) < 0.13 ? 0.12 : 1
        var look = CGPoint.zero
        switch face {
        case .searching: look.x = CGFloat(sin(t * 2 * .pi / 2.2)) * 0.09 * R
        case .lost: look = CGPoint(x: CGFloat(sin(t * 2 * .pi / 1.4)) * 0.08 * R, y: -0.04 * R)
        case .sad: look.y = 0.08 * R
        case .waving: look = CGPoint(x: 0.05 * R, y: -0.03 * R)
        default: break
        }
        if !animated, face == .searching || face == .lost { look.x = 0.06 * R }

        for s in [-1.0, 1.0] {
            let x = CGFloat(s) * ex
            switch face {
            case .happy:
                // Yeux plissés de joie : ^ ^
                var arc = Path()
                arc.addArc(center: CGPoint(x: x, y: ey + 0.08 * R), radius: 0.15 * R,
                           startAngle: .radians(1.1 * .pi), endAngle: .radians(1.9 * .pi), clockwise: false)
                context.stroke(arc, with: .color(.white), style: StrokeStyle(lineWidth: 0.09 * R, lineCap: .round))
            case .sleeping:
                var arc = Path()
                arc.addArc(center: CGPoint(x: x, y: ey - 0.02 * R), radius: 0.14 * R,
                           startAngle: .radians(0.15 * .pi), endAngle: .radians(0.85 * .pi), clockwise: false)
                context.stroke(arc, with: .color(.white), style: StrokeStyle(lineWidth: 0.08 * R, lineCap: .round))
            default:
                context.fill(Path(ellipseIn: CGRect(x: x - erx, y: ey - ery * blink, width: 2 * erx, height: 2 * ery * blink)),
                             with: .color(.white))
                if blink > 0.5 {
                    context.fill(Self.circle(CGPoint(x: x + look.x, y: ey + look.y + 0.03 * R), 0.105 * R), with: .color(Self.navy))
                    context.fill(Self.circle(CGPoint(x: x + look.x + 0.04 * R, y: ey + look.y - 0.01 * R), 0.035 * R),
                                 with: .color(.white))
                }
                if face == .sad {
                    var brow = Path()
                    brow.move(to: CGPoint(x: x - CGFloat(s) * 0.2 * R, y: ey - 0.38 * R))
                    brow.addLine(to: CGPoint(x: x + CGFloat(s) * 0.1 * R, y: ey - 0.3 * R))
                    context.stroke(brow, with: .color(Self.navy), style: StrokeStyle(lineWidth: 0.06 * R, lineCap: .round))
                }
            }
        }

        // La bouche.
        let my = 0.34 * R
        let line = StrokeStyle(lineWidth: 0.07 * R, lineCap: .round)
        var mouth = Path()
        switch face {
        case .happy:
            mouth.move(to: CGPoint(x: -0.2 * R, y: my - 0.04 * R))
            mouth.addQuadCurve(to: CGPoint(x: 0.2 * R, y: my - 0.04 * R), control: CGPoint(x: 0, y: my + 0.32 * R))
            mouth.closeSubpath()
            context.fill(mouth, with: .color(Self.navy))
        case .sad:
            mouth.move(to: CGPoint(x: -0.14 * R, y: my + 0.08 * R))
            mouth.addQuadCurve(to: CGPoint(x: 0.14 * R, y: my + 0.08 * R), control: CGPoint(x: 0, y: my - 0.08 * R))
            context.stroke(mouth, with: .color(Self.navy), style: line)
        case .lost:
            context.fill(Path(ellipseIn: CGRect(x: 0.02 * R - 0.07 * R, y: my + 0.02 * R - 0.09 * R, width: 0.14 * R, height: 0.18 * R)),
                         with: .color(Self.navy))
        case .sleeping:
            mouth.move(to: CGPoint(x: -0.07 * R, y: my))
            mouth.addLine(to: CGPoint(x: 0.07 * R, y: my))
            context.stroke(mouth, with: .color(Self.navy), style: line)
        case .calm, .waving, .searching:
            mouth.move(to: CGPoint(x: -0.14 * R, y: my - 0.02 * R))
            mouth.addQuadCurve(to: CGPoint(x: 0.14 * R, y: my - 0.02 * R), control: CGPoint(x: 0, y: my + 0.14 * R))
            context.stroke(mouth, with: .color(Self.navy), style: line)
        }

        // Les joues roses des bons moments.
        if [.happy, .calm, .waving].contains(face) {
            for s in [-1.0, 1.0] {
                context.fill(Path(ellipseIn: CGRect(x: CGFloat(s) * 0.6 * R - 0.11 * R, y: 0.2 * R - 0.07 * R,
                                                    width: 0.22 * R, height: 0.14 * R)),
                             with: .color(Color(red: 1, green: 0.47, blue: 0.63).opacity(0.35)))
            }
        }
    }

    private func drawAccessory(_ face: Mood, in context: GraphicsContext, S: CGFloat, R: CGFloat, center: CGPoint, t: Double) {
        switch face {
        case .searching:
            // La loupe, qui balaie un peu.
            let lens = CGPoint(x: center.x + 0.36 * S + (animated ? CGFloat(sin(t * 2 * .pi / 2.2)) * 0.01 * S : 0) - 0.06 * S,
                               y: center.y + 0.12 * S)
            var handle = Path()
            handle.move(to: CGPoint(x: lens.x + 0.03 * S, y: lens.y + 0.03 * S))
            handle.addLine(to: CGPoint(x: lens.x + 0.12 * S, y: lens.y + 0.12 * S))
            context.stroke(handle, with: .color(Theme.text), style: StrokeStyle(lineWidth: 0.03 * S, lineCap: .round))
            context.fill(Self.circle(lens, 0.07 * S), with: .color(Color(red: 0.55, green: 0.7, blue: 1).opacity(0.25)))
            context.stroke(Self.circle(lens, 0.07 * S), with: .color(Theme.text), lineWidth: 0.022 * S)
        case .sleeping:
            // Des « z » qui montent.
            for i in 0..<3 {
                let p = animated ? ((t / 2.4) + Double(i) / 3).truncatingRemainder(dividingBy: 1) : Double(i) / 3 + 0.15
                var z = context
                z.opacity = sin(p * .pi)
                z.draw(Text(verbatim: "z").font(.system(size: (0.07 + 0.05 * p) * S, weight: .heavy, design: .rounded))
                    .foregroundStyle(Theme.muted),
                       at: CGPoint(x: center.x + 0.22 * S + CGFloat(p) * 0.14 * S, y: center.y - 0.26 * S - CGFloat(p) * 0.2 * S))
            }
        case .lost:
            let p = animated ? t.truncatingRemainder(dividingBy: 1.4) / 1.4 : 0.5
            var mark = context
            mark.opacity = 0.6 + 0.4 * sin(p * .pi)
            mark.draw(Text(verbatim: "?").font(.system(size: 0.16 * S, weight: .black, design: .rounded)).foregroundStyle(Theme.warning),
                      at: CGPoint(x: center.x + 0.33 * S, y: center.y - 0.27 * S))
        case .waving:
            // Le bras levé qui fait coucou (seule, la main ressemblait à une pastille de notification), et deux petits
            // traits de mouvement de part et d'autre.
            let angle = (-50 + (animated ? 25 * sin(t * 2 * .pi / 0.8) : 0)) * .pi / 180
            let pivot = CGPoint(x: center.x + 0.9 * R, y: center.y + 0.1 * R)
            let hand = CGPoint(x: pivot.x + CGFloat(cos(angle)) * 0.2 * S, y: pivot.y + CGFloat(sin(angle)) * 0.2 * S)
            var arm = Path()
            arm.move(to: pivot)
            arm.addLine(to: hand)
            context.stroke(arm, with: .color(Theme.position), style: StrokeStyle(lineWidth: 0.05 * S, lineCap: .round))
            context.fill(Self.circle(hand, 0.066 * S), with: .color(.white))
            context.fill(Self.circle(hand, 0.05 * S), with: .color(Theme.position))
            for side in [-1.0, 1.0] {
                var swoosh = Path()
                for step in 0...6 {
                    let a: Double = angle + side * (0.34 + 0.3 * Double(step) / 6)
                    let point = CGPoint(x: pivot.x + CGFloat(cos(a)) * 0.29 * S, y: pivot.y + CGFloat(sin(a)) * 0.29 * S)
                    if step == 0 { swoosh.move(to: point) } else { swoosh.addLine(to: point) }
                }
                context.stroke(swoosh, with: .color(.white.opacity(0.55)), style: StrokeStyle(lineWidth: 0.022 * S, lineCap: .round))
            }
        default:
            break
        }
    }

    private static func circle(_ center: CGPoint, _ radius: CGFloat) -> Path {
        Path(ellipseIn: CGRect(x: center.x - radius, y: center.y - radius, width: radius * 2, height: radius * 2))
    }
}

/// Adoucissement des mouvements de la mascotte (lent au départ et à l'arrivée).
private enum MascotEase {
    static func inOut(_ t: Double) -> Double {
        let x = min(1, max(0, t))
        return x < 0.5 ? 4 * x * x * x : 1 - pow(-2 * x + 2, 3) / 2
    }
}

/// Un écran vide ou un moment difficile qui dit ce qui se passe et quoi faire ensuite : la mascotte, un titre, une
/// explication, et les actions possibles (réessayer, changer un réglage…).
struct EmptyState<Actions: View>: View {
    let mood: Mascot.Mood
    let title: Text
    var message: Text?
    var mascotSize: CGFloat = 112
    @ViewBuilder var actions: () -> Actions

    var body: some View {
        VStack(spacing: 14) {
            Mascot(mood: mood, size: mascotSize)
            VStack(spacing: 6) {
                title
                    .font(.system(size: 17, weight: .bold))
                    .foregroundStyle(Theme.text)
                if let message {
                    message
                        .font(.system(size: 14))
                        .foregroundStyle(Theme.muted)
                }
            }
            .multilineTextAlignment(.center)
            .fixedSize(horizontal: false, vertical: true)
            .accessibilityElement(children: .combine)
            VStack(spacing: 10) { actions() }
                .padding(.top, 2)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 24)
        .padding(.horizontal, 12)
    }
}

extension EmptyState where Actions == EmptyView {
    init(mood: Mascot.Mood, title: Text, message: Text? = nil, mascotSize: CGFloat = 112) {
        self.init(mood: mood, title: title, message: message, mascotSize: mascotSize) { EmptyView() }
    }
}
