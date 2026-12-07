import DBLCore
import SwiftUI

/// Modifier ou ajouter une entrée (heure oubliée, mauvaise machine, cause…).
struct EntryEditor: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var draft: Entry
    @State private var isOngoing: Bool
    let isNew: Bool

    init(entry: Entry, isNew: Bool) {
        _draft = State(initialValue: entry)
        _isOngoing = State(initialValue: entry.kind.isDuration && entry.end == nil)
        self.isNew = isNew
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Label(draft.kind.label, systemImage: draft.kind.symbol)
                        .font(.headline)
                        .foregroundStyle(draft.kind.tint)
                }
                if draft.kind.needsMachine || draft.kind == .conveyor {
                    machineSection
                }
                if draft.kind == .custom {
                    Section("Action") {
                        Picker("Action", selection: $draft.actionID) {
                            ForEach(model.journal.setup.customActions) { action in
                                Label(action.name, systemImage: action.symbol).tag(Optional(action.id))
                            }
                        }
                    }
                }
                timeSection
                if draft.kind == .count {
                    Section("Colis") {
                        TextField("Nombre de colis", value: $draft.quantity, format: .number)
                            .keyboardType(.numberPad)
                    }
                }
                if draft.kind == .stop {
                    Section {
                        Picker("Cause", selection: reasonBinding) {
                            Text(noReasonLabel).tag("")
                            ForEach(stopReasons, id: \.self) { reason in
                                Text(reason).tag(reason)
                            }
                        }
                    } header: {
                        Text("Cause")
                    } footer: {
                        Text("La cause choisie ici passe avant ce que l'app a lié toute seule.")
                    }
                    linkedSection
                }
                if draft.kind == .breakdown {
                    Section("Cause") {
                        Picker("Cause", selection: reasonBinding) {
                            Text(noReasonLabel).tag("")
                            ForEach(model.journal.setup.breakdownReasons, id: \.self) { reason in
                                Text(reason).tag(reason)
                            }
                        }
                    }
                }
                Section("Note") {
                    TextField("Facultatif", text: noteBinding, axis: .vertical)
                        .lineLimit(1...4)
                }
                if !isNew {
                    Section {
                        Button("Supprimer cette entrée", role: .destructive) {
                            model.delete(draft.id)
                            dismiss()
                        }
                    }
                }
            }
            .scrollContentBackground(.hidden)
            .background(Theme.background)
            .navigationTitle(isNew ? "Ajouter" : "Modifier")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Annuler") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Enregistrer") { save() }
                        .disabled(draft.kind.needsMachine && draft.machineID == nil)
                }
            }
        }
        .environment(\.locale, Locale(identifier: "fr_FR"))
    }

    @ViewBuilder
    private var machineSection: some View {
        let machines = model.journal.setup.machines.filter { !$0.isArchived || $0.id == draft.machineID }
        Section(draft.kind == .conveyor ? "Endroit" : "Machine") {
            Picker("Machine", selection: machineBinding) {
                if draft.kind == .conveyor {
                    Text("Non précisé").tag(UUID?.none)
                }
                ForEach(machines) { machine in
                    Text(machine.name).tag(Optional(machine.id))
                }
            }
            if draft.kind == .refill || draft.kind == .pallet {
                let consumables = (model.journal.setup.machine(draft.machineID)?.consumables ?? [])
                    .filter { draft.kind == .refill || $0.usesPallets }
                Picker("Consommable", selection: $draft.consumableID) {
                    ForEach(consumables) { consumable in
                        Text(consumable.name).tag(Optional(consumable.id))
                    }
                }
            }
        }
    }

    /// Ce que l'app a lié à l'arrêt ; chaque lien peut être retiré.
    @ViewBuilder
    private var linkedSection: some View {
        if let links = draft.linkedIDs, !links.isEmpty {
            Section {
                ForEach(links, id: \.self) { id in
                    HStack {
                        Text(linkLabel(id))
                            .font(.subheadline)
                        Spacer()
                        Button {
                            let remaining = links.filter { $0 != id }
                            draft.linkedIDs = remaining.isEmpty ? nil : remaining
                        } label: {
                            Image(systemName: "minus.circle.fill")
                                .font(.title3)
                                .foregroundStyle(Palette.down)
                        }
                        .buttonStyle(.borderless)
                        .accessibilityLabel(Text("Retirer"))
                    }
                }
            } header: {
                Text("Lié à")
            } footer: {
                Text("Pannes, nettoyages, palettes, poubelles, convoyeur… notés pendant l'arrêt s'y lient tout seuls. Retire ce qui n'a pas causé l'arrêt.")
            }
        }
    }

    private func linkLabel(_ id: UUID) -> String {
        guard let linked = model.journal.entry(id: id) else { return "Entrée supprimée" }
        let setup = model.journal.setup
        let time = Fmt.clock(linked.start, calendar: model.calendar)
        let consumable = setup.consumable(linked.consumableID, machineID: linked.machineID)
        let machine = setup.machine(linked.machineID)?.name ?? ""
        switch linked.kind {
        case .breakdown:
            return "Panne \(machine) · \(time)"
        case .cleaning:
            return "Nettoyage \(machine) · \(time)"
        case .pallet:
            return "\(consumable?.supplyUnit.label ?? "Palette") \(Fmt.ofNoun(consumable?.name ?? "consommable")) · \(time)"
        case .refill:
            return "Remplissage \(Fmt.lowercasedName(consumable?.name ?? "")) · \(time)"
        case .custom:
            return "\(setup.action(linked.actionID)?.name ?? "Action") · \(time)"
        default:
            return "\(linked.kind.label) · \(time)"
        }
    }

    @ViewBuilder
    private var timeSection: some View {
        Section("Horaires") {
            DatePicker(draft.kind.isDuration ? "Début" : "Heure", selection: $draft.start)
            if draft.kind.isDuration {
                Toggle("En cours", isOn: $isOngoing)
                if !isOngoing {
                    DatePicker("Fin", selection: endBinding, in: draft.start...)
                    LabeledContent("Durée", value: Fmt.duration(endBinding.wrappedValue.timeIntervalSince(draft.start)))
                }
            }
        }
    }

    /// Changer de machine remet un consommable valide (pour un convoyeur : la zone suit le nom).
    private var machineBinding: Binding<UUID?> {
        Binding(
            get: { draft.machineID },
            set: { id in
                draft.machineID = id
                if draft.kind == .conveyor {
                    draft.reason = model.journal.setup.machine(id)?.name
                }
                if draft.kind == .refill || draft.kind == .pallet {
                    let consumables = model.journal.setup.machine(id)?.consumables ?? []
                    if !consumables.contains(where: { $0.id == draft.consumableID }) {
                        draft.consumableID = consumables.first(where: { draft.kind == .refill || $0.usesPallets })?.id
                    }
                }
            }
        )
    }

    /// Causes proposées, plus celle déjà choisie si elle n'est plus dans la liste.
    private var stopReasons: [String] {
        var reasons = Defaults.stopReasons
        if let reason = draft.reason, !reasons.contains(reason) { reasons.append(reason) }
        return reasons
    }

    private var endBinding: Binding<Date> {
        Binding(
            get: { max(draft.start, draft.end ?? Date()) },
            set: { draft.end = $0 }
        )
    }

    private var reasonBinding: Binding<String> {
        Binding(
            get: { draft.reason ?? "" },
            set: { draft.reason = $0.isEmpty ? nil : $0 }
        )
    }

    private var noteBinding: Binding<String> {
        Binding(
            get: { draft.note ?? "" },
            set: { draft.note = $0 }
        )
    }

    private func save() {
        var entry = draft
        if entry.kind.isDuration {
            entry.end = isOngoing ? nil : endBinding.wrappedValue
        }
        model.save(entry)
        dismiss()
    }
}
