import Accelerate
import AudioToolbox
import AVFoundation
import Foundation

/// Niveau de nettoyage du fichier « voix ». L'original n'est jamais modifié.
public enum CleaningLevel: String, Codable, CaseIterable, Sendable, Identifiable {
    case none
    case light
    case strong

    public var id: String { rawValue }

    public var label: String {
        switch self {
        case .none: return "Aucun"
        case .light: return "Léger"
        case .strong: return "Fort"
        }
    }

    public var explanation: String {
        switch self {
        case .none: return "Les passages sont seulement découpés, le son reste brut."
        case .light: return "Coupe les grondements de machines, atténue le bruit de fond et remonte les voix faibles."
        case .strong: return "Isole les voix (pas, frottements de poche, machines) avec le traitement de la voix d'Apple quand l'iPhone le permet."
        }
    }
}

// MARK: - Filtre passe-haut

/// Passe-haut de Butterworth d'ordre 4 (deux biquads) : enlève les grondements de machines,
/// les chocs de pas et les frottements graves d'une poche, sans toucher aux voix.
public final class HighPassFilter {
    private struct Biquad {
        var b0: Float, b1: Float, b2: Float, a1: Float, a2: Float
        var z1: Float = 0, z2: Float = 0

        init(cutoff: Double, q: Double, sampleRate: Double) {
            let w0 = 2 * Double.pi * cutoff / sampleRate
            let cosw = cos(w0)
            let alpha = sin(w0) / (2 * q)
            let a0 = 1 + alpha
            b0 = Float((1 + cosw) / 2 / a0)
            b1 = Float(-(1 + cosw) / a0)
            b2 = Float((1 + cosw) / 2 / a0)
            a1 = Float(-2 * cosw / a0)
            a2 = Float((1 - alpha) / a0)
        }

        mutating func process(_ x: Float) -> Float {
            let y = b0 * x + z1
            z1 = b1 * x - a1 * y + z2
            z2 = b2 * x - a2 * y
            return y
        }
    }

    private var stages: [Biquad]

    public init(cutoff: Double, sampleRate: Double) {
        stages = [
            Biquad(cutoff: cutoff, q: 0.541_196, sampleRate: sampleRate),
            Biquad(cutoff: cutoff, q: 1.306_563, sampleRate: sampleRate),
        ]
    }

    public func process(_ samples: [Float]) -> [Float] {
        var output = samples
        for index in output.indices {
            var value = output[index]
            value = stages[0].process(value)
            value = stages[1].process(value)
            output[index] = value
        }
        return output
    }
}

// MARK: - Réduction de bruit spectrale

/// Réduction de bruit par filtre de Wiener (rapport signal/bruit a priori « decision-directed »),
/// avec un bruit de fond suivi par minima glissants sur ~1,4 s : il s'adapte aux machines qui
/// changent de régime, et ne laisse presque pas de « bruit musical ».
/// Flux continu : la sortie a exactement la longueur de l'entrée une fois `flush()` appelé.
public final class SpectralDenoiser {
    public let frameSize = 1024
    public let hop = 512
    private let bins = 513
    private let log2n: vDSP_Length = 10
    private let setup: FFTSetup
    private let window: [Float]
    private let gainFloor: Float

    private var pending: [Float]
    private var overlap: [Float]
    private var frame: [Float]
    private var real: [Float]
    private var imag: [Float]
    private var power: [Float]
    private var gains: [Float]

    private var smoothed: [Float]
    private var subMinimum: [Float]
    private var ring: [[Float]] = []
    private var ringMinimum: [Float]
    private var noise: [Float]
    private var previousClean: [Float]
    private var framesSeen = 0

    private let smoothing: Float = 0.8
    private let decisionDirected: Float = 0.98
    private let bias: Float = 1.8
    private let subWindowFrames = 8
    private let ringSize = 16

    private var latencyToDrop: Int
    private var totalIn = 0
    private var totalOut = 0

