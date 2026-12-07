import Foundation

/// Export tableur : séparateur « ; » et virgule décimale pour Excel en français.
public enum CSVExport {
    public static let header = ["Date", "Début", "Fin", "Durée (min)", "Type", "Machine", "Consommable", "Détail", "Note", "Quantité"]

    public static func make(entries: [Entry], setup: Setup, calendar: Calendar, now: Date) -> String {
        var lines = [header.joined(separator: ";")]
        var byID: [UUID: Entry] = [:]
        for entry in entries { byID[entry.id] = entry }
        for entry in entries.sorted(by: { $0.start < $1.start }) {
            let machine = setup.machine(entry.machineID)
            let consumable = setup.consumable(entry.consumableID, machineID: entry.machineID)
            var end = ""
            var minutes = ""
            if entry.kind.isDuration {
                end = entry.end.map { Fmt.clock($0, calendar: calendar) } ?? "en cours"
                minutes = decimal(Fmt.minutes(entry.duration(now: now)))
            }
            let detail: String
            switch entry.kind {
            case .custom:
                detail = setup.action(entry.actionID)?.name ?? "Action supprimée"
            case .stop:
                let causes = (entry.linkedIDs ?? []).compactMap { byID[$0] }.map { linked -> String in
                    switch linked.kind {
                    case .breakdown: return "panne \(setup.machine(linked.machineID)?.name ?? "?")"
                    case .cleaning: return "nettoyage \(setup.machine(linked.machineID)?.name ?? "?")"
                    case .custom: return setup.action(linked.actionID)?.name.lowercased() ?? "action"
                    default: return linked.kind.label.lowercased()
                    }
                }
                detail = ([entry.reason].compactMap { $0 } + causes).joined(separator: ", ")
            default:
                detail = entry.reason ?? ""
            }
            let fields = [
                Fmt.numericDay(entry.start, calendar: calendar),
                Fmt.clock(entry.start, calendar: calendar),
                end,
                minutes,
                entry.kind == .pallet ? (consumable?.supplyUnit.change ?? entry.kind.label) : entry.kind.label,
                machine?.name ?? "",
                consumable?.name ?? "",
                detail,
                entry.note ?? "",
                entry.quantity.map(String.init) ?? "",
            ]
            lines.append(fields.map(escape).joined(separator: ";"))
        }
        return "\u{FEFF}" + lines.joined(separator: "\r\n") + "\r\n"
    }

    static func decimal(_ value: Double) -> String {
        let text = value == value.rounded() ? String(Int(value)) : String(format: "%.1f", value)
        return text.replacingOccurrences(of: ".", with: ",")
    }

    static func escape(_ field: String) -> String {
        guard field.contains(where: { $0 == ";" || $0 == "\"" || $0 == "\n" || $0 == "\r" }) else { return field }
        return "\"" + field.replacingOccurrences(of: "\"", with: "\"\"") + "\""
    }
}

