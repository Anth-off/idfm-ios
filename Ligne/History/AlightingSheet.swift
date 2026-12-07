import LigneCore
import SwiftUI

/// « Où êtes-vous descendu ? » : un arrêt de la dernière ligne prise (trajet guidé), la gare où commence le trajet
/// suivant, ou un nom écrit (avec les gares et arrêts IDFM qui correspondent). Une validation Navigo ne dit que
/// l'entrée : sa sortie s'ajoute ici.
struct AlightingSheet: View {
    let trip: TripRecord
    /// Là où commence, peu après, le trajet suivant.
    let suggestion: (name: String, at: Date)?
    @Environment(\.dismiss) private var dismiss
    @Environment(AppModel.self) private var model
    @State private var name = ""
    /// Les gares et arrêts IDFM qui correspondent à ce qui est écrit.
    @State private var found: [Place] = []
    @FocusState private var typing: Bool

    private var history: TripHistory { TripHistory.shared }
    private var stops: [TripRecord.Stop] { trip.stops ?? [] }
    private var isValidation: Bool { trip.source == .navigo }
    private var trimmed: String { name.trimmingCharacters(in: .whitespacesAndNewlines) }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    summary
                }
                .listRowBackground(Theme.surface)

                if !stops.isEmpty {
                    Section {
                        ForEach(Array(stops.enumerated()), id: \.offset) { index, stop in
                            Button { choose(stop: index) } label: { stopRow(stop) }
                                .listRowBackground(Theme.surface)
                        }
                    } header: {
                        Text(stopsTitle)
                    }
                }

                if let suggestion, !stops.contains(where: { same($0.name, suggestion.name) }), !same(suggestion.name, trip.destination) {
                    Section {
                        Button { choose(name: suggestion.name) } label: {
                            HStack(spacing: 12) {
                                Image(systemName: "wave.3.right")
                                    .font(.system(size: 14, weight: .semibold))
                                    .foregroundStyle(Theme.live)
                                    .frame(width: 30, height: 30)
                                    .background(Theme.liveBackground, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(suggestion.name)
                                        .font(.system(size: 15, weight: .semibold))
                                        .foregroundStyle(Theme.text)
                                    Text("Votre trajet suivant part d'ici à \(LigneFormat.time(suggestion.at))")
                                        .font(.system(size: 12))
                                        .foregroundStyle(Theme.muted)
                                }
                                Spacer(minLength: 0)
                            }
                            .contentShape(Rectangle())
                        }
                        .listRowBackground(Theme.surface)
                    } header: {
                        Text("Sans doute ici")
                    }
                }

                Section {
                    HStack(spacing: 10) {
                        TextField("Gare ou arrêt", text: $name)
                            .focused($typing)
                            .submitLabel(.done)
                            .textInputAutocapitalization(.words)
                            .autocorrectionDisabled()
                            .onSubmit { if !trimmed.isEmpty { choose(name: trimmed) } }
                            .foregroundStyle(Theme.text)
                        // Sans style de liste : toucher le champ écrit, seul le bouton enregistre.
                        Button("Enregistrer") { choose(name: trimmed) }
                            .buttonStyle(.borderless)
                            .font(.system(size: 15, weight: .semibold))
                            .disabled(trimmed.isEmpty)
                    }
                    .listRowBackground(Theme.surface)
                    // Autocomplétion : les gares et arrêts qui commencent comme ce qui est écrit.
                    ForEach(found) { place in
                        Button { choose(name: place.name) } label: { placeRow(place) }
                            .listRowBackground(Theme.surface)
                    }
                    if isValidation && !trip.destination.isEmpty {
                        Button(role: .destructive) { forgetExit() } label: {
                            Label("Retirer la sortie", systemImage: "xmark.circle")
                        }
                        .listRowBackground(Theme.surface)
                    }
                } header: {
                    Text(stops.isEmpty ? String(localized: "Gare ou arrêt") : String(localized: "Ailleurs"))
                } footer: {
                    Text(isValidation
                         ? "Le portique ne dit que l'entrée : la sortie que vous indiquez complète le trajet."
                         : "L'arrivée, l'heure et la distance du trajet suivent l'arrêt choisi.")
                }
            }
            .listStyle(.insetGrouped)
            .scrollContentBackground(.hidden)
            .background(Theme.background.ignoresSafeArea())
            .task(id: trimmed) { await search(trimmed) }
            .animation(.snappy, value: found.map(\.id))
            .navigationTitle("Où êtes-vous descendu ?")
            .navigationBarTitleDisplayMode(.inline)
            .toolbarBackground(Theme.background, for: .navigationBar)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Fermer") { dismiss() }
                }
            }
        }
    }

    // MARK: Contenu

    /// Le trajet : ses lignes, d'où et quand il part, l'arrivée enregistrée.
    private var summary: some View {
        HStack(alignment: .top, spacing: 12) {
            if trip.lines.isEmpty {
                Image(systemName: "wave.3.right")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(Theme.textSecondary)
                    .frame(width: 34, height: 34)
                    .background(Theme.chip, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            } else {
                HStack(spacing: 4) {
                    ForEach(Array(trip.lines.prefix(3).enumerated()), id: \.offset) { _, line in LineBadge(line: line, size: 24) }
                }
            }
            VStack(alignment: .leading, spacing: 3) {
                Text(title)
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(Theme.text)
                Text(LigneFormat.time(trip.start))
                    .font(.system(size: 13))
                    .monospacedDigit()
                    .foregroundStyle(Theme.muted)
                Text(trip.destination.isEmpty ? String(localized: "Sortie pas encore indiquée") : String(localized: "Arrivée enregistrée : \(LigneFormat.shortName(trip.destination))"))
                    .font(.system(size: 13))
                    .foregroundStyle(trip.destination.isEmpty ? Theme.warning : Theme.textSecondary)
            }
            Spacer(minLength: 0)
        }
        .padding(.vertical, 4)
        .accessibilityElement(children: .combine)
    }

    private var title: String {
        guard isValidation else { return String(localized: "Depuis \(LigneFormat.shortName(trip.origin))") }
        return trip.origin == "Validation Navigo" ? String(localized: "Validation Navigo") : String(localized: "Entrée à \(LigneFormat.shortName(trip.origin))")
    }

    private var stopsTitle: String {
        guard let line = trip.lines.last else { return String(localized: "Arrêts de la ligne") }
        return String(localized: "Arrêts du \(line.displayName)")
    }

    private func stopRow(_ stop: TripRecord.Stop) -> some View {
        let chosen = same(stop.name, trip.destination)
        return HStack(spacing: 12) {
            Text(stop.name)
                .font(.system(size: 15, weight: chosen ? .bold : .regular))
                .foregroundStyle(Theme.text)
                .lineLimit(2)
            Spacer(minLength: 8)
            if let arrival = stop.arrival {
                Text(LigneFormat.time(arrival))
                    .font(.system(size: 14, weight: .semibold))
                    .monospacedDigit()
                    .foregroundStyle(Theme.muted)
            }
            Image(systemName: "checkmark")
                .font(.system(size: 14, weight: .bold))
                .foregroundStyle(Theme.live)
                .opacity(chosen ? 1 : 0)
                .accessibilityHidden(!chosen)
        }
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(chosen ? .isSelected : [])
    }

    /// Une gare ou un arrêt proposé pendant qu'on écrit.
    private func placeRow(_ place: Place) -> some View {
        HStack(spacing: 12) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(Theme.textSecondary)
                .frame(width: 30, height: 30)
                .background(Theme.chip, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            VStack(alignment: .leading, spacing: 2) {
                Text(place.name)
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(Theme.text)
                    .lineLimit(1)
                if place.label != place.name {
                    Text(place.label)
                        .font(.system(size: 12))
                        .foregroundStyle(Theme.muted)
                        .lineLimit(1)
                }
            }
            Spacer(minLength: 0)
        }
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
    }

    // MARK: Recherche

    /// Les gares et arrêts IDFM qui correspondent, à partir de 2 lettres et après une courte pause (le quota de PRIM).
    private func search(_ text: String) async {
        guard text.count >= 2 else {
            found = []
            return
        }
        try? await Task.sleep(nanoseconds: 300_000_000)
        guard !Task.isCancelled else { return }
        let places = (try? await model.service.places(matching: text, near: nil)) ?? []
        guard !Task.isCancelled else { return }
        var seen = Set<String>()
        found = Array(places.filter { place in
            (place.kind == .stopArea || place.kind == .stopPoint) && seen.insert(StationName.key(place.name)).inserted
        }.prefix(6))
    }

    // MARK: Actions

    private func choose(stop index: Int) {
        let before = trip
        history.alight(trip, atStop: index)
        confirm(stops[index].name, undo: before)
    }

    private func choose(name: String) {
        guard !name.isEmpty else { return }
        let before = trip
        history.alight(trip, named: name)
        confirm(name, undo: before)
    }

    private func forgetExit() {
        let before = trip
        history.alight(trip, named: "")
        Haptic.confirm.play()
        dismiss()
        Toasts.shared.show(String(localized: "Sortie retirée"), systemImage: "xmark.circle") {
            TripHistory.shared.revert(to: before)
        }
    }

    /// Enregistré, la feuille se ferme ; « Annuler » remet l'arrivée d'avant.
    private func confirm(_ place: String, undo before: TripRecord) {
        Haptic.confirm.play()
        dismiss()
        Toasts.shared.show(String(localized: "Arrivée : \(LigneFormat.shortName(place))"), systemImage: "mappin.and.ellipse") {
            TripHistory.shared.revert(to: before)
        }
    }

    private func same(_ a: String, _ b: String) -> Bool {
        a.compare(b, options: [.caseInsensitive, .diacriticInsensitive]) == .orderedSame
    }
}