    /// `reduction` : atténuation maximale du bruit, en dB (10 = léger, 20 = fort).
    public init(reduction: Float) {
        guard let setup = vDSP_create_fftsetup(10, FFTRadix(kFFTRadix2)) else {
            fatalError("FFT indisponible")
        }
        self.setup = setup
        gainFloor = powf(10, -max(reduction, 0) / 20)
        // Racine de Hann périodique : analyse × synthèse = Hann, dont les recouvrements de moitié font 1.
        window = (0..<1024).map { n in sqrtf(max(0, 0.5 - 0.5 * cosf(2 * Float.pi * Float(n) / 1024))) }
        pending = [Float](repeating: 0, count: 512)
        overlap = [Float](repeating: 0, count: 1024)
        frame = [Float](repeating: 0, count: 1024)
        real = [Float](repeating: 0, count: 512)
        imag = [Float](repeating: 0, count: 512)
        power = [Float](repeating: 0, count: 513)
        gains = [Float](repeating: 1, count: 513)
        smoothed = [Float](repeating: 0, count: 513)
        subMinimum = [Float](repeating: .greatestFiniteMagnitude, count: 513)
        ringMinimum = [Float](repeating: .greatestFiniteMagnitude, count: 513)
        noise = [Float](repeating: 1e-9, count: 513)
        previousClean = [Float](repeating: 0, count: 513)
        latencyToDrop = 512
    }

    deinit {
        vDSP_destroy_fftsetup(setup)
    }

    public func process(_ samples: [Float]) -> [Float] {
        totalIn += samples.count
        pending.append(contentsOf: samples)
        return emit(runFrames())
    }

    /// Termine le flux : rend les derniers échantillons.
    public func flush() -> [Float] {
        pending.append(contentsOf: [Float](repeating: 0, count: frameSize + hop))
        return emit(runFrames())
    }

    private func runFrames() -> [Float] {
        var produced: [Float] = []
        var offset = 0
        while pending.count - offset >= frameSize {
            processFrame(at: offset)
            for i in 0..<frameSize { overlap[i] += frame[i] }
            produced.append(contentsOf: overlap[0..<hop])
            overlap.removeFirst(hop)
            overlap.append(contentsOf: repeatElement(0, count: hop))
            offset += hop
        }
        if offset > 0 { pending.removeFirst(offset) }
        return produced
    }

    private func emit(_ produced: [Float]) -> [Float] {
        var slice = produced[...]
        if latencyToDrop > 0 {
            let drop = min(latencyToDrop, slice.count)
            slice = slice.dropFirst(drop)
            latencyToDrop -= drop
        }
        let allowed = max(0, totalIn - totalOut)
        let result = Array(slice.prefix(allowed))
        totalOut += result.count
        return result
    }

    private func processFrame(at offset: Int) {
        let n = frameSize
        let half = n / 2
        pending.withUnsafeBufferPointer { source in
            vDSP_vmul(source.baseAddress! + offset, 1, window, 1, &frame, 1, vDSP_Length(n))
        }
        real.withUnsafeMutableBufferPointer { realPointer in
            imag.withUnsafeMutableBufferPointer { imagPointer in
                var split = DSPSplitComplex(realp: realPointer.baseAddress!, imagp: imagPointer.baseAddress!)
                frame.withUnsafeBufferPointer { framePointer in
                    framePointer.baseAddress!.withMemoryRebound(to: DSPComplex.self, capacity: half) { complex in
                        vDSP_ctoz(complex, 2, &split, 1, vDSP_Length(half))
                    }
                }
                vDSP_fft_zrip(setup, &split, 1, log2n, FFTDirection(FFT_FORWARD))

                power[0] = realPointer[0] * realPointer[0]
                power[half] = imagPointer[0] * imagPointer[0]
                for k in 1..<half {
                    power[k] = realPointer[k] * realPointer[k] + imagPointer[k] * imagPointer[k]
                }
                updateNoise()
                updateGains()

                realPointer[0] *= gains[0]
                imagPointer[0] *= gains[half]
                for k in 1..<half {
                    realPointer[k] *= gains[k]
                    imagPointer[k] *= gains[k]
                }
                vDSP_fft_zrip(setup, &split, 1, log2n, FFTDirection(FFT_INVERSE))
                frame.withUnsafeMutableBufferPointer { framePointer in
                    framePointer.baseAddress!.withMemoryRebound(to: DSPComplex.self, capacity: half) { complex in
                        vDSP_ztoc(&split, 1, complex, 2, vDSP_Length(half))
                    }
                }
            }
        }
        // Aller-retour FFT réel de vDSP = ×2N ; puis fenêtre de synthèse.
        frame.withUnsafeMutableBufferPointer { framePointer in
            let pointer = framePointer.baseAddress!
            var scale = 1 / Float(2 * n)
            vDSP_vsmul(pointer, 1, &scale, pointer, 1, vDSP_Length(n))
            vDSP_vmul(pointer, 1, window, 1, pointer, 1, vDSP_Length(n))
        }
    }