/// Résumé texte d'une journée, à partager (SMS, WhatsApp, Teams, mail).
public enum ShiftReport {
    public static func text(_ r: DayReport, calendar: Calendar, now: Date) -> String {
        var lines: [String] = []
        lines.append("Poste DBL — \(Fmt.dayTitle(r.day, calendar: calendar, now: now))")
        if let start = r.start {
            let endText = r.end.map { Fmt.clock($0, calendar: calendar) } ?? "en cours"
            lines.append("Horaires : \(Fmt.clock(start, calendar: calendar)) → \(endText) (\(Fmt.duration(r.activeDuration)))")
        }
        if let total = r.parcelTotal {
            var line = "Colis : \(Fmt.number(total))"
            if r.parcels.count > 1 {
                line += " (" + r.parcels.map { "\($0.machine.name) \(Fmt.number($0.quantity))" }.joined(separator: " · ") + ")"
            }
            if let rate = r.parcelsPerHour { line += " · \(Fmt.rate(rate))/h" }
            lines.append(line)
        }
        if let availability = r.availability {
            lines.append("Disponibilité machines : \(Fmt.percent(availability))")
        }
        if r.breakdownCount == 0 {
            lines.append("Pannes : aucune")
        } else {
            lines.append("Pannes : \(r.breakdownCount) · \(Fmt.duration(r.totalDowntime)) d'arrêt")
            for m in r.machines where !m.breakdowns.isEmpty || m.downtime > 0 {
                let reasons = Array(Set(m.breakdowns.compactMap(\.reason))).sorted()
                var line = "  • \(m.machine.name) : \(m.breakdowns.count) (\(Fmt.duration(m.downtime)))"
                if !reasons.isEmpty { line += " — " + reasons.joined(separator: ", ") }
                if m.isDown { line += " — toujours en panne" }
                lines.append(line)
            }
        }
        if r.stopCount > 0 {
            var line = "Prod stoppée : \(Fmt.plural(r.stopCount, "fois", "fois")) · \(Fmt.duration(r.stopDuration))"
            let causes = r.stopCauses.prefix(4).map { "\($0.cause.replacingOccurrences(of: "Panne · ", with: "")) \(Fmt.duration($0.duration))" }
            if !causes.isEmpty { line += " (" + causes.joined(separator: ", ") + ")" }
            lines.append(line)
        }
        let cleaned = r.machines.filter { $0.cleaningTime > 0 }
        if !cleaned.isEmpty {
            lines.append("Nettoyages : " + cleaned.map { "\($0.machine.name) \(Fmt.duration($0.cleaningTime))" }.joined(separator: ", "))
        }
        if r.jamCount > 0 { lines.append("Bourrages : \(r.jamCount)") }
        if r.conveyorCount > 0 {
            var line = "Déblocages convoyeur : \(r.conveyorCount)"
            let zones = r.zones.filter { $0.zone != noZoneLabel }
            if !zones.isEmpty { line += " (" + zones.map { "\($0.zone) ×\($0.count)" }.joined(separator: ", ") + ")" }
            lines.append(line)
        }
        let refills = grouped(r.consumables, \.refills)
        if !refills.isEmpty { lines.append("Remplissages : " + refills) }
        let changes = supplyChanges(r.consumables)
        if !changes.isEmpty { lines.append("Changements : " + changes) }
        for action in r.actions { lines.append("\(action.name) : \(action.count)") }
        var personal: [String] = []
        if r.toilet.count > 0 { personal.append("toilettes \(r.toilet.count) (\(Fmt.duration(r.toilet.total)))") }
        if r.pause.count > 0 { personal.append("pauses \(r.pause.count) (\(Fmt.duration(r.pause.total)))") }
        if !personal.isEmpty { lines.append("Perso : " + personal.joined(separator: ", ")) }
        for note in r.notes {
            lines.append("Note \(Fmt.clock(note.start, calendar: calendar)) : \(note.note ?? "")")
        }
        return lines.joined(separator: "\n")
    }

    /// « 2 cartons de papier · 4 palettes de coiffes », cumulé par consommable.
    static func supplyChanges(_ stats: [ConsumableStats]) -> String {
        var order: [String] = []
        var totals: [String: (unit: SupplyUnit, name: String, count: Int)] = [:]
        for s in stats where s.pallets > 0 {
            let key = "\(s.consumable.supplyUnit.rawValue)|\(s.consumable.name)"
            if totals[key] == nil {
                order.append(key)
                totals[key] = (s.consumable.supplyUnit, s.consumable.name, 0)
            }
            totals[key]?.count += s.pallets
        }
        return order.compactMap { totals[$0] }.map { total in
            "\(Fmt.plural(total.count, total.unit.noun, total.unit.plural)) \(Fmt.ofNoun(total.name))"
        }.joined(separator: " · ")
    }

    /// « Coiffes ×12 · Papier ×6 », cumulé par nom de consommable.
    static func grouped(_ stats: [ConsumableStats], _ value: KeyPath<ConsumableStats, Int>) -> String {
        var order: [String] = []
        var totals: [String: Int] = [:]
        for s in stats where s[keyPath: value] > 0 {
            if totals[s.consumable.name] == nil { order.append(s.consumable.name) }
            totals[s.consumable.name, default: 0] += s[keyPath: value]
        }
        return order.map { "\($0) ×\(totals[$0] ?? 0)" }.joined(separator: " · ")
    }
}

/// Sauvegarde complète, lisible et réimportable.
public struct Backup: Codable, Sendable {
    public var format: String
    public var version: Int
    public var exportedAt: Date
    public var setup: Setup
    public var entries: [Entry]

    public static let formatName = "dbltrack-backup"

    public init(setup: Setup, entries: [Entry], exportedAt: Date) {
        format = Self.formatName
        version = 1
        self.exportedAt = exportedAt
        self.setup = setup
        self.entries = entries
    }

    public func encoded() throws -> Data {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return try encoder.encode(self)
    }

    public static func decode(_ data: Data) throws -> Backup {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let backup = try decoder.decode(Backup.self, from: data)
        guard backup.format == formatName else { throw BackupError.notABackup }
        return backup
    }
}

public enum BackupError: Error, LocalizedError {
    case notABackup

    public var errorDescription: String? {
        "Ce fichier n'est pas une sauvegarde DBLTrack."
    }
}
