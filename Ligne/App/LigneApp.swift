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

    var body: some View {
        @Bindable var model = model
        TabView {
            HomeView()
                .tabItem { Label("Trajet", systemImage: "map.fill") }
                .toolbarBackground(Theme.background, for: .tabBar)
                .toolbarBackground(.visible, for: .tabBar)

            NavigationStack { TrafficView() }
                .tabItem { Label("Trafic", systemImage: "exclamationmark.triangle") }
                .badge(model.worstStatuses.count)
                .toolbarBackground(Theme.background, for: .tabBar)
                .toolbarBackground(.visible, for: .tabBar)

            NavigationStack { SettingsView() }
                .tabItem { Label("Réglages", systemImage: "gearshape") }
                .toolbarBackground(Theme.background, for: .tabBar)
                .toolbarBackground(.visible, for: .tabBar)
        }
        .tint(Theme.text)
        .fullScreenCover(item: $model.guidance) { session in
            GuidanceView(session: session)
                .environment(model)
        }
    }
}
