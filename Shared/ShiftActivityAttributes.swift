import ActivityKit
import Foundation

/// La Live Activity du poste : état des machines et boutons rapides sur l'écran verrouillé.
/// L'app prépare tout ; l'extension ne fait qu'afficher.
struct ShiftActivityAttributes: ActivityAttributes {
    struct MachineState: Codable, Hashable {
        var id: String
        /// Nom court ("Imp. 1", "Jivaro").
        var name: String
        var isDown: Bool
        var since: Date?
        /// Début du nettoyage en cours (la machine est à l'arrêt).
        var cleaningSince: Date?
    }

    struct ContentState: Codable, Hashable {
        var shiftStart: Date
        var machines: [MachineState]
        /// "toilet", "pause" ou nil.
        var personal: String?
        var personalSince: Date?
        var conveyorCount: Int
        var breakdownCount: Int
        /// Début de l'arrêt de prod en cours.
        var prodStoppedSince: Date?
    }

    /// Début de cette Live Activity (iOS l'arrête au bout de 8 h : l'app la relance avant).
    var startedAt: Date
}

extension ShiftActivityAttributes.ContentState {
    var downCount: Int { machines.filter(\.isDown).count }
    var cleaningCount: Int { machines.filter { $0.cleaningSince != nil }.count }
    var earliestDown: Date? { machines.compactMap(\.since).min() }
}
