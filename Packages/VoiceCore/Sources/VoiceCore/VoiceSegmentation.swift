import Foundation

/// Scores de voix (0…1) d'une analyse par fenêtres glissantes, sur un octet chacun.
/// La fenêtre `i` couvre `[i × hop, i × hop + window]` secondes de l'enregistrement original.
/// Les garder permet de redécouper un enregistrement avec une autre sensibilité sans le réanalyser.
public struct VoiceScores: Equatable, Sendable {
    public var hop: Double
    public var window: Double
    public var values: [UInt8]

    public init(hop: Double, window: Double, values: [UInt8] = []) {
        self.hop = hop
        self.window = window
        self.values = values
    }

    /// Enregistre le score d'une fenêtre qui commence à `start` secondes (garde le plus fort en cas de doublon).
    public mutating func set(score: Float, atStart start: Double) {
        guard hop > 0, start.isFinite, start >= 0 else { return }
        let index = Int((start / hop).rounded())
        guard index < 10_000_000 else { return }
        if index >= values.count {
            values.append(contentsOf: repeatElement(0, count: index - values.count + 1))
        }
        values[index] = max(values[index], Self.quantize(score))
    }

    public func score(at index: Int) -> Float {
        guard values.indices.contains(index) else { return 0 }
        return Float(values[index]) / 255
    }

    /// Durée couverte par l'analyse.
    public var analyzedDuration: Double {
        values.isEmpty ? 0 : Double(values.count - 1) * hop + window
    }

    static func quantize(_ score: Float) -> UInt8 {
        guard score.isFinite else { return 0 }
        return UInt8(clamping: Int((min(max(score, 0), 1) * 255).rounded()))
    }

    // MARK: Fichier binaire « scores.bin »

    private static let magic = Data("TMS1".utf8)

    public func encoded() -> Data {
        var data = Self.magic
        var hopBits = hop.bitPattern.littleEndian
        var windowBits = window.bitPattern.littleEndian
        var count = UInt32(values.count).littleEndian
        withUnsafeBytes(of: &hopBits) { data.append(contentsOf: $0) }
        withUnsafeBytes(of: &windowBits) { data.append(contentsOf: $0) }
        withUnsafeBytes(of: &count) { data.append(contentsOf: $0) }
        data.append(contentsOf: values)
        return data
    }

    public init(data: Data) throws {
        let bytes = [UInt8](data)
        guard bytes.count >= 24, Data(bytes[0..<4]) == Self.magic else { throw VoiceCoreError.invalidData("scores") }
        func u64(_ offset: Int) -> UInt64 {
            var value: UInt64 = 0
            for i in 0..<8 { value |= UInt64(bytes[offset + i]) << (8 * UInt64(i)) }
            return value
        }
        var count: UInt32 = 0
        for i in 0..<4 { count |= UInt32(bytes[20 + i]) << (8 * UInt32(i)) }
        guard bytes.count >= 24 + Int(count) else { throw VoiceCoreError.invalidData("scores") }
        self.hop = Double(bitPattern: u64(4))
        self.window = Double(bitPattern: u64(12))
        self.values = Array(bytes[24..<(24 + Int(count))])
        guard hop > 0, window > 0 else { throw VoiceCoreError.invalidData("scores") }
    }
}

/// Un passage où quelqu'un parle, en secondes dans l'enregistrement original (marges comprises).
public struct VoiceSegment: Codable, Hashable, Sendable {
    public var start: Double
    public var end: Double
    /// Score de voix le plus fort du passage (0…1).
    public var peak: Float

    public init(start: Double, end: Double, peak: Float) {
        self.start = start
        self.end = end
        self.peak = peak
    }

    public var duration: Double { max(0, end - start) }
}

/// Sensibilité de la détection : plus elle est élevée, plus on garde de passages douteux.
public enum Sensitivity: String, Codable, CaseIterable, Sendable, Identifiable {
    case low
    case normal
    case high

    public var id: String { rawValue }

    public var threshold: Float {
        switch self {
        case .low: return 0.55
        case .normal: return 0.32
        case .high: return 0.16
        }
    }