    private func updateNoise() {
        if framesSeen == 0 {
            smoothed = power
            subMinimum = power
        } else {
            for k in 0..<bins {
                smoothed[k] = smoothing * smoothed[k] + (1 - smoothing) * power[k]
            }
        }
        for k in 0..<bins where smoothed[k] < subMinimum[k] {
            subMinimum[k] = smoothed[k]
        }
        framesSeen += 1
        if framesSeen % subWindowFrames == 0 {
            ring.append(subMinimum)
            if ring.count > ringSize { ring.removeFirst() }
            ringMinimum = ring[0]
            for entry in ring.dropFirst() {
                for k in 0..<bins where entry[k] < ringMinimum[k] {
                    ringMinimum[k] = entry[k]
                }
            }
            subMinimum = smoothed
        }
        for k in 0..<bins {
            noise[k] = max(bias * min(ringMinimum[k], subMinimum[k]), 1e-10)
        }
    }

    private func updateGains() {
        for k in 0..<bins {
            let noiseLevel = noise[k]
            let posterior = power[k] / noiseLevel
            let prior = decisionDirected * previousClean[k] / noiseLevel + (1 - decisionDirected) * max(posterior - 1, 0)
            var gain = prior / (1 + prior)
            if !(gain >= gainFloor) { gain = gainFloor }
            gains[k] = min(gain, 1)
            previousClean[k] = gains[k] * gains[k] * power[k]
        }
    }
}

// MARK: - Niveau des voix

/// Remonte doucement les voix faibles ou lointaines (jusqu'à +18 dB) et calme les voix trop fortes.
/// Le gain ne bouge que quand un son dépasse nettement le bruit de fond : entre les mots, il reste figé,
/// donc le bruit n'est jamais remonté plus que la voix qui l'entoure.
public final class SpeechLeveler {
    private let blockSize: Int
    private let target: Float = 0.1
    private let maxGain: Float = 8
    private let minGain: Float = 0.5
    private let gate: Float = 0.002
    private var energies: [Float] = []
    private var levels: [Float] = []
    private var blockEnergy: Float = 0
    private var blockCount = 0
    private var currentGain: Float = 1
    private var targetGain: Float = 1
    private var step: Float = 0

    public init(sampleRate: Double) {
        blockSize = max(64, Int(sampleRate * 0.05))
    }

    public func process(_ samples: [Float]) -> [Float] {
        var output = samples
        for index in output.indices {
            let x = output[index]
            blockEnergy += x * x
            blockCount += 1
            currentGain += step
            output[index] = x * currentGain
            if blockCount == blockSize {
                endBlock()
            }
        }
        return output
    }

    private func endBlock() {
        let energy = blockEnergy / Float(blockCount)
        let blockLevel = sqrtf(energy)
        blockEnergy = 0
        blockCount = 0
        energies.append(energy)
        if energies.count > 8 { energies.removeFirst() }
        levels.append(blockLevel)
        if levels.count > 40 { levels.removeFirst() }
        let floor = levels.min() ?? blockLevel
        let level = sqrtf(energies.reduce(0, +) / Float(energies.count))
        if blockLevel > gate, blockLevel > floor * 2.5 {
            let desired = min(max(target / max(level, 1e-6), minGain), maxGain)
            let rate: Float = desired < targetGain ? 0.35 : 0.05
            targetGain += (desired - targetGain) * rate
        }
        step = (targetGain - currentGain) / Float(blockSize)
    }
}

/// Limiteur de crête instantané : aucun échantillon ne dépasse -1 dBFS.
public final class PeakLimiter {
    private let ceiling: Float = 0.89
    private let release: Float
    private var envelope: Float = 0

    public init(sampleRate: Double) {
        release = expf(-1 / Float(0.08 * sampleRate))
    }

