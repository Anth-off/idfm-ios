import SwiftUI

extension Color {
    /// Couleur depuis "RRGGBB" ou "#RRGGBB" ; gris si la valeur est invalide.
    init(hex: String) {
        let clean = hex.hasPrefix("#") ? String(hex.dropFirst()) : hex
        let value = clean.count == 6 ? UInt32(clean, radix: 16) ?? 0x8A93A3 : 0x8A93A3
        self.init(
            .sRGB,
            red: Double((value >> 16) & 0xFF) / 255,
            green: Double((value >> 8) & 0xFF) / 255,
            blue: Double(value & 0xFF) / 255,
            opacity: 1
        )
    }
}