    public var label: String {
        switch self {
        case .low: return "Faible"
        case .normal: return "Normale"
        case .high: return "Élevée"
        }
    }

    public var explanation: String {
        switch self {
        case .low: return "Garde seulement les voix nettes. Fichier plus court, mais un chuchotement lointain peut être coupé."
        case .normal: return "Bon équilibre pour une poche ou un bureau bruyant."
        case .high: return "Garde tout ce qui ressemble à une voix, même faible ou lointaine. Fichier plus long."
        }
    }
}

/// Marges gardées avant et après chaque voix, pour ne jamais couper le début ou la fin d'une phrase.
public enum MarginLength: String, Codable, CaseIterable, Sendable, Identifiable {
    case short
    case normal
    case long

    public var id: String { rawValue }

    public var before: Double {
        switch self {
        case .short: return 0.5
        case .normal: return 1.0
        case .long: return 2.5
        }
    }

    public var after: Double {
        switch self {
        case .short: return 0.8
        case .normal: return 1.5
        case .long: return 3.0
        }
    }

    public var label: String {
        switch self {
        case .short: return "Courtes"
        case .normal: return "Normales"
        case .long: return "Longues"
        }
    }
}

public struct SegmentationParameters: Codable, Equatable, Sendable {
    /// Score minimal d'une fenêtre pour la compter comme voix.
    public var threshold: Float
    /// Secondes gardées avant la première voix d'un passage.
    public var preRoll: Double
    /// Secondes gardées après la dernière voix d'un passage.
    public var postRoll: Double
    /// Deux voix séparées par moins que cet écart restent dans le même passage.
    public var mergeGap: Double

    public init(threshold: Float, preRoll: Double, postRoll: Double, mergeGap: Double) {
        self.threshold = threshold
        self.preRoll = preRoll
        self.postRoll = postRoll
        self.mergeGap = mergeGap
    }

    public init(sensitivity: Sensitivity, margins: MarginLength) {
        self.init(threshold: sensitivity.threshold, preRoll: margins.before, postRoll: margins.after, mergeGap: 3.0)
    }

    public static let standard = SegmentationParameters(sensitivity: .normal, margins: .normal)
}

public enum VoiceSegmenter {
    /// Les passages à garder : fenêtres de voix regroupées, élargies des marges, sans chevauchement.
    public static func segments(
        from scores: VoiceScores,
        totalDuration: Double,
        parameters: SegmentationParameters
    ) -> [VoiceSegment] {
        let minimum = max(VoiceScores.quantize(parameters.threshold), 1)
        var voiced: [VoiceSegment] = []
        for (index, value) in scores.values.enumerated() where value >= minimum {
            let start = Double(index) * scores.hop
            let end = start + scores.window
            let score = Float(value) / 255
            if var last = voiced.last, start - last.end <= parameters.mergeGap {
                last.end = max(last.end, end)
                last.peak = max(last.peak, score)
                voiced[voiced.count - 1] = last
            } else {
                voiced.append(VoiceSegment(start: start, end: end, peak: score))
            }
        }

        let limit = totalDuration > 0 ? totalDuration : scores.analyzedDuration
        var result: [VoiceSegment] = []
        for segment in voiced {
            var padded = segment
            padded.start = max(0, segment.start - parameters.preRoll)
            padded.end = min(limit, segment.end + parameters.postRoll)
            guard padded.end - padded.start > 0.05 else { continue }
            if var last = result.last, padded.start <= last.end + 0.01 {
                last.end = max(last.end, padded.end)
                last.peak = max(last.peak, padded.peak)
                result[result.count - 1] = last
            } else {
                result.append(padded)
            }
        }
        return result
    }

    public static func totalDuration(of segments: [VoiceSegment]) -> Double {
        segments.reduce(0) { $0 + $1.duration }
    }
}

public enum VoiceCoreError: LocalizedError, Equatable {
    case invalidData(String)
    case audio(String)
    case timestamp(String)
    case cancelled

    public var errorDescription: String? {
        switch self {
        case .invalidData(let what): return "Données illisibles (\(what))."
        case .audio(let message): return message
        case .timestamp(let message): return message
        case .cancelled: return "Opération annulée."
        }
    }
}
