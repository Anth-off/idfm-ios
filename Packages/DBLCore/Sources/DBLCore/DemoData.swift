import Foundation

/// Données d'exemple réalistes (postes du matin et d'après-midi, en semaine) pour découvrir les stats.
/// Toutes les entrées sont marquées `demo` et s'effacent d'un coup.
public enum DemoData {
    public static func make(setup: Setup, days: Int = 14, now: Date, calendar: Calendar, seed: UInt64 = 2026) -> [Entry] {
        var rng = SplitMix64(seed: seed)
        var entries: [Entry] = []
        let today = calendar.startOfDay(for: now)
        let machines = setup.activeMachines
        for offset in stride(from: days, through: 1, by: -1) {
            guard let day = calendar.date(byAdding: .day, value: -offset, to: today) else { continue }
            let weekday = Fmt.mondayBasedWeekday(day, calendar: calendar)
            if weekday >= 6 { continue }
            let week = calendar.component(.weekOfYear, from: day)
            let startHour = week % 2 == 0 ? 5 : 13
            guard let shiftStart = calendar.date(byAdding: .minute, value: startHour * 60 + Int.random(in: 0...12, using: &rng), to: day) else { continue }
            let shiftEnd = shiftStart.addingTimeInterval(TimeInterval(7 * 3600 + Int.random(in: 0...25, using: &rng) * 60))
            entries.append(Entry(kind: .shift, start: shiftStart, end: shiftEnd, demo: true))
            for machine in machines where machine.countsParcels {
                entries.append(Entry(
                    kind: .count,
                    start: shiftEnd.addingTimeInterval(-60),
                    machineID: machine.id,
                    demo: true,
                    quantity: Int.random(in: 850...1450, using: &rng)
                ))
            }
            entries += dayEntries(setup: setup, machines: machines, from: shiftStart, to: shiftEnd, rng: &rng)
        }
        return entries.map { entry in
            var e = entry
            e.start = Journal.normalize(e.start)
            e.end = e.end.map(Journal.normalize)
            return e
        }.sorted { $0.start < $1.start }
    }

