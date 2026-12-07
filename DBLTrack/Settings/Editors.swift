import DBLCore
import SwiftUI

/// Nom, type, consommables d'une machine. Chaque modification est enregistrée aussitôt.
struct MachineEditor: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var draft: Machine
    @State private var confirmDelete = false

    init(machine: Machine) {
        _draft = State(initialValue: machine)
    }

    var body: some View {
        Form {
            Section("Machine") {
                TextField("Nom", text: $draft.name)
                TextField("Nom court", text: $draft.shortName, prompt: Text("Écran verrouillé : \(Machine.abbreviate(draft.name))"))
                Picker("Type", selection: kindBinding) {
                    ForEach(MachineKind.allCases) { kind in
                        Label(kind.label, systemImage: kind.symbol).tag(kind)
                    }
                }
                Toggle("Bouton « Bourrage »", isOn: $draft.showsJam)
                Toggle("Bouton « Nettoyage »", isOn: $draft.showsCleaning)
                Toggle("Compteur de colis (fin de poste)", isOn: $draft.countsParcels)
            }
            Section {
                ForEach($draft.consumables) { $consumable in
                    ConsumableRow(consumable: $consumable)
                }
                .onDelete { draft.consumables.remove(atOffsets: $0) }
                .onMove { draft.consumables.move(fromOffsets: $0, toOffset: $1) }
                Button {
                    draft.consumables.append(Consumable(name: "Consommable", symbol: "shippingbox.fill", usesPallets: true))
                } label: {
                    Label("Ajouter un consommable", systemImage: "plus.circle.fill")
                }
            } header: {
                Text("Consommables")
            } footer: {
                Text("Chaque consommable a son bouton « remplir ». « Bouton de changement » ajoute un bouton pour noter une nouvelle palette ou un nouveau carton (le papier arrive en cartons de feuilles).")
            }
            Section {
                Toggle("Retirée du poste", isOn: $draft.isArchived)
                Button("Supprimer la machine", role: .destructive) { confirmDelete = true }
            } footer: {
                Text("Une machine retirée disparaît de l'écran Poste mais reste dans l'historique. Supprimée, elle disparaît aussi des statistiques.")
            }
        }
        .scrollContentBackground(.hidden)
        .background(Theme.background.ignoresSafeArea())
        .navigationTitle(draft.name.isEmpty ? "Machine" : draft.name)
        .navigationBarTitleDisplayMode(.inline)
        .onChange(of: draft) { _, newValue in
            model.updateMachine(newValue)
        }
        .confirmationDialog("Supprimer \(draft.name) ?", isPresented: $confirmDelete, titleVisibility: .visible) {
            Button("Supprimer", role: .destructive) {
                let id = draft.id
                model.updateSetup { $0.machines.removeAll { $0.id == id } }
                dismiss()
            }
            Button("Retirer du poste plutôt") { draft.isArchived = true }
            Button("Annuler", role: .cancel) {}
        }
    }

    /// Changer de type propose les consommables habituels si la machine n'en avait pas de personnalisés.
    private var kindBinding: Binding<MachineKind> {
        Binding(
            get: { draft.kind },
            set: { kind in
                let defaultNames = Defaults.consumables(for: draft.kind).map(\.name)
                if draft.consumables.isEmpty || draft.consumables.map(\.name) == defaultNames {
                    draft.consumables = Defaults.consumables(for: kind)
                }
                draft.kind = kind
            }
        )
    }
}

struct ConsumableRow: View {
    @Binding var consumable: Consumable

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 12) {
                SymbolMenu(symbol: $consumable.symbol)
                TextField("Nom", text: $consumable.name)
                    .font(.body.weight(.semibold))
            }
            Toggle("Bouton de changement", isOn: $consumable.usesPallets)
                .font(.subheadline)
            if consumable.usesPallets {
                Picker("Arrive en", selection: $consumable.supplyUnit) {
                    ForEach(SupplyUnit.allCases) { unit in
                        Text(unit.plural.capitalized).tag(unit)
                    }
                }
                .pickerStyle(.segmented)
            }
        }
        .padding(.vertical, 2)
    }
}

/// Choix d'une icône dans une petite liste.
struct SymbolMenu: View {
    @Binding var symbol: String

    var body: some View {
        Menu {
            ForEach(Defaults.symbols, id: \.self) { name in
                Button {
                    symbol = name
                } label: {
                    Label(name, systemImage: name)
                }
            }
        } label: {
            Image(systemName: symbol)
                .font(.system(size: 16, weight: .bold))
                .foregroundStyle(Palette.refill)
                .frame(width: 36, height: 36)
                .background(Theme.raised, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        }
    }
}

/// Boutons personnalisés de l'écran Poste.
struct ActionsEditor: View {
    @Environment(AppModel.self) private var model
    @State private var actions: [CustomAction] = []
    @State private var loaded = false

