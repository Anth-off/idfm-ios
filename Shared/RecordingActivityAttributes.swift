import ActivityKit
import Foundation

/// La Live Activity d'un enregistrement : écran verrouillé et Dynamic Island.
/// L'app prépare tout ; l'extension ne fait qu'afficher.
struct RecordingActivityAttributes: ActivityAttributes {
    struct ContentState: Codable, Hashable {
        /// Début fictif du chrono (maintenant − durée enregistrée) ; nil pendant une pause.
        var timerStart: Date?
        /// Durée enregistrée, affichée telle quelle pendant une pause.
        var elapsed: TimeInterval
        var isPaused: Bool
        /// « Appel en cours », « Pause »…
        var pauseLabel: String?
        var voiceActive: Bool
        var passages: Int
        var voiceSeconds: Int
    }

    /// Début de cette Live Activity (iOS l'arrête au bout de 8 h : l'app la relance avant).
    var startedAt: Date
}

extension RecordingActivityAttributes.ContentState {
    var voiceText: String {
        let minutes = voiceSeconds / 60
        if minutes >= 60 { return String(format: "%d h %02d de voix", minutes / 60, minutes % 60) }
        if minutes > 0 { return "\(minutes) min de voix" }
        return "\(voiceSeconds) s de voix"
    }

    var passagesText: String {
        passages <= 1 ? "\(passages) passage" : "\(passages) passages"
    }
}
