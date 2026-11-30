import DBLCore
import SwiftUI

@main
struct DBLTrackApp: App {
    private let model = AppModel.shared

    var body: some Scene {
        WindowGroup {
            RootView()
                .environment(model)
                .preferredColorScheme(.dark)
                .tint(Theme.accent)
        }
    }
}

struct RootView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        @Bindable var model = model
        TabView(selection: $model.tab) {
            DashboardView()
                .tabItem { Label("Poste", systemImage: "square.grid.2x2.fill") }
                .tag(AppTab.poste)
            JournalView()
                .tabItem { Label("Journal", systemImage: "list.bullet.rectangle.fill") }
                .tag(AppTab.journal)
            StatsView()
                .tabItem { Label("Stats", systemImage: "chart.bar.fill") }
                .tag(AppTab.stats)
            SettingsView()
                .tabItem { Label("Réglages", systemImage: "gearshape.fill") }
                .tag(AppTab.settings)
        }
        .overlay(alignment: .bottom) {
            ToastHost()
        }
        .sheet(item: $model.retroRequest) { request in
            RetroTimeSheet(request: request)
        }
        .fullScreenCover(isPresented: $model.showOnboarding) {
            OnboardingView()
        }
        .alert("Attention", isPresented: Binding(get: { model.problem != nil }, set: { if !$0 { model.problem = nil } })) {
            Button("OK", role: .cancel) { model.problem = nil }
        } message: {
            Text(model.problem ?? "")
        }
        .onChange(of: scenePhase, initial: true) { _, phase in
            model.scenePhaseChanged(phase)
        }
    }
}