    var body: some View {
        Form {
            Section {
                ForEach($actions) { $action in
                    HStack(spacing: 12) {
                        SymbolMenu(symbol: $action.symbol)
                        TextField("Nom", text: $action.name)
                    }
                }
                .onDelete { actions.remove(atOffsets: $0) }
                .onMove { actions.move(fromOffsets: $0, toOffset: $1) }
                Button {
                    actions.append(CustomAction(name: "Nouvelle action", symbol: "star.fill"))
                } label: {
                    Label("Ajouter une action", systemImage: "plus.circle.fill")
                }
            } footer: {
                Text("Exemples : appel maintenance, nettoyage, changement de format, manque de cartons.")
            }
        }
        .scrollContentBackground(.hidden)
        .background(Theme.background.ignoresSafeArea())
        .navigationTitle("Actions rapides")
        .toolbar { EditButton() }
        .onAppear {
            guard !loaded else { return }
            actions = model.journal.setup.customActions
            loaded = true
        }
        .onChange(of: actions) { _, newValue in
            model.updateSetup { $0.customActions = newValue }
        }
    }
}

/// Causes proposées quand une machine tombe en panne.
struct ReasonsEditor: View {
    @Environment(AppModel.self) private var model
    @State private var reasons: [EditableText] = []
    @State private var loaded = false

    struct EditableText: Identifiable, Equatable {
        let id = UUID()
        var text: String
    }

    var body: some View {
        Form {
            Section {
                ForEach($reasons) { $reason in
                    TextField("Cause", text: $reason.text)
                }
                .onDelete { reasons.remove(atOffsets: $0) }
                .onMove { reasons.move(fromOffsets: $0, toOffset: $1) }
                Button {
                    reasons.append(EditableText(text: "Nouvelle cause"))
                } label: {
                    Label("Ajouter une cause", systemImage: "plus.circle.fill")
                }
                Button("Remettre la liste de départ") {
                    reasons = Defaults.breakdownReasons.map { EditableText(text: $0) }
                }
            } footer: {
                Text("Elles apparaissent sur la carte d'une machine en panne : un appui pour indiquer la cause.")
            }
        }
        .scrollContentBackground(.hidden)
        .background(Theme.background.ignoresSafeArea())
        .navigationTitle("Causes de panne")
        .toolbar { EditButton() }
        .onAppear {
            guard !loaded else { return }
            reasons = model.journal.setup.breakdownReasons.map { EditableText(text: $0) }
            loaded = true
        }
        .onChange(of: reasons) { _, newValue in
            let cleaned = newValue
                .map { $0.text.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty }
            model.updateSetup { $0.breakdownReasons = cleaned }
        }
    }
}

/// Premier lancement : vérifier les noms des machines.
struct OnboardingView: View {
    @Environment(AppModel.self) private var model
    @State private var machines: [Machine] = []

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    VStack(alignment: .leading, spacing: 10) {
                        Image(systemName: "shippingbox.fill")
                            .font(.system(size: 34, weight: .bold))
                            .foregroundStyle(Palette.running)
                        Text("Ton poste DBL")
                            .font(Theme.display(30))
                        Text("Pannes, remises en route, toilettes, consommables, palettes et cartons, convoyeurs : tout se note en un appui, et les statistiques se font toutes seules.")
                            .font(.subheadline)
                            .foregroundStyle(Theme.muted)
                    }
                    .padding(.vertical, 6)
                }
                Section {
                    ForEach($machines) { $machine in
                        VStack(alignment: .leading, spacing: 6) {
                            TextField("Nom", text: $machine.name)
                                .font(.headline)
                            Picker("Type", selection: Binding(
                                get: { machine.kind },
                                set: { kind in
                                    machine.kind = kind
                                    machine.consumables = Defaults.consumables(for: kind)
                                }
                            )) {
                                ForEach(MachineKind.allCases) { kind in
                                    Text(kind.label).tag(kind)
                                }
                            }
                            .font(.subheadline)
                        }
                        .padding(.vertical, 2)
                    }
                    .onDelete { machines.remove(atOffsets: $0) }
                    Button {
                        machines.append(Machine(name: "Machine \(machines.count + 1)", kind: .other, consumables: []))
                    } label: {
                        Label("Ajouter une machine", systemImage: "plus.circle.fill")
                    }
                } header: {
                    Text("Tes machines")
                } footer: {
                    Text("Touche un nom pour le corriger (ex. quelle fermeuse est la Jivaro). Consommables, palettes et bouton bourrage se règlent ensuite dans Réglages.")
                }
                Section {
                    Label("Appui long sur un bouton : noter l'action avec quelques minutes de retard.", systemImage: "hand.tap.fill")
                    Label("Deux appuis en moins de 10 s sur Panne : c'était une erreur, rien n'est gardé.", systemImage: "arrow.uturn.backward")
                    Label("Pendant le poste, l'écran verrouillé garde tes machines et les boutons WC, Pause, Convoyeur.", systemImage: "lock.iphone")
                } header: {
                    Text("Bon à savoir")
                }
                .font(.subheadline)
            }
            .scrollContentBackground(.hidden)
            .background(Theme.background.ignoresSafeArea())
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("C'est parti") {
                        model.finishOnboarding(machines: machines)
                    }
                    .bold()
                    .disabled(machines.isEmpty)
                }
            }
            .onAppear {
                if machines.isEmpty { machines = model.journal.setup.machines }
            }
        }
        .interactiveDismissDisabled()
    }
}
