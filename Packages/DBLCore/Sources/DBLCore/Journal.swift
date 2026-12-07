import Foundation

/// De quoi revenir en arrière après une action : les entrées créées à supprimer,
/// et l'état d'avant des entrées modifiées ou supprimées.
public struct UndoRecord: Equatable, Sendable {
    public var inserted: [UUID]
    public var previous: [Entry]

    public init(inserted: [UUID] = [], previous: [Entry] = []) {
        self.inserted = inserted
        self.previous = previous
    }

    public var isEmpty: Bool { inserted.isEmpty && previous.isEmpty }

    mutating func remember(_ entry: Entry) {
        guard !inserted.contains(entry.id), !previous.contains(where: { $0.id == entry.id }) else { return }
        previous.append(entry)
    }
}

public enum ChangeKind: Equatable, Sendable {
    /// Une durée commence (panne, toilettes, pause, poste).
    case started
    /// Une durée se termine.
    case ended
    /// Double appui en moins de 10 s : la durée est effacée.
    case cancelled
    /// Un événement instantané est noté.
    case logged
    /// Rien à faire (poste déjà démarré…).
    case unchanged
}

public struct ActionResult: Equatable, Sendable {
    public var change: ChangeKind
    /// L'entrée concernée, dans son nouvel état (ou l'état effacé pour `.cancelled`).
    public var entry: Entry?
    public var undo: UndoRecord
    /// Le poste a été démarré automatiquement par cette action.
    public var autoStartedShift: Bool
    /// Autres durées fermées au passage (pause terminée en partant aux toilettes…).
    public var closed: [Entry]

    public init(change: ChangeKind, entry: Entry?, undo: UndoRecord, autoStartedShift: Bool = false, closed: [Entry] = []) {
        self.change = change
        self.entry = entry
        self.undo = undo
        self.autoStartedShift = autoStartedShift
        self.closed = closed
    }
}

/// Le journal du poste : la configuration et toutes les entrées, triées par début.
/// Toutes les règles métier (bascule panne / remise en route, poste automatique…) sont ici.
public struct Journal: Equatable, Sendable {
    /// Une durée plus courte que ça est un double appui : elle est effacée.
    public static let misTapThreshold: TimeInterval = 10
    /// Un poste ouvert depuis plus longtemps a été oublié : il est clos à sa dernière activité.
    public static let staleShiftLimit: TimeInterval = 14 * 3600
    /// Une action notée « il y a X min » peut avancer le début du poste de 3 h au plus.
    public static let retroShiftExtension: TimeInterval = 3 * 3600

    public var setup: Setup
    public private(set) var entries: [Entry]

    public init(setup: Setup, entries: [Entry] = []) {
        self.setup = setup
        self.entries = entries.sorted { $0.start < $1.start }
    }

    /// Les heures sont gardées à la seconde près (exports et sauvegardes sans perte).
    public static func normalize(_ date: Date) -> Date {
        Date(timeIntervalSince1970: date.timeIntervalSince1970.rounded(.down))
    }

    // MARK: - Lecture

    public var openShift: Entry? {
        entries.last { $0.kind == .shift && $0.end == nil }
    }

    public var openStop: Entry? {
        entries.last { $0.kind == .stop && $0.end == nil }
    }

    public var openPersonal: Entry? {
        entries.last { $0.kind.isPersonal && $0.end == nil }
    }

    public var openBreakdowns: [Entry] {
        entries.filter { $0.kind == .breakdown && $0.end == nil }
    }

    public var openCleanings: [Entry] {
        entries.filter { $0.kind == .cleaning && $0.end == nil }
    }

    public func openCleaning(machineID: UUID) -> Entry? {
        entries.last { $0.kind == .cleaning && $0.end == nil && $0.machineID == machineID }
    }

    public func openBreakdown(machineID: UUID) -> Entry? {
        entries.last { $0.kind == .breakdown && $0.end == nil && $0.machineID == machineID }
    }

    public func entry(id: UUID) -> Entry? {
        index(of: id).map { entries[$0] }
    }

