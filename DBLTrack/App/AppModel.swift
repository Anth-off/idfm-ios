import DBLCore
import Foundation
import Observation
import SwiftUI
import UIKit

enum AppTab: Hashable {
    case poste, journal, stats, settings
}

struct Preferences: Codable, Equatable {
    var haptics = true
    var keepScreenOn = false
    var liveActivity = true
    var autoShift = true
    var onboardingDone = false
    /// Réparer la dernière panne liée relance la prod.
    var autoResumeProduction = true
    /// Le bouton « Vider les poubelles » a été ajouté aux réglages existants.
    var addedTrashAction = false
    /// Le nettoyage se fait sur chaque machine : l'ancien bouton global, jamais utilisé, a été retiré.
    var migratedCleaning = false

    init() {}

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let defaults = Preferences()
        haptics = try c.decodeIfPresent(Bool.self, forKey: .haptics) ?? defaults.haptics
        keepScreenOn = try c.decodeIfPresent(Bool.self, forKey: .keepScreenOn) ?? defaults.keepScreenOn
        liveActivity = try c.decodeIfPresent(Bool.self, forKey: .liveActivity) ?? defaults.liveActivity
        autoShift = try c.decodeIfPresent(Bool.self, forKey: .autoShift) ?? defaults.autoShift
        onboardingDone = try c.decodeIfPresent(Bool.self, forKey: .onboardingDone) ?? defaults.onboardingDone
        autoResumeProduction = try c.decodeIfPresent(Bool.self, forKey: .autoResumeProduction) ?? defaults.autoResumeProduction
        addedTrashAction = try c.decodeIfPresent(Bool.self, forKey: .addedTrashAction) ?? defaults.addedTrashAction
        migratedCleaning = try c.decodeIfPresent(Bool.self, forKey: .migratedCleaning) ?? defaults.migratedCleaning
    }
}

/// Confirmation en bas de l'écran, avec « Annuler ».
struct Toast: Identifiable, Equatable {
    let id = UUID()
    var symbol: String
    var tint: Color
    var title: String
    var detail: String?
    var undo: UndoRecord?
}

/// Saisie des colis d'une journée (fin de poste, ou après coup depuis le journal).
struct ParcelRequest: Identifiable {
    let id = UUID()
    var day: Date
}

/// « Autre heure… » dans un menu d'appui long.
struct RetroRequest: Identifiable {
    let id = UUID()
    var title: String
    var apply: (Date) -> Void
}

/// L'état de l'app : le journal, les réglages, et toutes les actions d'un appui.
/// Partagé avec les intentions (écran verrouillé, Siri) qui tournent dans le même processus.
@MainActor
@Observable
final class AppModel {
    static let shared = AppModel()

    var tab: AppTab = .poste
    private(set) var journal: Journal
    /// Augmente à chaque modification (pour recalculer les stats en arrière-plan).
    private(set) var revision = 0
    var toast: Toast?
    var retroRequest: RetroRequest?
    var parcelRequest: ParcelRequest?
    var showOnboarding: Bool
    private(set) var prefs: Preferences
    var problem: String?

    let calendar = Calendar.current
    private let store: JournalStore
    private let liveActivity = LiveActivityManager()
    @ObservationIgnored private var isActive = true

    private init() {
        let store = JournalStore(directory: JournalStore.defaultDirectory())
        var problem: String?
        var setup: Setup?
        var entries: [Entry] = []
        do {
            let loaded = try store.load()
            setup = loaded.setup
            entries = loaded.entries
            if !loaded.quarantined.isEmpty {
                problem = "Un fichier illisible a été mis de côté sans être effacé : \(loaded.quarantined.joined(separator: ", "))."
            }
        } catch {
            problem = "Lecture des données impossible : \(error.localizedDescription)"
        }
        let prefs = Self.loadPrefs()
        self.store = store
        self.prefs = prefs
        self.problem = problem
        self.showOnboarding = !prefs.onboardingDone
        self.journal = Journal(setup: setup ?? Defaults.setup(), entries: entries)
        if setup == nil {
            try? store.save(setup: journal.setup)
        }
        addTrashActionOnce()
        removeUnusedCleaningActionOnce()
    }