    public func process(_ samples: [Float]) -> [Float] {
        var output = samples
        for index in output.indices {
            let x = output[index]
            let level = abs(x)
            envelope = level > envelope ? level : envelope * release
            if envelope > ceiling {
                output[index] = x * (ceiling / envelope)
            }
        }
        return output
    }
}

// MARK: - Isolation de la voix d'Apple

/// L'unité audio « AUSoundIsolation » d'Apple (apprentissage automatique, sur l'appareil) : elle isole
/// les voix du reste. Utilisée seulement si l'iPhone la propose ; sinon on garde notre réduction de bruit.
public final class AppleVoiceIsolation {
    static var componentDescription: AudioComponentDescription {
        AudioComponentDescription(
            componentType: kAudioUnitType_Effect,
            componentSubType: 0x766F_6973, // 'vois'
            componentManufacturer: kAudioUnitManufacturer_Apple,
            componentFlags: 0,
            componentFlagsMask: 0
        )
    }

    public static var isAvailable: Bool {
        var description = componentDescription
        return AudioComponentFindNext(nil, &description) != nil
    }

    private let engine: AVAudioEngine
    private let fifo: SampleFIFO
    private let source: AVAudioSourceNode
    private let effect: AVAudioUnitEffect
    private let output: AVAudioPCMBuffer
    private let maxFrames: AVAudioFrameCount
    private var latencyToDrop: Int
    private var totalIn = 0
    private var totalOut = 0

    public init(sampleRate: Double, wetPercent: Float = 100) throws {
        guard Self.isAvailable else { throw VoiceCoreError.audio("Isolation de la voix indisponible sur cet appareil.") }
        let format = AudioFiles.workingFormat(sampleRate: sampleRate)
        let frames: AVAudioFrameCount = 4096
        let fifo = SampleFIFO()
        let engine = AVAudioEngine()
        let source = AVAudioSourceNode(format: format) { _, _, frameCount, bufferList -> OSStatus in
            let buffers = UnsafeMutableAudioBufferListPointer(bufferList)
            for buffer in buffers {
                guard let data = buffer.mData?.assumingMemoryBound(to: Float.self) else { continue }
                fifo.pop(into: data, count: Int(frameCount))
            }
            return noErr
        }
        let effect = AVAudioUnitEffect(audioComponentDescription: Self.componentDescription)
        engine.attach(source)
        engine.attach(effect)
        engine.connect(source, to: effect, format: format)
        engine.connect(effect, to: engine.mainMixerNode, format: format)
        try engine.enableManualRenderingMode(.offline, format: format, maximumFrameCount: frames)
        // Paramètre « mélange traité / brut » de AUSoundIsolation (kAUSoundIsolationParam_WetDryMixPercent).
        _ = AudioUnitSetParameter(effect.audioUnit, 95782, kAudioUnitScope_Global, 0, min(max(wetPercent, 0), 100), 0)
        try engine.start()
        guard let output = AVAudioPCMBuffer(pcmFormat: engine.manualRenderingFormat, frameCapacity: frames) else {
            engine.stop()
            throw VoiceCoreError.audio("Mémoire insuffisante.")
        }
        let latency = effect.auAudioUnit.latency
        self.engine = engine
        self.fifo = fifo
        self.source = source
        self.effect = effect
        self.output = output
        self.maxFrames = frames
        self.latencyToDrop = latency.isFinite && latency > 0 ? Int((latency * sampleRate).rounded()) : 0
    }

    deinit {
        engine.stop()
    }

    public func process(_ samples: [Float]) throws -> [Float] {
        totalIn += samples.count
        fifo.push(samples)
        return emit(try render(samples.count))
    }

    public func flush() throws -> [Float] {
        let padding = latencyToDrop + Int(maxFrames)
        fifo.push([Float](repeating: 0, count: padding))
        return emit(try render(padding))
    }

    private func render(_ count: Int) throws -> [Float] {
        var produced: [Float] = []
        produced.reserveCapacity(count)
        var remaining = count
        while remaining > 0 {
            let frames = AVAudioFrameCount(min(remaining, Int(maxFrames)))
            let status = try engine.renderOffline(frames, to: output)
            guard status == .success, output.frameLength > 0, let data = output.floatChannelData else {
                throw VoiceCoreError.audio("Isolation de la voix : traitement interrompu.")
            }
            let rendered = Int(output.frameLength)
            produced.append(contentsOf: UnsafeBufferPointer(start: data[0], count: rendered))
            remaining -= rendered
        }
        return produced
    }

