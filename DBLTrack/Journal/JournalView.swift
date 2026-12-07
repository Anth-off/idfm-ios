import DBLCore
import SwiftUI

/// Le suivi de la journée en cours, l'historique et l'ajout manuel.
struct JournalView: View {
    @Environment(AppModel.self) private var model
    @State private var newEntry: Entry?

    var body: some View {
        NavigationStack {
            DayDetailView(day: model.focusDay())
                .navigationTitle("Journal")
                .toolbarBackground(Theme.background, for: .navigationBar)
                .toolbar {
                    ToolbarItem(placement: .topBarLeading) {
                        NavigationLink {
                            HistoryView()
                        } label: {
                            Label("Historique", systemImage: "calendar")
                        }
                    }
                    ToolbarItem(placement: .topBarTrailing) {
                        AddEntryMenu { entry in newEntry = entry }
                    }
                }
                .sheet(item: $newEntry) { entry in
                    EntryEditor(entry: entry, isNew: true)
                }
        }
    }
}

/// Menu « + » : ajouter une entrée oubliée.
struct AddEntryMenu: View {
    @Environment(AppModel.self) private var model
    let onPick: (Entry) -> Void

    private static let kinds: [EntryKind] = [.breakdown, .stop, .cleaning, .jam, .refill, .pallet, .conveyor, .count, .toilet, .pause, .custom, .note, .shift]

    var body: some View {
        Menu {
            ForEach(Self.kinds) { kind in
                Button {
                    onPick(makeEntry(kind))
                } label: {
                    Label(kind.label, systemImage: kind.symbol)
                }
                .disabled(kind == .custom && model.journal.setup.customActions.isEmpty)
            }
        } label: {
            Label("Ajouter", systemImage: "plus")
        }
    }

    private func makeEntry(_ kind: EntryKind) -> Entry {
        let now = Journal.normalize(Date())
        let machine = model.journal.setup.activeMachines.first
        var entry = Entry(kind: kind, start: now)
        if kind.isDuration {
            entry.start = now.addingTimeInterval(kind == .shift ? -7 * 3600 : -10 * 60)
            entry.end = now
        }
        if kind.needsMachine {
            entry.machineID = machine?.id
        }
        if kind == .refill || kind == .pallet {
            let consumables = machine?.consumables ?? []
            entry.consumableID = (kind == .pallet ? consumables.first(where: \.usesPallets) : nil)?.id ?? consumables.first?.id
        }
        if kind == .custom {
            entry.actionID = model.journal.setup.customActions.first?.id
        }
        return entry
    }
}

/// Bilan complet d'une journée.
struct DayDetailView: View {
    @Environment(AppModel.self) private var model
    let day: Date
    @State private var editing: Entry?

    var body: some View {
        TimelineView(.periodic(from: .now, by: 60)) { context in
            DayDetailContent(report: model.report(for: day, now: context.date), now: context.date) { entry in
                editing = entry
            }
        }
        .background(Theme.background.ignoresSafeArea())
        .sheet(item: $editing) { entry in
            EntryEditor(entry: entry, isNew: false)
        }
    }
}

struct DayDetailContent: View {
    @Environment(AppModel.self) private var model
    let report: DayReport
    let now: Date
    let onEdit: (Entry) -> Void

    var body: some View {
        ScrollView {
            VStack(spacing: 16) {
                DayHeader(report: report, now: now)
                if report.hasActivity {
                    let insights = Insights.day(report)
                    if !insights.isEmpty {
                        InsightsCard(lines: insights)
                    }
                    Group {
                        ParcelsDayCard(report: report)
                        ProductionDayCard(report: report)
                    }
                    DayTimelineCard(report: report, now: now)
                    MachinesDayCard(report: report)
                    ConsumablesDayCard(report: report, now: now)
                    PersonalDayCard(report: report)
                    HourlyCard(report: report)
                    EntriesCard(report: report, onEdit: onEdit)
                    Group {
                        ShareDayCard(report: report)
                        DeleteDayButton(day: report.day)
                    }
                } else {
                    ContentUnavailableView(
                        "Rien de noté",
                        systemImage: "tray",
                        description: Text("Les actions de la journée apparaîtront ici, avec le bilan et les graphiques.")
                    )
                    .padding(.top, 30)
                }
            }
            .padding(16)
            .padding(.bottom, 90)
        }
        .scrollIndicators(.hidden)
    }
}