    // MARK: - Lecture

    func focusDay(now: Date = Date()) -> Date {
        journal.focusDay(now: now, calendar: calendar)
    }

    func report(for day: Date, now: Date = Date()) -> DayReport {
        journal.dayReport(day, now: now, calendar: calendar)
    }

    func machineName(_ id: UUID?) -> String {
        journal.setup.machine(id)?.name ?? "Machine supprimée"
    }

    // MARK: - Actions d'un appui

    func toggleBreakdown(_ machineID: UUID, at date: Date? = nil) {
        closeStaleShift()
        let name = machineName(machineID)
        let result = journal.toggleBreakdown(
            machineID: machineID,
            at: date ?? Date(),
            autoShift: prefs.autoShift,
            autoResume: prefs.autoResumeProduction
        )
        switch result.change {
        case .started:
            haptic(.warning)
            commit(Toast(
                symbol: "exclamationmark.triangle.fill",
                tint: Palette.down,
                title: "Panne · \(name)",
                detail: startDetail(result, fallback: "Choisis une cause sur la carte (facultatif)"),
                undo: result.undo
            ))
        case .ended:
            haptic(.success)
            let duration = result.entry.map { $0.duration(now: Date()) } ?? 0
            if let stop = result.closed.first(where: { $0.kind == .stop }) {
                commit(Toast(
                    symbol: "play.circle.fill",
                    tint: Palette.running,
                    title: "\(name) remise en route · prod relancée",
                    detail: "Panne \(Fmt.duration(duration)) · prod arrêtée \(Fmt.duration(stop.duration(now: Date())))",
                    undo: result.undo
                ))
            } else {
                commit(Toast(symbol: "checkmark.circle.fill", tint: Palette.running, title: "\(name) remise en route", detail: "Arrêt de \(Fmt.duration(duration))", undo: result.undo))
            }
        case .cancelled:
            haptic(.light)
            commit(Toast(symbol: "arrow.uturn.backward", tint: Palette.muted, title: "Panne annulée", detail: "Deux appuis en moins de 10 s", undo: result.undo))
        default:
            break
        }
    }

    func togglePersonal(_ kind: EntryKind, at date: Date? = nil) {
        closeStaleShift()
        let result = journal.togglePersonal(kind, at: date ?? Date(), autoShift: prefs.autoShift)
        let isToilet = kind == .toilet
        let tint = isToilet ? Palette.toilet : Palette.pause
        switch result.change {
        case .started:
            haptic(.tap)
            var detail = startDetail(result, fallback: nil)
            if let closed = result.closed.first {
                detail = "\(closed.kind == .toilet ? "Toilettes terminées" : "Pause terminée") (\(Fmt.duration(closed.duration(now: Date()))))"
            }
            commit(Toast(symbol: kind.symbol, tint: tint, title: isToilet ? "Toilettes" : "Pause", detail: detail ?? "Touche encore pour terminer", undo: result.undo))
        case .ended:
            haptic(.success)
            let duration = result.entry.map { $0.duration(now: Date()) } ?? 0
            commit(Toast(symbol: kind.symbol, tint: tint, title: isToilet ? "Fin des toilettes" : "Fin de la pause", detail: Fmt.duration(duration), undo: result.undo))
        case .cancelled:
            haptic(.light)
            commit(Toast(symbol: "arrow.uturn.backward", tint: Palette.muted, title: isToilet ? "Toilettes annulées" : "Pause annulée", detail: "Deux appuis en moins de 10 s", undo: result.undo))
        default:
            break
        }
    }