    private func emit(_ produced: [Float]) -> [Float] {
        var slice = produced[...]
        if latencyToDrop > 0 {
            let drop = min(latencyToDrop, slice.count)
            slice = slice.dropFirst(drop)
            latencyToDrop -= drop
        }
        let allowed = max(0, totalIn - totalOut)
        let result = Array(slice.prefix(allowed))
        totalOut += result.count
        return result
    }
}

/// File d'échantillons lue par le nœud source pendant le rendu hors ligne (même fil d'exécution).
final class SampleFIFO: @unchecked Sendable {
    private var storage: [Float] = []
    private var readIndex = 0

    func push(_ samples: [Float]) {
        if readIndex > 0, readIndex >= storage.count / 2 {
            storage.removeFirst(readIndex)
            readIndex = 0
        }
        storage.append(contentsOf: samples)
    }

    func pop(into pointer: UnsafeMutablePointer<Float>, count: Int) {
        let available = min(count, storage.count - readIndex)
        if available > 0 {
            storage.withUnsafeBufferPointer { buffer in
                pointer.update(from: buffer.baseAddress! + readIndex, count: available)
            }
            readIndex += available
        }
        if available < count {
            (pointer + max(available, 0)).initialize(repeating: 0, count: count - max(available, 0))
        }
    }
}

// MARK: - Chaîne complète

/// La chaîne de nettoyage d'un passage. Flux continu : sortie de même longueur que l'entrée après `flush()`.
public final class VoiceCleaner {
    public enum Engine: String, Codable, Sendable {
        case raw
        case spectral
        case appleIsolation

        public var label: String {
            switch self {
            case .raw: return "aucun traitement"
            case .spectral: return "filtre passe-haut, réduction de bruit (Wiener) et niveau des voix"
            case .appleIsolation: return "filtre passe-haut, isolation de la voix d'Apple et niveau des voix"
            }
        }
    }

    public let engine: Engine
    private let highPass: HighPassFilter?
    private let denoiser: SpectralDenoiser?
    private let isolation: AppleVoiceIsolation?
    private let leveler: SpeechLeveler?
    private let limiter: PeakLimiter?

    public init(level: CleaningLevel, sampleRate: Double, allowAppleIsolation: Bool = true) {
        switch level {
        case .none:
            engine = .raw
            highPass = nil
            denoiser = nil
            isolation = nil
            leveler = nil
            limiter = nil
        case .light:
            engine = .spectral
            highPass = HighPassFilter(cutoff: 80, sampleRate: sampleRate)
            denoiser = SpectralDenoiser(reduction: 10)
            isolation = nil
            leveler = SpeechLeveler(sampleRate: sampleRate)
            limiter = PeakLimiter(sampleRate: sampleRate)
        case .strong:
            highPass = HighPassFilter(cutoff: 110, sampleRate: sampleRate)
            leveler = SpeechLeveler(sampleRate: sampleRate)
            limiter = PeakLimiter(sampleRate: sampleRate)
            if allowAppleIsolation, let unit = try? AppleVoiceIsolation(sampleRate: sampleRate) {
                engine = .appleIsolation
                isolation = unit
                denoiser = nil
            } else {
                engine = .spectral
                isolation = nil
                denoiser = SpectralDenoiser(reduction: 20)
            }
        }
    }

    public func process(_ samples: [Float]) throws -> [Float] {
        guard engine != .raw else { return samples }
        var signal = highPass?.process(samples) ?? samples
        if let isolation {
            signal = try isolation.process(signal)
        } else if let denoiser {
            signal = denoiser.process(signal)
        }
        return finish(signal)
    }

    public func flush() throws -> [Float] {
        guard engine != .raw else { return [] }
        var signal: [Float] = []
        if let isolation {
            signal = try isolation.flush()
        } else if let denoiser {
            signal = denoiser.flush()
        }
        return finish(signal)
    }

    private func finish(_ signal: [Float]) -> [Float] {
        guard !signal.isEmpty else { return signal }
        let leveled = leveler?.process(signal) ?? signal
        return limiter?.process(leveled) ?? leveled
    }
}
