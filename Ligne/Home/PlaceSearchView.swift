import LigneCore
import SwiftUI

private struct FavoriteEntry: Identifiable {
    let name: String
    let icon: String
    let place: Place
    var id: String { name }
}

/// Recherche d'une gare, d'une adresse ou d'un lieu (API « places » de PRIM).
struct PlaceSearchView: View {
    let field: PlaceField
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var query = ""
    @State private var results: [Place] = []
    @State private var state: LoadState = .idle
    @FocusState private var focused: Bool

    var body: some View {
        NavigationStack {
            List {
                if query.trimmingCharacters(in: .whitespaces).count < 2 {
                    suggestions
                } else {
                    resultRows
                }
            }
            .listStyle(.plain)
            .scrollContentBackground(.hidden)
            .background(Theme.background)
            .safeAreaInset(edge: .top) { searchField }
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbarBackground(Theme.background, for: .navigationBar)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Fermer") { dismiss() }
                }
            }
            .task(id: query) { await search() }
            .onAppear { focused = true }
        }
    }

    private var title: String {
        switch field {
        case .origin: return "Départ"
        case .destination: return "Destination"
        case .home: return "Adresse de la maison"
        case .work: return "Adresse du travail"
        }
    }

    private var searchField: some View {
        HStack(spacing: 10) {
            Image(systemName: "magnifyingglass").foregroundStyle(Theme.muted)
            TextField("Gare, adresse, lieu…", text: $query)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .submitLabel(.search)
                .focused($focused)
                .foregroundStyle(Theme.text)
            if state.isLoading {
                ProgressView().controlSize(.small).tint(Theme.muted)
            } else if !query.isEmpty {
                Button { query = "" } label: {
                    Image(systemName: "xmark.circle.fill").foregroundStyle(Theme.faint)
                }
                .accessibilityLabel("Effacer")
            }
        }
        .padding(.horizontal, 14)
        .frame(height: 48)
        .background(Theme.surface, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
        .background(Theme.background)
    }

    @ViewBuilder
    private var suggestions: some View {
        if field == .origin {
            row(icon: "location.fill", title: "Ma position", subtitle: model.location.isDenied ? "Localisation désactivée dans Réglages" : nil) {
                model.origin = nil
                model.location.requestAccess()
                dismiss()
            }
        }
        let favorites = [
            model.home.map { FavoriteEntry(name: "Maison", icon: "house.fill", place: $0) },
            model.work.map { FavoriteEntry(name: "Travail", icon: "briefcase.fill", place: $0) },
        ].compactMap { $0 }
        if !favorites.isEmpty && (field == .origin || field == .destination) {
            Section("Favoris") {
                ForEach(favorites) { entry in
                    row(icon: entry.icon, title: entry.name, subtitle: entry.place.label) { choose(entry.place) }
                }
            }
        }
        if !model.recents.isEmpty {
            Section("Récents") {
                ForEach(model.recents) { place in
                    row(icon: PlaceIcon.name(for: place.kind), title: place.name, subtitle: place.label == place.name ? nil : place.label) { choose(place) }
                }
            }
        }
        if model.isDemo {
            Text("Mode démo : essayez « Défense », « Oberkampf » ou « Châtelet ».")
                .font(.system(size: 13))
                .foregroundStyle(Theme.warning)
                .listRowBackground(Color.clear)
        }
    }

    @ViewBuilder
    private var resultRows: some View {
        if let message = state.errorMessage {
            Text(message)
                .font(.system(size: 14))
                .foregroundStyle(Theme.muted)
                .listRowBackground(Color.clear)
        } else if results.isEmpty && state == .loaded {
            Text("Aucun résultat pour « \(query) ».")
                .font(.system(size: 14))
                .foregroundStyle(Theme.muted)
                .listRowBackground(Color.clear)
        }
        ForEach(results) { place in
            row(icon: PlaceIcon.name(for: place.kind), title: place.name, subtitle: place.label == place.name ? nil : place.label) { choose(place) }
        }
    }

    private func row(icon: String, title: String, subtitle: String?, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 14) {
                Image(systemName: icon)
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(Theme.text)
                    .frame(width: 34, height: 34)
                    .background(Theme.chip, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                VStack(alignment: .leading, spacing: 2) {
                    Text(title)
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(Theme.text)
                    if let subtitle {
                        Text(subtitle)
                            .font(.system(size: 13))
                            .foregroundStyle(Theme.muted)
                            .lineLimit(1)
                    }
                }
                Spacer(minLength: 0)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .listRowBackground(Theme.background)
        .listRowSeparatorTint(Theme.divider)
    }

    private func choose(_ place: Place) {
        switch field {
        case .origin: model.origin = place
        case .destination: model.destination = place
        case .home: model.home = place
        case .work: model.work = place
        }
        model.remember(place)
        dismiss()
    }

    private func search() async {
        let text = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard text.count >= 2 else {
            results = []
            state = .idle
            return
        }
        // Petite pause pour ne pas appeler PRIM à chaque lettre (le quota est limité).
        try? await Task.sleep(nanoseconds: 350_000_000)
        guard !Task.isCancelled else { return }
        state = .loading
        do {
            let found = try await model.service.places(matching: text, near: model.location.coordinate)
            guard !Task.isCancelled else { return }
            results = found
            state = .loaded
        } catch {
            guard !Task.isCancelled else { return }
            state = .failed(error.localizedDescription)
        }
    }
}