    /// Nettoyage d'une machine : début ↔ fin. La machine est à l'arrêt pendant ce temps.
    func toggleCleaning(_ machineID: UUID, at date: Date? = nil) {
        closeStaleShift()
        let name = machineName(machineID)
        let result = journal.toggleCleaning(
            machineID: machineID,
            at: date ?? Date(),
            autoShift: prefs.autoShift,
            autoResume: prefs.autoResumeProduction
        )
        switch result.change {
        case .started:
            haptic(.tap)
            commit(Toast(
                symbol: EntryKind.cleaning.symbol,
                tint: Palette.cleaning,
                title: "Nettoyage · \(name)",
                detail: startDetail(result, fallback: "Machine à l'arrêt · touche « Nettoyage terminé » à la fin"),
                undo: result.undo
            ))
        case .ended:
            haptic(.success)
            let duration = result.entry.map { $0.duration(now: Date()) } ?? 0
            let resumed = result.closed.contains { $0.kind == .stop }
            commit(Toast(
                symbol: resumed ? "play.circle.fill" : "checkmark.circle.fill",
                tint: Palette.running,
                title: resumed ? "Nettoyage terminé · prod relancée" : "Nettoyage terminé · \(name)",
                detail: "\(name) à l'arrêt \(Fmt.duration(duration))",
                undo: result.undo
            ))
        case .cancelled:
            haptic(.light)
            commit(Toast(symbol: "arrow.uturn.backward", tint: Palette.muted, title: "Nettoyage annulé", detail: "Deux appuis en moins de 10 s", undo: result.undo))
        default:
            break
        }
    }

    /// Prod stoppée ↔ relancée ; l'arrêt se lie tout seul aux pannes et à ce qui est noté pendant.
    func toggleProductionStop(at date: Date? = nil) {
        closeStaleShift()
        let result = journal.toggleProductionStop(at: date ?? Date(), autoShift: prefs.autoShift)
        switch result.change {
        case .started:
            haptic(.warning)
            let linked = linkedSummary(result.entry)
            commit(Toast(
                symbol: EntryKind.stop.symbol,
                tint: Palette.stop,
                title: "Prod stoppée",
                detail: startDetail(result, fallback: linked.isEmpty ? "Choisis une cause sur la carte (facultatif)" : "Liée à : \(linked)"),
                undo: result.undo
            ))
        case .ended:
            haptic(.success)
            let duration = result.entry.map { $0.duration(now: Date()) } ?? 0
            commit(Toast(symbol: "play.circle.fill", tint: Palette.running, title: "Prod relancée", detail: "Arrêt de \(Fmt.duration(duration))", undo: result.undo))
        case .cancelled:
            haptic(.light)
            commit(Toast(symbol: "arrow.uturn.backward", tint: Palette.muted, title: "Arrêt de prod annulé", detail: "Deux appuis en moins de 10 s", undo: result.undo))
        default:
            break
        }
    }

    /// « Jivaro, palette de coiffes » : ce à quoi un arrêt de prod est lié.
    func linkedSummary(_ entry: Entry?) -> String {
        let setup = journal.setup
        var names: [String] = []
        for id in entry?.linkedIDs ?? [] {
            // Un remplissage (lié par une ancienne version) n'est pas une cause d'arrêt.
            guard let linked = journal.entry(id: id), linked.kind != .refill else { continue }
            let name: String
            switch linked.kind {
            case .cleaning:
                name = "nettoyage \(setup.machine(linked.machineID)?.name ?? "")"
            case .breakdown:
                name = setup.machine(linked.machineID)?.name ?? "panne"
            case .custom:
                name = Fmt.lowercasedName(setup.action(linked.actionID)?.name ?? "action")
            case .pallet:
                let consumable = setup.consumable(linked.consumableID, machineID: linked.machineID)
                name = "\(consumable?.supplyUnit.noun ?? "palette") \(Fmt.ofNoun(consumable?.name ?? "consommable"))"
            case .refill:
                name = "remplissage \(Fmt.lowercasedName(setup.consumable(linked.consumableID, machineID: linked.machineID)?.name ?? ""))"
            default:
                name = linked.kind.label.lowercased()
            }
            if !names.contains(name) { names.append(name) }
        }
        return names.joined(separator: ", ")
    }