struct DayHeader: View {
    @Environment(AppModel.self) private var model
    let report: DayReport
    let now: Date

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                Text(Fmt.relativeDay(report.day, now: now, calendar: model.calendar))
                    .font(Theme.display(30))
                    .foregroundStyle(Theme.text)
                Text(hoursText)
                    .font(.subheadline)
                    .foregroundStyle(Theme.muted)
            }
            if report.hasActivity {
                KPIGrid {
                    KPITile(title: "Dispo machines", value: report.availability.map(Fmt.percent) ?? "—", tint: Theme.availabilityColor(report.availability))
                    KPITile(title: "Prod en marche", value: report.productionAvailability.map(Fmt.percent) ?? "—", tint: Theme.availabilityColor(report.productionAvailability))
                    KPITile(title: "Prod perdue", value: Fmt.duration(report.stopDuration), tint: report.stopDuration > 0 ? Palette.stop : Theme.text)
                    KPITile(title: "Pannes", value: "\(report.breakdownCount)", tint: report.breakdownCount > 0 ? Palette.down : Theme.text)
                    KPITile(title: "Arrêt machines", value: Fmt.duration(report.totalStoppedTime), tint: report.totalStoppedTime > 0 ? Palette.down : Theme.text)
                    KPITile(title: "Bourrages", value: "\(report.jamCount)", tint: Palette.jam)
                    KPITile(title: "Convoyeur", value: "\(report.conveyorCount)", tint: Palette.conveyor)
                    KPITile(title: "Remplissages", value: "\(report.refillCount)", tint: Palette.refill)
                    KPITile(title: "Palettes/cartons", value: "\(report.palletCount)", tint: Palette.pallet)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var hoursText: String {
        guard let start = report.start else { return "Pas encore d'activité" }
        let end = report.end.map { Fmt.clock($0, calendar: model.calendar) } ?? "en cours"
        return "\(Fmt.clock(start, calendar: model.calendar)) → \(end) · \(Fmt.duration(report.activeDuration))"
    }
}

struct InsightsCard: View {
    let lines: [String]

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            SectionTitle("À retenir")
            ForEach(lines, id: \.self) { line in
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Image(systemName: "sparkle")
                        .font(.system(size: 11, weight: .bold))
                        .foregroundStyle(Palette.refill)
                    Text(line)
                        .font(.system(size: 15))
                        .foregroundStyle(Theme.text)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .card()
    }
}

/// Temps de prod perdu dans la journée, par cause.
struct ProductionDayCard: View {
    let report: DayReport

    var body: some View {
        if report.stopCount > 0 {
            VStack(alignment: .leading, spacing: 12) {
                SectionTitle("Arrêts de prod", trailing: Fmt.plural(report.stopCount, "arrêt", "arrêts"))
                HStack(spacing: 8) {
                    KPITile(title: "Prod perdue", value: Fmt.duration(report.stopDuration), tint: Palette.stop)
                    KPITile(title: "Prod en marche", value: report.productionAvailability.map(Fmt.percent) ?? "—", tint: Theme.availabilityColor(report.productionAvailability))
                }
                ForEach(report.stopCauses) { cause in
                    StopCauseRow(cause: cause, total: report.stopDuration)
                }
                if report.breakdownCount > 0 {
                    Text("\(report.breakdownsStoppingProd) panne\(report.breakdownsStoppingProd > 1 ? "s" : "") sur \(report.breakdownCount) \(report.breakdownsStoppingProd > 1 ? "ont" : "a") stoppé la prod.")
                        .font(.system(size: 12))
                        .foregroundStyle(Theme.muted)
                }
            }
            .card()
        }
    }
}

struct StopCauseRow: View {
    let cause: StopCauseStats
    let total: TimeInterval

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(cause.cause)
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(Theme.text)
                    .lineLimit(1)
                Spacer()
                Text(Fmt.duration(cause.duration))
                    .font(.system(size: 14, weight: .bold))
                    .monospacedDigit()
                    .foregroundStyle(Palette.stop)
            }
            GeometryReader { proxy in
                ZStack(alignment: .leading) {
                    Capsule().fill(Theme.raised)
                    Capsule()
                        .fill(Palette.stop)
                        .frame(width: proxy.size.width * CGFloat(total > 0 ? min(1, cause.duration / total) : 0))
                }
            }
            .frame(height: 6)
            Text(Fmt.plural(cause.count, "arrêt", "arrêts"))
                .font(.system(size: 11))
                .foregroundStyle(Theme.muted)
        }
    }
}

