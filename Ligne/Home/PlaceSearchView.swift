import LigneCore
import SwiftUI

private struct FavoriteEntry: Identifiable {
    let name: String
    let icon: String
    let place: Place
    var id: String { "\(name)|\(place.id)" }
}

/// Un lieu autour duquel chercher (destination, maison…), et son nom court.
private struct AreaEntry: Identifiable {
    let name: String
    let place: Place
    var id: String { place.id }
}

/// Recherche d'une gare, d'une adresse ou d'un lieu, comme dans une app de cartes : gares et arrêts
/// (PRIM), commerces, centres commerciaux, restaurants, pharmacies… (Plans d'Apple), adresses.
/// Une enseigne ou une catégorie (« Monoprix », « centre commercial ») donne d'abord les plus proches :
/// de vous, ou de l'endroit où vous voulez aller (« Autour de »).
struct PlaceSearchView: View {
    let field: PlaceField
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var query = ""
    @State private var results = PlaceResults()
    @State private var state: LoadState = .idle
    /// Autour de quoi chercher : vous (nil) ou un autre lieu.
    @State private var area: Place?
    /// On cherche l'endroit autour duquel chercher (le champ sert alors à le trouver).
    @State private var pickingArea = false
    @State private var areaQuery = ""
    @State private var showMapPicker = false
    @FocusState private var focused: Bool

    /// Recherches toutes prêtes, autour de vous ou du lieu choisi.
    private static let categories: [(title: String, icon: String, query: String)] = [
        (String(localized: "Centres commerciaux"), "bag", String(localized: "centre commercial")),
        (String(localized: "Supermarchés"), "cart", String(localized: "supermarché")),
        (String(localized: "Pharmacies"), "cross.case", String(localized: "pharmacie")),
        (String(localized: "Restaurants"), "fork.knife", String(localized: "restaurant")),
        (String(localized: "Cafés"), "cup.and.saucer", String(localized: "café")),
        (String(localized: "Boulangeries"), "basket", String(localized: "boulangerie")),
        (String(localized: "Hôpitaux"), "cross", String(localized: "hôpital")),
        (String(localized: "Parcs"), "tree", String(localized: "parc")),
        (String(localized: "Musées"), "building.columns", String(localized: "musée")),
        (String(localized: "Cinémas"), "film", String(localized: "cinéma")),
        (String(localized: "Hôtels"), "bed.double", String(localized: "hôtel")),
        (String(localized: "Salles de sport"), "dumbbell", String(localized: "salle de sport")),
    ]