    func logTrash(at date: Date? = nil) {
        if let action = journal.setup.customActions.first(where: { $0.name == Defaults.trashActionName }) {
            logCustom(action.id, at: date)
        } else {
            let action = CustomAction(name: Defaults.trashActionName, symbol: "trash.fill")
            updateSetup { $0.customActions.insert(action, at: 0) }
            logCustom(action.id, at: date)
        }
    }

    func logConveyor(zone: String? = nil, at date: Date? = nil) {
        closeStaleShift()
        let result = journal.log(.conveyor, reason: zone, at: date ?? Date(), autoShift: prefs.autoShift)
        haptic(.tap)
        let count = todayCount(.conveyor)
        commit(Toast(
            symbol: EntryKind.conveyor.symbol,
            tint: Palette.conveyor,
            title: zone.map { "Convoyeur débloqué · \($0)" } ?? "Convoyeur débloqué",
            detail: startDetail(result, fallback: "\(Fmt.ordinal(count)) aujourd'hui"),
            undo: result.undo
        ))
    }

    func logRefill(machineID: UUID, consumableID: UUID, at date: Date? = nil) {
        closeStaleShift()
        let consumable = journal.setup.consumable(consumableID, machineID: machineID)
        let result = journal.log(.refill, machineID: machineID, consumableID: consumableID, at: date ?? Date(), autoShift: prefs.autoShift)
        haptic(.tap)
        let count = todayCount(.refill, machineID: machineID, consumableID: consumableID)
        commit(Toast(
            symbol: EntryKind.refill.symbol,
            tint: Palette.refill,
            title: "Remplissage \(Fmt.lowercasedName(consumable?.name ?? "consommable")) · \(machineName(machineID))",
            detail: startDetail(result, fallback: "\(Fmt.ordinal(count)) remplissage aujourd'hui"),
            undo: result.undo
        ))
    }

    func logPallet(machineID: UUID, consumableID: UUID, at date: Date? = nil) {
        closeStaleShift()
        let consumable = journal.setup.consumable(consumableID, machineID: machineID)
        let result = journal.log(.pallet, machineID: machineID, consumableID: consumableID, at: date ?? Date(), autoShift: prefs.autoShift)
        haptic(.tap)
        let count = todayCount(.pallet, machineID: machineID, consumableID: consumableID)
        let unit = consumable?.supplyUnit ?? .pallet
        commit(Toast(
            symbol: unit.symbol,
            tint: Palette.pallet,
            title: "\(unit.label) \(Fmt.ofNoun(consumable?.name ?? "consommable")) · \(machineName(machineID))",
            detail: startDetail(result, fallback: "\(Fmt.ordinal(count)) \(unit.noun) aujourd'hui"),
            undo: result.undo
        ))
    }

    func logJam(machineID: UUID, at date: Date? = nil) {
        closeStaleShift()
        let result = journal.log(.jam, machineID: machineID, at: date ?? Date(), autoShift: prefs.autoShift)
        haptic(.tap)
        let count = todayCount(.jam, machineID: machineID)
        commit(Toast(
            symbol: EntryKind.jam.symbol,
            tint: Palette.jam,
            title: "Bourrage · \(machineName(machineID))",
            detail: startDetail(result, fallback: "\(Fmt.ordinal(count)) aujourd'hui"),
            undo: result.undo
        ))
    }

    func logCustom(_ actionID: UUID, at date: Date? = nil) {
        closeStaleShift()
        let action = journal.setup.action(actionID)
        let result = journal.log(.custom, actionID: actionID, at: date ?? Date(), autoShift: prefs.autoShift)
        haptic(.tap)
        let count = todayCount(.custom, actionID: actionID)
        commit(Toast(
            symbol: action?.symbol ?? EntryKind.custom.symbol,
            tint: Palette.custom,
            title: action?.name ?? "Action",
            detail: startDetail(result, fallback: "\(Fmt.ordinal(count)) aujourd'hui"),
            undo: result.undo
        ))
    }