    public var hasRealEntries: Bool { entries.contains { !$0.isDemo } }
    public var hasDemoEntries: Bool { entries.contains { $0.isDemo } }

    // MARK: - Actions

    /// Panne ↔ remise en route d'une machine.
    /// Une panne qui commence pendant un arrêt de prod y est liée ; avec `autoResume`, réparer la dernière
    /// panne liée relance la prod (l'arrêt se termine à la même heure, il est alors dans `closed`).
    public mutating func toggleBreakdown(machineID: UUID, at date: Date, autoShift: Bool, autoResume: Bool = true) -> ActionResult {
        let date = Self.normalize(date)
        var undo = UndoRecord()
        if var open = openBreakdown(machineID: machineID) {
            undo.remember(open)
            open.end = max(date, open.start)
            if open.duration(now: date) < Self.misTapThreshold {
                removeEntry(id: open.id)
                unlinkFromOpenStop(open.id, undo: &undo)
                return ActionResult(change: .cancelled, entry: open, undo: undo)
            }
            put(open)
            let resumed = autoResume ? resumeStopIfDone(after: open.id, at: date, undo: &undo) : nil
            return ActionResult(change: .ended, entry: open, undo: undo, closed: resumed.map { [$0] } ?? [])
        }
        let auto = ensureShift(at: date, autoShift: autoShift, undo: &undo)
        let entry = Entry(kind: .breakdown, start: date, machineID: machineID)
        insertSorted(entry)
        undo.inserted.append(entry.id)
        linkToOpenStop(entry.id, undo: &undo)
        return ActionResult(change: .started, entry: entry, undo: undo, autoStartedShift: auto)
    }

    /// Nettoyage d'une machine : début ↔ fin. La machine est à l'arrêt pendant ce temps ; comme une panne,
    /// le nettoyage se lie à l'arrêt de prod en cours et sa fin peut relancer la prod.
    public mutating func toggleCleaning(machineID: UUID, at date: Date, autoShift: Bool, autoResume: Bool = true) -> ActionResult {
        let date = Self.normalize(date)
        var undo = UndoRecord()
        if var open = openCleaning(machineID: machineID) {
            undo.remember(open)
            open.end = max(date, open.start)
            if open.duration(now: date) < Self.misTapThreshold {
                removeEntry(id: open.id)
                unlinkFromOpenStop(open.id, undo: &undo)
                return ActionResult(change: .cancelled, entry: open, undo: undo)
            }
            put(open)
            let resumed = autoResume ? resumeStopIfDone(after: open.id, at: date, undo: &undo) : nil
            return ActionResult(change: .ended, entry: open, undo: undo, closed: resumed.map { [$0] } ?? [])
        }
        let auto = ensureShift(at: date, autoShift: autoShift, undo: &undo)
        let entry = Entry(kind: .cleaning, start: date, machineID: machineID)
        insertSorted(entry)
        undo.inserted.append(entry.id)
        linkToOpenStop(entry.id, undo: &undo)
        return ActionResult(change: .started, entry: entry, undo: undo, autoStartedShift: auto)
    }

    /// Prod stoppée ↔ prod relancée. Un arrêt qui commence est lié aux pannes et à l'absence en cours ;
    /// ce qui est noté pendant l'arrêt (panne, palette, poubelles, convoyeur…) y est lié ensuite.
    public mutating func toggleProductionStop(at date: Date, autoShift: Bool) -> ActionResult {
        let date = Self.normalize(date)
        var undo = UndoRecord()
        if var open = openStop {
            undo.remember(open)
            open.end = max(date, open.start)
            if open.duration(now: date) < Self.misTapThreshold {
                removeEntry(id: open.id)
                return ActionResult(change: .cancelled, entry: open, undo: undo)
            }
            put(open)
            return ActionResult(change: .ended, entry: open, undo: undo)
        }
        let auto = ensureShift(at: date, autoShift: autoShift, undo: &undo)
        let links = openBreakdowns.map(\.id) + openCleanings.map(\.id) + (openPersonal.map { [$0.id] } ?? [])
        let entry = Entry(kind: .stop, start: date, linkedIDs: links.isEmpty ? nil : links)
        insertSorted(entry)
        undo.inserted.append(entry.id)
        return ActionResult(change: .started, entry: entry, undo: undo, autoStartedShift: auto)
    }

