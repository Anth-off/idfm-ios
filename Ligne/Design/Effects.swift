import Foundation
import Observation

/// Effets et animations : complets, réduits, ou automatiques (réduits quand le mode Économie d'énergie
/// de l'iPhone est activé). Réduits, l'app garde toutes ses fonctions et ses informations, sans les
/// animations décoratives (reflets, pulsations, confettis, traits de vitesse), et le guidage redessine
/// la carte un peu moins souvent.
@Observable
final class Effects {
    enum Mode: String, CaseIterable, Identifiable {
        case automatic, reduced, full

        var id: String { rawValue }

        var title: String {
            switch self {
            case .automatic: return String(localized: "Automatique")
            case .reduced: return String(localized: "Réduits")
            case .full: return String(localized: "Complets")
            }
        }
    }

    static let shared = Effects()
    private static let key = "effects.mode"

    var mode: Mode {
        didSet { UserDefaults.standard.set(mode.rawValue, forKey: Self.key) }
    }

    /// Mode Économie d'énergie de l'iPhone.
    private(set) var lowPower = ProcessInfo.processInfo.isLowPowerModeEnabled

    var reduced: Bool { mode == .reduced || (mode == .automatic && lowPower) }

    private init() {
        mode = Mode(rawValue: UserDefaults.standard.string(forKey: Self.key) ?? "") ?? .automatic
        NotificationCenter.default.addObserver(forName: .NSProcessInfoPowerStateDidChange, object: nil, queue: .main) { [weak self] _ in
            self?.lowPower = ProcessInfo.processInfo.isLowPowerModeEnabled
        }
    }
}
