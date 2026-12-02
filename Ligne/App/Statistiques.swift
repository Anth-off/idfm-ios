import LigneCore
import SwiftUI
import UIKit

/// Les statistiques d'utilisation anonymes (UsageStats, dans LigneCore), branchées sur l'app : rien en développement
/// (Debug : simulateur, captures d'écran) ; marquées « testflight » dans la version de test, « appstore » dans la
/// version publique. Les écrans et les fonctions sont notés par des noms courts, lus dans le tableau de bord de la
/// version TestFlight (Réglages › Statistiques de l'app). Refus : Réglages › Statistiques d'utilisation.
@MainActor
enum Statistiques {
    private(set) static var shared: UsageStats?

    static func configure(_ config: AppConfig) {
        #if !DEBUG
        guard shared == nil, !ScreenshotMode.isActive, let host = config.accountHost, let url = URL(string: "https://\(host)") else { return }
        let client = UsageClient(baseURL: url, token: config.proxyToken)
        #if OUTILS
        let channel = "testflight"
        #else
        let channel = "appstore"
        #endif
        let lang = String((Bundle.main.preferredLocalizations.first ?? "fr").prefix(2))
        shared = UsageStats(configuration: .init(channel: channel, version: AppInfo.version, lang: lang),
                            storage: UserDefaults.standard,
                            send: { try await client.send($0) },
                            erase: { try await client.erase(install: $0) })
        #endif
    }

    /// Refusées dans les Réglages : tout ce qui vient de l'iPhone est effacé, ici et sur le serveur.
    static func setEnabled(_ enabled: Bool) {
        shared?.setEnabled(enabled)
    }

    static func screen(_ name: String) {
        shared?.screen(name)
    }

    static func action(_ name: String) {
        shared?.action(name)
    }

    /// Premier plan : une session commence, et ce qui n'était pas parti la dernière fois est envoyé.
    static func appDidBecomeActive() {
        guard let stats = shared else { return }
        stats.appDidBecomeActive()
        Task { await stats.flush() }
    }

    /// Arrière-plan : la session se termine ; l'envoi profite des quelques secondes qu'iOS accorde.
    static func appDidEnterBackground() {
        guard let stats = shared else { return }
        stats.appDidEnterBackground()
        let task = BackgroundTask.begin("statistiques")
        Task {
            await stats.flush()
            task.end()
        }
    }

    /// Le nom d'un onglet, pour les statistiques.
    static func tabName(_ tab: Int) -> String {
        switch tab {
        case 0: return "trajet"
        case 4: return "carte"
        case 1: return "mes_trajets"
        case 2: return "trafic"
        default: return "reglages"
        }
    }
}

/// Quelques secondes accordées par iOS pour finir un envoi une fois l'app en arrière-plan.
@MainActor
final class BackgroundTask {
    private var identifier: UIBackgroundTaskIdentifier = .invalid

    static func begin(_ name: String) -> BackgroundTask {
        let task = BackgroundTask()
        task.identifier = UIApplication.shared.beginBackgroundTask(withName: name) { [weak task] in
            MainActor.assumeIsolated { task?.end() }
        }
        return task
    }

    func end() {
        guard identifier != .invalid else { return }
        UIApplication.shared.endBackgroundTask(identifier)
        identifier = .invalid
    }
}

extension View {
    /// Compte l'écran dans les statistiques d'utilisation anonymes quand il s'affiche.
    func statistiques(_ ecran: String) -> some View {
        onAppear { Statistiques.screen(ecran) }
    }
}
