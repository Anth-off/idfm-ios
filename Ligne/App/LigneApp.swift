import LigneCore
import SwiftUI
import UIKit

@main
struct LigneApp: App {
    @UIApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @State private var model: AppModel

    init() {
        #if DEBUG && targetEnvironment(simulator)
        PassSimulator.start()
        #endif
        #if DEBUG
        // Contrôle de la localisation au simulateur (CI) : avant toute carte.
        AuditLocalisation.start()
        #endif
        // La carte en relief (Mapbox) ne suit la position que l'onglet Carte à l'écran, jamais en arrière-plan.
        GardeLocalisation.install()
        // Les textes de LigneCore dans la langue de l'app (français, français fun, anglais, espagnol, allemand ou
        // italien), avant tout le reste.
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
                .modifier(FunFrenchLocale())
                .preferredColorScheme(.dark)
        }
    }
}

/// Français fun : les textes de SwiftUI (Text, Button, Label…) choisissent leur traduction d'après la langue de
/// l'environnement (vérifié par une sonde en CI). On leur donne fr-AQ, celle que String(localized:) prend déjà au
/// lancement, pour que tout l'écran parle fun. Dans les autres langues, rien ne change.
private struct FunFrenchLocale: ViewModifier {
    @ViewBuilder func body(content: Content) -> some View {
        if L10n.isFun {
            content.environment(\.locale, Locale(identifier: L10n.funIdentifier))
        } else {
            content
        }
    }
}