    func addNote(_ text: String, at date: Date? = nil) {
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        let result = journal.log(.note, note: text, at: date ?? Date(), autoShift: false)
        haptic(.light)
        commit(Toast(symbol: EntryKind.note.symbol, tint: Palette.note, title: "Note ajoutée", detail: text, undo: result.undo))
    }

    func setReason(_ reason: String?, for entryID: UUID) {
        guard journal.setReason(reason, for: entryID) != nil else { return }
        haptic(.light)
        commit(nil)
    }

    func startShift(at date: Date? = nil) {
        closeStaleShift()
        let result = journal.startShift(at: date ?? Date())
        guard result.change == .started, let entry = result.entry else { return }
        haptic(.success)
        commit(Toast(symbol: "play.fill", tint: Palette.running, title: "Poste démarré", detail: "à \(Fmt.clock(entry.start, calendar: calendar))", undo: result.undo))
    }

    func endShift(at date: Date? = nil, closeBreakdowns: Bool) {
        let day = focusDay()
        let result = journal.endShift(at: date ?? Date(), closeBreakdowns: closeBreakdowns)
        guard result.change == .ended else { return }
        haptic(.success)
        let summary = self.report(for: day)
        var detail = Fmt.duration(summary.activeDuration)
        if let availability = summary.availability { detail += " · dispo \(Fmt.percent(availability))" }
        commit(Toast(symbol: "flag.checkered", tint: Palette.running, title: "Poste terminé", detail: detail, undo: result.undo))
        if journal.setup.activeMachines.contains(where: \.countsParcels) {
            parcelRequest = ParcelRequest(day: day)
        }
    }

    /// Le dernier poste, fini depuis moins de 12 h, dont les colis n'ont pas été notés.
    func pendingParcelDay(now: Date = Date()) -> Date? {
        guard journal.openShift == nil, journal.setup.activeMachines.contains(where: \.countsParcels),
              let last = journal.entries.last(where: { $0.kind == .shift }), let end = last.end,
              now.timeIntervalSince(end) < 12 * 3600 else { return nil }
        let day = calendar.startOfDay(for: last.start)
        return report(for: day, now: now).parcelTotal == nil ? day : nil
    }

    /// Enregistre les colis de la journée (0 efface un comptage).
    func saveParcelCounts(_ counts: [UUID: Int], day: Date) {
        let summary = report(for: day)
        let now = Date()
        let date = min(summary.end ?? now, now)
        let undo = journal.setParcelCounts(counts, day: day, at: date, now: now, calendar: calendar)
        guard !undo.isEmpty else { return }
        haptic(.success)
        let total = self.report(for: day).parcelTotal ?? 0
        commit(Toast(symbol: EntryKind.count.symbol, tint: Palette.running, title: "Colis notés", detail: "\(Fmt.number(total)) au total", undo: undo))
    }

    /// Supprime toute une journée ; « Annuler » la remet.
    func deleteDay(_ day: Date) {
        let undo = journal.deleteDay(day, now: Date(), calendar: calendar)
        guard !undo.isEmpty else { return }
        haptic(.warning)
        commit(Toast(
            symbol: "trash.fill",
            tint: Palette.muted,
            title: "Journée supprimée",
            detail: "\(Fmt.dayTitle(day, calendar: calendar)) · \(undo.previous.count) entrées",
            undo: undo
        ))
    }

    // MARK: - Édition

    func save(_ entry: Entry) {
        let undo = journal.upsert(entry)
        commit(Toast(symbol: "checkmark", tint: Palette.running, title: "Enregistré", detail: nil, undo: undo))
    }

    func delete(_ entryID: UUID) {
        let undo = journal.delete(id: entryID)
        guard !undo.isEmpty else { return }
        haptic(.light)
        commit(Toast(symbol: "trash.fill", tint: Palette.muted, title: "Entrée supprimée", detail: nil, undo: undo))
    }

