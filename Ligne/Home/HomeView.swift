import LigneCore
import SwiftUI

enum PlaceField: String, Identifiable {
    case origin, destination, home, work, favorite
    var id: String { rawValue }
}

/// Écran 1 de la maquette : « Où va-t-on ? »
struct HomeView: View {
    @Environment(AppModel.self) private var model
    @State private var picking: PlaceField?
    @State private var showTime = false
    @State private var showResults = false
    @State private var swapTurns = 0.0
    @State private var showProfile = false
    @State private var renaming: FavoritePlace?
    @State private var newName = ""

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    header.staggeredAppear(0)
                    searchCard.staggeredAppear(1)
                    optionChips.staggeredAppear(2)
                    Button {
                        Haptic.confirm.play()
                        showResults = true
                        Task { await model.searchJourneys() }
                    } label: {
                        Label("Voir les itinéraires", systemImage: "arrow.right")
                            .labelStyle(TrailingIconLabelStyle())
                    }
                    .buttonStyle(PrimaryButtonStyle())
                    .disabled(model.destination == nil)
                    .opacity(model.destination == nil ? 0.5 : 1)
                    .animation(.easeInOut(duration: 0.25), value: model.destination == nil)
                    .staggeredAppear(3)

                    HomeCards { place, arriveBy in
                        model.destination = place
                        if let arriveBy {
                            model.date = arriveBy
                            model.timeMode = .arrival
                        }
                        showResults = true
                        Task { await model.searchJourneys() }
                    }
                    .staggeredAppear(4)