struct MachinesDayCard: View {
    let report: DayReport

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            SectionTitle("Machines", trailing: report.totalStoppedTime > 0 ? "\(Fmt.duration(report.totalStoppedTime)) à l'arrêt" : nil)
            ForEach(report.machines) { stats in
                MachineDayRow(stats: stats, active: report.activeDuration)
            }
        }
        .card()
    }
}

struct MachineDayRow: View {
    let stats: MachineDayStats
    let active: TimeInterval

    var body: some View {
        let availability = stats.availability
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(stats.machine.name)
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(Theme.text)
                if stats.isDown {
                    Text("en panne")
                        .font(.system(size: 11, weight: .heavy))
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(Palette.down, in: Capsule())
                        .foregroundStyle(Color.white)
                }
                Spacer()
                Text(availability.map(Fmt.percent) ?? "—")
                    .font(.system(size: 15, weight: .bold))
                    .monospacedDigit()
                    .foregroundStyle(Theme.availabilityColor(availability))
            }
            GeometryReader { proxy in
                ZStack(alignment: .leading) {
                    Capsule().fill(Theme.raised)
                    Capsule()
                        .fill(Theme.availabilityColor(availability))
                        .frame(width: proxy.size.width * CGFloat(availability ?? 0))
                }
            }
            .frame(height: 6)
            Text(detail)
                .font(.system(size: 12))
                .foregroundStyle(Theme.muted)
        }
    }

    private var detail: String {
        var parts = [Fmt.plural(stats.breakdowns.count, "panne", "pannes")]
        if stats.downtime > 0 { parts.append("\(Fmt.duration(stats.downtime)) de panne") }
        if stats.cleaningTime > 0 { parts.append("nettoyage \(Fmt.duration(stats.cleaningTime))") }
        if let mttr = stats.mttr { parts.append("moy. \(Fmt.duration(mttr))") }
        if stats.jams > 0 { parts.append(Fmt.plural(stats.jams, "bourrage", "bourrages")) }
        return parts.joined(separator: " · ")
    }
}

struct ConsumablesDayCard: View {
    let report: DayReport
    let now: Date

