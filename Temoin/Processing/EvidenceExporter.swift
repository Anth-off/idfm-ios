import Foundation
import VoiceCore

/// Prépare les fichiers à envoyer (avocat, syndicat, inspection du travail, police…).
/// Les fichiers d'origine ne sont jamais déplacés ni modifiés : on partage des liens ou des copies.
enum EvidenceExporter {
    enum File {
        case original
        case voices
        case timestamp
    }

    static let exportFolderName = "Exports Témoin"

    /// « Témoin 2026-12-03_08h32 »
    static func baseName(of session: RecordingSession) -> String {
        "Témoin \(TemoinFormat.fileStamp(session.startedAt, timeZone: session.timeZone))"
    }

    private static func exportsFolder() throws -> URL {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(exportFolderName, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder
    }

    /// Un fichier avec un nom parlant (« Témoin 2026-12-03_08h32 - voix.m4a »), sans le copier si possible.
    static func shareable(_ file: File, of session: RecordingSession, store: SessionStore) throws -> URL {
        let source: URL?
        let suffix: String
        switch file {
        case .original:
            source = store.originalURL(for: session)
            suffix = "original.aac"
        case .voices:
            source = store.condensedURL(for: session)
            suffix = "voix.m4a"
        case .timestamp:
            source = session.timestampFileName.flatMap { store.url(for: session.id, file: $0) }
            suffix = "horodatage.tsr"
        }
        guard let source, FileManager.default.fileExists(atPath: source.path) else {
            throw VoiceCoreError.invalidData("fichier introuvable")
        }
        let destination = try exportsFolder().appendingPathComponent("\(baseName(of: session)) - \(suffix)")
        try link(source, to: destination)
        return destination
    }

    /// Le rapport PDF seul.
    static func report(for session: RecordingSession, store: SessionStore) throws -> URL {
        let destination = try exportsFolder().appendingPathComponent("\(baseName(of: session)) - rapport.pdf")
        try? FileManager.default.removeItem(at: destination)
        try EvidenceReport.pdf(for: session, store: store).write(to: destination, options: .atomic)
        return destination
    }

    /// Dossier complet compressé en .zip : original, voix, rapport PDF, jeton d'horodatage, LISEZMOI, session.json.
    static func package(for session: RecordingSession, store: SessionStore) throws -> URL {
        let exports = try exportsFolder()
        let name = baseName(of: session)
        let folder = exports.appendingPathComponent(name, isDirectory: true)
        try? FileManager.default.removeItem(at: folder)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }

        if let original = store.originalURL(for: session), FileManager.default.fileExists(atPath: original.path) {
            try link(original, to: folder.appendingPathComponent("original.aac"))
        }
        if let voices = store.condensedURL(for: session), FileManager.default.fileExists(atPath: voices.path) {
            try link(voices, to: folder.appendingPathComponent("voix.m4a"))
        }
        if let token = session.timestampFileName.flatMap({ store.url(for: session.id, file: $0) }),
           FileManager.default.fileExists(atPath: token.path) {
            try link(token, to: folder.appendingPathComponent("horodatage.tsr"))
        }
        if let json = store.url(for: session.id, file: SessionStore.sessionFile),
           FileManager.default.fileExists(atPath: json.path) {
            try link(json, to: folder.appendingPathComponent("session.json"))
        }
        try EvidenceReport.pdf(for: session, store: store).write(to: folder.appendingPathComponent("rapport.pdf"))
        try Data(EvidenceReport.readme(for: session).utf8).write(to: folder.appendingPathComponent("LISEZMOI.txt"))

        let destination = exports.appendingPathComponent("\(name).zip")
        try? FileManager.default.removeItem(at: destination)
        var coordinationError: NSError?
        var copyError: Error?
        NSFileCoordinator().coordinate(readingItemAt: folder, options: [.forUploading], error: &coordinationError) { zip in
            do {
                try FileManager.default.moveItem(at: zip, to: destination)
            } catch {
                do {
                    try FileManager.default.copyItem(at: zip, to: destination)
                } catch {
                    copyError = error
                }
            }
        }
        if let coordinationError { throw coordinationError }
        if let copyError { throw copyError }
        return destination
    }

    /// Lien physique (aucune place en plus), ou copie si ce n'est pas possible.
    private static func link(_ source: URL, to destination: URL) throws {
        try? FileManager.default.removeItem(at: destination)
        do {
            try FileManager.default.linkItem(at: source, to: destination)
        } catch {
            try FileManager.default.copyItem(at: source, to: destination)
        }
    }
}