struct RootView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.scenePhase) private var scenePhase
    @AppStorage(WelcomeView.seenKey) private var welcomeSeen = false
    @AppStorage(WhatsNewView.seenKey) private var whatsNewSeen = ""
    @AppStorage(PassColor.key) private var passColor = PassColor.blue
    @State private var tab = ScreenshotMode.initialTab
    @State private var update = AppUpdate()
    @State private var shownSheet: StartSheet?

    /// Les fenêtres de démarrage, une à la fois.
    private enum StartSheet: String, Identifiable {
        case welcome, whatsNew, update
        var id: String { rawValue }
    }

    /// Dans l'ordre : la présentation (premier lancement), les nouveautés (après une mise à jour), puis une nouvelle
    /// version sur l'App Store. Jamais pendant un trajet guidé : elles attendent l'arrivée.
    private var startSheet: StartSheet? {
        guard model.guidance == nil else { return nil }
        if !welcomeSeen { return .welcome }
        if WhatsNewView.isPending(welcomeSeen: welcomeSeen, seenVersion: whatsNewSeen) { return .whatsNew }
        if update.available != nil { return .update }
        return nil
    }

    /// Le véhicule suivi sur l'écran verrouillé : sa Live Activity est reprise, et le serveur reçoit de nouveau son jeton.
    private func resumeVehicleFollow() {
        VehicleFollow.shared.client = model.isDemo ? nil : model.vehicleClient
        VehicleFollow.shared.resume()
    }

    /// Une fenêtre fermée d'un glissement compte comme lue (nouveautés) ou reportée (mise à jour).
    private func finish(_ sheet: StartSheet) {
        switch sheet {
        case .welcome:
            welcomeSeen = true
            // Première installation : les nouveautés de cette version ne sont pas des nouveautés.
            whatsNewSeen = WhatsNewView.version
        case .whatsNew:
            whatsNewSeen = WhatsNewView.version
        case .update:
            update.snooze()
        }
    }

    /// Icône d'onglet (Heroicons) : au trait fin, pleine pour l'onglet ouvert, comme les meilleures apps.
    private func tabLabel(_ title: LocalizedStringKey, icon: String, tag: Int) -> some View {
        Label {
            Text(title)
        } icon: {
            Image(tab == tag ? "onglet-\(icon)-actif" : "onglet-\(icon)")
        }
    }

    var body: some View {
        TabView(selection: $tab) {
            HomeView()
                .guidanceMiniBar()
                .tint(Theme.text)
                .tabItem { tabLabel("Trajet", icon: "trajet", tag: 0) }
                .tag(0)
                .toolbarBackground(Theme.background, for: .tabBar)
                .toolbarBackground(.visible, for: .tabBar)

            // Les véhicules en direct sur la carte, qui passe sous la barre d'onglets (floutée par-dessus) au lieu de
            // s'arrêter net au-dessus d'une bande sombre.
            LiveMapView()
                .guidanceMiniBar()
                .tint(Theme.text)
                .tabItem { tabLabel("Carte", icon: "carte", tag: 4) }
                .tag(4)
                .toolbarBackground(.ultraThinMaterial, for: .tabBar)
                .toolbarBackground(.visible, for: .tabBar)

            NavigationStack { HistoryView() }
                .guidanceMiniBar()
                .tint(Theme.text)
                .tabItem { tabLabel("Mes trajets", icon: "mes-trajets", tag: 1) }
                .tag(1)
                .toolbarBackground(Theme.background, for: .tabBar)
                .toolbarBackground(.visible, for: .tabBar)

            NavigationStack { TrafficView() }
                .guidanceMiniBar()
                .tint(Theme.text)
                .tabItem { tabLabel("Trafic", icon: "trafic", tag: 2) }
                .tag(2)
                .badge(model.worstStatuses.count)
                .toolbarBackground(Theme.background, for: .tabBar)
                .toolbarBackground(.visible, for: .tabBar)

            NavigationStack { SettingsView() }
                .guidanceMiniBar()
                .tint(Theme.text)
                .tabItem { tabLabel("Réglages", icon: "reglages", tag: 3) }
                .tag(3)
                .toolbarBackground(Theme.background, for: .tabBar)
                .toolbarBackground(.visible, for: .tabBar)
        }
        // L'onglet choisi, en bleu (celui de la mascotte et de votre position) : lisible sur la barre sombre comme sur
        // le verre clair au-dessus de la carte de jour, où le blanc disparaissait. Le contenu des onglets garde le
        // blanc.
        .tint(model.networkPass.unlocked ? passColor.accent : Theme.position)
        .task { await model.networkPass.observe() }
        .task(id: scenePhase) {
            if scenePhase == .active { await model.networkPass.refresh() }
        }
        .task(id: model.networkPass.nextCheck) {
            guard let next = model.networkPass.nextCheck else { return }
            do {
                try await Task.sleep(for: .seconds(max(0, next.timeIntervalSinceNow)))
                await model.networkPass.refresh()
            } catch { return }
        }
        // Changer d'onglet, c'est changer de page : une vibration légère.
        .haptic(.page, trigger: tab)
        // Le réseau revient : ce qui avait échoué faute de réseau repart tout seul.
        .onChange(of: Connectivity.shared.reconnections) { _, _ in model.networkCameBack() }
        #if DEBUG
        // Galerie de la mascotte et des écrans vides, photographiée par la CI.
        .overlay {
            if let page = Galerie.page { GalerieView(page: page).tint(Theme.text) }
        }
        #endif
        // Plan B ouvert depuis une notification : l'onglet Trajet.
        .onChange(of: model.resultsRequest) { _, _ in
            model.minimizeGuidance()
            tab = 0
        }
        // Guidage en plein écran ; la croix le réduit sans arrêter le trajet.
        .fullScreenCover(isPresented: Binding(
            get: { model.guidance != nil && model.isGuidanceExpanded },
            set: { presented in if !presented { model.minimizeGuidance() } }
        )) {
            if let session = model.guidance {
                GuidanceView(session: session)
                    .tint(Theme.text)
                    .statistiques("guidage")
                    .id(session.id)
                    .environment(model)
            }
        }
        // Toucher la Live Activity ou la Dynamic Island ramène au guidage.
        .onOpenURL { url in
            guard url.scheme == "ligne" else { return }
            if url.host == "guidance" { model.expandGuidance() }
            // La Live Activity d'un véhicule suivi : la carte, sur ce véhicule.
            if url.host == "carte" {
                let id = URLComponents(url: url, resolvingAgainstBaseURL: false)?
                    .queryItems?.first { $0.name == "vehicule" }?.value
                model.minimizeGuidance()
                tab = 4
                if let id, !id.isEmpty { model.mapFocus = id }
            }
        }
        // De retour à l'écran après l'arrière-plan : position, temps réel et carte à jour tout de suite.
        .onChange(of: scenePhase) { _, phase in
            GardeLocalisation.setMapVisible(tab == 4 && phase == .active)
            if phase == .active {
                Task { await update.check() }
                Statistiques.appDidBecomeActive()
                Statistiques.screen(Statistiques.tabName(tab))
                model.resumeActiveTripIfNeeded()
                model.releaseIfIdle()
                model.guidance?.refreshNow()
                resumeVehicleFollow()
                #if OUTILS || DEBUG
                // Enregistreur de trajets (version de test) : ce qui n'a pas pu partir repart.
                RecordingStore.shared.upload()
                #endif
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
        .onChange(of: tab) { _, tab in
            #if DEBUG
            // D'abord l'onglet, puis la reprise (ou la pause) de la carte par le garde-fou : le relevé les voit dans
            // cet ordre, sinon la reprise semble arriver encore sur l'onglet précédent.
            AuditLocalisation.note("onglet \(Statistiques.tabName(tab))")
            #endif
            GardeLocalisation.setMapVisible(tab == 4 && scenePhase == .active)
            Statistiques.screen(Statistiques.tabName(tab))
        }
        .onAppear {
            GardeLocalisation.setMapVisible(tab == 4 && UIApplication.shared.applicationState == .active)
            if UIApplication.shared.applicationState == .active {
                Statistiques.appDidBecomeActive()
                Statistiques.screen(Statistiques.tabName(tab))
            }
            model.resumeActiveTripIfNeeded()
            if UIApplication.shared.applicationState != .background {
                model.releaseIfIdle()
                resumeVehicleFollow()
            }
            model.account.checkAppleCredential()
            if model.account.isSignedIn { Task { await model.account.enableNotifications() } }
        }
        // Premier lancement : la présentation, puis la demande de localisation. Après une mise à jour : les nouveautés.
        // Version App Store dépassée : la fenêtre de mise à jour.
        .sheet(item: Binding(
            get: { shownSheet },
            set: { sheet in
                if sheet == nil, let current = shownSheet { finish(current) }
                shownSheet = sheet
            }
        )) { sheet in
            Group {
                switch sheet {
                case .welcome:
                    WelcomeView {
                        finish(.welcome)
                        model.location.requestAccess()
                    }
                    .interactiveDismissDisabled()
                case .whatsNew:
                    WhatsNewView { finish(.whatsNew) }
                case .update:
                    if let listing = update.available {
                        UpdateAvailableView(listing: listing, onUpdate: { update.openStore() }, onLater: { update.snooze() })
                    }
                }
            }
            .tint(Theme.text)
        }
        .onAppear { shownSheet = startSheet }
        .onChange(of: startSheet) { _, next in shownSheet = next }
        .task { await update.check() }
    }
}
