import SwiftUI

/// Thème sombre et sobre : rouge « enregistrement », vert « voix », bleu « preuve ».
enum Theme {
    static let background = Color(hex: "0A0C0F")
    static let surface = Color(hex: "14181D")
    static let raised = Color(hex: "1C2128")
    static let stroke = Color(hex: "2A313A")
    static let text = Color(hex: "F2F4F7")
    static let muted = Color(hex: "9AA4B2")
    static let faint = Color(hex: "6B7583")

    static let record = Color(hex: "FF453A")
    static let voice = Color(hex: "30D158")
    static let pause = Color(hex: "FF9F0A")
    static let proof = Color(hex: "64D2FF")
    static let accent = record

    /// Gros chiffres du chrono.
    static func timer(_ size: CGFloat) -> Font {
        .system(size: size, weight: .semibold, design: .rounded).monospacedDigit()
    }
}

struct CardBackground: ViewModifier {
    var padding: CGFloat = 16

    func body(content: Content) -> some View {
        content
            .padding(padding)
            .background(Theme.surface, in: RoundedRectangle(cornerRadius: 22, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 22, style: .continuous).stroke(Theme.stroke, lineWidth: 1))
    }
}

extension View {
    func card(padding: CGFloat = 16) -> some View {
        modifier(CardBackground(padding: padding))
    }
}
