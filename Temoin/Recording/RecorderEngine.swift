import Accelerate
import AVFoundation
import Foundation
import VoiceCore

enum RecorderError: LocalizedError {
    case noMicrophone
    case analysisUnavailable

    var errorDescription: String? {
        switch self {
        case .noMicrophone: return "Aucun micro disponible."
        case .analysisUnavailable: return "Détection des voix indisponible."
        }
    }
}

/// Capture du micro : tout est écrit dans l'original (AAC ADTS, résistant aux coupures) et
/// passe en même temps dans la détection des voix. Rien n'est coupé pendant l'enregistrement :
/// la découpe se fait après, à partir de l'original intact.
final class RecorderEngine: @unchecked Sendable {
    let format = AudioFiles.workingFormat()
    let hop: Double
    let window: Double

    var onLevel: (@Sendable (Float) -> Void)?
    var onWindow: (@Sendable (VoiceWindow) -> Void)?
    var onAnalysisError: (@Sendable (Error) -> Void)?
    var onWriteError: (@Sendable (Error) -> Void)?
    var onConfigurationChange: (@Sendable () -> Void)?

    private var engine = AVAudioEngine()
    private var converter: AVAudioConverter?
    private var file: AVAudioFile?
    private var detector: LiveVoiceDetector?
    private var tapInstalled = false
    private var configurationObserver: NSObjectProtocol?
    private let io = DispatchQueue(label: "temoin.recorder.io", qos: .userInitiated)
    private let writing = LockedFlag(true)
    /// Nombre d'échantillons écrits dans l'original (file `io`).
    private var framesWritten: Int64 = 0
    private var writeFailed = false

    init(fileURL: URL, bitRate: Int) throws {
        file = try AudioFiles.makeAACWriter(url: fileURL, sampleRate: AudioFiles.sampleRate, bitRate: bitRate)
        let probe = try? VoiceDetector.makeRequest()
        window = probe?.windowDuration.seconds ?? VoiceDetector.preferredWindow
        hop = window * (1 - (probe?.overlapFactor ?? VoiceDetector.overlap))
        attachDetector()
    }

    deinit {
        if let configurationObserver {
            NotificationCenter.default.removeObserver(configurationObserver)
        }
    }

    private func attachDetector() {
        detector = try? LiveVoiceDetector(format: format, onWindow: { [weak self] window in
            self?.onWindow?(window)
        }, onError: { [weak self] error in
            self?.onAnalysisError?(error)
        })
    }

    var hasLiveAnalysis: Bool { detector != nil }

    /// Échantillons écrits jusqu'ici.
    var currentFrame: Int64 {
        io.sync { framesWritten }
    }

    /// Faux pendant une pause : le micro reste ouvert (l'app reste active), mais rien n'est gardé.
    var isWriting: Bool {
        get { writing.value }
        set { writing.value = newValue }
    }

    var isRunning: Bool { engine.isRunning }

    func startCapture() throws {
        let input = engine.inputNode
        let inputFormat = input.outputFormat(forBus: 0)
        guard inputFormat.sampleRate > 0, inputFormat.channelCount > 0 else { throw RecorderError.noMicrophone }
        if inputFormat.sampleRate == format.sampleRate, inputFormat.channelCount == 1,
           inputFormat.commonFormat == .pcmFormatFloat32, !inputFormat.isInterleaved {
            converter = nil
        } else {
            guard let converter = AVAudioConverter(from: inputFormat, to: format) else { throw RecorderError.noMicrophone }
            converter.downmix = true
            self.converter = converter
        }
        input.installTap(onBus: 0, bufferSize: 4_800, format: inputFormat) { [weak self] buffer, _ in
            self?.receive(buffer)
        }
        tapInstalled = true
        if configurationObserver == nil {
            configurationObserver = NotificationCenter.default.addObserver(
                forName: .AVAudioEngineConfigurationChange, object: engine, queue: nil
            ) { [weak self] _ in
                self?.onConfigurationChange?()
            }
        }
        engine.prepare()
        do {
            try engine.start()
        } catch {
            removeTap()
            throw error
        }
    }

    func stopCapture() {
        removeTap()
        engine.stop()
    }

    /// Après un appel, un changement de micro ou une réinitialisation des services audio.
    func restartCapture(rebuild: Bool = false) throws {
        stopCapture()
        if rebuild {
            if let configurationObserver {
                NotificationCenter.default.removeObserver(configurationObserver)
                self.configurationObserver = nil
            }
            engine = AVAudioEngine()
        }
        try startCapture()
    }

    private func removeTap() {
        if tapInstalled {
            engine.inputNode.removeTap(onBus: 0)
            tapInstalled = false
        }
    }

    /// Termine l'enregistrement : vide la file, finit l'analyse, referme l'original.
    /// Renvoie le nombre d'échantillons écrits.
    func finish() -> Int64 {
        stopCapture()
        let frames = io.sync { framesWritten }
        detector?.finish()
        io.sync {
            file = nil
        }
        return frames
    }

    // MARK: Fil du micro

    private func receive(_ buffer: AVAudioPCMBuffer) {
        guard writing.value, let converted = convert(buffer) else { return }
        io.async { [weak self] in
            self?.write(converted)
        }
    }

    private func convert(_ buffer: AVAudioPCMBuffer) -> AVAudioPCMBuffer? {
        guard let converter else { return AudioFiles.copy(buffer) }
        let ratio = format.sampleRate / buffer.format.sampleRate
        let capacity = AVAudioFrameCount(Double(buffer.frameLength) * ratio + 64)
        guard let output = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: capacity) else { return nil }
        let feed = OneShotFeed(buffer)
        var error: NSError?
        let status = converter.convert(to: output, error: &error) { _, inputStatus in
            feed.next(inputStatus)
        }
        guard status != .error, output.frameLength > 0 else { return nil }
        return output
    }

    private func write(_ buffer: AVAudioPCMBuffer) {
        guard let file, !writeFailed else { return }
        do {
            try file.write(from: buffer)
        } catch {
            writeFailed = true
            onWriteError?(error)
            return
        }
        let position = framesWritten
        framesWritten += Int64(buffer.frameLength)
        detector?.analyze(buffer, at: position)
        if let samples = buffer.floatChannelData?[0], buffer.frameLength > 0 {
            var rms: Float = 0
            vDSP_rmsqv(samples, 1, &rms, vDSP_Length(buffer.frameLength))
            onLevel?(rms)
        }
    }
}

/// Donne une seule fois le tampon du micro au convertisseur, puis « plus rien pour l'instant ».
private final class OneShotFeed: @unchecked Sendable {
    private var buffer: AVAudioPCMBuffer?

    init(_ buffer: AVAudioPCMBuffer) {
        self.buffer = buffer
    }

    func next(_ status: UnsafeMutablePointer<AVAudioConverterInputStatus>) -> AVAudioBuffer? {
        guard let buffer else {
            status.pointee = .noDataNow
            return nil
        }
        self.buffer = nil
        status.pointee = .haveData
        return buffer
    }
}

/// Booléen partagé entre le fil du micro et l'app.
final class LockedFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: Bool

    init(_ value: Bool) {
        stored = value
    }

    var value: Bool {
        get {
            lock.lock()
            defer { lock.unlock() }
            return stored
        }
        set {
            lock.lock()
            stored = newValue
            lock.unlock()
        }
    }
}
