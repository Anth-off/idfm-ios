import SwiftUI

/// Couleurs communes à l'app et à l'écran verrouillé.
enum Palette {
    static let running = Color(hex: "34D399")
    static let down = Color(hex: "FF5A5F")
    /// Prod stoppée : la ligne ne tourne plus.
    static let stop = Color(hex: "E11D48")
    /// Machine arrêtée pour nettoyage.
    static let cleaning = Color(hex: "A3E635")
    static let toilet = Color(hex: "FFB020")
    static let pause = Color(hex: "4C8DFF")
    static let conveyor = Color(hex: "A78BFA")
    static let refill = Color(hex: "22D3EE")
    static let pallet = Color(hex: "FB923C")
    static let jam = Color(hex: "F472B6")
    static let custom = Color(hex: "94A3B8")
    static let note = Color(hex: "CBD5E1")

    /// Texte sur les boutons pleins (vert, jaune…).
    static let ink = Color(hex: "0C0F13")
    static let text = Color(hex: "F2F4F7")
    static let muted = Color(hex: "9AA4B2")
}
