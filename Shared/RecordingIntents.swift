import AppIntents
import Foundation

/// Ce que demandent le Centre de contrôle, l'écran verrouillé, le bouton Action, Siri et Raccourcis.
enum RecordingCommand: Sendable, Equatable {
    case start
    case stop
    case toggle
    case togglePause
}

// Apple refuse le build (ITMS-90626) si un titre, une description ou une phrase d'intention contient
// une de ses marques (iPhone, Siri…) : scripts/check_intents.py le vérifie avant chaque envoi.
//
// Démarrer un enregistrement sans ouvrir l'app (écran verrouillé, dans la poche) n'est permis qu'à une
// AudioRecordingIntent : iOS lance l'app en arrière-plan, qui ouvre le micro et affiche la Live Activity.
// Le même fichier est compilé dans l'extension, où `RecordingCommandRunner` ne fait rien.

struct StartRecordingIntent: AudioRecordingIntent {
    static let title: LocalizedStringResource = "Démarrer l'enregistrement"
    static let description = IntentDescription("Démarre un enregistrement Témoin, même écran verrouillé.")
    static let authenticationPolicy: IntentAuthenticationPolicy = .alwaysAllowed

    init() {}

    func perform() async throws -> some IntentResult {
        await RecordingCommandRunner.run(.start)
        return .result()
    }
}

struct ToggleRecordingIntent: AudioRecordingIntent {
    static let title: LocalizedStringResource = "Démarrer ou arrêter l'enregistrement"
    static let description = IntentDescription("Démarre un enregistrement Témoin, ou arrête celui en cours.")
    static let authenticationPolicy: IntentAuthenticationPolicy = .alwaysAllowed

    init() {}

    func perform() async throws -> some IntentResult {
        await RecordingCommandRunner.run(.toggle)
        return .result()
    }
}

struct StopRecordingIntent: LiveActivityIntent {
    static let title: LocalizedStringResource = "Arrêter l'enregistrement"
    static let description = IntentDescription("Arrête l'enregistrement Témoin en cours et prépare le fichier des voix.")
    static let authenticationPolicy: IntentAuthenticationPolicy = .alwaysAllowed

    init() {}

    func perform() async throws -> some IntentResult {
        await RecordingCommandRunner.run(.stop)
        return .result()
    }
}

struct TogglePauseIntent: LiveActivityIntent {
    static let title: LocalizedStringResource = "Pause ou reprise"
    static let description = IntentDescription("Met l'enregistrement en pause (rien n'est gardé), ou le reprend.")
    static let authenticationPolicy: IntentAuthenticationPolicy = .alwaysAllowed

    init() {}

    func perform() async throws -> some IntentResult {
        await RecordingCommandRunner.run(.togglePause)
        return .result()
    }
}
