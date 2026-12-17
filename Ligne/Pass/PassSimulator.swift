#if DEBUG && targetEnvironment(simulator)
import Foundation
import StoreKitTest

/// Catalogue et achats locaux exclusivement pour le test d'interface sur simulateur.
@MainActor
enum PassSimulator {
    private(set) static var session: SKTestSession?

    static func start() {
        guard ProcessInfo.processInfo.arguments.contains("-pass-test") else { return }
        do {
            let store = try SKTestSession(configurationFileNamed: "PassReseau")
            store.resetToDefaultState()
            store.clearTransactions()
            store.disableDialogs = true
            session = store
        } catch {
            print("Impossible de charger le catalogue StoreKit du simulateur.")
        }
    }
}
#endif