    func undo(_ record: UndoRecord) {
        journal.undo(record)
        toast = nil
        haptic(.light)
        commit(nil)
    }

    func updateSetup(_ change: (inout Setup) -> Void) {
        var setup = journal.setup
        change(&setup)
        guard setup != journal.setup else { return }
        journal.setup = setup
        revision += 1
        do {
            try store.save(setup: setup)
        } catch {
            problem = "Enregistrement des réglages impossible : \(error.localizedDescription)"
        }
        refreshLiveActivity()
    }

    func updateMachine(_ machine: Machine) {
        updateSetup { setup in
            if let i = setup.machines.firstIndex(where: { $0.id == machine.id }) {
                setup.machines[i] = machine
            }
        }
    }

    func finishOnboarding(machines: [Machine]) {
        updateSetup { $0.machines = machines }
        updatePrefs { $0.onboardingDone = true }
        showOnboarding = false
    }

    // MARK: - Données

    func loadDemo() {
        let demo = DemoData.make(setup: journal.setup, days: 21, now: Date(), calendar: calendar)
        journal.add(demo)
        commit(Toast(symbol: "sparkles", tint: Palette.refill, title: "Exemple chargé", detail: "3 semaines de postes fictifs, effaçables dans Réglages", undo: nil))
    }

    func removeDemo() {
        let count = journal.removeDemoEntries()
        commit(Toast(symbol: "trash.fill", tint: Palette.muted, title: "Exemple effacé", detail: "\(count) entrées", undo: nil))
    }

    func wipeJournal() {
        journal.replaceAll(setup: journal.setup, entries: [])
        commit(Toast(symbol: "trash.fill", tint: Palette.muted, title: "Journal effacé", detail: nil, undo: nil))
    }

    func restore(_ backup: Backup) {
        journal.replaceAll(setup: backup.setup, entries: backup.entries)
        do {
            try store.save(setup: backup.setup)
        } catch {
            problem = "Enregistrement des réglages impossible : \(error.localizedDescription)"
        }
        commit(Toast(symbol: "arrow.down.doc.fill", tint: Palette.running, title: "Sauvegarde restaurée", detail: "\(backup.entries.count) entrées", undo: nil))
    }

    // MARK: - Réglages

    func updatePrefs(_ change: (inout Preferences) -> Void) {
        var copy = prefs
        change(&copy)
        guard copy != prefs else { return }
        let liveChanged = copy.liveActivity != prefs.liveActivity
        prefs = copy
        if let data = try? JSONEncoder().encode(copy) {
            UserDefaults.standard.set(data, forKey: Self.prefsKey)
        }
        applyIdleTimer()
        if liveChanged { refreshLiveActivity() }
    }

    func prefBinding(_ keyPath: WritableKeyPath<Preferences, Bool>) -> Binding<Bool> {
        Binding(
            get: { self.prefs[keyPath: keyPath] },
            set: { value in self.updatePrefs { $0[keyPath: keyPath] = value } }
        )
    }

    // MARK: - Cycle de vie

    func scenePhaseChanged(_ phase: ScenePhase) {
        isActive = phase == .active
        applyIdleTimer()
        guard phase == .active else { return }
        closeStaleShift()
        revision += 1
        refreshLiveActivity()
    }

    /// Exécute une demande venue de l'écran verrouillé, du centre de contrôle ou de Siri.
    func perform(_ command: QuickCommand) async {
        switch command {
        case .toggleBreakdown(let id):
            // Sur l'écran verrouillé, toucher une machine en nettoyage termine le nettoyage.
            if let uuid = UUID(uuidString: id) {
                if journal.openCleaning(machineID: uuid) != nil {
                    toggleCleaning(uuid)
                } else {
                    toggleBreakdown(uuid)
                }
            }
        case .toggleToilet:
            togglePersonal(.toilet)
        case .togglePause:
            togglePersonal(.pause)
        case .conveyor:
            logConveyor()
        case .toggleProductionStop:
            toggleProductionStop()
        case .trash:
            logTrash()
        case .startShift:
            startShift()
        case .endShift:
            endShift(closeBreakdowns: false)
        }
        await syncLiveActivity()
    }

