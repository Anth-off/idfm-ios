import SwiftUI

/// Palette et typographie de Ligne, reprises de la maquette.
enum Theme {
    static let background = Color(hex: "0E1116")
    static let surface = Color(hex: "171B23")
    static let surfaceRaised = Color(hex: "1F2430")
    static let chip = Color(hex: "232937")
    static let divider = Color(hex: "262C37")
    static let stroke = Color(hex: "2C3340")
    static let track = Color(hex: "2A303C")

    static let text = Color(hex: "F2F4F7")
    static let textSecondary = Color(hex: "C9D0DA")
    static let muted = Color(hex: "A3ACB9")
    static let faint = Color(hex: "7C8594")
    static let walk = Color(hex: "8A93A3")

    static let live = Color(hex: "3DDC97")
    static let liveBackground = Color(hex: "13261F")
    static let yoursBackground = Color(hex: "12281F")
    static let warning = Color(hex: "FFB547")
    static let warningBackground = Color(hex: "2A2113")
    static let warningText = Color(hex: "F5DDB6")
    static let blocked = Color(hex: "FF6B6B")
    static let position = Color(hex: "2F6BFF")

    /// Titres façon signalétique : SF Pro condensé, très gras.
    static func display(_ size: CGFloat) -> Font {
        .system(size: size, weight: .heavy).width(.condensed)
    }

    static let eyebrow = Font.system(size: 11, weight: .semibold)
}

extension View {
    /// Petit libellé en capitales espacées ("DÉPART", "RECOMMANDÉ").
    func eyebrowStyle(_ color: Color = Theme.muted) -> some View {
        font(Theme.eyebrow).tracking(1.4).textCase(.uppercase).foregroundStyle(color)
    }

    func card(padding: CGFloat = 16, radius: CGFloat = 22) -> some View {
        self.padding(padding)
            .background(Theme.surface, in: RoundedRectangle(cornerRadius: radius, style: .continuous))
    }
}

/// Bouton principal blanc, pleine largeur.
struct PrimaryButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 16, weight: .bold))
            .foregroundStyle(Theme.background)
            .frame(maxWidth: .infinity, minHeight: 56)
            .background(Theme.text, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
            .opacity(configuration.isPressed ? 0.85 : 1)
            .scaleEffect(configuration.isPressed ? 0.98 : 1)
            .animation(.spring(response: 0.25, dampingFraction: 0.7), value: configuration.isPressed)
    }
}

/// Pastille ronde ou carrée, discrète.
struct ChipButtonStyle: ButtonStyle {
    var isOn = true

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 13, weight: .semibold))
            .foregroundStyle(isOn ? Theme.text : Theme.muted)
            .padding(.horizontal, 13)
            .frame(minHeight: 36)
            .background(Theme.surface, in: Capsule())
            .overlay(Capsule().strokeBorder(isOn ? Theme.stroke : Theme.divider))
            .scaleEffect(configuration.isPressed ? 0.94 : 1)
            .opacity(configuration.isPressed ? 0.8 : 1)
            .animation(.spring(response: 0.25, dampingFraction: 0.65), value: configuration.isPressed)
            .animation(.easeInOut(duration: 0.2), value: isOn)
    }
}
