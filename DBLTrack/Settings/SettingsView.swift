import DBLCore
import SwiftUI
import UniformTypeIdentifiers

struct SettingsView: View {
    @Environment(AppModel.self) private var model
    @State private var importing = false
    @State private var pendingBackup: Backup?
    @State private var confirmWipe = false
    @State private var importError: String?

    var body: some View {
        NavigationStack {
            Form {
                machinesSection
                Section {
                    NavigationLink {
                        ActionsEditor()
                    } label: {
                        LabeledContent("Actions rapides", value: "\(model.journal.setup.customActions.count)")
                    }
                    NavigationLink {
                        ReasonsEditor()
                    } label: {
                        LabeledContent("Causes de panne", value: "\(model.journal.setup.breakdownReasons.count)")
                    }
                } header: {
                    Text("Boutons")
                } footer: {
                    Text("Les actions rapides (appel maintenance, nettoyage…) se notent en un appui sur l'écran Poste.")
                }
                Section {
                    Toggle("Démarrer le poste à la 1re action", isOn: model.prefBinding(\.autoShift))
                    Toggle("Relancer la prod à la réparation", isOn: model.prefBinding(\.autoResumeProduction))
                    Toggle("Vibrations", isOn: model.prefBinding(\.haptics))
                    Toggle("Garder l'écran allumé", isOn: model.prefBinding(\.keepScreenOn))
                } header: {
                    Text("Poste")
                } footer: {
                    Text("Prod stoppée : l'arrêt se lie aux pannes en cours ; quand la dernière est réparée, la prod repart toute seule (si l'option est active). Écran allumé : pratique si l'iPhone est posé au poste. Un poste oublié est clos tout seul après 14 h.")
                }
                Section {
                    Toggle("Écran verrouillé et Dynamic Island", isOn: model.prefBinding(\.liveActivity))
                } header: {
                    Text("Sans déverrouiller")
                } footer: {
                    Text("Pendant le poste, l'écran verrouillé affiche tes machines : touche une machine pour signaler la panne ou la remise en route, ou les boutons WC, Pause et Convoyeur. Sur iOS 18, ajoute aussi les commandes DBLTrack au centre de contrôle ou au bouton Action, et dis « Toilettes dans DBLTrack » à Siri.")
                }
                dataSection
                Section {
                    LabeledContent("Version", value: Self.version)
                    LabeledContent("Données", value: "sur cet iPhone uniquement")
                }
            }
            .scrollContentBackground(.hidden)
            .background(Theme.background.ignoresSafeArea())
            .navigationTitle("Réglages")
            .toolbarBackground(Theme.background, for: .navigationBar)
            .fileImporter(isPresented: $importing, allowedContentTypes: [.json]) { result in
                handleImport(result)
            }
            .alert("Restaurer cette sauvegarde ?", isPresented: Binding(get: { pendingBackup != nil }, set: { if !$0 { pendingBackup = nil } })) {
                Button("Remplacer mes données", role: .destructive) {
                    if let backup = pendingBackup { model.restore(backup) }
                    pendingBackup = nil
                }
                Button("Annuler", role: .cancel) { pendingBackup = nil }
            } message: {
                Text("\(pendingBackup?.entries.count ?? 0) entrées. Le journal et les machines actuels seront remplacés.")
            }
            .alert("Import impossible", isPresented: Binding(get: { importError != nil }, set: { if !$0 { importError = nil } })) {
                Button("OK", role: .cancel) { importError = nil }
            } message: {
                Text(importError ?? "")
            }
            .confirmationDialog("Effacer tout le journal ?", isPresented: $confirmWipe, titleVisibility: .visible) {
                Button("Effacer le journal", role: .destructive) { model.wipeJournal() }
                Button("Annuler", role: .cancel) {}
            } message: {
                Text("Les machines et réglages sont gardés. Fais une sauvegarde avant si besoin.")
            }
        }
    }

