import AVFoundation
import Foundation
import UIKit
import VoiceCore

/// Scores de voix partagés entre le fil d'analyse et l'app.
final class ScoreBox: @unchecked Sendable {
    private let lock = NSLock()
    private var scores = VoiceScores(hop: 0.5, window: 1)

    func reset(hop: Double, window: Double) {
        lock.lock()
        scores = VoiceScores(hop: hop, window: window)
        lock.unlock()
    }

    func add(_ window: VoiceWindow) {
        lock.lock()
        scores.set(score: window.score, atStart: window.start)
        lock.unlock()
    }

    func snapshot() -> VoiceScores {
        lock.lock()
        defer { lock.unlock() }
        return scores
    }
}

/// Démarrage, pauses, appels, changements de micro et arrêt d'un enregistrement.
/// Tout est enregistré sur le disque au fil de l'eau : une coupure brutale ne perd presque rien.
@MainActor
@Observable
final class RecordingController {
    enum Phase: Equatable {
        case idle
        case starting
        case recording
        case paused(PauseEvent.Reason)
    }

    private(set) var phase: Phase = .idle
    private(set) var sessionID: UUID?
    private(set) var level: Float = 0
    private(set) var voiceActive = false
    private(set) var passages = 0
    private(set) var voiceSeconds: Double = 0
    private(set) var liveAnalysis = true

    @ObservationIgnored private var runningSince: Date?
    @ObservationIgnored private var accumulated: TimeInterval = 0
    @ObservationIgnored private var engine: RecorderEngine?
    @ObservationIgnored private var session: RecordingSession?
    @ObservationIgnored private var tickTask: Task<Void, Never>?
    @ObservationIgnored private var observers: [NSObjectProtocol] = []
    @ObservationIgnored private var lastActivityUpdate = Date.distantPast
    @ObservationIgnored private var lastLevelUpdate = Date.distantPast

    @ObservationIgnored var onFinished: ((RecordingSession) -> Void)?
    @ObservationIgnored var onProblem: ((String) -> Void)?
    @ObservationIgnored var onLateLocation: ((UUID, LocationRecord) -> Void)?

    private let scoreBox = ScoreBox()
    private let activity = RecordingActivityController()
    private let store: SessionStore
    private let preferences: () -> Preferences

    init(store: SessionStore, preferences: @escaping () -> Preferences) {
        self.store = store
        self.preferences = preferences
    }

    var isActive: Bool { phase != .idle }

    var isPaused: Bool {
        if case .paused = phase { return true }
        return false
    }

    /// Durée réellement enregistrée (pauses exclues).
    var elapsed: TimeInterval {
        accumulated + (runningSince.map { Date().timeIntervalSince($0) } ?? 0)
    }

    var pauseLabel: String? {
        guard case .paused(let reason) = phase else { return nil }
        switch reason {
        case .user: return "En pause"
        case .interruption: return "Appel en cours"
        case .system: return "Micro indisponible"
        }
    }

    // MARK: - Démarrer

    func start() async {
        guard phase == .idle else { return }
        phase = .starting
        let prefs = preferences()
        guard await microphoneAllowed() else {
            phase = .idle
            return
        }
        guard StorageInfo.freeBytes() > 300_000_000 else {
            phase = .idle
            report("Il reste moins de 300 Mo sur l'iPhone : libérez de la place pour enregistrer.")
            return
        }

        let now = Date()
        let session = RecordingSession(
            startedAt: now,
            sampleRate: AudioFiles.sampleRate,
            bitRate: prefs.quality.bitRate,
            sensitivity: prefs.sensitivity,
            margins: prefs.margins,
            cleaning: prefs.cleaning,
            markers: prefs.markers,
            device: DeviceInfo.current
        )
        let engine: RecorderEngine
        do {
            let folder = try store.makeFolder(for: session)
            try configureAudioSession(prefs)
            engine = try RecorderEngine(fileURL: folder.appendingPathComponent(session.originalFileName), bitRate: prefs.quality.bitRate)
            scoreBox.reset(hop: engine.hop, window: engine.window)
            connect(engine)
            try engine.startCapture()
        } catch {
            phase = .idle
            try? store.delete(session.id)
            try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
            report("Impossible de démarrer l'enregistrement : \(error.localizedDescription)")
            return
        }

        try? store.save(session)
        self.engine = engine
        self.session = session
        sessionID = session.id
        liveAnalysis = engine.hasLiveAnalysis
        accumulated = 0
        runningSince = now
        level = 0
        voiceActive = false
        passages = 0
        voiceSeconds = 0
        phase = .recording
        observeAudioSession()
        startTicking()
        lastActivityUpdate = Date()
        await activity.start(state: activityState())
        if prefs.vibrate { Vibration.started() }
        Notifier.clear(id: "interruption")
        if prefs.location {
            let id = session.id
            Task { await self.captureLocation(for: id) }
        }
    }

