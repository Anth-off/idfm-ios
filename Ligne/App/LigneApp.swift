import LigneCore
import SwiftUI

@main
struct LigneApp: App {
    @State private var model = AppModel()

    init() {
        NotificationService.shared.configure()
    }

    var body: some Scene {
        WindowGroup {
            RootView()
                .environment(model)
                .preferredColorScheme(.dark)
        }
    }
}

struct RootView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.scenePhase) private var scenePhase
    @AppStorage(WelcomeView.seenKey) private var welcomeSeen = false

    var body: some View {
        TabView {
            HomeView()
                .guidanceMiniBar()
                .tabItem { Label("Trajet", systemImage: "map.fill") }
                .toolbarBackground(Theme.background, for: .tabBar)
                .toolbarBackground(.visible, for: .tabBar)

            NavigationStack { HistoryView() }
                .guidanceMiniBar()
                .tabItem { Label("Mes trajets", systemImage: "list.bullet.rectangle.portrait") }
                .toolbarBackground(Theme.background, for: .tabBar)
                .toolbarBackground(.visible, for: .tabBar)

            NavigationStack { TrafficView() }
                .guidanceMiniBar()
                .tabItem { Label("Trafic", systemImage: "exclamationmark.triangle") }
                .badge(model.worstStatuses.count)
                .toolbarBackground(Theme.background, for: .tabBar)
                .toolbarBackground(.visible, for: .tabBar)

            NavigationStack { SettingsView() }
                .guidanceMiniBar()
                .tabItem { Label("Réglages", systemImage: "gearshape") }
                .toolbarBackground(Theme.background, for: .tabBar)
                .toolbarBackground(.visible, for: .tabBar)
        }
        .tint(Theme.text)
        // Guidage en plein écran ; la croix le réduit sans arrêter le trajet.
        .fullScreenCover(isPresented: Binding(
            get: { model.guidance != nil && model.isGuidanceExpanded },
            set: { presented in if !presented { model.minimizeGuidance() } }
        )) {
            if let session = model.guidance {
                GuidanceView(session: session)
                    .id(session.id)
                    .environment(model)
            }
        }
        // Toucher la Live Activity ou la Dynamic Island ramène au guidage.
        .onOpenURL { url in
            if url.scheme == "ligne", url.host == "guidance" { model.expandGuidance() }
        }
        // De retour à l'écran après l'arrière-plan : position, temps réel et carte à jour tout de suite.
        .onChange(of: scenePhase) { _, phase in
            if phase == .active {
                model.resumeActiveTripIfNeeded()
                model.guidance?.refreshNow()
                // Le profil se met à jour à chaque retour dans l'app (changements faits sur un autre appareil).
                Task { await model.account.sync() }
            }
        }
        .onAppear {
            model.resumeActiveTripIfNeeded()
            model.account.checkAppleCredential()
        }
        // Premier lancement : la présentation, puis la demande de localisation.
        .sheet(isPresented: Binding(
            get: { !welcomeSeen && model.guidance == nil },
            set: { presented in if !presented { welcomeSeen = true } }
        )) {
            WelcomeView {
                welcomeSeen = true
                model.location.requestAccess()
            }
            .interactiveDismissDisabled()
        }
    }
}
