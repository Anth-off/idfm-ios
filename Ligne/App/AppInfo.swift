import SwiftUI

/// Nom, éditeur et version de l'app, au même endroit.
enum AppInfo {
    static let name = "Mon Réseau IDF"
    static let developer = "N0thyTV"

    /// « 1.0 (42) » : la version et le numéro du build TestFlight.
    static var version: String {
        let short = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "1.0"
        guard let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String else { return short }
        return "\(short) (\(build))"
    }

    /// « Version 1.0 (42) » dans les réglages ; la version de test (TestFlight, avec les outils de debug) le dit, pour
    /// savoir d'un coup d'œil laquelle est installée. La version App Store est compilée sans le drapeau OUTILS.
    static var versionLabel: String {
        #if OUTILS || DEBUG
        return String(localized: "Version \(version) · version de test")
        #else
        return String(localized: "Version \(version)")
        #endif
    }
}

/// Le logo de l'app, dessiné comme son icône : une ligne jaune sur le plan, la station de départ
/// et votre position.
struct AppMark: View {
    var size: CGFloat = 52

    var body: some View {
        Canvas { ctx, canvas in
            let w = canvas.width
            func p(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: x / 1024 * w, y: y / 1024 * w) }
            func disc(_ center: CGPoint, _ radius: CGFloat) -> Path {
                Path(ellipseIn: CGRect(x: center.x - radius, y: center.y - radius, width: radius * 2, height: radius * 2))
            }

            var streets = Path()
            streets.move(to: p(160, 0)); streets.addLine(to: p(420, 1024))
            streets.move(to: p(690, 0)); streets.addLine(to: p(560, 1024))
            streets.move(to: p(0, 340)); streets.addLine(to: p(1024, 550))
            streets.move(to: p(0, 810)); streets.addLine(to: p(1024, 640))
            ctx.stroke(streets, with: .color(Color(hex: "1C202A")), lineWidth: w * 0.022)

            var line = Path()
            line.move(to: p(210, 330))
            line.addLine(to: p(330, 470))
            line.addLine(to: p(535, 585))
            line.addLine(to: p(720, 690))
            line.addLine(to: p(860, 800))
            ctx.stroke(line, with: .color(Color(hex: "D4D400")),
                       style: StrokeStyle(lineWidth: w * 0.065, lineCap: .round, lineJoin: .round))

            ctx.fill(disc(p(210, 330), w * 0.06), with: .color(Theme.text))
            ctx.fill(disc(p(210, 330), w * 0.029), with: .color(Theme.background))
            ctx.fill(disc(p(535, 585), w * 0.068), with: .color(Theme.text))
            ctx.fill(disc(p(535, 585), w * 0.045), with: .color(Theme.position))
        }
        .frame(width: size, height: size)
        .background(Theme.background)
        .clipShape(RoundedRectangle(cornerRadius: size * 0.225, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: size * 0.225, style: .continuous).strokeBorder(Theme.stroke, lineWidth: 0.5))
        .accessibilityHidden(true)
    }
}
