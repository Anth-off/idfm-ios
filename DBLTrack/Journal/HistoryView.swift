import DBLCore
import SwiftUI

/// Tous les postes, du plus récent au plus ancien.
struct HistoryView: View {
    @Environment(AppModel.self) private var model
    @State private var days: [DayReport]?
    @State private var pendingDelete: Date?

    var body: some View {
        List {
            if let days {
                ForEach(days) { report in
                    NavigationLink {
                        DayDetailView(day: report.day)
                            .navigationTitle(Fmt.shortDay(report.day, calendar: model.calendar))
                            .navigationBarTitleDisplayMode(.inline)
                    } label: {
                        HistoryRow(report: report)
                    }
                    .listRowBackground(Theme.surface)
                    .swipeActions(edge: .trailing) {
                        Button(role: .destructive) {
                            pendingDelete = report.day
                        } label: {
                            Label("Supprimer", systemImage: "trash")
                        }
                    }
                }
            }
        }
        .scrollContentBackground(.hidden)
        .background(Theme.background.ignoresSafeArea())
        .navigationTitle("Historique")
        .confirmationDialog(
            "Supprimer cette journée ?",
            isPresented: Binding(get: { pendingDelete != nil }, set: { if !$0 { pendingDelete = nil } }),
            titleVisibility: .visible
        ) {
            Button("Supprimer la journée", role: .destructive) {
                if let day = pendingDelete { model.deleteDay(day) }
                pendingDelete = nil
            }
            Button("Annuler", role: .cancel) { pendingDelete = nil }
        } message: {
            Text("Tout ce qui a été noté ce jour-là. Tu pourras annuler juste après.")
        }
        .overlay {
            if days == nil {
                ProgressView()
            } else if days?.isEmpty == true {
                ContentUnavailableView("Aucun poste", systemImage: "calendar", description: Text("Tes postes apparaîtront ici."))
            }
        }
        .task(id: model.revision) {
            let journal = model.journal
            let calendar = model.calendar
            let computed = await Task.detached(priority: .userInitiated) {
                Array(journal.periodReport(lastDays: nil, now: Date(), calendar: calendar).days.reversed())
            }.value
            days = computed
        }
    }
}

struct HistoryRow: View {
    @Environment(AppModel.self) private var model
    let report: DayReport

    var body: some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 3) {
                Text(Fmt.relativeDay(report.day, now: Date(), calendar: model.calendar))
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(Theme.text)
                Text(summary)
                    .font(.system(size: 12))
                    .foregroundStyle(Theme.muted)
                    .lineLimit(2)
            }
            Spacer()
            VStack(alignment: .trailing, spacing: 2) {
                Text(report.availability.map(Fmt.percent) ?? "—")
                    .font(Theme.display(22))
                    .foregroundStyle(Theme.availabilityColor(report.availability))
                Text("dispo")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(Theme.faint)
            }
        }
        .padding(.vertical, 4)
    }

    private var summary: String {
        var parts: [String] = []
        if let start = report.start {
            let end = report.end.map { Fmt.clock($0, calendar: model.calendar) } ?? "en cours"
            parts.append("\(Fmt.clock(start, calendar: model.calendar))→\(end)")
        }
        if let total = report.parcelTotal { parts.append("\(Fmt.number(total)) colis") }
        parts.append(Fmt.plural(report.breakdownCount, "panne", "pannes"))
        if report.totalDowntime > 0 { parts.append(Fmt.duration(report.totalDowntime)) }
        parts.append("convoyeur \(report.conveyorCount)")
        parts.append("\(report.refillCount) rempl.")
        return parts.joined(separator: " · ")
    }
}
