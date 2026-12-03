import Foundation
import VoiceCore

/// Les enregistrements sur l'iPhone : un dossier par enregistrement dans Documents/Enregistrements,
/// visible dans l'app Fichiers (« Sur mon iPhone › Témoin »).
///
///     2026-12-03_08h32 A1B2/
///         original.aac     l'enregistrement intégral, jamais modifié
///         voix.m4a         les passages avec des voix, nettoyés
///         scores.bin       la détection des voix (pour redécouper sans réanalyser)
///         horodatage.tsr   le jeton d'horodatage certifié de l'original
///         session.json     dates, pauses, passages, empreintes
final class SessionStore: @unchecked Sendable {
    static let sessionFile = "session.json"
    static let scoresFile = "scores.bin"
    static let condensedFile = "voix.m4a"
    static let timestampFile = "horodatage.tsr"

    let root: URL
    private var folders: [UUID: URL] = [:]
    private let lock = NSLock()

    static func defaultRoot() -> URL {
        let documents = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        return documents.appendingPathComponent("Enregistrements", isDirectory: true)
    }

    init(root: URL = SessionStore.defaultRoot()) {
        self.root = root
        try? FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    static let encoder: JSONEncoder = {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .custom { date, encoder in
            var container = encoder.singleValueContainer()
            try container.encode(isoFormatter.string(from: date))
        }
        return encoder
    }()

    static let decoder: JSONDecoder = {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .custom { decoder in
            let container = try decoder.singleValueContainer()
            let text = try container.decode(String.self)
            if let date = isoFormatter.date(from: text) ?? plainISOFormatter.date(from: text) { return date }
            throw DecodingError.dataCorruptedError(in: container, debugDescription: "Date illisible : \(text)")
        }
        return decoder
    }()

    private static let isoFormatter: ISO8601DateFormatter = {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter
    }()

    private static let plainISOFormatter = ISO8601DateFormatter()

    /// Lit tous les enregistrements, du plus récent au plus ancien.
    func loadAll() -> (sessions: [RecordingSession], problems: [String]) {
        let manager = FileManager.default
        let entries = (try? manager.contentsOfDirectory(at: root, includingPropertiesForKeys: [.isDirectoryKey], options: [.skipsHiddenFiles])) ?? []
        var sessions: [RecordingSession] = []
        var problems: [String] = []
        var found: [UUID: URL] = [:]
        for folder in entries {
            let file = folder.appendingPathComponent(Self.sessionFile)
            guard manager.fileExists(atPath: file.path) else { continue }
            do {
                let session = try Self.decoder.decode(RecordingSession.self, from: Data(contentsOf: file))
                sessions.append(session)
                found[session.id] = folder
            } catch {
                problems.append(folder.lastPathComponent)
            }
        }
        lock.lock()
        folders = found
        lock.unlock()
        return (sessions.sorted { $0.startedAt > $1.startedAt }, problems)
    }

    func makeFolder(for session: RecordingSession) throws -> URL {
        let name = "\(TemoinFormat.fileStamp(session.startedAt, timeZone: session.timeZone)) \(session.id.uuidString.prefix(4))"
        let folder = root.appendingPathComponent(name, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        lock.lock()
        folders[session.id] = folder
        lock.unlock()
        return folder
    }

    func folder(for id: UUID) -> URL? {
        lock.lock()
        defer { lock.unlock() }
        return folders[id]
    }

    func url(for id: UUID, file: String) -> URL? {
        folder(for: id)?.appendingPathComponent(file)
    }

    func originalURL(for session: RecordingSession) -> URL? {
        url(for: session.id, file: session.originalFileName)
    }

    func condensedURL(for session: RecordingSession) -> URL? {
        guard let name = session.condensedFileName else { return nil }
        return url(for: session.id, file: name)
    }

    func save(_ session: RecordingSession) throws {
        guard let folder = folder(for: session.id) else { throw VoiceCoreError.invalidData("dossier introuvable") }
        let data = try Self.encoder.encode(session)
        try data.write(to: folder.appendingPathComponent(Self.sessionFile), options: .atomic)
    }

    func delete(_ id: UUID) throws {
        guard let folder = folder(for: id) else { return }
        try FileManager.default.removeItem(at: folder)
        lock.lock()
        folders[id] = nil
        lock.unlock()
    }

    func saveScores(_ scores: VoiceScores, for id: UUID) {
        guard let url = url(for: id, file: Self.scoresFile) else { return }
        try? scores.encoded().write(to: url, options: .atomic)
    }

    func loadScores(for id: UUID) -> VoiceScores? {
        guard let url = url(for: id, file: Self.scoresFile), let data = try? Data(contentsOf: url) else { return nil }
        return try? VoiceScores(data: data)
    }

    func fileSize(_ url: URL?) -> Int64 {
        guard let url, let attributes = try? FileManager.default.attributesOfItem(atPath: url.path) else { return 0 }
        return (attributes[.size] as? NSNumber)?.int64Value ?? 0
    }

    /// Place occupée par tous les enregistrements.
    func totalSize() -> Int64 {
        let enumerator = FileManager.default.enumerator(at: root, includingPropertiesForKeys: [.fileSizeKey])
        var total: Int64 = 0
        while let url = enumerator?.nextObject() as? URL {
            total += Int64((try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0)
        }
        return total
    }
}
