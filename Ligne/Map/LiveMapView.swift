import LigneCore
import SwiftUI

/// Onglet « Carte » : les métros, RER, trains, trams et bus de la zone affichée, qui avancent en direct.
/// Les positions sont estimées par le serveur de l'app d'après les heures de passage en temps réel
/// d'Île-de-France Mobilités (les véhicules ne transmettent pas leur GPS) ; l'app les fait avancer en douceur
/// entre deux réponses. Rien ne tourne hors de l'écran : ni requêtes, ni animation, ni localisation.
struct LiveMapView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.scenePhase) private var scenePhase
    @State private var store = LiveMapStore()
    @State private var onScreen = false
    @State private var selection: LiveMapSelection?
    @State private var showsInfo = false

    private var active: Bool { onScreen && scenePhase == .active }
    private var showsUser: Bool { model.location.isAuthorized }

    var body: some View {
        ZStack(alignment: .top) {
            LiveMapCanvas(store: store, generation: store.generation, active: active, showsUser: active && showsUser,
                          selectedID: selection?.id, initialCenter: model.location.coordinate) { selected in
                selection = selected
            }
            .ignoresSafeArea(edges: .top)

            header
        }
        .overlay(alignment: .bottomTrailing) { buttons }
        .background(Theme.background)
        .onAppear {
            store.configure(client: model.isDemo ? nil : model.vehicleClient)
            onScreen = true
            store.setActive(active, showsUser: showsUser)
        }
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
        .sheet(item: $selection) { selected in
            LiveVehicleSheet(selection: selected, client: store.client, following: store.follow == .vehicle(selected.id)) {
                store.center(on: selected.id)
            }
            .statistiques("vehicule")
            .presentationDetents([.fraction(0.45), .large])
            .presentationBackgroundInteraction(.enabled(upThrough: .fraction(0.45)))
            .presentationDragIndicator(.visible)
        }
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
                Text("Positions estimées d'après les horaires en temps réel d'Île-de-France Mobilités, recalculées toutes les 90 secondes : les véhicules ne transmettent pas leur position GPS. Touchez un véhicule pour voir ses prochains arrêts.")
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
            Image(systemName: "exclamationmark.triangle.fill")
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
            if store.busesNeedZoom { return count == 0 ? String(localized: "Zoomez pour voir les bus") : String(localized: "\(count) en circulation · zoomez pour voir les bus") }
            if truncated { return String(localized: "\(count) en circulation · zoomez pour tout voir") }
            if count == 0 { return String(localized: "Aucun véhicule en circulation ici pour l'instant") }
            let real = store.response.vehicles.filter { $0.observed != nil }.count
            if real > 0 { return String(localized: "\(count) en circulation · \(real) position\(real > 1 ? "s" : "") réelle\(real > 1 ? "s" : "")") }
            return String(localized: "\(count) en circulation · positions estimées")
        }
    }

    // MARK: Boutons

    /// Suivre ma position : la carte vous suit ensuite d'elle-même (flèche pleine) jusqu'à ce qu'on la fasse glisser.
    @ViewBuilder
    private var buttons: some View {
        if showsUser {
            let following = store.follow == .user
            Button {
                store.centerOnUser()
            } label: {
                Image(systemName: following ? "location.fill" : "location")
                    .font(.system(size: 17, weight: .semibold))
                    .foregroundStyle(following ? Theme.position : Theme.text)
                    .frame(width: 46, height: 46)
                    .background(Theme.surface.opacity(0.96), in: Circle())
                    .overlay(Circle().stroke(Theme.stroke, lineWidth: 1))
                    .shadow(color: .black.opacity(0.4), radius: 8, y: 3)
            }
            .buttonStyle(.plain)
            .padding(16)
            .accessibilityLabel(following ? String(localized: "La carte suit votre position") : String(localized: "Suivre ma position"))
        }
    }
}
