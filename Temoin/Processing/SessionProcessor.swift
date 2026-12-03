import Foundation
import UIKit
import VoiceCore

/// Annulation partagée entre l'app et le fil de traitement.
final class CancelToken: @unchecked Sendable {
    private let flag = LockedFlag(false)

    var isCancelled: Bool { flag.value }

    func cancel() {
        flag.value = true
    }
}

/// N'envoie l'avancement à l'écran que par pas de 1 %.
final class ProgressThrottle: @unchecked Sendable {
    private let lock = NSLock()
    private var last: (stage: SessionProcessor.Stage, value: Double)?

    func shouldReport(_ stage: SessionProcessor.Stage, _ value: Double) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        if let last, last.stage == stage, abs(value - last.value) < 0.01, value < 1 { return false }
        last = (stage, value)
        return true
    }
}

/// Après l'arrêt, dans cet ordre :
/// 1. empreinte SHA-256 de l'original puis horodatage certifié (c'est la preuve : fait en premier) ;
/// 2. recherche des voix dans le fichier si l'analyse en direct a manqué ;
/// 3. découpe et nettoyage du fichier « voix » ;
/// 4. empreinte du fichier « voix ».
/// Chaque étape déjà faite est sautée : on peut relancer sans risque après une coupure.
@MainActor
@Observable
final class SessionProcessor {
    enum Stage: Equatable, Sendable {
        case waiting
        case hashing
        case timestamping
        case analyzing
        case condensing

        var label: String {
            switch self {
            case .waiting: return "En attente"
            case .hashing: return "Empreinte"
            case .timestamping: return "Horodatage"
            case .analyzing: return "Recherche des voix"
            case .condensing: return "Nettoyage des voix"
            }
        }
    }

    struct Job: Equatable {
        var stage: Stage
        var progress: Double

        var text: String {
            switch stage {
            case .analyzing, .condensing:
                return "\(stage.label) · \(Int((progress * 100).rounded())) %"
            default:
                return stage.label
            }
        }
    }

    /// Ce que le traitement change dans un enregistrement, et seulement cela :
    /// le titre et les notes modifiés pendant ce temps sont gardés.
    struct Update: Sendable {
        var id: UUID
        var apply: @Sendable (inout RecordingSession) -> Void
    }

    private(set) var jobs: [UUID: Job] = [:]

    /// Donne l'état actuel d'un enregistrement (avec les réglages de découpe choisis).
    @ObservationIgnored var sessionProvider: ((UUID) -> RecordingSession?)?
    /// Applique et enregistre une mise à jour.
    @ObservationIgnored var onUpdate: ((Update) -> Void)?
    /// Un enregistrement est prêt (ou en échec).
    @ObservationIgnored var onFinished: ((UUID) -> Void)?

    @ObservationIgnored private var queue: [(id: UUID, condense: Bool)] = []
    @ObservationIgnored private var current: (id: UUID, token: CancelToken, condense: Bool)?
    @ObservationIgnored private var backgroundTask: UIBackgroundTaskIdentifier = .invalid
    @ObservationIgnored private var restartAfterCancel: Set<UUID> = []
    @ObservationIgnored private var forcedTimestamps: Set<UUID> = []

    private let store: SessionStore
    private let preferences: () -> Preferences

    init(store: SessionStore, preferences: @escaping () -> Preferences) {
        self.store = store
        self.preferences = preferences
    }

    func isBusy(_ id: UUID) -> Bool {
        jobs[id] != nil
    }

    #if DEBUG
    func showDemoJob(_ id: UUID) {
        jobs[id] = Job(stage: .condensing, progress: 0.42)
    }
    #endif

    /// Traitement complet : jusqu'au fichier « voix ».
    func enqueue(_ id: UUID) {
        add(id, condense: true)
    }

    /// Seulement l'empreinte et l'horodatage, s'ils manquent (réseau revenu…).
    /// `force` : demandé à la main, même si l'horodatage automatique est désactivé.
    func enqueueTimestamp(_ id: UUID, force: Bool = false) {
        if force { forcedTimestamps.insert(id) }
        add(id, condense: false)
    }

    private func add(_ id: UUID, condense: Bool) {
        if let current, current.id == id {
            // Un horodatage seul est en cours : le traitement complet suivra.
            if condense, !current.condense { restartAfterCancel.insert(id) }
            return
        }
        if let index = queue.firstIndex(where: { $0.id == id }) {
            if condense { queue[index].condense = true }
            return
        }
        queue.append((id, condense))
        jobs[id] = Job(stage: .waiting, progress: 0)
        runNext()
    }

    /// Les réglages de découpe ont changé pendant le traitement : on recommence.
    func restart(_ id: UUID) {
        if let current, current.id == id {
            restartAfterCancel.insert(id)
            current.token.cancel()
        } else {
            enqueue(id)
        }
    }

