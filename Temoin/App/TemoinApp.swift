import AppIntents
import SwiftUI
import UIKit
import UserNotifications

final class AppDelegate: NSObject, UIApplicationDelegate, UNUserNotificationCenterDelegate {
    func application(
        _ application: UIApplication,
        didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil
    ) -> Bool {
        UNUserNotificationCenter.current().delegate = self
        return true
    }

    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        willPresent notification: UNNotification,
        withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void
    ) {
        completionHandler([.banner, .list, .sound])
    }
}

@main
struct TemoinApp: App {
    @UIApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    @Environment(\.scenePhase) private var scenePhase
    @State private var model = AppModel.shared

    var body: some Scene {
        WindowGroup {
            RootView()
                .environment(model)
                .preferredColorScheme(.dark)
                .tint(Theme.accent)
        }
        .onChange(of: scenePhase, initial: true) { _, phase in
            model.scenePhaseChanged(phase)
        }
    }
}

struct RootView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        @Bindable var model = model
        ZStack {
            Theme.background.ignoresSafeArea()
            if model.preferences.onboardingDone {
                NavigationStack(path: $model.path) {
                    HomeView()
                }
            } else {
                OnboardingView()
                    .transition(.opacity)
            }
            if model.discreet {
                DiscreetView()
                    .transition(.opacity)
                    .zIndex(2)
            }
            if model.isLocked {
                LockView()
                    .transition(.opacity)
                    .zIndex(3)
            }
        }
        .alert(
            model.message?.title ?? "",
            isPresented: Binding(
                get: { model.message != nil },
                set: { if !$0 { model.message = nil } }
            ),
            presenting: model.message
        ) { _ in
            Button("OK", role: .cancel) {}
        } message: { message in
            Text(message.text)
        }
    }
}

/// Les intentions (Centre de contrôle, écran verrouillé, bouton Action, Siri, Live Activity) s'exécutent dans l'app.
enum RecordingCommandRunner {
    @MainActor
    static func run(_ command: RecordingCommand) async {
        await AppModel.shared.handle(command)
    }
}

/// « Dis Siri, démarre Témoin » ; aussi dans Raccourcis et Spotlight.
struct TemoinShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(
            intent: StartRecordingIntent(),
            phrases: [
                "Démarre \(.applicationName)",
                "Enregistre avec \(.applicationName)",
                "Lance \(.applicationName)",
                "Commence un enregistrement \(.applicationName)",
            ],
            shortTitle: "Enregistrer",
            systemImageName: "record.circle"
        )
        AppShortcut(
            intent: StopRecordingIntent(),
            phrases: [
                "Arrête \(.applicationName)",
                "Arrête l'enregistrement \(.applicationName)",
                "Stoppe \(.applicationName)",
            ],
            shortTitle: "Arrêter",
            systemImageName: "stop.circle"
        )
        AppShortcut(
            intent: TogglePauseIntent(),
            phrases: [
                "Mets \(.applicationName) en pause",
                "Reprends \(.applicationName)",
            ],
            shortTitle: "Pause ou reprise",
            systemImageName: "pause.circle"
        )
    }

    static let shortcutTileColor: ShortcutTileColor = .red
}
