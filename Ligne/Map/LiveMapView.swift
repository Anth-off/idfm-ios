import LigneCore
import SwiftUI

/// Onglet « Carte » : les métros, RER, trains, trams et bus de la zone affichée, qui avancent en direct.
/// Les positions sont estimées par le serveur de l'app d'après les heures de passage en temps réel
/// d'Île-de-France Mobilités (les véhicules ne transmettent pas leur GPS) ; l'app les fait avancer en douceur
/// entre deux réponses. Rien ne tourne hors de l'écran : ni requêtes, ni animation, ni localisation.
///
/// Avec Mapbox, la carte est en relief : bâtiments, arbres et véhicules en 3D, lumière du jour ou de la nuit selon
/// l'heure, et le temps qu'il fait (pluie, neige, brume). Touché, un véhicule ouvre sa fiche en bas de la carte,
/// qui le suit.
struct LiveMapView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.scenePhase) private var scenePhase
    @State private var store = LiveMapStore()
    @State private var onScreen = false
    @State private var selection: LiveMapSelection?
    /// La liste complète des arrêts du véhicule (bouton « Arrêts » de la fiche).
    @State private var stopsOf: LiveMapSelection?
    @State private var showsInfo = false
    @State private var cardHeight: CGFloat = 0
    @State private var weather: MapWeather?
    @AppStorage("liveMap.relief") private var relief = true
    @AppStorage("liveMap.light") private var light: LiveMapOptions.Light = .automatic
    @AppStorage("liveMap.weather") private var showsWeather = true

    private var active: Bool { onScreen && scenePhase == .active }
    private var showsUser: Bool { model.location.isAuthorized }
    private var usesMapbox: Bool { MapboxConfig.isAvailable }
    private var options: LiveMapOptions { LiveMapOptions(relief: relief, light: light, weather: showsWeather) }

    var body: some View {
        ZStack(alignment: .top) {
            // Jusqu'en bas de l'écran : la barre d'onglets flotte au-dessus de la carte (floutée), sans bande sombre.
            canvas
                .ignoresSafeArea(edges: [.top, .bottom])

            // L'heure et la batterie restent lisibles sur la carte de jour, claire (comme dans le guidage).
            LinearGradient(colors: [.black.opacity(0.45), .black.opacity(0)], startPoint: .top, endPoint: .bottom)
                .frame(height: 36)
                .ignoresSafeArea(edges: .top)
                .allowsHitTesting(false)

            header
        }
        .overlay(alignment: .bottom) { bottom }
        .background(Theme.background)
        .onAppear {
            store.configure(client: model.isDemo ? nil : model.vehicleClient)
            if VehicleFollow.shared.client == nil { VehicleFollow.shared.client = store.client }
            #if DEBUG
            if let shot = MapCaptureMode.shot { weather = shot.weather }
            #endif
            onScreen = true
            store.setActive(active, showsUser: showsUser)
            focusRequested()
        }
        // La Live Activity d'un véhicule suivi, touchée : la carte va sur lui et ouvre sa fiche.
        .onChange(of: model.mapFocus) { _, _ in focusRequested() }
        // Le véhicule de la fiche ouverte revient dans chaque réponse du serveur, même hors de la zone affichée.
        .onChange(of: selection?.id) { _, id in store.vehicleOpened(id) }
        .onDisappear {
            onScreen = false
            store.setActive(false, showsUser: false)
        }
        .onChange(of: scenePhase) { _, _ in
            store.setActive(active, showsUser: showsUser)
        }
        .task(id: active) {
            guard active else { return }
            await store.run()
        }
        // Le temps qu'il fait à Paris, toutes les 10 minutes tant que la carte est à l'écran.
        .task(id: active && usesMapbox && showsWeather) {
            guard active, usesMapbox, showsWeather, let client = store.client else { return }
            #if DEBUG
            if MapCaptureMode.isActive { return }
            #endif
            while !Task.isCancelled {
                if let fresh = try? await client.weather() { weather = fresh }
                try? await Task.sleep(nanoseconds: 600_000_000_000)
            }
        }
        .sheet(item: $stopsOf) { selected in
            LiveVehicleSheet(selection: selected, client: store.client, following: store.follow == .vehicle(selected.id)) {
                stopsOf = nil
                store.center(on: selected.id)
            }
            .statistiques("vehicule-arrets")
            .presentationDetents([.medium, .large])
            .presentationDragIndicator(.visible)
        }
    }

    // MARK: Carte

    /// À bord d'un trajet guidé, avec un vrai GPS : la ligne et la position de l'iPhone, lues à chaque image par la
    /// carte (le véhicule où l'on est les suit, au lieu de son estimation).
    private var onBoard: @MainActor () -> LiveOnBoard? {
        let model = model
        return {
            guard let session = model.guidance, session.progress.phase == .riding, !session.liveIsEstimated,
                  let position = session.livePosition,
                  let line = CrowdCorrection.lineCode(session.progress.leg?.line?.id) else { return nil }
            return LiveOnBoard(line: line, position: position)
        }
    }

    @ViewBuilder
    private var canvas: some View {
        if usesMapbox {
            LiveMapboxCanvas(store: store, generation: store.generation, active: active, showsUser: active && showsUser,
                             selectedID: selection?.id, initialCenter: model.location.coordinate, options: options,
                             weather: showsWeather ? weather : nil,
                             bottomInset: selection == nil ? 0 : cardHeight + 24,
                             onSelect: select, onBoard: onBoard)
        } else {
            LiveMapCanvas(store: store, generation: store.generation, active: active, showsUser: active && showsUser,
                          selectedID: selection?.id, initialCenter: model.location.coordinate) { selected in
                select(selected)
            }
        }
    }

    private func select(_ selected: LiveMapSelection?) {
        guard selected != selection else { return }
        withAnimation(.spring(response: 0.38, dampingFraction: 0.86)) { selection = selected }
    }

    /// Le véhicule demandé par la Live Activity : pris en charge une fois (la carte s'en occupe ensuite).
    private func focusRequested() {
        guard onScreen, let id = model.mapFocus else { return }
        model.mapFocus = nil
        store.focus(on: id)
    }

    // MARK: Bas de l'écran : boutons et fiche du véhicule

    private var bottom: some View {
        VStack(alignment: .trailing, spacing: 10) {
            VStack(spacing: 10) {
                if usesMapbox { optionsMenu }
                if showsUser { locationButton }
            }
            if let selection {
                let follow = VehicleFollow.shared
                let followed = follow.isFollowing(selection.id)
                LiveVehicleCard(selection: selection, client: store.client,
                                following: store.follow == .vehicle(selection.id),
                                liveActivityOn: followed,
                                followNotice: follow.notice,
                                onCenter: { store.center(on: selection.id) },
                                onStops: { stopsOf = selection },
                                onClose: { select(nil) },
                                onLiveActivity: followed || (follow.canFollow && store.response.follow == true)
                                    ? { detail in follow.toggle(selection, detail: detail) }
                                    : nil)
                    .id(selection.id)
                    .statistiques("vehicule")
                    .onGeometryChange(for: CGFloat.self) { proxy in
                        proxy.size.height
                    } action: { height in
                        cardHeight = height
                    }
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .frame(maxWidth: .infinity, alignment: .trailing)
        .padding(.horizontal, 12)
        .padding(.bottom, 12)
    }

    /// Relief, lumière et météo de la carte.
    private var optionsMenu: some View {
        Menu {
            Toggle(isOn: $relief.animation()) {
                Label(String(localized: "Relief 3D"), systemImage: "building.2")
            }
            Toggle(isOn: $showsWeather) {
                Label(String(localized: "Météo en direct"), systemImage: "cloud.sun.rain")
            }
            Picker(selection: $light) {
                ForEach(LiveMapOptions.Light.allCases) { option in
                    Label(option.title, systemImage: option.symbol).tag(option)
                }
            } label: {
                Label(String(localized: "Lumière"), systemImage: light.symbol)
            }
            .pickerStyle(.menu)
        } label: {
            roundIcon(relief ? "view.3d" : "map", tint: Theme.text)
        }
        .accessibilityLabel(String(localized: "Réglages de la carte"))
    }

    /// Suivre ma position : la carte vous suit ensuite d'elle-même (flèche pleine) jusqu'à ce qu'on la fasse glisser.
    private var locationButton: some View {
        let following = store.follow == .user
        return Button {
            store.centerOnUser()
        } label: {
            roundIcon(following ? "location.fill" : "location", tint: following ? Theme.position : Theme.text)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(following ? String(localized: "La carte suit votre position") : String(localized: "Suivre ma position"))
    }

    private func roundIcon(_ symbol: String, tint: Color) -> some View {
        Image(systemName: symbol)
            .font(.system(size: 17, weight: .semibold))
            .foregroundStyle(tint)
            .frame(width: 46, height: 46)
            .background(.ultraThinMaterial, in: Circle())
            .background(Theme.surface.opacity(0.7), in: Circle())
            .overlay(Circle().stroke(Theme.stroke, lineWidth: 1))
            .shadow(color: .black.opacity(0.4), radius: 8, y: 3)
    }

    // MARK: En-tête : modes et état

    private var header: some View {
        VStack(alignment: .leading, spacing: 8) {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(LiveMapFilter.allCases) { filter in
                        chip(filter)
                    }
                }
                .padding(.horizontal, 16)
            }
            status
                .padding(.horizontal, 16)
            if showsInfo {
                Text("Positions estimées d'après les horaires en temps réel d'Île-de-France Mobilités, relus chaque minute en journée, et recalées quand un voyageur à bord partage la sienne : les véhicules ne transmettent pas leur position GPS. Touchez un véhicule pour voir ses prochains arrêts.")
                    .font(.system(size: 13))
                    .foregroundStyle(Theme.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(12)
                    .background(Theme.surface.opacity(0.96), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).stroke(Theme.stroke, lineWidth: 1))
                    .padding(.horizontal, 16)
                    .transition(.opacity.combined(with: .move(edge: .top)))
                    .onTapGesture { withAnimation(.easeOut(duration: 0.2)) { showsInfo = false } }
            }
        }
        .padding(.top, 6)
    }

    private func chip(_ filter: LiveMapFilter) -> some View {
        let on = store.selected.contains(filter.rawValue)
        return Button {
            store.toggle(filter)
        } label: {
            HStack(spacing: 5) {
                Image(systemName: filter.symbol)
                    .font(.system(size: 12, weight: .bold))
                Text(filter.title)
                    .font(.system(size: 13, weight: .semibold))
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .foregroundStyle(on ? Theme.background : Theme.textSecondary)
            .background(on ? Theme.text : Theme.surface.opacity(0.96), in: Capsule())
            .overlay(Capsule().stroke(on ? Color.clear : Theme.stroke, lineWidth: 1))
            .shadow(color: .black.opacity(0.35), radius: 6, y: 2)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(filter == .rer ? String(localized: "RER et trains") : filter.title)
        .accessibilityAddTraits(on ? .isSelected : [])
    }

    private var status: some View {
        Button {
            if case .failed = store.status {
                store.retry()
            } else {
                withAnimation(.easeOut(duration: 0.2)) { showsInfo.toggle() }
            }
        } label: {
            HStack(spacing: 8) {
                statusIcon
                Text(statusText)
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(Theme.textSecondary)
                    .lineLimit(2)
                    .multilineTextAlignment(.leading)
                if let weather, usesMapbox, showsWeather, let temperature = weather.temperature {
                    Text(verbatim: "· \(Int(temperature.rounded()))°")
                        .font(.system(size: 12, weight: .semibold).monospacedDigit())
                        .foregroundStyle(Theme.muted)
                        .accessibilityLabel(String(localized: "\(Int(temperature.rounded())) degrés à Paris"))
                }
                Image(systemName: statusAccessory)
                    .font(.system(size: 11, weight: .bold))
                    .foregroundStyle(Theme.faint)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 7)
            .background(Theme.surface.opacity(0.96), in: Capsule())
            .overlay(Capsule().stroke(Theme.stroke, lineWidth: 1))
            .shadow(color: .black.opacity(0.35), radius: 6, y: 2)
        }
        .buttonStyle(.plain)
        .accessibilityHint(statusAccessory == "arrow.clockwise" ? String(localized: "Réessayer") : String(localized: "Explication des positions"))
    }

    @ViewBuilder
    private var statusIcon: some View {
        switch store.status {
        case .loading:
            ProgressView().controlSize(.mini).tint(Theme.muted)
        case .failed, .unavailable:
            Image(systemName: "exclamationmark.triangle")
                .font(.system(size: 11))
                .foregroundStyle(Theme.warning)
        case .live where store.response.lateMinutes != nil:
            Image(systemName: "exclamationmark.triangle")
                .font(.system(size: 11))
                .foregroundStyle(Theme.warning)
        case .live, .idle:
            LiveDot(size: 7)
        }
    }

    private var statusAccessory: String {
        if case .failed = store.status { return "arrow.clockwise" }
        return showsInfo ? "chevron.up" : "info.circle"
    }

    private var statusText: String {
        switch store.status {
        case .unavailable:
            return model.isDemo ? String(localized: "Carte en temps réel indisponible en mode démo") : String(localized: "Carte en temps réel bientôt disponible")
        case .failed(let message):
            return message
        case .loading:
            return String(localized: "Chargement des véhicules…")
        case .idle:
            if store.selected.isEmpty { return String(localized: "Choisissez au moins un mode de transport") }
            if store.busesNeedZoom { return String(localized: "Zoomez pour voir les bus") }
            return String(localized: "Positions estimées en direct")
        case .live(let count, let truncated):
            // PRIM ne répond plus au serveur depuis quelques minutes : le dire, plutôt qu'une carte qui se vide sans raison.
            if let late = store.response.lateMinutes {
                return count == 0 ? String(localized: "Temps réel momentanément indisponible") : String(localized: "\(count) en circulation · données d'il y a \(late) min")
            }
            if store.busesNeedZoom { return count == 0 ? String(localized: "Zoomez pour voir les bus") : String(localized: "\(count) en circulation · zoomez pour voir les bus") }
            if truncated { return String(localized: "\(count) en circulation · zoomez pour tout voir") }
            if count == 0 { return String(localized: "Aucun véhicule en circulation ici pour l'instant") }
            let real = store.response.vehicles.filter { $0.observed != nil }.count
            if real > 0 { return String(localized: "\(count) en circulation · \(real) position\(real > 1 ? "s" : "") réelle\(real > 1 ? "s" : "")") }
            return String(localized: "\(count) en circulation · positions estimées")
        }
    }
}