    /// Enregistrement supprimé.
    func cancel(_ id: UUID) {
        queue.removeAll { $0.id == id }
        restartAfterCancel.remove(id)
        if let current, current.id == id {
            current.token.cancel()
        }
        jobs[id] = nil
    }

    private func runNext() {
        guard current == nil, !queue.isEmpty else {
            if current == nil { endBackgroundTask() }
            return
        }
        let next = queue.removeFirst()
        guard let session = sessionProvider?(next.id) else {
            jobs[next.id] = nil
            runNext()
            return
        }
        let token = CancelToken()
        current = (next.id, token, next.condense)
        beginBackgroundTask()
        let store = store
        let timestamping = preferences().timestamping || forcedTimestamps.remove(next.id) != nil
        let condense = next.condense
        let id = next.id
        let throttle = ProgressThrottle()
        let report: @Sendable (Stage, Double) -> Void = { [weak self] stage, progress in
            guard throttle.shouldReport(stage, progress) else { return }
            Task { await self?.report(id, stage, progress) }
        }
        // Attendue : chaque étape est enregistrée avant de passer à la suivante.
        let update: @Sendable (Update) async -> Void = { [weak self] change in
            await self?.apply(change)
        }
        Task.detached(priority: .utility) { [weak self] in
            await SessionProcessor.process(
                session,
                store: store,
                timestamping: timestamping,
                condense: condense,
                token: token,
                report: report,
                update: update
            )
            await self?.finished(id, token: token, condense: condense)
        }
    }

    private func apply(_ change: Update) {
        onUpdate?(change)
    }

    private func report(_ id: UUID, _ stage: Stage, _ progress: Double) {
        guard current?.id == id else { return }
        let rounded = (progress * 100).rounded() / 100
        let job = Job(stage: stage, progress: rounded)
        if jobs[id] != job { jobs[id] = job }
    }

    private func finished(_ id: UUID, token: CancelToken, condense: Bool) {
        current = nil
        jobs[id] = nil
        if restartAfterCancel.remove(id) != nil {
            add(id, condense: true)
            return
        }
        if !token.isCancelled, condense {
            onFinished?(id)
        }
        runNext()
    }

    // MARK: Temps d'exécution en arrière-plan

    /// iOS laisse environ 30 s quand l'app passe en arrière-plan (arrêt depuis l'écran verrouillé).
    /// Si ce n'est pas assez, le traitement est suspendu et reprend à la prochaine ouverture.
    private func beginBackgroundTask() {
        guard backgroundTask == .invalid else { return }
        backgroundTask = UIApplication.shared.beginBackgroundTask(withName: "Traitement Témoin") { [weak self] in
            // Appelé sur le fil principal : la tâche doit être rendue tout de suite.
            MainActor.assumeIsolated { self?.endBackgroundTask() }
        }
    }

    private func endBackgroundTask() {
        guard backgroundTask != .invalid else { return }
        UIApplication.shared.endBackgroundTask(backgroundTask)
        backgroundTask = .invalid
    }

    // MARK: Le traitement (hors du fil principal)

