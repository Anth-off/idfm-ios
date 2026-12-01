import AppIntents
import CoreTransferable
import SwiftUI
import UIKit
import UniformTypeIdentifiers

/// Côté app, les intentions passent par le modèle partagé.
enum QuickCommandRunner {
    @MainActor
    static func run(_ command: QuickCommand) async {
        await AppModel.shared.perform(command)
    }
}

/// Raccourcis proposés à Siri, à Spotlight, à l'app Raccourcis et au bouton Action.
struct DBLShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(
            intent: ToggleToiletIntent(),
            phrases: ["Toilettes dans \(.applicationName)", "Pause toilettes avec \(.applicationName)"],
            shortTitle: "Toilettes",
            systemImageName: "toilet.fill"
        )
        AppShortcut(
            intent: TogglePauseIntent(),
            phrases: ["Pause dans \(.applicationName)", "Je prends ma pause avec \(.applicationName)"],
            shortTitle: "Pause",
            systemImageName: "cup.and.saucer.fill"
        )
        AppShortcut(
            intent: LogConveyorIntent(),
            phrases: ["Convoyeur débloqué dans \(.applicationName)", "Déblocage convoyeur avec \(.applicationName)"],
            shortTitle: "Convoyeur",
            systemImageName: "hand.raised.fill"
        )
        AppShortcut(
            intent: ToggleProductionStopIntent(),
            phrases: ["Prod stoppée dans \(.applicationName)", "Prod relancée dans \(.applicationName)"],
            shortTitle: "Prod stoppée / relancée",
            systemImageName: "stop.circle.fill"
        )
        AppShortcut(
            intent: LogTrashIntent(),
            phrases: ["Vider les poubelles dans \(.applicationName)", "Poubelles avec \(.applicationName)"],
            shortTitle: "Poubelles",
            systemImageName: "trash.fill"
        )
        AppShortcut(
            intent: StartShiftIntent(),
            phrases: ["Début de poste dans \(.applicationName)", "Commencer mon poste avec \(.applicationName)"],
            shortTitle: "Début de poste",
            systemImageName: "play.fill"
        )
        AppShortcut(
            intent: EndShiftIntent(),
            phrases: ["Fin de poste dans \(.applicationName)", "Terminer mon poste avec \(.applicationName)"],
            shortTitle: "Fin de poste",
            systemImageName: "stop.fill"
        )
    }
}

enum Haptics {
    enum Kind {
        case tap, light, success, warning
    }

    @MainActor
    static func play(_ kind: Kind) {
        switch kind {
        case .tap:
            UIImpactFeedbackGenerator(style: .medium).impactOccurred()
        case .light:
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
        case .success:
            UINotificationFeedbackGenerator().notificationOccurred(.success)
        case .warning:
            UINotificationFeedbackGenerator().notificationOccurred(.warning)
        }
    }
}

/// Fichier CSV créé seulement au moment du partage.
struct CSVFile: Transferable {
    var filename: String
    var make: () -> String

    static var transferRepresentation: some TransferRepresentation {
        FileRepresentation(exportedContentType: .commaSeparatedText) { file in
            let url = FileManager.default.temporaryDirectory.appendingPathComponent(file.filename)
            try Data(file.make().utf8).write(to: url, options: .atomic)
            return SentTransferredFile(url)
        }
    }
}

/// Sauvegarde JSON créée seulement au moment du partage.
struct BackupFile: Transferable {
    var filename: String
    var make: () throws -> Data

    static var transferRepresentation: some TransferRepresentation {
        FileRepresentation(exportedContentType: .json) { file in
            let url = FileManager.default.temporaryDirectory.appendingPathComponent(file.filename)
            try file.make().write(to: url, options: .atomic)
            return SentTransferredFile(url)
        }
    }
}