                    favorites.staggeredAppear(4)
                    if !model.recents.isEmpty { recents.staggeredAppear(5) }
                    TrafficSummary().staggeredAppear(6)
                }
                .padding(.horizontal, 20)
                .padding(.top, 12)
                .padding(.bottom, 24)
            }
            .scrollIndicators(.hidden)
            .background(Theme.background.ignoresSafeArea())
            .toolbar(.hidden, for: .navigationBar)
            .navigationDestination(isPresented: $showResults) { JourneyListView().statistiques("itineraires") }
            // Plan B ouvert depuis une notification : directement les itinéraires.
            .onChange(of: model.resultsRequest) { _, _ in showResults = true }
            .sheet(item: $picking) { field in
                PlaceSearchView(field: field)
                    .statistiques("recherche_lieu")
                    .presentationDragIndicator(.visible)
            }
            .sheet(isPresented: $showTime) {
                TimeOptionsSheet()
                    .presentationDetents([.medium])
                    .presentationDragIndicator(.visible)
            }
            .sheet(isPresented: $showProfile) {
                ProfileView()
                    .statistiques("profil")
                    .presentationDragIndicator(.visible)
            }
            .alert("Renommer le favori", isPresented: Binding(get: { renaming != nil }, set: { if !$0 { renaming = nil } })) {
                TextField("Nom", text: $newName)
                Button("Renommer") {
                    if let renaming { model.renameFavorite(renaming, to: newName) }
                    renaming = nil
                }
                Button("Annuler", role: .cancel) { renaming = nil }
            }
            .task {
                // Au premier lancement, la localisation est demandée après la présentation.
                if UserDefaults.standard.bool(forKey: WelcomeView.seenKey) && !ScreenshotMode.isActive { model.location.requestAccess() }
                if model.statuses.isEmpty { await model.refreshTraffic() }
                // Captures d'écran : les itinéraires, puis le guidage (au départ, ou à bord).
                let scene = ScreenshotMode.scene
                if scene == .journeys || scene == .guidance || scene == .ride || scene == .approach {
                    showResults = true
                    await model.searchJourneys()
                    if let first = model.sortedJourneys.first {
                        if scene == .guidance { model.startGuidance(first) }
                        if scene == .ride { model.startGuidance(ScreenshotMode.onBoard(first)) }
                        if scene == .approach { model.startGuidance(ScreenshotMode.nearAlighting(first)) }
                    }
                }
            }
        }
    }

    // MARK: Sections

    private var header: some View {
        HStack(alignment: .bottom) {
            VStack(alignment: .leading, spacing: 8) {
                Text("\(AppInfo.name) · Temps réel").eyebrowStyle()
                Text("Où va-t-on ?")
                    .font(Theme.display(46))
                    .foregroundStyle(Theme.text)
            }
            Spacer()
            VStack(alignment: .trailing, spacing: 12) {
                profileButton
                if model.isDemo {
                    DemoBadge()
                } else {
                    HStack(spacing: 8) {
                        LiveDot()
                        Text("En direct")
                    }
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(Theme.live)
                    .padding(.horizontal, 11)
                    .padding(.vertical, 7)
                    .background(Theme.liveBackground, in: Capsule())
                }
            }
        }
    }

    /// Le profil : initiales une fois connecté, silhouette sinon.
    private var profileButton: some View {
        Button { showProfile = true } label: {
            ZStack {
                if let initials = profileInitials {
                    Circle().fill(LinearGradient(colors: [Theme.position, Color(hex: "B48CFF")], startPoint: .topLeading, endPoint: .bottomTrailing))
                    Text(initials)
                        .font(.system(size: 14, weight: .bold))
                        .foregroundStyle(.white)
                } else {
                    Circle().fill(Theme.surfaceRaised)
                    Image(systemName: model.account.isSignedIn ? "person.fill.checkmark" : "person")
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(Theme.text)
                }
            }
            .frame(width: 40, height: 40)
            .overlay(Circle().strokeBorder(Theme.stroke))
        }
        .buttonStyle(PressableStyle())
        .accessibilityLabel(model.account.isSignedIn ? String(localized: "Mon profil") : String(localized: "Profil et connexion"))
    }

    private var profileInitials: String? {
        guard let name = model.account.user?.name, !name.isEmpty else { return nil }
        let letters = name.split(separator: " ").prefix(2).compactMap(\.first)
        return letters.isEmpty ? nil : String(letters).uppercased()
    }

    private var searchCard: some View {
        ZStack(alignment: .trailing) {
            VStack(spacing: 0) {
                fieldButton(label: String(localized: "Départ"), value: model.originLabel, isOrigin: true) { picking = .origin }
                Rectangle().fill(Theme.divider).frame(height: 1).padding(.leading, 40).padding(.trailing, 64)
                    .overlay(alignment: .leading) {
                        // Rester centré sur la séparation quand un nom occupe deux lignes.
                        DashedLine()
                            .rotation(.degrees(90))
                            .stroke(Color(hex: "5A6372"), style: StrokeStyle(lineWidth: 2, dash: [4, 4]))
                            .frame(width: 40, height: 2)
                            .allowsHitTesting(false)
                            .accessibilityHidden(true)
                    }
                fieldButton(label: String(localized: "Arrivée"), value: model.destination?.label ?? String(localized: "Choisir une destination"), isOrigin: false, isPlaceholder: model.destination == nil) {
                    picking = .destination
                }
            }
            .padding(6)

            Button {
                withAnimation(.spring(response: 0.45, dampingFraction: 0.7)) {
                    swapTurns += 180
                    model.swapPlaces()
                }
            } label: {
                Image(systemName: "arrow.up.arrow.down")
                    .rotationEffect(.degrees(swapTurns))
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(Theme.text)
                    .frame(width: 44, height: 44)
                    .background(Theme.surfaceRaised, in: Circle())
                    .overlay(Circle().strokeBorder(Theme.stroke))
            }
            .padding(.trailing, 16)
            .accessibilityLabel("Inverser départ et arrivée")
            .haptic(.tap, trigger: swapTurns)
        }
        .background(Theme.surface, in: RoundedRectangle(cornerRadius: 24, style: .continuous))
        .animation(.spring(response: 0.45, dampingFraction: 0.8), value: model.destination?.id)
        .animation(.spring(response: 0.45, dampingFraction: 0.8), value: model.origin?.id)
    }

    private func fieldButton(label: String, value: String, isOrigin: Bool, isPlaceholder: Bool = false, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 14) {
                Group {
                    if isOrigin {
                        Circle().strokeBorder(Theme.text, lineWidth: 3)
                    } else {
                        RoundedRectangle(cornerRadius: 3).fill(Theme.text)
                    }
                }
                .frame(width: 12, height: 12)

                VStack(alignment: .leading, spacing: 3) {
                    Text(label).eyebrowStyle()
                    Text(value)
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundStyle(isPlaceholder ? Theme.muted : Theme.text)
                        .multilineTextAlignment(.leading)
                        .lineLimit(2)
                        .fixedSize(horizontal: false, vertical: true)
                        .id(value)
                        .transition(.push(from: isOrigin ? .bottom : .top))
                }
                Spacer(minLength: 64)
            }
            .padding(14)
            .contentShape(Rectangle())
        }
        .buttonStyle(PressableStyle(scale: 0.98))
        .accessibilityLabel("\(label) : \(value)")
    }

    private var optionChips: some View {
        ScrollView(.horizontal) {
            HStack(spacing: 8) {
                Button { showTime = true } label: {
                    Label(timeLabel, systemImage: "clock")
                }
                .buttonStyle(ChipButtonStyle())

                Button {
                    Haptic.tap.play()
                    withAnimation(.snappy) { model.wheelchair.toggle() }
                } label: {
                    Label("Sans escaliers", systemImage: model.wheelchair ? "checkmark" : "figure.roll")
                        .contentTransition(.symbolEffect(.replace))
                }
                .buttonStyle(ChipButtonStyle(isOn: model.wheelchair))
                .accessibilityAddTraits(model.wheelchair ? .isSelected : [])
            }
        }
        .scrollIndicators(.hidden)
    }

    private var timeLabel: String {
        guard let date = model.date else { return String(localized: "Partir maintenant") }
        let prefix = model.timeMode == .departure ? String(localized: "Départ") : String(localized: "Arrivée")
        let day = Calendar.current.isDateInToday(date) ? "" : date.formatted(.dateTime.weekday(.abbreviated).day()) + " "
        return "\(prefix) \(day)\(LigneFormat.time(date))"
    }

    private var favorites: some View {
        VStack(alignment: .leading, spacing: 10) {
            Grid(horizontalSpacing: 10) {
                GridRow {
                    FavoriteTile(title: "Maison", systemImage: "house", place: model.home) {
                        open(model.home, or: .home)
                    } onEdit: { picking = .home } onClear: { withAnimation(.snappy) { model.clearPlace(.home) } }
                    FavoriteTile(title: "Travail", systemImage: "briefcase", place: model.work) {
                        open(model.work, or: .work)
                    } onEdit: { picking = .work } onClear: { withAnimation(.snappy) { model.clearPlace(.work) } }
                }
            }
            // Les autres lieux favoris : un toucher pour y aller, appui long pour renommer ou retirer.
            ScrollView(.horizontal) {
                HStack(spacing: 8) {
                    ForEach(Array(model.favorites.enumerated()), id: \.element.id) { index, favorite in
                        Button { open(favorite.place, or: .destination) } label: {
                            Label(favorite.name, systemImage: "star")
                        }
                        .buttonStyle(ChipButtonStyle())
                        .contextMenu {
                            Button("Renommer", systemImage: "pencil") {
                                newName = favorite.name
                                renaming = favorite
                            }
                            Button("Retirer", systemImage: "trash", role: .destructive) {
                                withAnimation(.snappy) { model.removeFavorite(favorite) }
                            }
                        }
                        .popIn(index)
                        .transition(.scale.combined(with: .opacity))
                    }
                    Button { picking = .favorite } label: {
                        Label(model.favorites.isEmpty ? String(localized: "Ajouter un lieu favori") : String(localized: "Ajouter"), systemImage: "plus")
                    }
                    .buttonStyle(ChipButtonStyle(isOn: false))
                }
                .animation(.snappy, value: model.favorites)
            }
            .scrollIndicators(.hidden)
        }
    }

    private var recents: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Récents")
                .font(.system(size: 15, weight: .bold))
                .foregroundStyle(Theme.text)
            ScrollView(.horizontal) {
                HStack(spacing: 8) {
                    ForEach(Array(model.recents.prefix(6).enumerated()), id: \.element.id) { index, place in
                        Button { open(place, or: .destination) } label: {
                            Label(place.name, systemImage: PlaceIcon.name(for: place))
                        }
                        .buttonStyle(ChipButtonStyle())
                        .popIn(index)
                    }
                }
            }
            .scrollIndicators(.hidden)
        }
    }

    private func open(_ place: Place?, or field: PlaceField) {
        guard let place else {
            picking = field
            return
        }
        Haptic.confirm.play()
        model.destination = place
        showResults = true
        Task { await model.searchJourneys() }
    }
}