    private func microphoneAllowed() async -> Bool {
        switch AVAudioApplication.shared.recordPermission {
        case .granted:
            return true
        case .undetermined:
            if UIApplication.shared.applicationState == .active {
                return await AVAudioApplication.requestRecordPermission()
            }
            Notifier.post(id: "micro", title: "Micro non autorisé", body: "Ouvrez Témoin une première fois pour autoriser le micro, puis recommencez.")
            return false
        case .denied:
            report("Témoin n'a pas accès au micro. Autorisez-le dans Réglages › Apps › Témoin › Micro.")
            if UIApplication.shared.applicationState != .active {
                Notifier.post(id: "micro", title: "Micro refusé", body: "Autorisez le micro dans Réglages › Apps › Témoin pour pouvoir enregistrer.")
            }
            return false
        @unknown default:
            return false
        }
    }

    private func configureAudioSession(_ prefs: Preferences) throws {
        let audio = AVAudioSession.sharedInstance()
        try audio.setCategory(.playAndRecord, mode: .default, options: [.mixWithOthers, .allowBluetoothA2DP, .defaultToSpeaker])
        try? audio.setPreferredSampleRate(AudioFiles.sampleRate)
        try? audio.setAllowHapticsAndSystemSoundsDuringRecording(true)
        try audio.setActive(true)
        if prefs.microphone == .iPhone, let builtIn = audio.availableInputs?.first(where: { $0.portType == .builtInMic }) {
            try? audio.setPreferredInput(builtIn)
        }
    }

    private func connect(_ engine: RecorderEngine) {
        let box = scoreBox
        engine.onWindow = { window in
            box.add(window)
        }
        engine.onLevel = { [weak self] value in
            Task { @MainActor [weak self] in self?.receiveLevel(value) }
        }
        engine.onAnalysisError = { [weak self] _ in
            Task { @MainActor [weak self] in self?.liveAnalysis = false }
        }
        engine.onWriteError = { [weak self] error in
            Task { @MainActor [weak self] in await self?.writeFailed(error) }
        }
        engine.onConfigurationChange = { [weak self] in
            Task { @MainActor [weak self] in self?.configurationChanged() }
        }
    }

    private func receiveLevel(_ value: Float) {
        let now = Date()
        guard now.timeIntervalSince(lastLevelUpdate) > 0.08 else { return }
        lastLevelUpdate = now
        level = phase == .recording ? value : 0
    }

    // MARK: - Pause et reprise

    func togglePause() async {
        switch phase {
        case .recording:
            pause(.user)
        case .paused:
            await resume()
        default:
            break
        }
    }

    private func pause(_ reason: PauseEvent.Reason) {
        guard phase == .recording, var session else { return }
        engine?.isWriting = false
        if let runningSince { accumulated += Date().timeIntervalSince(runningSince) }
        runningSince = nil
        session.pauses.append(PauseEvent(start: Date(), reason: reason))
        self.session = session
        phase = .paused(reason)
        voiceActive = false
        level = 0
        persist()
        Task { await self.updateActivity(force: true) }
    }

