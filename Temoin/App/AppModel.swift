import Foundation
import SwiftUI
import UIKit
import VoiceCore

struct AppMessage: Identifiable, Equatable {
    let id = UUID()
    var title: String
    var text: String
}

/// L'état de l'app : réglages, enregistrements, enregistrement en cours et traitements.
/// Partagé avec les intentions (Centre de contrôle, bouton Action, Siri), qui peuvent lancer l'app en arrière-plan.
@MainActor
@Observable
final class AppModel {
    static let shared = AppModel()

    let store: SessionStore
    let recorder: RecordingController
    let processor: SessionProcessor

    /// Réglages : chaque changement est enregistré tout de suite.
    var preferences: Preferences {
        get { storedPreferences }
        set {
            guard newValue != storedPreferences else { return }
            storedPreferences = newValue
            newValue.save()
            if !newValue.faceIDLock { isLocked = false }
        }
    }
    private var storedPreferences: Preferences

    private(set) var sessions: [RecordingSession] = []
    private(set) var unreadableFolders: [String] = []
    private(set) var storageUsed: Int64 = 0
    private(set) var storageFree: Int64 = 0
    var message: AppMessage?
    var isLocked: Bool
    /// Pour l'alerte : la fermer efface le message.
    var showsMessage: Bool {
        get { message != nil }
        set { if !newValue { message = nil } }
    }
    var discreet = false
    /// Écrans ouverts dans l'accueil (fiches d'enregistrements).
    var path: [UUID] = []

    @ObservationIgnored private var isActive = false
    @ObservationIgnored private var unlocking = false

    private init() {
        let store = SessionStore()
        var preferences = Preferences.load()
        #if DEBUG
        if let screen = DemoContent.screen {
            preferences.onboardingDone = screen != "onboarding"
            preferences.faceIDLock = false
        }
        #endif
        self.store = store
        storedPreferences = preferences
        isLocked = preferences.faceIDLock && preferences.onboardingDone
        recorder = RecordingController(store: store, preferences: Preferences.load)
        processor = SessionProcessor(store: store, preferences: Preferences.load)

        recorder.onFinished = { [weak self] session in self?.recordingFinished(session) }
        recorder.onProblem = { [weak self] text in self?.show("Enregistrement", text) }
        recorder.onLateLocation = { [weak self] id, location in
            self?.modify(id) { $0.location = location }
        }
        processor.sessionProvider = { [weak self] id in self?.session(id) }
        processor.onUpdate = { [weak self] update in
            self?.modify(update.id, update.apply)
        }
        processor.onFinished = { [weak self] id in self?.processingFinished(id) }

        #if DEBUG
        if let screen = DemoContent.screen {
            startDemo(screen)
            return
        }
        #endif

        loadSessions()
        cleanTemporaryFiles()
        Task { @MainActor [weak self] in
            guard let self else { return }
            await self.recorder.cleanUpStaleActivities()
            self.resumePendingWork()
            self.refreshStorage()
        }
    }

    // MARK: - Commandes (app, Centre de contrôle, écran verrouillé, Siri)

    func handle(_ command: RecordingCommand) async {
        switch command {
        case .start:
            if !recorder.isActive { await startRecording(fromApp: false) }
        case .stop:
            if recorder.isActive { await recorder.stop() }
        case .toggle:
            if recorder.isActive {
                await recorder.stop()
            } else {
                await startRecording(fromApp: false)
            }
        case .togglePause:
            await recorder.togglePause()
        }
    }

    func startRecording(fromApp: Bool) async {
        await recorder.start()
        if fromApp, recorder.isActive, preferences.discreetOnStart {
            withAnimation { discreet = true }
        }
    }

    func stopRecording() async {
        await recorder.stop()
    }

    private func recordingFinished(_ session: RecordingSession) {
        if let index = sessions.firstIndex(where: { $0.id == session.id }) {
            sessions[index] = session
        } else {
            sessions.insert(session, at: 0)
        }
        discreet = false
        processor.enqueue(session.id)
        refreshStorage()
    }

    private func processingFinished(_ id: UUID) {
        refreshStorage()
        guard !isActive, let session = session(id) else { return }
        switch session.status {
        case .ready:
            let body: String
            if session.segments.isEmpty {
                body = "Aucune voix détectée. L'original (\(TemoinFormat.duration(session.originalDuration))) est gardé."
            } else {
                let count = session.segments.count
                body = "\(count) passage\(count > 1 ? "s" : "") avec des voix · \(TemoinFormat.duration(session.voiceDuration))."
            }
            Notifier.post(id: "ready-\(id.uuidString)", title: "Enregistrement prêt", body: body)
        case .failed:
            Notifier.post(
                id: "ready-\(id.uuidString)",
                title: "Enregistrement gardé",
                body: "Le fichier des voix n'a pas pu être fabriqué. L'original est intact : ouvrez Témoin pour réessayer."
            )
        default:
            break
        }
    }

    // MARK: - Enregistrements

    func session(_ id: UUID) -> RecordingSession? {
        sessions.first { $0.id == id }
    }

    /// Modifie un enregistrement et l'enregistre sur le disque.
    func modify(_ id: UUID, _ change: (inout RecordingSession) -> Void) {
        guard let index = sessions.firstIndex(where: { $0.id == id }) else { return }
        var session = sessions[index]
        change(&session)
        guard session != sessions[index] else { return }
        sessions[index] = session
        do {
            try store.save(session)
        } catch {
            show("Enregistrement", "Impossible d'enregistrer les modifications : \(error.localizedDescription)")
        }
    }

