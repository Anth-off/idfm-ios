import Foundation

// MARK: - Machines

/// Les familles de machines du poste DBL.
public enum MachineKind: String, Codable, CaseIterable, Identifiable, Sendable {
    case printer
    case lidder
    case separator
    case other

    public var id: String { rawValue }

    public var label: String {
        switch self {
        case .printer: return "Imprimante"
        case .lidder: return "Fermeuse à coiffe"
        case .separator: return "Poseuse de séparateurs"
        case .other: return "Autre machine"
        }
    }

    public var symbol: String {
        switch self {
        case .printer: return "printer.fill"
        case .lidder: return "shippingbox.fill"
        case .separator: return "rectangle.split.3x1.fill"
        case .other: return "gearshape.2.fill"
        }
    }

    public init(from decoder: Decoder) throws {
        let raw = try decoder.singleValueContainer().decode(String.self)
        self = MachineKind(rawValue: raw) ?? .other
    }
}

/// Comment arrive un consommable : sur palette (coiffes, séparateurs) ou en carton (feuilles de papier).
public enum SupplyUnit: String, Codable, CaseIterable, Identifiable, Sendable {
    case pallet
    case box

    public var id: String { rawValue }

    /// « Palette », « Carton ».
    public var label: String { self == .pallet ? "Palette" : "Carton" }
    public var noun: String { self == .pallet ? "palette" : "carton" }
    public var plural: String { noun + "s" }
    /// « une palette », « un carton ».
    public var indefinite: String { self == .pallet ? "une palette" : "un carton" }
    /// « Changement de palette », « Changement de carton ».
    public var change: String { "Changement de \(noun)" }
    public var symbol: String { self == .pallet ? "square.stack.3d.up.fill" : "shippingbox.fill" }

    public init(from decoder: Decoder) throws {
        let raw = try decoder.singleValueContainer().decode(String.self)
        self = SupplyUnit(rawValue: raw) ?? .pallet
    }
}

/// Un consommable d'une machine (papier, coiffes, séparateurs…).
public struct Consumable: Codable, Hashable, Identifiable, Sendable {
    public var id: UUID
    public var name: String
    public var symbol: String
    /// Un bouton de changement (de palette ou de carton) est proposé.
    public var usesPallets: Bool
    /// Palette ou carton.
    public var supplyUnit: SupplyUnit

    public init(id: UUID = UUID(), name: String, symbol: String, usesPallets: Bool, supplyUnit: SupplyUnit = .pallet) {
        self.id = id
        self.name = name
        self.symbol = symbol
        self.usesPallets = usesPallets
        self.supplyUnit = supplyUnit
    }

    enum CodingKeys: String, CodingKey {
        case id, name, symbol, usesPallets, supplyUnit
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        name = try c.decodeIfPresent(String.self, forKey: .name) ?? "Consommable"
        symbol = try c.decodeIfPresent(String.self, forKey: .symbol) ?? "shippingbox.fill"
        usesPallets = try c.decodeIfPresent(Bool.self, forKey: .usesPallets) ?? true
        // Avant ce réglage, tout était « sur palette » : le papier arrive en fait en cartons de feuilles.
        supplyUnit = try c.decodeIfPresent(SupplyUnit.self, forKey: .supplyUnit) ?? Self.guessedUnit(for: name)
    }

    static func guessedUnit(for name: String) -> SupplyUnit {
        let lower = name.lowercased()
        return lower.contains("papier") || lower.contains("feuille") ? .box : .pallet
    }
}

public struct Machine: Codable, Hashable, Identifiable, Sendable {
    public var id: UUID
    public var name: String
    /// Nom court pour l'écran verrouillé (vide = abréviation automatique).
    public var shortName: String
    public var kind: MachineKind
    public var consumables: [Consumable]
    /// Affiche un bouton « Bourrage » (micro-arrêt) sur la carte de la machine.
    public var showsJam: Bool
    /// Affiche un bouton « Nettoyage » (la machine est arrêtée pendant le nettoyage).
    public var showsCleaning: Bool
    /// La machine affiche un compteur de colis, noté en fin de poste (les imprimantes).
    public var countsParcels: Bool
    /// Machine retirée du poste : masquée, mais son historique reste dans les stats.
    public var isArchived: Bool

