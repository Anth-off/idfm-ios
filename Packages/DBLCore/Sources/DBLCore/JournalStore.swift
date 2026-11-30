import Foundation

/// Enregistre le journal sur l'iPhone : `setup.json` et un fichier JSON par mois d'entrées.
/// Seuls les mois modifiés sont réécrits ; un fichier illisible est mis de côté, jamais écrasé.
public final class JournalStore {
    public let directory: URL
    private var entriesDirectory: URL { directory.appendingPathComponent("entries", isDirectory: true) }
    private var setupURL: URL { directory.appendingPathComponent("setup.json") }
    private var savedMonths: [String: [Entry]] = [:]
    private var savedSetup: Setup?
    private let fileManager = FileManager.default

    public init(directory: URL) {
        self.directory = directory
    }

    /// Application Support/DBLTrack (sauvegardé avec l'iPhone).
    public static func defaultDirectory() -> URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        return base.appendingPathComponent("DBLTrack", isDirectory: true)
    }

    public struct Loaded {
        public var setup: Setup?
        public var entries: [Entry]
        /// Fichiers illisibles mis de côté.
        public var quarantined: [String]
    }

    public func load() throws -> Loaded {
        try fileManager.createDirectory(at: entriesDirectory, withIntermediateDirectories: true)
        var setup: Setup?
        var quarantined: [String] = []
        if fileManager.fileExists(atPath: setupURL.path) {
            do {
                setup = try decoder.decode(Setup.self, from: Data(contentsOf: setupURL))
                savedSetup = setup
            } catch {
                quarantined.append(quarantine(setupURL))
            }
        }
        var entries: [Entry] = []
        savedMonths = [:]
        let files = try fileManager.contentsOfDirectory(at: entriesDirectory, includingPropertiesForKeys: nil)
        for file in files where file.pathExtension == "json" {
            let month = file.deletingPathExtension().lastPathComponent
            guard Self.isMonthKey(month) else { continue }
            do {
                let monthEntries = try decoder.decode([Entry].self, from: Data(contentsOf: file))
                savedMonths[month] = monthEntries
                entries.append(contentsOf: monthEntries)
            } catch {
                quarantined.append(quarantine(file))
            }
        }
        entries.sort { $0.start < $1.start }
        return Loaded(setup: setup, entries: entries, quarantined: quarantined)
    }

    public func save(setup: Setup) throws {
        guard setup != savedSetup else { return }
        try fileManager.createDirectory(at: directory, withIntermediateDirectories: true)
        try encoder.encode(setup).write(to: setupURL, options: .atomic)
        savedSetup = setup
    }

    /// Réécrit uniquement les mois dont le contenu a changé ; renvoie les mois écrits.
    @discardableResult
    public func save(entries: [Entry], calendar: Calendar) throws -> [String] {
        try fileManager.createDirectory(at: entriesDirectory, withIntermediateDirectories: true)
        var months: [String: [Entry]] = [:]
        for entry in entries {
            months[Self.monthKey(entry.start, calendar: calendar), default: []].append(entry)
        }
        var written: [String] = []
        for month in Set(months.keys).union(savedMonths.keys).sorted() {
            let url = entriesDirectory.appendingPathComponent("\(month).json")
            if let monthEntries = months[month] {
                guard monthEntries != savedMonths[month] else { continue }
                try encoder.encode(monthEntries).write(to: url, options: .atomic)
                written.append(month)
            } else if fileManager.fileExists(atPath: url.path) {
                try fileManager.removeItem(at: url)
                written.append(month)
            }
        }
        savedMonths = months
        return written
    }

    /// Efface tout (les fichiers mis de côté restent).
    public func wipe() throws {
        if fileManager.fileExists(atPath: setupURL.path) { try fileManager.removeItem(at: setupURL) }
        for month in savedMonths.keys {
            let url = entriesDirectory.appendingPathComponent("\(month).json")
            if fileManager.fileExists(atPath: url.path) { try fileManager.removeItem(at: url) }
        }
        savedMonths = [:]
        savedSetup = nil
    }

    public static func monthKey(_ date: Date, calendar: Calendar) -> String {
        let c = calendar.dateComponents([.year, .month], from: date)
        return String(format: "%04d-%02d", c.year ?? 0, c.month ?? 0)
    }

    static func isMonthKey(_ text: String) -> Bool {
        let parts = text.split(separator: "-")
        return parts.count == 2 && parts[0].count == 4 && parts[1].count == 2
            && parts.allSatisfy { $0.allSatisfy(\.isNumber) }
    }

    private func quarantine(_ url: URL) -> String {
        let stamp = Int(Date().timeIntervalSince1970)
        let target = url.deletingPathExtension().appendingPathExtension("illisible-\(stamp).json")
        try? fileManager.moveItem(at: url, to: target)
        return target.lastPathComponent
    }

    private var encoder: JSONEncoder {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .secondsSince1970
        return encoder
    }

    private var decoder: JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .secondsSince1970
        return decoder
    }
}