    func refreshLiveActivity() {
        Task { await syncLiveActivity() }
    }

    func syncLiveActivity() async {
        let state = ShiftActivityAttributes.ContentState.make(journal: journal, calendar: calendar, now: Date())
        await liveActivity.sync(state: state, enabled: prefs.liveActivity)
    }

    // MARK: - Interne

    private static let prefsKey = "dbltrack.preferences"

    private static func loadPrefs() -> Preferences {
        guard let data = UserDefaults.standard.data(forKey: prefsKey),
              let prefs = try? JSONDecoder().decode(Preferences.self, from: data) else { return Preferences() }
        return prefs
    }

    private func commit(_ newToast: Toast?) {
        revision += 1
        do {
            try store.save(entries: journal.entries, calendar: calendar)
        } catch {
            problem = "Enregistrement impossible : \(error.localizedDescription)"
        }
        if let newToast { toast = newToast }
        refreshLiveActivity()
    }

    /// Un poste ouvert depuis plus de 14 h est clos à sa dernière action.
    private func closeStaleShift() {
        guard let result = journal.closeStaleShift(now: Date()), let end = result.entry?.end else { return }
        commit(Toast(
            symbol: "clock.arrow.circlepath",
            tint: Palette.muted,
            title: "Poste précédent clos",
            detail: "Terminé automatiquement à \(Fmt.clock(end, calendar: calendar))",
            undo: nil
        ))
    }

    private func startDetail(_ result: ActionResult, fallback: String?) -> String? {
        guard let entry = result.entry else { return fallback }
        if result.autoStartedShift {
            return "Poste démarré à \(Fmt.clock(entry.start, calendar: calendar))"
        }
        if entry.kind != .stop, journal.openStop?.linkedIDs?.contains(entry.id) == true {
            return "Lié à l'arrêt de prod en cours"
        }
        return fallback
    }

    /// Le nettoyage se note désormais sur chaque machine : retire une fois l'ancien bouton global s'il n'a jamais servi.
    private func removeUnusedCleaningActionOnce() {
        guard !prefs.migratedCleaning else { return }
        if let action = journal.setup.customActions.first(where: { $0.name == "Nettoyage" }),
           !journal.entries.contains(where: { $0.actionID == action.id }) {
            var setup = journal.setup
            setup.customActions.removeAll { $0.id == action.id }
            journal.setup = setup
            try? store.save(setup: setup)
        }
        prefs.migratedCleaning = true
        if let data = try? JSONEncoder().encode(prefs) {
            UserDefaults.standard.set(data, forKey: Self.prefsKey)
        }
    }

    /// Ajoute une fois le bouton « Vider les poubelles » aux réglages d'avant sa création.
    private func addTrashActionOnce() {
        guard !prefs.addedTrashAction else { return }
        if !journal.setup.customActions.contains(where: { $0.name == Defaults.trashActionName }) {
            var setup = journal.setup
            setup.customActions.insert(CustomAction(name: Defaults.trashActionName, symbol: "trash.fill"), at: 0)
            journal.setup = setup
            try? store.save(setup: setup)
        }
        prefs.addedTrashAction = true
        if let data = try? JSONEncoder().encode(prefs) {
            UserDefaults.standard.set(data, forKey: Self.prefsKey)
        }
    }

    private func todayCount(_ kind: EntryKind, machineID: UUID? = nil, consumableID: UUID? = nil, actionID: UUID? = nil) -> Int {
        report(for: focusDay()).count(kind, machineID: machineID, consumableID: consumableID, actionID: actionID)
    }

    private func haptic(_ kind: Haptics.Kind) {
        guard prefs.haptics, isActive else { return }
        Haptics.play(kind)
    }

    private func applyIdleTimer() {
        UIApplication.shared.isIdleTimerDisabled = prefs.keepScreenOn && isActive
    }
}