    public init(
        id: UUID = UUID(),
        name: String,
        shortName: String = "",
        kind: MachineKind,
        consumables: [Consumable],
        showsJam: Bool = true,
        showsCleaning: Bool = true,
        countsParcels: Bool? = nil,
        isArchived: Bool = false
    ) {
        self.id = id
        self.name = name
        self.shortName = shortName
        self.kind = kind
        self.consumables = consumables
        self.showsJam = showsJam
        self.showsCleaning = showsCleaning
        self.countsParcels = countsParcels ?? (kind == .printer)
        self.isArchived = isArchived
    }

    public var displayShortName: String {
        let custom = shortName.trimmingCharacters(in: .whitespacesAndNewlines)
        return custom.isEmpty ? Machine.abbreviate(name) : custom
    }

    /// "Imprimante 1" → "Imp. 1", "Jivaro" → "Jivaro".
    public static func abbreviate(_ name: String) -> String {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.count <= 7 { return trimmed }
        let words = trimmed.split(separator: " ")
        if words.count >= 2, let last = words.last, last.count <= 3 {
            return "\(words[0].prefix(3)). \(last)"
        }
        return String(trimmed.prefix(5)) + "."
    }

    public func consumable(_ id: UUID?) -> Consumable? {
        guard let id else { return nil }
        return consumables.first { $0.id == id }
    }

    enum CodingKeys: String, CodingKey {
        case id, name, shortName, kind, consumables, showsJam, showsCleaning, countsParcels, isArchived
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        name = try c.decodeIfPresent(String.self, forKey: .name) ?? "Machine"
        shortName = try c.decodeIfPresent(String.self, forKey: .shortName) ?? ""
        kind = try c.decodeIfPresent(MachineKind.self, forKey: .kind) ?? .other
        consumables = try c.decodeIfPresent([Consumable].self, forKey: .consumables) ?? []
        showsJam = try c.decodeIfPresent(Bool.self, forKey: .showsJam) ?? true
        showsCleaning = try c.decodeIfPresent(Bool.self, forKey: .showsCleaning) ?? true
        countsParcels = try c.decodeIfPresent(Bool.self, forKey: .countsParcels) ?? (kind == .printer)
        isArchived = try c.decodeIfPresent(Bool.self, forKey: .isArchived) ?? false
    }
}

/// Bouton personnalisé (« Appel maintenance », « Nettoyage »…).
public struct CustomAction: Codable, Hashable, Identifiable, Sendable {
    public var id: UUID
    public var name: String
    public var symbol: String

    public init(id: UUID = UUID(), name: String, symbol: String) {
        self.id = id
        self.name = name
        self.symbol = symbol
    }
}

/// Configuration du poste : machines, actions perso, causes de panne.
public struct Setup: Codable, Equatable, Sendable {
    public var machines: [Machine]
    public var customActions: [CustomAction]
    public var breakdownReasons: [String]

    public init(machines: [Machine], customActions: [CustomAction], breakdownReasons: [String]) {
        self.machines = machines
        self.customActions = customActions
        self.breakdownReasons = breakdownReasons
    }

    public var activeMachines: [Machine] { machines.filter { !$0.isArchived } }

    public func machine(_ id: UUID?) -> Machine? {
        guard let id else { return nil }
        return machines.first { $0.id == id }
    }

    public func action(_ id: UUID?) -> CustomAction? {
        guard let id else { return nil }
        return customActions.first { $0.id == id }
    }

    /// Cherche le consommable dans la machine donnée, puis dans toutes les machines.
    public func consumable(_ id: UUID?, machineID: UUID? = nil) -> Consumable? {
        guard let id else { return nil }
        if let found = machine(machineID)?.consumable(id) { return found }
        for machine in machines {
            if let found = machine.consumable(id) { return found }
        }
        return nil
    }

    enum CodingKeys: String, CodingKey {
        case machines, customActions, breakdownReasons
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        machines = try c.decodeIfPresent([Machine].self, forKey: .machines) ?? []
        customActions = try c.decodeIfPresent([CustomAction].self, forKey: .customActions) ?? []
        breakdownReasons = try c.decodeIfPresent([String].self, forKey: .breakdownReasons) ?? Defaults.breakdownReasons
    }
}

// MARK: - Journal

public enum EntryKind: String, Codable, CaseIterable, Identifiable, Sendable {
    case shift
    case breakdown
    /// Arrêt de la production (la ligne ne tourne plus), lié aux pannes en cours.
    case stop
    /// Nettoyage d'une machine : elle est à l'arrêt pendant ce temps (arrêt prévu, pas une panne).
    case cleaning
    case toilet
    case pause
    case refill
    case pallet
    case conveyor
    case jam
    case custom
    case note
    /// Nombre de colis passés sur une machine pendant le poste (compteur lu en fin de poste).
    case count

