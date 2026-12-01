import AppIntents
import Foundation

/// Ce que demandent les boutons de l'écran verrouillé, du centre de contrôle, du bouton Action et de Siri.
enum QuickCommand: Sendable, Equatable {
    case toggleBreakdown(machineID: String)
    case toggleToilet
    case togglePause
    case conveyor
    case toggleProductionStop
    case trash
    case startShift
    case endShift
}

// Toutes ces intentions sont des LiveActivityIntent : iOS les exécute dans le processus de l'app
// (même lancées depuis l'écran verrouillé), qui enregistre l'action et met à jour la Live Activity.
// Le même fichier est compilé dans l'extension, où `QuickCommandRunner` ne fait rien.

struct ToggleToiletIntent: LiveActivityIntent {
    static let title: LocalizedStringResource = "Toilettes"
    static let description = IntentDescription("Commence ou termine une pause toilettes.")
    static let authenticationPolicy: IntentAuthenticationPolicy = .alwaysAllowed

    init() {}

    func perform() async throws -> some IntentResult {
        await QuickCommandRunner.run(.toggleToilet)
        return .result()
    }
}

struct TogglePauseIntent: LiveActivityIntent {
    static let title: LocalizedStringResource = "Pause"
    static let description = IntentDescription("Commence ou termine une pause.")
    static let authenticationPolicy: IntentAuthenticationPolicy = .alwaysAllowed

    init() {}

    func perform() async throws -> some IntentResult {
        await QuickCommandRunner.run(.togglePause)
        return .result()
    }
}

struct LogConveyorIntent: LiveActivityIntent {
    static let title: LocalizedStringResource = "Déblocage convoyeur"
    static let description = IntentDescription("Note un déblocage de convoyeur.")
    static let authenticationPolicy: IntentAuthenticationPolicy = .alwaysAllowed

    init() {}

    func perform() async throws -> some IntentResult {
        await QuickCommandRunner.run(.conveyor)
        return .result()
    }
}

struct ToggleProductionStopIntent: LiveActivityIntent {
    static let title: LocalizedStringResource = "Prod stoppée ou relancée"
    static let description = IntentDescription("Note que la prod s'arrête, ou qu'elle repart. L'arrêt est lié aux pannes en cours.")
    static let authenticationPolicy: IntentAuthenticationPolicy = .alwaysAllowed

    init() {}

    func perform() async throws -> some IntentResult {
        await QuickCommandRunner.run(.toggleProductionStop)
        return .result()
    }
}

struct LogTrashIntent: LiveActivityIntent {
    static let title: LocalizedStringResource = "Vider les poubelles"
    static let description = IntentDescription("Note que tu vides les poubelles.")
    static let authenticationPolicy: IntentAuthenticationPolicy = .alwaysAllowed

    init() {}

    func perform() async throws -> some IntentResult {
        await QuickCommandRunner.run(.trash)
        return .result()
    }
}

struct StartShiftIntent: LiveActivityIntent {
    static let title: LocalizedStringResource = "Début de poste"
    static let description = IntentDescription("Démarre le suivi du poste.")
    static let authenticationPolicy: IntentAuthenticationPolicy = .alwaysAllowed

    init() {}

    func perform() async throws -> some IntentResult {
        await QuickCommandRunner.run(.startShift)
        return .result()
    }
}

struct EndShiftIntent: LiveActivityIntent {
    static let title: LocalizedStringResource = "Fin de poste"
    static let description = IntentDescription("Termine le poste en cours.")
    static let authenticationPolicy: IntentAuthenticationPolicy = .alwaysAllowed

    init() {}

    func perform() async throws -> some IntentResult {
        await QuickCommandRunner.run(.endShift)
        return .result()
    }
}

/// Bouton d'une machine sur l'écran verrouillé : panne ↔ remise en route.
struct ToggleBreakdownIntent: LiveActivityIntent {
    static let title: LocalizedStringResource = "Panne ou remise en route"
    static let isDiscoverable = false
    static let authenticationPolicy: IntentAuthenticationPolicy = .alwaysAllowed

    @Parameter(title: "Machine")
    var machineID: String

    init() {}

    init(machineID: String) {
        self.machineID = machineID
    }

    func perform() async throws -> some IntentResult {
        await QuickCommandRunner.run(.toggleBreakdown(machineID: machineID))
        return .result()
    }
}