    private var machinesSection: some View {
        Section {
            ForEach(model.journal.setup.machines) { machine in
                NavigationLink {
                    MachineEditor(machine: machine)
                } label: {
                    MachineSettingsRow(machine: machine)
                }
            }
            .onMove { source, destination in
                model.updateSetup { $0.machines.move(fromOffsets: source, toOffset: destination) }
            }
            Button {
                model.updateSetup { setup in
                    setup.machines.append(Machine(name: "Nouvelle machine", kind: .other, consumables: []))
                }
            } label: {
                Label("Ajouter une machine", systemImage: "plus.circle.fill")
            }
        } header: {
            HStack {
                Text("Machines")
                Spacer()
                EditButton().font(.caption.weight(.semibold))
            }
        } footer: {
            Text("Touche une machine pour la renommer, changer ses consommables ou la retirer du poste.")
        }
    }

    private var dataSection: some View {
        let journal = model.journal
        let calendar = model.calendar
        return Section {
            ShareLink(
                item: CSVFile(filename: "DBLTrack-journal.csv") {
                    CSVExport.make(entries: journal.entries, setup: journal.setup, calendar: calendar, now: Date())
                },
                preview: SharePreview("Journal DBL (CSV)", image: Image(systemName: "tablecells"))
            ) {
                Label("Exporter tout le journal (CSV)", systemImage: "tablecells")
            }
            ShareLink(
                item: BackupFile(filename: "DBLTrack-sauvegarde.json") {
                    try Backup(setup: journal.setup, entries: journal.entries, exportedAt: Date()).encoded()
                },
                preview: SharePreview("Sauvegarde DBLTrack", image: Image(systemName: "externaldrive.fill"))
            ) {
                Label("Faire une sauvegarde", systemImage: "externaldrive.fill")
            }
            Button {
                importing = true
            } label: {
                Label("Restaurer une sauvegarde…", systemImage: "arrow.down.doc.fill")
            }
            if journal.hasDemoEntries {
                Button(role: .destructive) {
                    model.removeDemo()
                } label: {
                    Label("Effacer les données d'exemple", systemImage: "sparkles")
                }
            } else if !journal.hasRealEntries {
                Button {
                    model.loadDemo()
                } label: {
                    Label("Essayer avec 3 semaines d'exemple", systemImage: "sparkles")
                }
            }
            Button(role: .destructive) {
                confirmWipe = true
            } label: {
                Label("Effacer tout le journal", systemImage: "trash")
            }
        } header: {
            Text("Données")
        } footer: {
            Text("Le journal reste sur l'iPhone (et dans sa sauvegarde iCloud). Le CSV s'ouvre dans Excel ou Numbers.")
        }
    }

    private func handleImport(_ result: Result<URL, Error>) {
        switch result {
        case .success(let url):
            let access = url.startAccessingSecurityScopedResource()
            defer { if access { url.stopAccessingSecurityScopedResource() } }
            do {
                pendingBackup = try Backup.decode(Data(contentsOf: url))
            } catch {
                importError = error.localizedDescription
            }
        case .failure(let error):
            importError = error.localizedDescription
        }
    }

    private static var version: String {
        let info = Bundle.main.infoDictionary
        let short = info?["CFBundleShortVersionString"] as? String ?? "?"
        let build = info?["CFBundleVersion"] as? String ?? "?"
        return "\(short) (\(build))"
    }
}

struct MachineSettingsRow: View {
    let machine: Machine

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: machine.kind.symbol)
                .foregroundStyle(machine.isArchived ? Theme.faint : Palette.running)
                .frame(width: 28)
            VStack(alignment: .leading, spacing: 2) {
                Text(machine.name)
                    .foregroundStyle(machine.isArchived ? Theme.faint : Theme.text)
                Text(subtitle)
                    .font(.caption)
                    .foregroundStyle(Theme.muted)
                    .lineLimit(1)
            }
        }
    }

    private var subtitle: String {
        if machine.isArchived { return "Retirée du poste" }
        let consumables = machine.consumables.map(\.name).joined(separator: ", ")
        return consumables.isEmpty ? machine.kind.label : "\(machine.kind.label) · \(consumables)"
    }
}