    /// Toilettes ou pause : une seule à la fois, la précédente est terminée au passage.
    public mutating func togglePersonal(_ kind: EntryKind, at date: Date, autoShift: Bool) -> ActionResult {
        precondition(kind.isPersonal, "togglePersonal attend .toilet ou .pause")
        let date = Self.normalize(date)
        var undo = UndoRecord()
        var closed: [Entry] = []
        if var open = openPersonal {
            undo.remember(open)
            open.end = max(date, open.start)
            let tooShort = open.duration(now: date) < Self.misTapThreshold
            if tooShort {
                removeEntry(id: open.id)
            } else {
                put(open)
            }
            if open.kind == kind {
                return ActionResult(change: tooShort ? .cancelled : .ended, entry: open, undo: undo)
            }
            if !tooShort { closed.append(open) }
        }
        let auto = ensureShift(at: date, autoShift: autoShift, undo: &undo)
        let entry = Entry(kind: kind, start: date)
        insertSorted(entry)
        undo.inserted.append(entry.id)
        linkToOpenStop(entry.id, undo: &undo)
        return ActionResult(change: .started, entry: entry, undo: undo, autoStartedShift: auto, closed: closed)
    }

    /// Événement instantané : remplissage, palette, convoyeur, bourrage, action perso, note.
    public mutating func log(
        _ kind: EntryKind,
        machineID: UUID? = nil,
        consumableID: UUID? = nil,
        actionID: UUID? = nil,
        reason: String? = nil,
        note: String? = nil,
        at date: Date,
        autoShift: Bool
    ) -> ActionResult {
        precondition(!kind.isDuration, "log attend un événement instantané")
        let date = Self.normalize(date)
        var undo = UndoRecord()
        let auto = ensureShift(at: date, autoShift: autoShift && kind != .note, undo: &undo)
        let entry = Entry(
            kind: kind,
            start: date,
            machineID: machineID,
            consumableID: consumableID,
            actionID: actionID,
            reason: Self.clean(reason),
            note: Self.clean(note)
        )
        insertSorted(entry)
        undo.inserted.append(entry.id)
        // Un remplissage est un geste courant : il n'est pas la cause d'un arrêt de prod.
        if Self.stopCauseKinds.contains(kind) {
            linkToOpenStop(entry.id, undo: &undo)
        }
        return ActionResult(change: .logged, entry: entry, undo: undo, autoStartedShift: auto)
    }

    public mutating func startShift(at date: Date) -> ActionResult {
        let date = Self.normalize(date)
        if let open = openShift {
            return ActionResult(change: .unchanged, entry: open, undo: UndoRecord())
        }
        let entry = Entry(kind: .shift, start: date)
        insertSorted(entry)
        return ActionResult(change: .started, entry: entry, undo: UndoRecord(inserted: [entry.id]))
    }

    /// Fin de poste : la pause ou les toilettes en cours sont terminées ;
    /// les pannes en cours aussi si `closeBreakdowns` (sinon elles restent ouvertes pour le poste suivant).
    public mutating func endShift(at date: Date, closeBreakdowns: Bool) -> ActionResult {
        let date = Self.normalize(date)
        guard var shift = openShift else {
            return ActionResult(change: .unchanged, entry: nil, undo: UndoRecord())
        }
        var undo = UndoRecord()
        undo.remember(shift)
        shift.end = max(date, shift.start)
        put(shift)
        var closed: [Entry] = []
        var toClose: [Entry] = []
        if let personal = openPersonal { toClose.append(personal) }
        if let stop = openStop { toClose.append(stop) }
        toClose.append(contentsOf: openCleanings)
        if closeBreakdowns { toClose.append(contentsOf: openBreakdowns) }
        for var entry in toClose {
            undo.remember(entry)
            entry.end = max(date, entry.start)
            put(entry)
            closed.append(entry)
        }
        return ActionResult(change: .ended, entry: shift, undo: undo, closed: closed)
    }

