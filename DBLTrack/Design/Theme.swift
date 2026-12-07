import DBLCore
import SwiftUI

/// Thème sombre « atelier » : fort contraste, gros boutons, couleurs d'état.
enum Theme {
    static let background = Color(hex: "0C0F13")
    static let surface = Color(hex: "151A21")
    static let raised = Color(hex: "1D232C")
    static let stroke = Color(hex: "29313C")
    static let text = Color(hex: "F2F4F7")
    static let muted = Color(hex: "9AA4B2")
    static let faint = Color(hex: "6B7583")
    static let accent = Palette.running

    /// Couleurs des machines dans les graphiques.
    static let machineColors: [Color] = [
        Color(hex: "4C8DFF"),
        Color(hex: "F59E0B"),
        Color(hex: "10B981"),
        Color(hex: "EC4899"),
        Color(hex: "8B5CF6"),
        Color(hex: "06B6D4"),
        Color(hex: "EF4444"),
        Color(hex: "84CC16"),
    ]

    static func machineColor(_ index: Int) -> Color {
        machineColors[index % machineColors.count]
    }

    /// Gros chiffres : SF Pro condensé, très gras.
    static func display(_ size: CGFloat) -> Font {
        .system(size: size, weight: .heavy).width(.condensed)
    }

    /// Couleur d'une disponibilité : verte au-dessus de 95 %, orange au-dessus de 85 %, rouge sinon.
    static func availabilityColor(_ value: Double?) -> Color {
        guard let value else { return muted }
        if value >= 0.95 { return Palette.running }
        if value >= 0.85 { return Palette.toilet }
        return Palette.down
    }
}

extension EntryKind {
    var tint: Color {
        switch self {
        case .shift: return Palette.running
        case .breakdown: return Palette.down
        case .stop: return Palette.stop
        case .cleaning: return Palette.cleaning
        case .toilet: return Palette.toilet
        case .pause: return Palette.pause
        case .refill: return Palette.refill
        case .pallet: return Palette.pallet
        case .conveyor: return Palette.conveyor
        case .jam: return Palette.jam
        case .custom: return Palette.custom
        case .note: return Palette.note
        case .count: return Palette.running
        }
    }
}

extension View {
    /// Carte arrondie sur fond légèrement relevé.
    func card(padding: CGFloat = 16, tint: Color? = nil) -> some View {
        self.padding(padding)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(tint.map { $0.opacity(0.12) } ?? Theme.surface, in: RoundedRectangle(cornerRadius: 22, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 22, style: .continuous)
                    .strokeBorder(tint.map { $0.opacity(0.55) } ?? Theme.stroke, lineWidth: 1)
            )
    }

    /// Petit titre en capitales espacées.
    func eyebrow(_ color: Color = Theme.muted) -> some View {
        font(.system(size: 11, weight: .bold)).tracking(1.3).textCase(.uppercase).foregroundStyle(color)
    }
}