    func rename(_ id: UUID, title: String) {
        modify(id) { $0.title = title }
    }

    func setNotes(_ id: UUID, notes: String) {
        modify(id) { $0.notes = notes }
    }

    func delete(_ id: UUID) {
        processor.cancel(id)
        do {
            try store.delete(id)
            sessions.removeAll { $0.id == id }
        } catch {
            show("Suppression", "Impossible de supprimer cet enregistrement : \(error.localizedDescription)")
        }
        refreshStorage()
    }

    /// Refait le fichier « voix » avec d'autres réglages (l'original ne change pas).
    func recut(_ id: UUID, sensitivity: Sensitivity, margins: MarginLength, cleaning: CleaningLevel, markers: Bool) {
        modify(id) {
            $0.sensitivity = sensitivity
            $0.margins = margins
            $0.cleaning = cleaning
            $0.markers = markers
            $0.status = .processing
            $0.processingError = nil
        }
        processor.restart(id)
    }

    func retry(_ id: UUID) {
        modify(id) {
            $0.status = .processing
            $0.processingError = nil
        }
        processor.enqueue(id)
    }

    func requestTimestamp(_ id: UUID) {
        modify(id) { $0.timestampError = nil }
        processor.enqueueTimestamp(id, force: true)
    }

    private func loadSessions() {
        let result = store.loadAll()
        var loaded = result.sessions
        for index in loaded.indices where loaded[index].status == .recording && loaded[index].id != recorder.sessionID {
            // Arrêt brutal pendant l'enregistrement (batterie, app fermée par iOS) : on récupère l'original.
            var session = loaded[index]
            let lastWrite = store.originalURL(for: session).flatMap { url in
                (try? FileManager.default.attributesOfItem(atPath: url.path))?[.modificationDate] as? Date
            }
            session.recovered = true
            session.status = .processing
            session.analysisComplete = false
            session.endedAt = session.endedAt ?? lastWrite ?? session.startedAt
            if let last = session.pauses.indices.last, session.pauses[last].end == nil {
                session.pauses[last].end = session.endedAt
            }
            try? store.save(session)
            loaded[index] = session
        }
        sessions = loaded
        unreadableFolders = result.problems
    }

    /// Reprend ce qui n'a pas été terminé : traitements interrompus, horodatages en attente de réseau.
    func resumePendingWork() {
        for session in sessions {
            switch session.status {
            case .processing:
                processor.enqueue(session.id)
            case .ready, .failed:
                if session.timestamp == nil, preferences.timestamping {
                    processor.enqueueTimestamp(session.id)
                }
            case .recording:
                break
            }
        }
    }

    func refreshStorage() {
        storageUsed = store.totalSize()
        storageFree = StorageInfo.freeBytes()
    }

    private func cleanTemporaryFiles() {
        let temporary = FileManager.default.temporaryDirectory
        for name in [EvidenceExporter.exportFolderName] {
            try? FileManager.default.removeItem(at: temporary.appendingPathComponent(name))
        }
    }

    // MARK: - Fichiers à partager

    func reportURL(for id: UUID) async throws -> URL {
        guard let session = session(id) else { throw VoiceCoreError.invalidData("enregistrement") }
        let store = store
        return try await Task.detached(priority: .userInitiated) {
            try EvidenceExporter.report(for: session, store: store)
        }.value
    }

    func packageURL(for id: UUID) async throws -> URL {
        guard let session = session(id) else { throw VoiceCoreError.invalidData("enregistrement") }
        let store = store
        return try await Task.detached(priority: .userInitiated) {
            try EvidenceExporter.package(for: session, store: store)
        }.value
    }

    func shareableURL(for id: UUID, file: EvidenceExporter.File) throws -> URL {
        guard let session = session(id) else { throw VoiceCoreError.invalidData("enregistrement") }
        return try EvidenceExporter.shareable(file, of: session, store: store)
    }

    // MARK: - Cycle de vie, verrouillage

    func scenePhaseChanged(_ phase: ScenePhase) {
        #if DEBUG
        // Captures d'écran : données fictives, rien à reprendre ni à mesurer sur le disque.
        if DemoContent.screen != nil { return }
        #endif
        switch phase {
        case .active:
            isActive = true
            Notifier.clear(id: "interruption")
            resumePendingWork()
            refreshStorage()
            Task { await recorder.resumeAfterInterruptionIfNeeded() }
        case .background:
            isActive = false
            if preferences.faceIDLock { isLocked = true }
        default:
            break
        }
    }

    func unlock() async {
        guard isLocked, !unlocking else { return }
        unlocking = true
        let allowed = await DeviceOwner.authenticate(reason: "Ouvrir vos enregistrements")
        unlocking = false
        if allowed {
            withAnimation { isLocked = false }
        }
    }

    func show(_ title: String, _ text: String) {
        message = AppMessage(title: title, text: text)
    }

    func finishOnboarding() {
        preferences.onboardingDone = true
    }

    #if DEBUG
    /// Données fictives pour les captures d'écran de la CI (rien n'est écrit sur le disque).
    private func startDemo(_ screen: String) {
        sessions = DemoContent.sessions()
        storageUsed = 182_400_000
        storageFree = 41_300_000_000
        if sessions.count > 1 { processor.showDemoJob(sessions[1].id) }
        switch screen {
        case "recording":
            recorder.showDemo()
        case "detail":
            path = [sessions[0].id]
        default:
            break
        }
    }
    #endif
}