    func resume() async {
        guard case .paused(let reason) = phase, let engine, var session else { return }
        if !engine.isRunning {
            do {
                try AVAudioSession.sharedInstance().setActive(true)
                try engine.restartCapture()
            } catch {
                if reason == .interruption {
                    Notifier.post(
                        id: "interruption",
                        title: "Enregistrement en pause",
                        body: "Un appel l'a interrompu. Touchez pour ouvrir Témoin et reprendre."
                    )
                }
                return
            }
        }
        let now = Date()
        session.anchors.append(TimeAnchor(frame: engine.currentFrame, date: now))
        if let index = session.pauses.indices.last, session.pauses[index].end == nil {
            session.pauses[index].end = now
        }
        self.session = session
        engine.isWriting = true
        runningSince = now
        phase = .recording
        Notifier.clear(id: "interruption")
        persist()
        await updateActivity(force: true)
    }

    /// À l'ouverture de l'app : reprend un enregistrement resté en pause après un appel.
    func resumeAfterInterruptionIfNeeded() async {
        if phase == .paused(.interruption) || phase == .paused(.system) {
            await resume()
        }
    }

    // MARK: - Événements audio

    private func observeAudioSession() {
        removeObservers()
        let center = NotificationCenter.default
        observers.append(center.addObserver(
            forName: AVAudioSession.interruptionNotification,
            object: AVAudioSession.sharedInstance(),
            queue: .main
        ) { [weak self] note in
            let raw = note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt
            let type = raw.flatMap(AVAudioSession.InterruptionType.init(rawValue:))
            Task { @MainActor [weak self] in self?.interruption(type) }
        })
        observers.append(center.addObserver(
            forName: AVAudioSession.mediaServicesWereResetNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in self?.mediaServicesReset() }
        })
    }

    private func removeObservers() {
        for observer in observers {
            NotificationCenter.default.removeObserver(observer)
        }
        observers.removeAll()
    }

    private func interruption(_ type: AVAudioSession.InterruptionType?) {
        guard let type else { return }
        switch type {
        case .began:
            guard phase == .recording else { return }
            pause(.interruption)
        case .ended:
            guard phase == .paused(.interruption) else { return }
            Task {
                try? await Task.sleep(for: .milliseconds(700))
                await self.resume()
            }
        default:
            break
        }
    }

    private func configurationChanged() {
        guard let engine, phase != .idle, phase != .paused(.interruption), !engine.isRunning else { return }
        do {
            try engine.restartCapture()
            markGap()
        } catch {
            pause(.system)
        }
    }

    private func mediaServicesReset() {
        guard let engine, phase != .idle else { return }
        do {
            try configureAudioSession(preferences())
            try engine.restartCapture(rebuild: true)
            markGap()
        } catch {
            pause(.system)
        }
    }

    /// Quelques millisecondes ont pu manquer : nouveau repère d'horloge.
    private func markGap() {
        guard phase == .recording, let engine, var session else { return }
        session.anchors.append(TimeAnchor(frame: engine.currentFrame, date: Date()))
        self.session = session
    }

    private func writeFailed(_ error: Error) async {
        guard isActive else { return }
        report("L'enregistrement a été arrêté (écriture impossible : \(error.localizedDescription)). Ce qui a été enregistré est gardé.")
        Notifier.post(id: "write", title: "Enregistrement arrêté", body: "L'iPhone n'a pas pu écrire la suite. Ce qui a été enregistré est gardé.")
        await stop()
    }

    // MARK: - Suivi

    private func startTicking() {
        tickTask?.cancel()
        tickTask = Task { [weak self] in
            var tick = 0
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(1))
                guard let self, self.isActive else { return }
                tick += 1
                await self.refresh()
                if tick % 15 == 0 { self.persist() }
                if tick % 60 == 0 { await self.checkHealth() }
            }
        }
    }

    private func refresh() async {
        guard let session else { return }
        let scores = scoreBox.snapshot()
        let recent = scores.values.suffix(2).max().map { Float($0) / 255 } ?? 0
        voiceActive = phase == .recording && recent >= session.sensitivity.threshold
        let segments = VoiceSegmenter.segments(from: scores, totalDuration: 0, parameters: session.parameters)
        passages = segments.count
        voiceSeconds = VoiceSegmenter.totalDuration(of: segments)
        await updateActivity(force: false)
    }

    private func updateActivity(force: Bool) async {
        let now = Date()
        guard force || now.timeIntervalSince(lastActivityUpdate) >= 3 else { return }
        lastActivityUpdate = now
        await activity.update(activityState(), force: force)
    }

    private func activityState() -> RecordingActivityAttributes.ContentState {
        let paused = isPaused
        let voice = Int(voiceSeconds)
        return RecordingActivityAttributes.ContentState(
            timerStart: runningSince.map { $0.addingTimeInterval(-accumulated) },
            elapsed: accumulated,
            isPaused: paused,
            pauseLabel: pauseLabel,
            voiceActive: voiceActive && !paused,
            passages: passages,
            voiceSeconds: voice < 60 ? voice / 5 * 5 : voice / 30 * 30
        )
    }

    private func persist() {
        guard var session, let engine else { return }
        session.originalDuration = Double(engine.currentFrame) / AudioFiles.sampleRate
        self.session = session
        try? store.save(session)
        store.saveScores(scoreBox.snapshot(), for: session.id)
    }

    private func checkHealth() async {
        if StorageInfo.freeBytes() < 150_000_000 {
            Notifier.post(id: "storage", title: "Enregistrement arrêté", body: "L'iPhone est presque plein : l'enregistrement a été arrêté et gardé.")
            await stop()
            return
        }
        if phase == .recording, let engine, !engine.isRunning {
            configurationChanged()
        }
    }

    private func captureLocation(for id: UUID) async {
        let provider = LocationProvider()
        guard provider.isAuthorized, let location = await provider.currentLocation() else { return }
        let address = await LocationProvider.address(of: location)
        let record = LocationRecord(
            latitude: location.coordinate.latitude,
            longitude: location.coordinate.longitude,
            accuracy: location.horizontalAccuracy,
            address: address,
            date: location.timestamp
        )
        if var session, session.id == id {
            session.location = record
            self.session = session
            try? store.save(session)
        } else {
            onLateLocation?(id, record)
        }
    }

    private func report(_ message: String) {
        onProblem?(message)
    }

    // MARK: - Arrêter

    func stop() async {
        guard let engine, var session, phase != .idle, phase != .starting else { return }
        tickTask?.cancel()
        tickTask = nil
        removeObservers()
        let now = Date()
        if let runningSince { accumulated += now.timeIntervalSince(runningSince) }
        runningSince = nil
        if let index = session.pauses.indices.last, session.pauses[index].end == nil {
            session.pauses[index].end = now
        }

        let frames = engine.finish()
        let scores = scoreBox.snapshot()
        session.endedAt = now
        session.originalDuration = Double(frames) / AudioFiles.sampleRate
        session.status = .processing
        let complete = liveAnalysis && (!scores.values.isEmpty || session.originalDuration < 2)
        session.analysisSource = complete ? .live : nil
        session.analysisComplete = complete
        store.saveScores(scores, for: session.id)
        try? store.save(session)

        self.engine = nil
        self.session = nil
        sessionID = nil
        phase = .idle
        level = 0
        voiceActive = false
        await activity.endAll()
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
        if preferences().vibrate { Vibration.stopped() }
        Notifier.clear(id: "interruption")
        onFinished?(session)
    }

    #if DEBUG
    /// Captures d'écran de la CI : un enregistrement fictif en cours.
    func showDemo() {
        phase = .recording
        accumulated = 754
        runningSince = Date()
        passages = 3
        voiceSeconds = 96
        voiceActive = true
        level = 0.05
    }
    #endif

    /// Au lancement : aucune Live Activity ne doit rester d'un enregistrement interrompu.
    func cleanUpStaleActivities() async {
        await activity.endStale()
    }
}