    static func dayEntries(setup: Setup, machines: [Machine], from start: Date, to end: Date, rng: inout SplitMix64) -> [Entry] {
        var entries: [Entry] = []
        let length = end.timeIntervalSince(start)
        func at(_ seconds: TimeInterval) -> Date { start.addingTimeInterval(seconds) }

        // Pause repas au milieu du poste, puis toilettes en dehors de la pause.
        let pauseStart = 3.5 * 3600 + Double(Int.random(in: -1800...1800, using: &rng))
        let pauseLength = Double(Int.random(in: 15...25, using: &rng) * 60)
        entries.append(Entry(kind: .pause, start: at(pauseStart), end: at(pauseStart + pauseLength), demo: true))
        for _ in 0..<Int.random(in: 1...3, using: &rng) {
            let t = Double.random(in: 1800...(length - 1800), using: &rng)
            let duration = Double(Int.random(in: 180...480, using: &rng))
            if t + duration > pauseStart - 60 && t < pauseStart + pauseLength + 60 { continue }
            entries.append(Entry(kind: .toilet, start: at(t), end: at(t + duration), demo: true))
        }

        // Déblocages de convoyeur, plus fréquents en milieu de poste.
        for _ in 0..<Int.random(in: 3...9, using: &rng) {
            let t = Bool.random(using: &rng)
                ? Double.random(in: 2 * 3600...(4.5 * 3600), using: &rng)
                : Double.random(in: 600...(length - 600), using: &rng)
            entries.append(Entry(kind: .conveyor, start: at(t), demo: true))
        }

        for (index, machine) in machines.enumerated() {
            // Pannes : la 4e machine est la plus capricieuse.
            let weights = index == 3 ? [25, 35, 25, 15] : [50, 32, 14, 4]
            let count = weighted(weights, rng: &rng)
            var busyUntil: TimeInterval = 0
            for t in (0..<count).map({ _ in Double.random(in: 900...(length - 1800), using: &rng) }).sorted() {
                guard t > busyUntil + 300 else { continue }
                let duration = min(2400, 90 + Double.random(in: 0...1, using: &rng) * Double.random(in: 0...1, using: &rng) * 1800)
                let reason = Bool.random(using: &rng) || index == 3 ? setup.breakdownReasons.randomElement(using: &rng) : nil
                entries.append(Entry(kind: .breakdown, start: at(t), end: at(t + duration), machineID: machine.id, reason: reason, demo: true))
                if duration > 900, let call = setup.customActions.first(where: { $0.name != Defaults.trashActionName }) {
                    entries.append(Entry(kind: .custom, start: at(t + 120), actionID: call.id, demo: true))
                }
                busyUntil = t + duration
            }
            if machine.showsCleaning, Double.random(in: 0...1, using: &rng) < 0.6 {
                let t = length - Double.random(in: 1500...4200, using: &rng)
                let duration = Double(Int.random(in: 6...18, using: &rng) * 60)
                if t > busyUntil + 120 {
                    entries.append(Entry(kind: .cleaning, start: at(t), end: at(t + duration), machineID: machine.id, demo: true))
                }
            }
            if machine.showsJam {
                for _ in 0..<Int.random(in: 0...(machine.kind == .printer ? 4 : 2), using: &rng) {
                    entries.append(Entry(kind: .jam, start: at(Double.random(in: 600...(length - 600), using: &rng)), machineID: machine.id, demo: true))
                }
            }
            for consumable in machine.consumables {
                let rhythm = refillRhythm(machine.kind, consumable)
                var t = Double(Int.random(in: 600...1800, using: &rng))
                while rhythm > 0, t < length - 300 {
                    entries.append(Entry(kind: .refill, start: at(t), machineID: machine.id, consumableID: consumable.id, demo: true))
                    t += rhythm * Double.random(in: 0.75...1.3, using: &rng)
                }
                if consumable.usesPallets {
                    let palletRhythm = machine.kind == .printer ? 4.5 * 3600 : 3 * 3600
                    var p = Double.random(in: 3600...(2.5 * 3600), using: &rng)
                    while p < length - 600 {
                        entries.append(Entry(kind: .pallet, start: at(p), machineID: machine.id, consumableID: consumable.id, demo: true))
                        p += palletRhythm * Double.random(in: 0.8...1.25, using: &rng)
                    }
                }
            }
        }

        // Arrêts de prod : pendant une partie des pannes, et parfois sans panne (palette, poubelles…).
        var stopBusyUntil = Date.distantPast
        for breakdown in entries.filter({ $0.kind == .breakdown }).sorted(by: { $0.start < $1.start }) {
            guard let end = breakdown.end, breakdown.start > stopBusyUntil,
                  Double.random(in: 0...1, using: &rng) < 0.45 else { continue }
            let stopStart = breakdown.start.addingTimeInterval(Double(Int.random(in: 20...90, using: &rng)))
            let stopEnd = end.addingTimeInterval(Double(Int.random(in: 0...60, using: &rng)))
            guard stopEnd > stopStart.addingTimeInterval(30) else { continue }
            entries.append(Entry(kind: .stop, start: stopStart, end: stopEnd, demo: true, linkedIDs: [breakdown.id]))
            stopBusyUntil = stopEnd
        }
        if Double.random(in: 0...1, using: &rng) < 0.5 {
            let t = Double.random(in: 1800...(length - 2400), using: &rng)
            let stopStart = at(t)
            if stopStart > stopBusyUntil {
                let causes = Defaults.stopReasons.filter { $0 != "Autre" }
                let cause = causes.randomElement(using: &rng) ?? "Manque de cartons"
                var linked: [UUID]?
                if cause == Defaults.trashActionName, let trash = setup.customActions.first(where: { $0.name == Defaults.trashActionName }) {
                    let event = Entry(kind: .custom, start: at(t + 30), actionID: trash.id, demo: true)
                    entries.append(event)
                    linked = [event.id]
                }
                entries.append(Entry(kind: .stop, start: stopStart, end: at(t + Double(Int.random(in: 240...900, using: &rng))),
                                     reason: linked == nil ? cause : nil, demo: true, linkedIDs: linked))
            }
        }

        if let trash = setup.customActions.first(where: { $0.name == Defaults.trashActionName }),
           Double.random(in: 0...1, using: &rng) < 0.7 {
            entries.append(Entry(kind: .custom, start: at(Double.random(in: 3600...(length - 1200), using: &rng)), actionID: trash.id, demo: true))
        }
        if Double.random(in: 0...1, using: &rng) < 0.25 {
            entries.append(Entry(kind: .note, start: at(Double.random(in: 1800...(length - 1800), using: &rng)), note: "Changement de format cartons", demo: true))
        }
        return entries
    }

    /// Secondes entre deux remplissages (0 = jamais pendant un poste).
    static func refillRhythm(_ kind: MachineKind, _ consumable: Consumable) -> TimeInterval {
        let name = consumable.name.lowercased()
        if name.contains("toner") || name.contains("encre") { return 0 }
        switch kind {
        case .printer: return 55 * 60
        case .lidder: return 40 * 60
        case .separator: return 65 * 60
        case .other: return 90 * 60
        }
    }

    static func weighted(_ weights: [Int], rng: inout SplitMix64) -> Int {
        let total = weights.reduce(0, +)
        var pick = Int.random(in: 0..<total, using: &rng)
        for (value, weight) in weights.enumerated() {
            if pick < weight { return value }
            pick -= weight
        }
        return 0
    }
}

/// Générateur pseudo-aléatoire reproductible.
struct SplitMix64: RandomNumberGenerator {
    var state: UInt64

    init(seed: UInt64) { state = seed }

    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
}