    var body: some View {
        let active = report.consumables.filter { $0.refills > 0 || $0.pallets > 0 }
        VStack(alignment: .leading, spacing: 12) {
            SectionTitle("Consommables")
            if active.isEmpty {
                Text("Aucun remplissage noté.")
                    .font(.subheadline)
                    .foregroundStyle(Theme.muted)
            }
            ForEach(active) { stats in
                HStack(alignment: .top, spacing: 12) {
                    Image(systemName: stats.consumable.symbol)
                        .font(.system(size: 15, weight: .bold))
                        .foregroundStyle(Palette.refill)
                        .frame(width: 34, height: 34)
                        .background(Palette.refill.opacity(0.14), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                    VStack(alignment: .leading, spacing: 2) {
                        Text("\(stats.consumable.name) · \(stats.machineName)")
                            .font(.system(size: 15, weight: .semibold))
                            .foregroundStyle(Theme.text)
                        Text(detail(stats))
                            .font(.system(size: 12))
                            .foregroundStyle(Theme.muted)
                    }
                    Spacer()
                    VStack(alignment: .trailing, spacing: 2) {
                        Text("×\(stats.refills)")
                            .font(.system(size: 16, weight: .heavy))
                            .foregroundStyle(Palette.refill)
                        if stats.pallets > 0 {
                            Text(Fmt.plural(stats.pallets, stats.consumable.supplyUnit.noun, stats.consumable.supplyUnit.plural))
                                .font(.system(size: 12, weight: .bold))
                                .foregroundStyle(Palette.pallet)
                        }
                    }
                }
            }
        }
        .card()
    }

    private func detail(_ stats: ConsumableStats) -> String {
        var parts: [String] = []
        if let average = stats.averageRefillInterval { parts.append("toutes les \(Fmt.duration(average))") }
        if let last = stats.lastRefill { parts.append("dernier \(Fmt.ago(last, now: now))") }
        return parts.isEmpty ? "1 remplissage" : parts.joined(separator: " · ")
    }
}

struct PersonalDayCard: View {
    let report: DayReport

    var body: some View {
        if report.toilet.count > 0 || report.pause.count > 0 {
            VStack(alignment: .leading, spacing: 12) {
                SectionTitle("Pauses perso")
                HStack(spacing: 8) {
                    KPITile(title: "Toilettes", value: Fmt.duration(report.toilet.total), tint: Palette.toilet, symbol: EntryKind.toilet.symbol)
                    KPITile(title: "Pauses", value: Fmt.duration(report.pause.total), tint: Palette.pause, symbol: EntryKind.pause.symbol)
                }
                Text(personalDetail)
                    .font(.system(size: 12))
                    .foregroundStyle(Theme.muted)
            }
            .card()
        }
    }

    private var personalDetail: String {
        var parts: [String] = []
        if let average = report.toilet.average {
            parts.append("Toilettes : \(report.toilet.count)×, \(Fmt.duration(average)) en moyenne")
        }
        if report.pause.count > 0 {
            parts.append("Pauses : \(report.pause.count)×")
        }
        return parts.joined(separator: " · ")
    }
}

/// Liste chronologique de la journée ; un appui pour modifier.
struct EntriesCard: View {
    @Environment(AppModel.self) private var model
    let report: DayReport
    let onEdit: (Entry) -> Void

    var body: some View {
        let entries = (report.entries + report.shifts).sorted { $0.start > $1.start }
        VStack(alignment: .leading, spacing: 4) {
            SectionTitle("Toutes les actions", trailing: "\(entries.count)")
                .padding(.bottom, 6)
            ForEach(entries) { entry in
                Button {
                    onEdit(entry)
                } label: {
                    EntryRow(entry: entry)
                }
                .buttonStyle(.plain)
                .contextMenu {
                    Button {
                        onEdit(entry)
                    } label: {
                        Label("Modifier", systemImage: "pencil")
                    }
                    Button(role: .destructive) {
                        model.delete(entry.id)
                    } label: {
                        Label("Supprimer", systemImage: "trash")
                    }
                }
                if entry.id != entries.last?.id {
                    Divider().overlay(Theme.stroke)
                }
            }
        }
        .card()
    }
}

struct EntryRow: View {
    @Environment(AppModel.self) private var model
    let entry: Entry

    var body: some View {
        HStack(spacing: 12) {
            Text(Fmt.clock(entry.start, calendar: model.calendar))
                .font(.system(size: 14, weight: .semibold))
                .monospacedDigit()
                .foregroundStyle(Theme.muted)
                .frame(width: 46, alignment: .leading)
            Image(systemName: symbol)
                .font(.system(size: 13, weight: .bold))
                .foregroundStyle(entry.kind.tint)
                .frame(width: 30, height: 30)
                .background(entry.kind.tint.opacity(0.15), in: RoundedRectangle(cornerRadius: 9, style: .continuous))
            VStack(alignment: .leading, spacing: 1) {
                Text(title)
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(Theme.text)
                    .lineLimit(1)
                if let detail {
                    Text(detail)
                        .font(.system(size: 12))
                        .foregroundStyle(entry.isOpen ? entry.kind.tint : Theme.muted)
                        .lineLimit(2)
                }
            }
            Spacer(minLength: 0)
            Image(systemName: "chevron.right")
                .font(.system(size: 11, weight: .bold))
                .foregroundStyle(Theme.faint)
        }
        .padding(.vertical, 8)
        .contentShape(Rectangle())
    }