    /// Ferme un poste oublié (ouvert depuis plus de 14 h) à sa dernière activité.
    public mutating func closeStaleShift(now: Date) -> ActionResult? {
        guard var shift = openShift, now.timeIntervalSince(shift.start) > Self.staleShiftLimit else { return nil }
        var undo = UndoRecord()
        undo.remember(shift)
        var last = shift.start
        let from = entries.lowerBound(start: shift.start)
        for entry in entries[from...] where entry.id != shift.id {
            last = max(last, entry.start)
            if let end = entry.end { last = max(last, end) }
        }
        last = min(last, shift.start.addingTimeInterval(Self.staleShiftLimit))
        shift.end = last
        put(shift)
        var closed: [Entry] = []
        for var open in [openPersonal, openStop].compactMap({ $0 }) + openCleanings {
            undo.remember(open)
            open.end = max(open.start, last)
            put(open)
            closed.append(open)
        }
        return ActionResult(change: .ended, entry: shift, undo: undo, closed: closed)
    }

    // MARK: - Colis et journées

    /// Note le nombre de colis passés par machine pour la journée `day` (0 efface le comptage).
    /// Un comptage existant est mis à jour ; un nouveau est daté de `date` (fin du poste).
    @discardableResult
    public mutating func setParcelCounts(_ counts: [UUID: Int], day: Date, at date: Date, now: Date, calendar: Calendar) -> UndoRecord {
        var undo = UndoRecord()
        let existing = workDay(day, now: now, calendar: calendar).entries.filter { $0.kind == .count }
        for (machineID, quantity) in counts.sorted(by: { $0.key.uuidString < $1.key.uuidString }) {
            let current = existing.filter { $0.machineID == machineID }
            if quantity <= 0 {
                for entry in current {
                    undo.remember(entry)
                    removeEntry(id: entry.id)
                }
                continue
            }
            if var first = current.first {
                if first.quantity != quantity {
                    undo.remember(first)
                    first.quantity = quantity
                    put(first)
                }
                for extra in current.dropFirst() {
                    undo.remember(extra)
                    removeEntry(id: extra.id)
                }
            } else {
                let entry = Entry(kind: .count, start: Self.normalize(date), machineID: machineID, quantity: quantity)
                insertSorted(entry)
                undo.inserted.append(entry.id)
            }
        }
        return undo
    }

    /// Supprime toute une journée de travail (ses postes et tout ce qui s'y rattache).
    @discardableResult
    public mutating func deleteDay(_ day: Date, now: Date, calendar: Calendar) -> UndoRecord {
        let workDay = workDay(day, now: now, calendar: calendar)
        let ids = Set((workDay.shifts + workDay.entries).map(\.id))
        guard !ids.isEmpty else { return UndoRecord() }
        let removed = entries.filter { ids.contains($0.id) }
        entries.removeAll { ids.contains($0.id) }
        return UndoRecord(previous: removed)
    }

    // MARK: - Édition

    @discardableResult
    public mutating func setReason(_ reason: String?, for id: UUID) -> UndoRecord? {
        guard let i = index(of: id) else { return nil }
        let old = entries[i]
        entries[i].reason = Self.clean(reason)
        return UndoRecord(previous: [old])
    }

    /// Ajoute ou remplace une entrée (éditeur du journal).
    @discardableResult
    public mutating func upsert(_ entry: Entry) -> UndoRecord {
        var e = entry
        e.start = Self.normalize(e.start)
        if e.kind.isDuration {
            if let end = e.end { e.end = max(e.start, Self.normalize(end)) }
        } else {
            e.end = nil
        }
        e.reason = Self.clean(e.reason)
        e.note = Self.clean(e.note)
        let old = self.entry(id: e.id)
        put(e)
        if let old { return UndoRecord(previous: [old]) }
        return UndoRecord(inserted: [e.id])
    }

    @discardableResult
    public mutating func delete(id: UUID) -> UndoRecord {
        guard let old = removeEntry(id: id) else { return UndoRecord() }
        return UndoRecord(previous: [old])
    }

