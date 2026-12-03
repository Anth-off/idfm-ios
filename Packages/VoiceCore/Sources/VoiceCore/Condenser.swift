import AVFoundation
import Foundation

/// Un passage du fichier « voix » et sa place dans l'original.
public struct CondensedPassage: Codable, Hashable, Sendable {
    public var originalStart: Double
    public var originalEnd: Double
    public var condensedStart: Double
    public var condensedEnd: Double

    public init(originalStart: Double, originalEnd: Double, condensedStart: Double, condensedEnd: Double) {
        self.originalStart = originalStart
        self.originalEnd = originalEnd
        self.condensedStart = condensedStart
        self.condensedEnd = condensedEnd
    }

    public var duration: Double { max(0, originalEnd - originalStart) }
}

public struct CondenseResult: Sendable {
    public var passages: [CondensedPassage]
    public var duration: Double
    public var engine: VoiceCleaner.Engine
}

/// Fabrique le fichier « voix » : seulement les passages où l'on parle, mis bout à bout,
/// nettoyés, avec un court bip entre deux passages pour montrer qu'il y a eu une coupure.
public enum Condenser {
    /// Bip de coupure : 0,25 s de silence, 0,12 s de bip doux, 0,25 s de silence.
    public static func markerSamples(sampleRate: Double) -> [Float] {
        let silence = [Float](repeating: 0, count: Int(0.25 * sampleRate))
        let length = Int(0.12 * sampleRate)
        let fade = max(1, Int(0.01 * sampleRate))
        var tone = [Float](repeating: 0, count: length)
        for i in 0..<length {
            var envelope: Float = 1
            if i < fade {
                envelope = Float(i) / Float(fade)
            } else if i > length - fade {
                envelope = Float(length - i) / Float(fade)
            }
            tone[i] = 0.08 * envelope * sinf(2 * Float.pi * 880 * Float(i) / Float(sampleRate))
        }
        return silence + tone + silence
    }

    /// Si l'isolation de la voix d'Apple échoue en cours de route, tout est refait avec notre réduction de bruit.
    public static func condense(
        original: URL,
        segments: [VoiceSegment],
        output: URL,
        cleaning: CleaningLevel,
        markers: Bool,
        bitRate: Int = 64_000,
        allowAppleIsolation: Bool = true,
        progress: ((Double) -> Void)? = nil,
        isCancelled: (() -> Bool)? = nil
    ) throws -> CondenseResult {
        do {
            return try run(
                original: original, segments: segments, output: output, cleaning: cleaning, markers: markers,
                bitRate: bitRate, allowAppleIsolation: allowAppleIsolation, progress: progress, isCancelled: isCancelled
            )
        } catch VoiceCoreError.cancelled {
            try? FileManager.default.removeItem(at: output)
            throw VoiceCoreError.cancelled
        } catch {
            guard allowAppleIsolation, cleaning == .strong else {
                try? FileManager.default.removeItem(at: output)
                throw error
            }
            return try run(
                original: original, segments: segments, output: output, cleaning: cleaning, markers: markers,
                bitRate: bitRate, allowAppleIsolation: false, progress: progress, isCancelled: isCancelled
            )
        }
    }

    private static func run(
        original: URL,
        segments: [VoiceSegment],
        output: URL,
        cleaning: CleaningLevel,
        markers: Bool,
        bitRate: Int,
        allowAppleIsolation: Bool,
        progress: ((Double) -> Void)?,
        isCancelled: (() -> Bool)?
    ) throws -> CondenseResult {
        let reader = try MonoReader(url: original)
        let rate = reader.sampleRate
        var passages: [CondensedPassage] = []
        var engine: VoiceCleaner.Engine = cleaning == .none ? .raw : .spectral
        var written: Int64 = 0
        let marker = markers ? markerSamples(sampleRate: rate) : []
        let total = max(VoiceSegmenter.totalDuration(of: segments), 0.001)
        var done = 0.0
        let fadeLength = max(1, Int(0.006 * rate))
        let chunkSize = Int(rate)

        do {
            let writer = try AudioFiles.makeAACWriter(url: output, sampleRate: rate, bitRate: bitRate)

            for segment in segments {
                if isCancelled?() == true { throw VoiceCoreError.cancelled }
                let startFrame = max(0, Int64((segment.start * rate).rounded()))
                let endFrame = min(Int64((segment.end * rate).rounded()), reader.length)
                guard endFrame - startFrame > Int64(fadeLength * 2) else { continue }

                if !passages.isEmpty, !marker.isEmpty {
                    try AudioFiles.write(marker, to: writer)
                    written += Int64(marker.count)
                }

                let cleaner = VoiceCleaner(level: cleaning, sampleRate: rate, allowAppleIsolation: allowAppleIsolation)
                if cleaner.engine == .appleIsolation { engine = .appleIsolation }
                // Un peu de son avant le passage sert à mesurer le bruit de fond ; il n'est pas gardé.
                let context = cleaning == .none ? 0 : min(startFrame, Int64(2 * rate))
                reader.position = startFrame - context
                var toDrop = Int(context)
                var remaining = Int(endFrame - startFrame + context)
                var emitted = 0
                var tail: [Float] = []
                let passageStart = written

                func handle(_ produced: [Float]) throws {
                    var slice = produced[...]
                    if toDrop > 0 {
                        let drop = min(toDrop, slice.count)
                        slice = slice.dropFirst(drop)
                        toDrop -= drop
                    }
                    guard !slice.isEmpty else { return }
                    var samples = Array(slice)
                    for i in samples.indices where !samples[i].isFinite {
                        throw VoiceCoreError.audio("Traitement du son instable.")
                    }
                    if emitted < fadeLength {
                        for i in 0..<min(samples.count, fadeLength - emitted) {
                            samples[i] *= Float(emitted + i) / Float(fadeLength)
                        }
                    }
                    emitted += samples.count
                    tail.append(contentsOf: samples)
                    if tail.count > fadeLength {
                        let ready = Array(tail[0..<(tail.count - fadeLength)])
                        tail.removeFirst(ready.count)
                        try AudioFiles.write(ready, to: writer)
                        written += Int64(ready.count)
                    }
                }

                while remaining > 0 {
                    if isCancelled?() == true { throw VoiceCoreError.cancelled }
                    let chunk = reader.read(min(remaining, chunkSize))
                    if chunk.isEmpty { break }
                    remaining -= chunk.count
                    try handle(try cleaner.process(chunk))
                    done += Double(chunk.count) / rate
                    progress?(min(0.99, done / total))
                }
                try handle(try cleaner.flush())

                let count = tail.count
                for i in 0..<count {
                    tail[i] *= Float(count - i) / Float(count)
                }
                try AudioFiles.write(tail, to: writer)
                written += Int64(count)

                guard emitted > 0 else { continue }
                passages.append(CondensedPassage(
                    originalStart: Double(startFrame) / rate,
                    originalEnd: Double(startFrame + Int64(emitted)) / rate,
                    condensedStart: Double(passageStart) / rate,
                    condensedEnd: Double(written) / rate
                ))
            }
        }
        // Le fichier est refermé ici (fin de portée du `writer`).
        progress?(1)
        return CondenseResult(passages: passages, duration: Double(written) / rate, engine: engine)
    }
}
