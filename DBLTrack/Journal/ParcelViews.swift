import DBLCore
import SwiftUI

/// Saisie des colis passés sur chaque machine à compteur (les imprimantes), pour une journée.
struct ParcelCountSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    let day: Date
    @State private var values: [UUID: Int] = [:]
    @State private var loaded = false

    var body: some View {
        let machines = model.journal.setup.machines.filter { $0.countsParcels && !$0.isArchived }
        NavigationStack {
            Form {
                Section {
                    ForEach(machines) { machine in
                        HStack(spacing: 12) {
                            Label(machine.name, systemImage: machine.kind.symbol)
                            Spacer()
                            TextField("0", value: binding(machine.id), format: .number)
                                .keyboardType(.numberPad)
                                .multilineTextAlignment(.trailing)
                                .font(.system(size: 22, weight: .bold))
                                .frame(width: 120)
                        }
                        .padding(.vertical, 4)
                    }
                } header: {
                    Text("Colis passés")
                } footer: {
                    Text("Le nombre de colis affiché par chaque imprimante pour ce poste.")
                }
                Section {
                    LabeledContent("Total", value: Fmt.number(values.values.reduce(0, +)))
                        .font(.headline)
                }
            }
            .scrollDismissesKeyboard(.interactively)
            .scrollContentBackground(.hidden)
            .background(Theme.background)
            .navigationTitle("Colis · \(Fmt.relativeDay(day, now: Date(), calendar: model.calendar))")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Plus tard") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Enregistrer") {
                        var counts: [UUID: Int] = [:]
                        for machine in machines { counts[machine.id] = values[machine.id] ?? 0 }
                        model.saveParcelCounts(counts, day: day)
                        dismiss()
                    }
                    .bold()
                }
            }
            .onAppear {
                guard !loaded else { return }
                for stats in model.report(for: day).parcels { values[stats.machine.id] = stats.quantity }
                loaded = true
            }
        }
        .presentationDetents([.medium, .large])
    }

    private func binding(_ id: UUID) -> Binding<Int?> {
        Binding(
            get: { values[id] },
            set: { values[id] = $0 ?? 0 }
        )
    }
}

/// Colis de la journée : total, rythme, colis perdus pendant les arrêts, saisie.
struct ParcelsDayCard: View {
    @Environment(AppModel.self) private var model
    let report: DayReport
    @State private var editing = false

    var body: some View {
        let counting = model.journal.setup.machines.contains { $0.countsParcels && !$0.isArchived }
        if counting || report.parcelTotal != nil {
            VStack(alignment: .leading, spacing: 12) {
                SectionTitle("Colis", trailing: report.parcelTotal.map { "\(Fmt.number($0)) au total" })
                if report.parcelTotal != nil {
                    KPIGrid {
                        KPITile(title: "Colis", value: report.parcelTotal.map(Fmt.number) ?? "—", tint: Palette.running)
                        KPITile(title: "Par heure", value: report.parcelsPerHour.map(Fmt.rate) ?? "—", tint: Theme.text)
                        KPITile(title: "Perdus (arrêts)", value: report.parcelsLostEstimate.map(Fmt.number) ?? "0", tint: Palette.stop)
                    }
                    ForEach(report.parcels) { stats in
                        HStack {
                            Label(stats.machine.name, systemImage: stats.machine.kind.symbol)
                                .font(.system(size: 15, weight: .semibold))
                                .foregroundStyle(Theme.text)
                            Spacer()
                            Text(Fmt.number(stats.quantity))
                                .font(.system(size: 16, weight: .heavy))
                                .monospacedDigit()
                                .foregroundStyle(Palette.running)
                        }
                    }
                    if let rate = report.parcelsPerRunningHour, report.stopDuration > 0 {
                        Text("\(Fmt.rate(rate)) colis par heure où la prod tournait.")
                            .font(.system(size: 12))
                            .foregroundStyle(Theme.muted)
                    }
                }
                Button {
                    editing = true
                } label: {
                    Label(report.parcelTotal == nil ? "Noter les colis du poste" : "Modifier les colis", systemImage: EntryKind.count.symbol)
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(BigButtonStyle(tint: report.parcelTotal == nil ? Palette.running : Theme.raised, foreground: report.parcelTotal == nil ? Palette.ink : Theme.text))
            }
            .card()
            .sheet(isPresented: $editing) {
                ParcelCountSheet(day: report.day)
            }
        }
    }
}

/// Supprimer toute la journée, avec confirmation (et « Annuler » ensuite).
struct DeleteDayButton: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    let day: Date
    @State private var confirm = false

    var body: some View {
        Button(role: .destructive) {
            confirm = true
        } label: {
            Label("Supprimer cette journée", systemImage: "trash")
                .font(.system(size: 15, weight: .semibold))
                .frame(maxWidth: .infinity, minHeight: 48)
        }
        .foregroundStyle(Palette.down)
        .confirmationDialog("Supprimer toute la journée ?", isPresented: $confirm, titleVisibility: .visible) {
            Button("Supprimer la journée", role: .destructive) {
                model.deleteDay(day)
                dismiss()
            }
            Button("Annuler", role: .cancel) {}
        } message: {
            Text("Postes, pannes, arrêts, consommables, colis : tout ce qui a été noté ce jour-là. Tu pourras annuler juste après.")
        }
    }
}
