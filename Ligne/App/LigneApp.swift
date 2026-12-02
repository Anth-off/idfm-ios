import LigneCore
import SwiftUI
import UIKit

@main
struct LigneApp: App {
    @UIApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @State private var model: AppModel

    init() {
        // Les textes de LigneCore dans la langue de l'app (français ou anglais), avant tout le reste.
        L10n.use(language: Bundle.main.preferredLocalizations.first ?? "fr")
        TripJournal.discardIfUnused()
        Statistiques.configure(AppConfig.load())
        _model = State(wrappedValue: AppModel())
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
    @State private var tab = ScreenshotMode.initialTab

    var body: some View {
        TabView(selection: $tab) {
            HomeView()
                .guidanceMiniBar()
                .tabItem { Label("Trajet", systemImage: "arrow.triangle.turn.up.right.diamond.fill") }
                .tag(0)
                .toolbarBackground(Theme.background, for: .tabBar)
                .toolbarBackground(.visible, for: .tabBar)

            // Les véhicules en direct sur la carte.
            LiveMapView()
                .guidanceMiniBar()
                .tabItem { Label("Carte", systemImage: "map.fill") }
                .tag(4)
                .toolbarBackground(Theme.background, for: .tabBar)
                .toolbarBackground(.visible, for: .tabBar)

            NavigationStack { HistoryView() }
                .guidanceMiniBar()
                .tabItem { Label("Mes trajets", systemImage: "list.bullet.rectangle.portrait") }
                .tag(1)
                .toolbarBackground(Theme.background, for: .tabBar)
                .toolbarBackground(.visible, for: .tabBar)

            NavigationStack { TrafficView() }
                .guidanceMiniBar()
                .tabItem { Label("Trafic", systemImage: "exclamationmark.triangle") }
                .tag(2)
                .badge(model.worstStatuses.count)
                .toolbarBackground(Theme.background, for: .tabBar)
                .toolbarBackground(.visible, for: .tabBar)

            NavigationStack { SettingsView() }
                .guidanceMiniBar()
                .tabItem { Label("Réglages", systemImage: "gearshape") }
                .tag(3)
                .toolbarBackground(Theme.background, for: .tabBar)
                .toolbarBackground(.visible, for: .tabBar)
        }
        .tint(Theme.text)
        // Plan B ouvert depuis une notification : l'onglet Trajet.
        .onChange(of: model.resultsRequest) { _, _ in tab = 0 }
        // Guidage en plein écran ; la croix le réduit sans arrêter le trajet.
        .fullScreenCover(isPresented: Binding(
            get: { model.guidance != nil && model.isGuidanceExpanded },
            set: { presented in if !presented { model.minimizeGuidance() } }
        )) {
            if let session = model.guidance {
                GuidanceView(session: session)
                    .statistiques("guidage")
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
                Statistiques.appDidBecomeActive()
                Statistiques.screen(Statistiques.tabName(tab))
                model.resumeActiveTripIfNeeded()
                model.releaseIfIdle()
                model.guidance?.refreshNow()
                // Le profil se met à jour à chaque retour dans l'app (changements faits sur un autre appareil),
                // et les alertes du serveur sont relevées.
                Task {
                    await model.account.sync()
                    await model.account.relayAlerts()
                }
            } else if phase == .background {
                Statistiques.appDidEnterBackground()
                model.releaseIfIdle()
                if model.account.isSignedIn { AppDelegate.scheduleRefresh() }
            }
        }
        // Les onglets consultés (statistiques d'utilisation anonymes).
        .onChange(of: tab) { _, tab in Statistiques.screen(Statistiques.tabName(tab)) }
        .onAppear {
            if UIApplication.shared.applicationState == .active {
                Statistiques.appDidBecomeActive()
                Statistiques.screen(Statistiques.tabName(tab))
            }
            model.resumeActiveTripIfNeeded()
            if UIApplication.shared.applicationState != .background { model.releaseIfIdle() }
            model.account.checkAppleCredential()
            if model.account.isSignedIn { Task { await model.account.enableNotifications() } }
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