    var body: some View {
        NavigationStack {
            List {
                if currentText.count < 2 {
                    if pickingArea { areaHint } else { suggestions }
                } else {
                    resultRows
                }
            }
            .listStyle(.plain)
            .scrollContentBackground(.hidden)
            .scrollDismissesKeyboard(.interactively)
            .background(Theme.background)
            .safeAreaInset(edge: .top) {
                VStack(spacing: 0) {
                    searchField
                    if !pickingArea { areaBar }
                }
                .background(Theme.background)
            }
            .navigationTitle(pickingArea ? String(localized: "Autour de…") : title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbarBackground(Theme.background, for: .navigationBar)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    if pickingArea {
                        Button("Annuler") { closeAreaPicker() }
                    } else {
                        Button("Fermer") { dismiss() }
                    }
                }
            }
            .task(id: searchKey) { await search() }
            .navigationDestination(isPresented: $showMapPicker) {
                MapPlacePicker(start: reference) { place in
                    showMapPicker = false
                    if pickingArea { chooseArea(place) } else { choose(place) }
                }
            }
            .onAppear { focused = true }
        }
    }

    private var title: String {
        switch field {
        case .origin: return String(localized: "Départ")
        case .destination: return String(localized: "Destination")
        case .home: return String(localized: "Adresse de la maison")
        case .work: return String(localized: "Adresse du travail")
        case .favorite: return String(localized: "Nouveau lieu favori")
        }
    }

    private var currentText: String {
        (pickingArea ? areaQuery : query).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var searchKey: String {
        "\(pickingArea)|\(currentText)|\(area?.id ?? "moi")"
    }

    /// Le point d'où se comptent les distances : le lieu choisi, sinon vous.
    private var reference: Coordinate? {
        // Sous terre, pas de GPS : la position approximative (Wi-Fi, antennes) suffit pour classer.
        let here = model.location.coordinate ?? model.location.approximateCoordinate
        return pickingArea ? here : (area?.coordinate ?? here)
    }

    // MARK: Champ et « Autour de »

    private var searchField: some View {
        HStack(spacing: 10) {
            Image(systemName: pickingArea ? "scope" : "magnifyingglass").foregroundStyle(Theme.muted)
            TextField(pickingArea ? String(localized: "Ville, gare, adresse…") : String(localized: "Lieu, commerce, adresse, gare…"),
                      text: pickingArea ? $areaQuery : $query)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .submitLabel(.search)
                .focused($focused)
                .foregroundStyle(Theme.text)
                .id(pickingArea)
            if state.isLoading {
                ProgressView().controlSize(.small).tint(Theme.muted)
            } else if !(pickingArea ? areaQuery : query).isEmpty {
                Button {
                    if pickingArea { areaQuery = "" } else { query = "" }
                } label: {
                    Image(systemName: "xmark.circle").foregroundStyle(Theme.faint)
                }
                .accessibilityLabel("Effacer")
            }
        }
        .padding(.horizontal, 14)
        .frame(height: 48)
        .background(Theme.surface, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
    }

    /// Les lieux autour desquels on peut chercher : destination, départ, maison, travail.
    private var suggestedAreas: [AreaEntry] {
        var list: [AreaEntry] = []
        if let destination = model.destination {
            list.append(AreaEntry(name: field == .destination ? String(localized: "Destination actuelle") : LigneFormat.shortName(destination.name), place: destination))
        }
        if let origin = model.origin, origin.kind != .currentLocation {
            list.append(AreaEntry(name: LigneFormat.shortName(origin.name), place: origin))
        }
        if let home = model.home { list.append(AreaEntry(name: String(localized: "Maison"), place: home)) }
        if let work = model.work { list.append(AreaEntry(name: String(localized: "Travail"), place: work)) }
        var seen = Set<String>()
        return list.filter { $0.place.coordinate != nil && seen.insert($0.id).inserted }
    }

    private var areaBar: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                Text("Autour de")
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(Theme.muted)
                areaChip(String(localized: "Moi"), icon: "location", selected: area == nil) { area = nil }
                ForEach(suggestedAreas) { entry in
                    areaChip(entry.name, icon: PlaceIcon.name(for: entry.place), selected: area?.id == entry.place.id) {
                        area = entry.place
                    }
                }
                if let area, !suggestedAreas.contains(where: { $0.place.id == area.id }) {
                    areaChip(LigneFormat.shortName(area.name), icon: "mappin", selected: true) {}
                }
                areaChip(String(localized: "Ailleurs…"), icon: "scope", selected: false) {
                    areaQuery = ""
                    pickingArea = true
                    // Le champ est recréé pour cette recherche : le clavier revient juste après.
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { focused = true }
                }
            }
            .padding(.horizontal, 16)
            .padding(.bottom, 8)
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Chercher autour de")
    }

    private func areaChip(_ title: String, icon: String, selected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 5) {
                Image(systemName: icon).font(.system(size: 11, weight: .bold))
                Text(title).font(.system(size: 13, weight: .semibold)).lineLimit(1)
            }
            .foregroundStyle(selected ? Theme.background : Theme.text)
            .padding(.horizontal, 11)
            .frame(height: 32)
            .background(selected ? Theme.text : Theme.chip, in: Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private func closeAreaPicker() {
        pickingArea = false
        areaQuery = ""
    }

    // MARK: Avant de taper

    @ViewBuilder
    private var suggestions: some View {
        if field == .origin {
            row(icon: "location", title: String(localized: "Ma position"), subtitle: model.location.isDenied ? String(localized: "Localisation désactivée dans Réglages") : nil) {
                model.origin = nil
                model.location.requestAccess()
                dismiss()
            }
        }
        if !model.isDemo {
            row(icon: "map", title: String(localized: "Choisir sur la carte"), subtitle: String(localized: "Commerces, monuments, adresses…")) { showMapPicker = true }
        }
        if !model.isDemo && (field == .origin || field == .destination) {
            Section {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(Self.categories, id: \.query) { category in
                            Button { query = category.query } label: {
                                Label(category.title, systemImage: category.icon)
                                    .font(.system(size: 13, weight: .semibold))
                                    .foregroundStyle(Theme.text)
                                    .padding(.horizontal, 12)
                                    .frame(height: 36)
                                    .background(Theme.surface, in: Capsule())
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(.horizontal, 16)
                }
                .listRowInsets(EdgeInsets(top: 4, leading: 0, bottom: 8, trailing: 0))
                .listRowBackground(Theme.background)
                .listRowSeparator(.hidden)
            } header: {
                Text(area.map { String(localized: "À proximité de \(LigneFormat.shortName($0.name))") } ?? String(localized: "À proximité"))
            }
        }
        let favorites = [
            model.home.map { FavoriteEntry(name: String(localized: "Maison"), icon: "house", place: $0) },
            model.work.map { FavoriteEntry(name: String(localized: "Travail"), icon: "briefcase", place: $0) },
        ].compactMap { $0 } + model.favorites.map { FavoriteEntry(name: $0.name, icon: "star", place: $0.place) }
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
                    row(icon: PlaceIcon.name(for: place), title: place.name, subtitle: place.label == place.name ? nil : place.label) { choose(place) }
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
    private var areaHint: some View {
        Text("Tapez une ville, une gare ou une adresse : les lieux seront classés du plus proche au plus loin de cet endroit.")
            .font(.system(size: 14))
            .foregroundStyle(Theme.muted)
            .listRowBackground(Color.clear)
            .listRowSeparator(.hidden)
        if !model.isDemo {
            row(icon: "map", title: String(localized: "Choisir sur la carte"), subtitle: String(localized: "Placez le repère où vous voulez")) { showMapPicker = true }
        }
    }

    // MARK: Résultats

    @ViewBuilder
    private var resultRows: some View {
        if let message = state.errorMessage {
            Text(message)
                .font(.system(size: 14))
                .foregroundStyle(Theme.muted)
                .listRowBackground(Color.clear)
        } else if results.isEmpty && state == .loaded {
            EmptyState(mood: .searching, title: Text("Aucun résultat pour « \(currentText) »"),
                       message: Text("Vérifiez l'orthographe, ou essayez une gare, une adresse ou un commerce proche."),
                       mascotSize: 88)
                .listRowBackground(Color.clear)
                .listRowSeparator(.hidden)
        }
        ForEach(results.sections) { section in
            if let title = header(for: section) {
                Section { resultList(section.places) } header: { Text(title) }
            } else {
                Section { resultList(section.places) }
            }
        }
        if !pickingArea, area == nil, !model.location.isAuthorized, !results.isEmpty {
            Text("Activez la localisation pour voir d'abord les lieux les plus proches de vous.")
                .font(.system(size: 12))
                .foregroundStyle(Theme.faint)
                .listRowBackground(Color.clear)
                .listRowSeparator(.hidden)
        }
    }

    private func resultList(_ places: [Place]) -> some View {
        ForEach(places) { place in
            let text = describe(place)
            row(icon: PlaceIcon.name(for: place), title: text.title, subtitle: text.subtitle,
                distance: PlaceSearch.distance(place, from: reference), highlighting: currentText) {
                if pickingArea { chooseArea(place) } else { choose(place) }
            }
        }
    }

    /// Le titre d'une section : le meilleur résultat à part, les plus proches (de vous, du lieu choisi ou du lieu
    /// nommé dans la recherche), puis les autres. Une liste de résultats à peu près égaux n'a pas de titre.
    private func header(for section: PlaceResults.Section) -> String? {
        switch section.group {
        case .best: return String(localized: "Meilleur résultat")
        case .nearest:
            if let near = section.near { return String(localized: "Près de \(LigneFormat.shortName(near.name))") }
            if !pickingArea, let area { return String(localized: "Les plus proches de \(LigneFormat.shortName(area.name))") }
            return String(localized: "Les plus proches de vous")
        case .results: return nil
        case .others: return String(localized: "Autres résultats")
        case .approximate: return String(localized: "Résultats approchants")
        }
    }

    /// « Parc Floral (Paris) » → « Parc Floral », « Paris » : le nom seul en titre, la ville dessous ; l'adresse ou la
    /// catégorie de Plans quand il y en a une. Le repère d'un arrêt de gare routière (« (C4) ») reste dans le nom.
    private func describe(_ place: Place) -> (title: String, subtitle: String?) {
        let title = LigneFormat.stopCode(place.name) == nil ? LigneFormat.shortName(place.name) : place.name
        let city = [place.name, place.label].lazy.compactMap { text -> String? in
            guard LigneFormat.stopCode(text) == nil, LigneFormat.shortName(text) == title, text != title else { return nil }
            return String(text.dropFirst(title.count + 2).dropLast())
        }.first
        if place.label != place.name, place.label != title, LigneFormat.shortName(place.label) != title {
            return (title, place.label)
        }
        return (title, city)
    }

    /// Le nom, les mots qui répondent à la recherche en gras (« **Gare de Lyon** », « Parking **Val Fleuri** »).
    private func highlighted(_ title: String, query: String) -> AttributedString {
        let segments = PlaceSearch.highlights(in: title, query: query)
        let partial = segments.contains(where: \.matched) && !segments.allSatisfy(\.matched)
        var text = AttributedString()
        for segment in segments {
            var part = AttributedString(segment.text)
            part.font = Font.system(size: 15, weight: partial && !segment.matched ? .regular : .semibold)
            text += part
        }
        return text
    }

    private func row(icon: String, title: String, subtitle: String?, distance: Double? = nil, highlighting query: String? = nil,
                     action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 14) {
                Image(systemName: icon)
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(Theme.text)
                    .frame(width: 34, height: 34)
                    .background(Theme.chip, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                VStack(alignment: .leading, spacing: 2) {
                    Group {
                        if let query, !query.isEmpty { Text(highlighted(title, query: query)) } else { Text(title) }
                    }
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(Theme.text)
                    .lineLimit(2)
                    if let subtitle {
                        Text(subtitle)
                            .font(.system(size: 13))
                            .foregroundStyle(Theme.muted)
                            .lineLimit(1)
                    }
                }
                Spacer(minLength: 8)
                if let distance {
                    Text(LigneFormat.distance(distance))
                        .font(.system(size: 13, weight: .medium))
                        .monospacedDigit()
                        .foregroundStyle(Theme.muted)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .listRowBackground(Theme.background)
        .listRowSeparatorTint(Theme.divider)
    }

    private func choose(_ place: Place) {
        Haptic.tap.play()
        let name = LigneFormat.shortName(place.name)
        switch field {
        case .origin: model.origin = place
        case .destination: model.destination = place
        case .home:
            model.home = place
            Toasts.shared.show(String(localized: "Maison : \(name)"), systemImage: "house")
        case .work:
            model.work = place
            Toasts.shared.show(String(localized: "Travail : \(name)"), systemImage: "briefcase")
        case .favorite:
            model.addFavorite(place)
            Toasts.shared.show(String(localized: "« \(name) » ajouté aux favoris"), systemImage: "star")
        }
        model.remember(place)
        dismiss()
    }

    /// L'endroit autour duquel chercher est choisi : on revient à la recherche, classée depuis là.
    private func chooseArea(_ place: Place) {
        area = place
        closeAreaPicker()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { focused = query.isEmpty }
    }

    private func search() async {
        let text = currentText
        guard text.count >= 2 else {
            results = PlaceResults()
            state = .idle
            return
        }
        // Petite pause pour ne pas chercher à chaque lettre (le quota de PRIM est limité).
        try? await Task.sleep(nanoseconds: 350_000_000)
        guard !Task.isCancelled else { return }
        state = .loading
        let around = reference
        let service = model.service
        let withMaps = !model.isDemo
        async let transit: [Place]? = try? service.places(matching: text, near: around)
        async let nearby: [Place] = withMaps ? NearbySearch.places(matching: text, around: around) : []
        let (fromTransit, fromMaps) = await (transit, nearby)
        guard !Task.isCancelled else { return }
        // Les lieux déjà choisis (maison, travail, favoris, récents) se retrouvent aussi en tapant leur nom.
        let saved = ([model.home, model.work].compactMap { $0 } + model.favorites.map(\.place) + model.recents)
            .filter { $0.kind != .currentLocation && $0.coordinate != nil }
        results = PlaceSearch.merge(query: text, transit: fromTransit ?? [], nearby: fromMaps, around: around, saved: saved)
        if fromTransit == nil && fromMaps.isEmpty {
            state = .failed(String(localized: "Recherche impossible pour l'instant. Vérifiez la connexion."))
        } else {
            state = .loaded
        }
    }
}