    public mutating func undo(_ record: UndoRecord) {
        for id in record.inserted { removeEntry(id: id) }
        for entry in record.previous { put(entry) }
    }

    /// Supprime les données d'exemple ; renvoie le nombre d'entrées effacées.
    @discardableResult
    public mutating func removeDemoEntries() -> Int {
        let before = entries.count
        entries.removeAll { $0.isDemo }
        return before - entries.count
    }

    public mutating func replaceAll(setup: Setup, entries newEntries: [Entry]) {
        self.setup = setup
        entries = newEntries.sorted { $0.start < $1.start }
    }

    public mutating func add(_ newEntries: [Entry]) {
        entries.append(contentsOf: newEntries)
        entries.sort { $0.start < $1.start }
    }

    // MARK: - Interne

    static func clean(_ text: String?) -> String? {
        guard let trimmed = text?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty else { return nil }
        return trimmed
    }

    /// Les événements notés pendant un arrêt de prod qui peuvent en être la cause.
    public static let stopCauseKinds: Set<EntryKind> = [.pallet, .conveyor, .jam, .custom]

    /// Ce qui arrive pendant un arrêt de prod lui est lié : c'en est sans doute la cause.
    private mutating func linkToOpenStop(_ id: UUID, undo: inout UndoRecord) {
        guard var stop = openStop, stop.id != id else { return }
        undo.remember(stop)
        stop.linkedIDs = (stop.linkedIDs ?? []) + [id]
        put(stop)
    }

    /// Relance la prod quand plus rien de ce qui lui était lié n'est en cours (pannes, nettoyages, absence).
    private mutating func resumeStopIfDone(after id: UUID, at date: Date, undo: inout UndoRecord) -> Entry? {
        guard var stop = openStop, let links = stop.linkedIDs, links.contains(id),
              links.allSatisfy({ linkID in self.entry(id: linkID).map { !$0.isOpen } ?? true }) else { return nil }
        undo.remember(stop)
        stop.end = max(date, stop.start)
        if stop.duration(now: date) < Self.misTapThreshold {
            removeEntry(id: stop.id)
            return nil
        }
        put(stop)
        return stop
    }

    /// Une panne effacée (double appui) ne reste pas liée à l'arrêt de prod en cours.
    private mutating func unlinkFromOpenStop(_ id: UUID, undo: inout UndoRecord) {
        guard var stop = openStop, let links = stop.linkedIDs, links.contains(id) else { return }
        undo.remember(stop)
        let remaining = links.filter { $0 != id }
        stop.linkedIDs = remaining.isEmpty ? nil : remaining
        put(stop)
    }

    private func index(of id: UUID) -> Int? {
        entries.lastIndex { $0.id == id }
    }

    /// Démarre le poste si besoin ; avance son début pour une action notée en retard.
    private mutating func ensureShift(at date: Date, autoShift: Bool, undo: inout UndoRecord) -> Bool {
        if var shift = openShift {
            if date < shift.start, shift.start.timeIntervalSince(date) <= Self.retroShiftExtension {
                undo.remember(shift)
                shift.start = date
                put(shift)
            }
            return false
        }
        guard autoShift else { return false }
        let shift = Entry(kind: .shift, start: date)
        insertSorted(shift)
        undo.inserted.append(shift.id)
        return true
    }

    private mutating func insertSorted(_ entry: Entry) {
        if let last = entries.last, last.start > entry.start {
            var i = entries.lowerBound(start: entry.start)
            while i < entries.count, entries[i].start == entry.start { i += 1 }
            entries.insert(entry, at: i)
        } else {
            entries.append(entry)
        }
    }

    /// Remplace l'entrée de même identifiant (ou l'ajoute), en gardant le tri.
    private mutating func put(_ entry: Entry) {
        if let i = index(of: entry.id) {
            if entries[i].start == entry.start {
                entries[i] = entry
                return
            }
            entries.remove(at: i)
        }
        insertSorted(entry)
    }

    @discardableResult
    private mutating func removeEntry(id: UUID) -> Entry? {
        guard let i = index(of: id) else { return nil }
        return entries.remove(at: i)
    }
}