    private var symbol: String {
        if entry.kind == .custom, let action = model.journal.setup.action(entry.actionID) { return action.symbol }
        if entry.kind == .pallet, let consumable = model.journal.setup.consumable(entry.consumableID, machineID: entry.machineID) {
            return consumable.supplyUnit.symbol
        }
        return entry.kind.symbol
    }

    private var title: String {
        let setup = model.journal.setup
        let machine = setup.machine(entry.machineID)?.name
        switch entry.kind {
        case .breakdown, .jam, .cleaning, .count:
            return "\(entry.kind.label) · \(machine ?? "?")"
        case .refill:
            let name = setup.consumable(entry.consumableID, machineID: entry.machineID)?.name ?? "Consommable"
            return "\(name) · \(machine ?? "?")"
        case .pallet:
            let consumable = setup.consumable(entry.consumableID, machineID: entry.machineID)
            let unit = consumable?.supplyUnit ?? .pallet
            return "\(unit.label) \(Fmt.ofNoun(consumable?.name ?? "consommable")) · \(machine ?? "?")"
        case .custom:
            return setup.action(entry.actionID)?.name ?? "Action"
        case .conveyor:
            return entry.reason.map { "Convoyeur · \($0)" } ?? entry.kind.label
        case .stop:
            let linked = model.linkedSummary(entry)
            if !linked.isEmpty { return "Arrêt de prod · \(linked)" }
            return entry.reason.map { "Arrêt de prod · \($0)" } ?? entry.kind.label
        default:
            return entry.kind.label
        }
    }

    private var detail: String? {
        var parts: [String] = []
        if entry.kind.isDuration {
            if let end = entry.end {
                parts.append("\(Fmt.duration(end.timeIntervalSince(entry.start))) · jusqu'à \(Fmt.clock(end, calendar: model.calendar))")
            } else {
                parts.append("en cours")
            }
        }
        if entry.kind == .count, let quantity = entry.quantity { parts.append("\(Fmt.number(quantity)) colis") }
        if entry.kind == .breakdown, let reason = entry.reason { parts.append(reason) }
        if let note = entry.note { parts.append(note) }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }
}

struct ShareDayCard: View {
    @Environment(AppModel.self) private var model
    let report: DayReport

    var body: some View {
        let calendar = model.calendar
        let journal = model.journal
        let day = report.day
        let text = ShiftReport.text(report, calendar: calendar, now: Date())
        VStack(alignment: .leading, spacing: 10) {
            SectionTitle("Partager")
            ShareLink(item: text, subject: Text("Poste DBL"), message: nil) {
                Label("Envoyer le bilan du poste", systemImage: "square.and.arrow.up")
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(BigButtonStyle(tint: Palette.running))
            ShareLink(
                item: CSVFile(filename: "DBL-\(JournalStore.monthKey(day, calendar: calendar))-\(calendar.component(.day, from: day)).csv") {
                    let dayEntries = journal.workDay(day, now: Date(), calendar: calendar)
                    return CSVExport.make(entries: dayEntries.shifts + dayEntries.entries, setup: journal.setup, calendar: calendar, now: Date())
                },
                preview: SharePreview("Journal du poste (CSV)", image: Image(systemName: "tablecells"))
            ) {
                Label("Exporter la journée en CSV", systemImage: "tablecells")
                    .font(.system(size: 15, weight: .semibold))
                    .frame(maxWidth: .infinity, minHeight: 44)
            }
            .foregroundStyle(Theme.text)
        }
        .card()
    }
}