    private nonisolated static func process(
        _ initial: RecordingSession,
        store: SessionStore,
        timestamping: Bool,
        condense: Bool,
        token: CancelToken,
        report: @escaping @Sendable (Stage, Double) -> Void,
        update: @escaping @Sendable (Update) async -> Void
    ) async {
        var session = initial
        let id = session.id
        guard let original = store.originalURL(for: session),
              FileManager.default.fileExists(atPath: original.path) else {
            if condense {
                await update(Update(id: id) { $0.status = .failed; $0.processingError = "Le fichier original est introuvable." })
            }
            return
        }

        // 1. Durée réelle et empreinte de l'original.
        if session.originalDuration <= 0 || session.recovered {
            let measured = (try? AudioFiles.duration(of: original)) ?? 0
            if measured > 0 {
                session.originalDuration = measured
                await update(Update(id: id) { $0.originalDuration = measured })
            }
        }
        if session.originalSHA256 == nil {
            report(.hashing, 0)
            do {
                let hash = try FileHasher.sha256(of: original).hexString
                session.originalSHA256 = hash
                await update(Update(id: id) { $0.originalSHA256 = hash })
            } catch {
                if condense {
                    let message = "Lecture de l'original impossible : \(error.localizedDescription)"
                    await update(Update(id: id) { $0.status = .failed; $0.processingError = message })
                }
                return
            }
        }

        // 2. Horodatage certifié de l'empreinte : seule l'empreinte quitte l'iPhone.
        if timestamping, session.timestamp == nil, let hash = session.originalSHA256, let digest = Data(hexString: hash) {
            report(.timestamping, 0)
            do {
                let (reply, info) = try await TimestampClient().timestamp(digest: digest)
                guard let url = store.url(for: id, file: SessionStore.timestampFile) else { return }
                try reply.write(to: url, options: .atomic)
                session.timestamp = info
                await update(Update(id: id) {
                    $0.timestamp = info
                    $0.timestampFileName = SessionStore.timestampFile
                    $0.timestampError = nil
                })
            } catch {
                let message = Self.timestampMessage(for: error)
                await update(Update(id: id) { $0.timestampError = message })
            }
        }

        guard condense, !token.isCancelled else { return }

        // 3. Recherche des voix dans le fichier si l'analyse en direct manque ou ne couvre pas tout.
        var scores = store.loadScores(for: id)
        let covered = scores?.analyzedDuration ?? 0
        let needsAnalysis = !session.analysisComplete || scores == nil
            || covered + 3 < session.originalDuration
        if needsAnalysis {
            report(.analyzing, 0)
            do {
                let analyzed = try VoiceDetector.analyzeFile(at: original) { fraction in
                    report(.analyzing, fraction)
                }
                store.saveScores(analyzed, for: id)
                scores = analyzed
                session.analysisSource = .file
                session.analysisComplete = true
                await update(Update(id: id) {
                    $0.analysisSource = .file
                    $0.analysisComplete = true
                })
            } catch {
                let message = "Recherche des voix impossible : \(error.localizedDescription)"
                await update(Update(id: id) { $0.status = .failed; $0.processingError = message })
                return
            }
        }
        guard let scores, !token.isCancelled else { return }

        // 4. Passages avec des voix, puis fichier « voix » nettoyé.
        let segments = VoiceSegmenter.segments(
            from: scores,
            totalDuration: session.originalDuration,
            parameters: session.parameters
        )
        guard let folder = store.folder(for: id) else { return }
        let finalURL = folder.appendingPathComponent(SessionStore.condensedFile)
        guard !segments.isEmpty else {
            try? FileManager.default.removeItem(at: finalURL)
            await update(Update(id: id) {
                $0.segments = []
                $0.passages = []
                $0.condensedFileName = nil
                $0.condensedDuration = 0
                $0.condensedSHA256 = nil
                $0.cleaningEngine = nil
                $0.processingError = nil
                $0.status = .ready
            })
            return
        }

        report(.condensing, 0)
        let temporary = folder.appendingPathComponent("voix-en-cours.m4a")
        try? FileManager.default.removeItem(at: temporary)
        do {
            let result = try Condenser.condense(
                original: original,
                segments: segments,
                output: temporary,
                cleaning: session.cleaning,
                markers: session.markers,
                bitRate: max(session.bitRate, 64_000),
                progress: { fraction in report(.condensing, fraction) },
                isCancelled: { token.isCancelled }
            )
            if token.isCancelled {
                try? FileManager.default.removeItem(at: temporary)
                return
            }
            if FileManager.default.fileExists(atPath: finalURL.path) {
                _ = try FileManager.default.replaceItemAt(finalURL, withItemAt: temporary)
            } else {
                try FileManager.default.moveItem(at: temporary, to: finalURL)
            }
            let condensedHash = try FileHasher.sha256(of: finalURL).hexString
            await update(Update(id: id) {
                $0.segments = segments
                $0.passages = result.passages
                $0.condensedFileName = SessionStore.condensedFile
                $0.condensedDuration = result.duration
                $0.condensedSHA256 = condensedHash
                $0.cleaningEngine = result.engine
                $0.processingError = nil
                $0.status = .ready
            })
        } catch VoiceCoreError.cancelled {
            try? FileManager.default.removeItem(at: temporary)
        } catch {
            try? FileManager.default.removeItem(at: temporary)
            guard !token.isCancelled else { return }
            let message = "Fabrication du fichier des voix impossible : \(error.localizedDescription)"
            await update(Update(id: id) {
                $0.segments = segments
                $0.status = .failed
                $0.processingError = message
            })
        }
    }

    private nonisolated static func timestampMessage(for error: Error) -> String {
        if let urlError = error as? URLError {
            switch urlError.code {
            case .notConnectedToInternet, .networkConnectionLost, .dataNotAllowed, .internationalRoamingOff:
                return "Pas de connexion Internet : l'horodatage sera demandé dès que possible."
            case .timedOut, .cannotConnectToHost, .cannotFindHost, .dnsLookupFailed:
                return "Les serveurs d'horodatage ne répondent pas : nouvel essai plus tard."
            default:
                break
            }
        }
        return "Horodatage impossible pour l'instant (\(error.localizedDescription)). Nouvel essai plus tard."
    }
}