struct TrailingIconLabelStyle: LabelStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: 10) {
            configuration.title
            configuration.icon
        }
    }
}

/// Raccourci Maison / Travail. Appui long pour modifier.
struct FavoriteTile: View {
    let title: LocalizedStringKey
    let systemImage: String
    let place: Place?
    let onTap: () -> Void
    let onEdit: () -> Void
    let onClear: () -> Void

    var body: some View {
        Button(action: onTap) {
            VStack(alignment: .leading, spacing: 12) {
                Image(systemName: systemImage)
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(Theme.text)
                    .frame(width: 34, height: 34)
                    .background(Theme.chip, in: RoundedRectangle(cornerRadius: 11, style: .continuous))
                VStack(alignment: .leading, spacing: 3) {
                    Text(title)
                        .font(.system(size: 15, weight: .bold))
                        .foregroundStyle(Theme.text)
                    Text(place.map { LigneFormat.shortName($0.label) } ?? String(localized: "Ajouter"))
                        .font(.system(size: 13))
                        .foregroundStyle(Theme.muted)
                        .lineLimit(1)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .card(padding: 14, radius: 20)
        }
        .buttonStyle(PressableStyle())
        .contextMenu {
            Button("Modifier", systemImage: "pencil", action: onEdit)
            if place != nil {
                Button("Retirer", systemImage: "trash", role: .destructive, action: onClear)
            }
        }
    }
}

enum PlaceIcon {
    /// L'icône de sa catégorie pour un lieu de Plans (magasin, pharmacie…), sinon celle de son type.
    static func name(for place: Place) -> String {
        if let category = place.category, let symbol = PlaceCategory.symbol(rawValue: category) { return symbol }
        return name(for: place.kind)
    }

    static func name(for kind: Place.Kind) -> String {
        switch kind {
        case .stopArea, .stopPoint: return "tram"
        case .address: return "mappin.and.ellipse"
        case .poi: return "star"
        case .city: return "building.2"
        case .currentLocation: return "location"
        case .other: return "mappin"
        }
    }
}

/// Réglage de l'heure et de l'accessibilité.
struct TimeOptionsSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var mode: JourneyRequest.TimeMode = .departure
    @State private var date = Date()

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            Text("Quand partez-vous ?")
                .font(Theme.display(30))
                .foregroundStyle(Theme.text)
            Picker("Type d'horaire", selection: $mode) {
                Text("Partir à").tag(JourneyRequest.TimeMode.departure)
                Text("Arriver à").tag(JourneyRequest.TimeMode.arrival)
            }
            .pickerStyle(.segmented)

            DatePicker("Heure", selection: $date, in: Date().addingTimeInterval(-3600)..., displayedComponents: [.date, .hourAndMinute])
                .datePickerStyle(.compact)
                .environment(\.locale, L10n.locale)
                .foregroundStyle(Theme.text)

            HStack(spacing: 10) {
                Button("Maintenant") {
                    Haptic.tap.play()
                    model.date = nil
                    model.timeMode = .departure
                    dismiss()
                }
                .buttonStyle(ChipButtonStyle())
                Button("Valider") {
                    Haptic.confirm.play()
                    model.date = date
                    model.timeMode = mode
                    dismiss()
                }
                .buttonStyle(PrimaryButtonStyle())
            }
        }
        .padding(24)
        .frame(maxHeight: .infinity, alignment: .top)
        .background(Theme.surface.ignoresSafeArea())
        .onAppear {
            date = model.date ?? Date()
            mode = model.timeMode
        }
    }
}