    public var id: String { rawValue }

    /// Les entrées qui ont un début et une fin.
    public var isDuration: Bool {
        switch self {
        case .shift, .breakdown, .stop, .cleaning, .toilet, .pause: return true
        default: return false
        }
    }

    public var isPersonal: Bool { self == .toilet || self == .pause }

    /// Ce qui arrête ou gêne la production.
    public var isIncident: Bool { self == .breakdown || self == .jam || self == .conveyor }

    public var needsMachine: Bool { self == .breakdown || self == .cleaning || self == .refill || self == .pallet || self == .jam || self == .count }

    /// Ce qui met une machine à l'arrêt.
    public var stopsMachine: Bool { self == .breakdown || self == .cleaning }

    public var label: String {
        switch self {
        case .shift: return "Poste"
        case .breakdown: return "Panne"
        case .stop: return "Arrêt de prod"
        case .cleaning: return "Nettoyage"
        case .toilet: return "Toilettes"
        case .pause: return "Pause"
        case .refill: return "Remplissage"
        case .pallet: return "Palette ou carton"
        case .conveyor: return "Déblocage convoyeur"
        case .jam: return "Bourrage"
        case .custom: return "Action"
        case .note: return "Note"
        case .count: return "Colis passés"
        }
    }

    public var symbol: String {
        switch self {
        case .shift: return "clock.fill"
        case .breakdown: return "exclamationmark.triangle.fill"
        case .stop: return "stop.circle.fill"
        case .cleaning: return "sparkles"
        case .toilet: return "toilet.fill"
        case .pause: return "cup.and.saucer.fill"
        case .refill: return "arrow.triangle.2.circlepath"
        case .pallet: return "square.stack.3d.up.fill"
        case .conveyor: return "hand.raised.fill"
        case .jam: return "exclamationmark.octagon.fill"
        case .custom: return "star.fill"
        case .note: return "note.text"
        case .count: return "number.square.fill"
        }
    }

    public init(from decoder: Decoder) throws {
        let raw = try decoder.singleValueContainer().decode(String.self)
        self = EntryKind(rawValue: raw) ?? .note
    }
}

/// Une ligne du journal : un événement instantané, ou une durée (fin nulle = en cours).
public struct Entry: Codable, Hashable, Identifiable, Sendable {
    public var id: UUID
    public var kind: EntryKind
    public var start: Date
    public var end: Date?
    public var machineID: UUID?
    public var consumableID: UUID?
    public var actionID: UUID?
    /// Cause d'une panne, zone d'un convoyeur.
    public var reason: String?
    public var note: String?
    /// Données d'exemple, effaçables d'un coup.
    public var demo: Bool?
    /// Arrêt de prod : les pannes pendant lesquelles la ligne était arrêtée.
    public var linkedIDs: [UUID]?
    /// Comptage : nombre de colis.
    public var quantity: Int?

    public init(
        id: UUID = UUID(),
        kind: EntryKind,
        start: Date,
        end: Date? = nil,
        machineID: UUID? = nil,
        consumableID: UUID? = nil,
        actionID: UUID? = nil,
        reason: String? = nil,
        note: String? = nil,
        demo: Bool? = nil,
        linkedIDs: [UUID]? = nil,
        quantity: Int? = nil
    ) {
        self.id = id
        self.kind = kind
        self.start = start
        self.end = end
        self.machineID = machineID
        self.consumableID = consumableID
        self.actionID = actionID
        self.reason = reason
        self.note = note
        self.demo = demo
        self.linkedIDs = linkedIDs
        self.quantity = quantity
    }

    public var isOpen: Bool { kind.isDuration && end == nil }

    public var isDemo: Bool { demo == true }

    /// Fin effective : la fin enregistrée, ou maintenant si l'entrée est en cours.
    public func effectiveEnd(now: Date) -> Date {
        guard kind.isDuration else { return start }
        return max(start, end ?? now)
    }

    public func duration(now: Date) -> TimeInterval {
        effectiveEnd(now: now).timeIntervalSince(start)
    }

    public func interval(now: Date) -> DateInterval {
        DateInterval(start: start, end: effectiveEnd(now: now))
    }
}

extension Array where Element == Entry {
    /// Index du premier élément dont le début est ≥ date (tableau trié par début).
    func lowerBound(start date: Date) -> Int {
        var low = 0
        var high = count
        while low < high {
            let mid = (low + high) / 2
            if self[mid].start < date {
                low = mid + 1
            } else {
                high = mid
            }
        }
        return low
    }
}
