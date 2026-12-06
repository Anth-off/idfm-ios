import SwiftUI
import UIKit

/// Les vibrations de l'app, dosées : légère pour un geste fréquent (choisir, cocher, trier), un peu plus marquée pour
/// changer d'écran, moyenne pour valider quelque chose d'important (partir, enregistrer, supprimer), forte pour ce
/// qu'il ne faut pas rater (descendre ici). Le réglage « Vibrations » les coupe toutes ; celui de l'iPhone (Sons et
/// vibrations › Vibrations du système) aussi.
enum Haptic {
    /// Geste fréquent : choisir, cocher, trier.
    case tap
    /// Changer d'écran ou d'onglet.
    case page
    /// Valider quelque chose d'important : partir, enregistrer, supprimer.
    case confirm
    /// À ne pas rater : descendre ici, mauvais sens.
    case alert
    /// Très douce : la rame repart.
    case soft
    case success, warning, error

    static let enabledKey = "haptics.enabled"

    static var isEnabled: Bool {
        UserDefaults.standard.object(forKey: enabledKey) as? Bool ?? true
    }

    var feedback: SensoryFeedback {
        switch self {
        case .tap: return .selection
        case .page: return .impact(weight: .light)
        case .confirm: return .impact(weight: .medium)
        case .alert: return .impact(weight: .heavy)
        case .soft: return .impact(flexibility: .soft, intensity: 0.6)
        case .success: return .success
        case .warning: return .warning
        case .error: return .error
        }
    }

    /// Tout de suite, dans l'action d'un bouton.
    @MainActor
    func play() {
        guard Haptic.isEnabled else { return }
        switch self {
        case .tap: UISelectionFeedbackGenerator().selectionChanged()
        case .page: UIImpactFeedbackGenerator(style: .light).impactOccurred()
        case .confirm: UIImpactFeedbackGenerator(style: .medium).impactOccurred()
        case .alert: UIImpactFeedbackGenerator(style: .heavy).impactOccurred()
        case .soft: UIImpactFeedbackGenerator(style: .soft).impactOccurred(intensity: 0.6)
        case .success: UINotificationFeedbackGenerator().notificationOccurred(.success)
        case .warning: UINotificationFeedbackGenerator().notificationOccurred(.warning)
        case .error: UINotificationFeedbackGenerator().notificationOccurred(.error)
        }
    }
}

extension View {
    /// Une vibration chaque fois que `trigger` change.
    func haptic<T: Equatable>(_ haptic: Haptic, trigger: T) -> some View {
        sensoryFeedback(trigger: trigger) { _, _ in Haptic.isEnabled ? haptic.feedback : nil }
    }

    /// Une vibration quand `trigger` change et que `condition(avant, après)` est vraie.
    func haptic<T: Equatable>(_ haptic: Haptic, trigger: T, condition: @escaping (T, T) -> Bool) -> some View {
        sensoryFeedback(trigger: trigger) { old, new in Haptic.isEnabled && condition(old, new) ? haptic.feedback : nil }
    }

    /// La vibration qui convient au changement (`nil` : aucune).
    func haptic<T: Equatable>(trigger: T, _ choose: @escaping (T, T) -> Haptic?) -> some View {
        sensoryFeedback(trigger: trigger) { old, new in Haptic.isEnabled ? choose(old, new)?.feedback : nil }
    }
}
