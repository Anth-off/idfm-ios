import AVFoundation
import Foundation

/// Formats des fichiers de Témoin.
///
/// L'original est en AAC « ADTS » (.aac) : chaque trame porte son propre en-tête, donc un fichier
/// coupé net (batterie vide, app tuée, iPhone éteint) reste lisible jusqu'à la dernière seconde.
/// Un .m4a, lui, est illisible tant qu'il n'a pas été refermé proprement.
public enum AudioFiles {
    public static let sampleRate: Double = 48_000

    /// Format de travail : flottants 32 bits, mono, non entrelacé.
    public static func workingFormat(sampleRate: Double = AudioFiles.sampleRate) -> AVAudioFormat {
        AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: sampleRate, channels: 1, interleaved: false)!
    }

    static func aacSettings(sampleRate: Double, bitRate: Int?) -> [String: Any] {
        var settings: [String: Any] = [
            AVFormatIDKey: kAudioFormatMPEG4AAC,
            AVSampleRateKey: sampleRate,
            AVNumberOfChannelsKey: 1,
        ]
        if let bitRate {
            settings[AVEncoderBitRateKey] = bitRate
        }
        return settings
    }

    /// Fichier AAC mono prêt à recevoir des tampons au format de travail.
    /// L'extension choisit le conteneur : .aac (ADTS, résistant aux coupures) ou .m4a.
    /// Si le débit demandé est refusé par l'encodeur, on retombe sur son débit par défaut.
    public static func makeAACWriter(url: URL, sampleRate: Double = AudioFiles.sampleRate, bitRate: Int? = 64_000) throws -> AVAudioFile {
        try? FileManager.default.removeItem(at: url)
        do {
            return try AVAudioFile(
                forWriting: url,
                settings: aacSettings(sampleRate: sampleRate, bitRate: bitRate),
                commonFormat: .pcmFormatFloat32,
                interleaved: false
            )
        } catch {
            guard bitRate != nil else { throw error }
            try? FileManager.default.removeItem(at: url)
            return try AVAudioFile(
                forWriting: url,
                settings: aacSettings(sampleRate: sampleRate, bitRate: nil),
                commonFormat: .pcmFormatFloat32,
                interleaved: false
            )
        }
    }

    /// Durée d'un fichier audio, en secondes.
    public static func duration(of url: URL) throws -> Double {
        let file = try AVAudioFile(forReading: url)
        let rate = file.processingFormat.sampleRate
        return rate > 0 ? Double(file.length) / rate : 0
    }

    /// Copie d'un tampon (ceux du micro ne vivent que le temps de leur bloc).
    public static func copy(_ buffer: AVAudioPCMBuffer) -> AVAudioPCMBuffer? {
        guard let copy = AVAudioPCMBuffer(pcmFormat: buffer.format, frameCapacity: max(buffer.frameLength, 1)) else { return nil }
        copy.frameLength = buffer.frameLength
        let frames = Int(buffer.frameLength)
        let channels = Int(buffer.format.channelCount)
        if let source = buffer.floatChannelData, let target = copy.floatChannelData {
            let perChannel = buffer.format.isInterleaved ? 1 : channels
            let samples = buffer.format.isInterleaved ? frames * channels : frames
            for channel in 0..<perChannel {
                target[channel].update(from: source[channel], count: samples)
            }
            return copy
        }
        if let source = buffer.int16ChannelData, let target = copy.int16ChannelData {
            let perChannel = buffer.format.isInterleaved ? 1 : channels
            let samples = buffer.format.isInterleaved ? frames * channels : frames
            for channel in 0..<perChannel {
                target[channel].update(from: source[channel], count: samples)
            }
            return copy
        }
        return nil
    }

    /// Tampon mono au format de travail, rempli avec `samples`.
    public static func buffer(from samples: [Float], sampleRate: Double = AudioFiles.sampleRate) -> AVAudioPCMBuffer? {
        let format = workingFormat(sampleRate: sampleRate)
        guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(max(samples.count, 1))) else { return nil }
        buffer.frameLength = AVAudioFrameCount(samples.count)
        if let channel = buffer.floatChannelData?[0], !samples.isEmpty {
            samples.withUnsafeBufferPointer { channel.update(from: $0.baseAddress!, count: samples.count) }
        }
        return buffer
    }

    /// Écrit des échantillons mono dans un fichier ouvert au format de travail.
    public static func write(_ samples: [Float], to file: AVAudioFile) throws {
        guard !samples.isEmpty else { return }
        let chunk = 65_536
        var offset = 0
        while offset < samples.count {
            let end = min(offset + chunk, samples.count)
            guard let buffer = buffer(from: Array(samples[offset..<end]), sampleRate: file.processingFormat.sampleRate) else {
                throw VoiceCoreError.audio("Mémoire insuffisante pour écrire le son.")
            }
            try file.write(from: buffer)
            offset = end
        }
    }
}

/// Lecture d'un fichier par morceaux, ramenée en mono. S'arrête proprement sur une fin de fichier
/// abîmée (dernière trame incomplète après une coupure).
public final class MonoReader {
    public let file: AVAudioFile
    public let sampleRate: Double
    public let length: Int64
    private let buffer: AVAudioPCMBuffer

    public init(url: URL, chunk: AVAudioFrameCount = 32_768) throws {
        file = try AVAudioFile(forReading: url)
        sampleRate = file.processingFormat.sampleRate
        length = file.length
        guard let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: chunk) else {
            throw VoiceCoreError.audio("Mémoire insuffisante pour lire le son.")
        }
        self.buffer = buffer
    }

    public var position: Int64 {
        get { file.framePosition }
        set { file.framePosition = min(max(0, newValue), length) }
    }

    /// Lit jusqu'à `count` échantillons ; renvoie moins (ou rien) en fin de fichier.
    public func read(_ count: Int) -> [Float] {
        var result: [Float] = []
        result.reserveCapacity(count)
        while result.count < count {
            let want = AVAudioFrameCount(min(count - result.count, Int(buffer.frameCapacity)))
            do {
                try file.read(into: buffer, frameCount: want)
            } catch {
                break
            }
            let frames = Int(buffer.frameLength)
            if frames == 0 { break }
            guard let data = buffer.floatChannelData else { break }
            let channels = Int(buffer.format.channelCount)
            if channels <= 1 {
                result.append(contentsOf: UnsafeBufferPointer(start: data[0], count: frames))
            } else {
                for i in 0..<frames {
                    var sum: Float = 0
                    for c in 0..<channels { sum += data[c][i] }
                    result.append(sum / Float(channels))
                }
            }
        }
        return result
    }
}
