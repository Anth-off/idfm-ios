import AVFoundation
import Foundation
import SoundAnalysis

/// Une fenêtre analysée : où elle commence dans l'enregistrement, et la probabilité qu'on y parle.
public struct VoiceWindow: Sendable, Equatable {
    public var start: Double
    public var duration: Double
    public var score: Float

    public init(start: Double, duration: Double, score: Float) {
        self.start = start
        self.duration = duration
        self.score = score
    }
}

/// Détection des voix avec le classifieur de sons intégré à iOS (SoundAnalysis, sur l'appareil).
/// Il reconnaît la parole, les cris, les chuchotements… et les distingue des machines, des pas,
/// des frottements de tissu ou de la musique : seuls les sons de voix comptent.
public enum VoiceDetector {
    /// Catégories du classifieur qui comptent comme une voix humaine.
    static let voiceCategories: Set<String> = [
        "speech", "conversation", "chatter", "babble", "crowd", "whispering",
        "shout", "yell", "screaming", "children_shouting", "battle_cry",
        "laughter", "giggling", "belly_laugh", "chuckle_chortle", "snicker",
        "crying_sobbing", "booing",
    ]

    /// Fenêtres d'environ 1 s qui se chevauchent de moitié : un score toutes les 0,5 s.
    public static let preferredWindow: Double = 1.0
    public static let overlap: Double = 0.5

    public static func makeRequest(
        preferredWindow: Double = VoiceDetector.preferredWindow,
        overlap: Double = VoiceDetector.overlap
    ) throws -> SNClassifySoundRequest {
        let request = try SNClassifySoundRequest(classifierIdentifier: .version1)
        request.windowDuration = bestWindow(for: request.windowDurationConstraint, preferred: preferredWindow)
        request.overlapFactor = min(max(overlap, 0), 0.9)
        return request
    }

    static func bestWindow(for constraint: SNTimeDurationConstraint, preferred: Double) -> CMTime {
        let wanted = CMTime(seconds: preferred, preferredTimescale: 48_000)
        switch constraint {
        case .enumeratedDurations(let durations):
            let options: [CMTime] = times(durations).filter { $0.isValid && $0.seconds > 0 }
            var best: CMTime?
            for option in options where best == nil || abs(option.seconds - preferred) < abs(best!.seconds - preferred) {
                best = option
            }
            return best ?? wanted
        case .durationRange(let range):
            let low: Double = range.start.seconds
            let high: Double = CMTimeRangeGetEnd(range).seconds
            guard low.isFinite, high.isFinite, high >= low else { return wanted }
            return CMTime(seconds: min(max(preferred, low), high), preferredTimescale: 48_000)
        @unknown default:
            return wanted
        }
    }

    /// Selon le SDK, les durées permises arrivent en `NSValue` ou directement en `CMTime`.
    private static func times(_ values: [NSValue]) -> [CMTime] { values.map(\.timeValue) }
    private static func times(_ values: [CMTime]) -> [CMTime] { values }

    /// Les catégories de voix que ce classifieur connaît réellement.
    public static func voiceLabels(for request: SNClassifySoundRequest) -> [String] {
        request.knownClassifications.filter { label in
            voiceCategories.contains(label) || label.contains("speech") || label.contains("speak")
                || label.contains("talk") || label.contains("conversation")
        }
    }

    /// Analyse complète d'un fichier (quand l'analyse en direct a manqué, ou pour un fichier importé).
    public static func analyzeFile(
        at url: URL,
        progress: ((Double) -> Void)? = nil
    ) throws -> VoiceScores {
        let request = try makeRequest()
        let window = request.windowDuration.seconds
        let hop = window * (1 - request.overlapFactor)
        let duration = (try? AudioFiles.duration(of: url)) ?? 0
        let collector = ScoreCollector(scores: VoiceScores(hop: hop, window: window))
        let observer = VoiceResultObserver(labels: voiceLabels(for: request)) { result in
            collector.add(result)
            if duration > 0 { progress?(min(1, (result.start + result.duration) / duration)) }
        } onError: { error in
            collector.fail(error)
        }
        let analyzer = try SNAudioFileAnalyzer(url: url)
        try analyzer.add(request, withObserver: observer)
        analyzer.analyze()
        if let error = collector.error { throw error }
        progress?(1)
        return collector.scores
    }
}

/// Analyse en direct pendant l'enregistrement, sur une file à part (le micro n'attend jamais).
public final class LiveVoiceDetector: @unchecked Sendable {
    public let hop: Double
    public let window: Double
    private let analyzer: SNAudioStreamAnalyzer
    private let observer: VoiceResultObserver
    private let queue = DispatchQueue(label: "temoin.voice-detector", qos: .utility)

    public init(
        format: AVAudioFormat,
        onWindow: @escaping @Sendable (VoiceWindow) -> Void,
        onError: @escaping @Sendable (Error) -> Void
    ) throws {
        let request = try VoiceDetector.makeRequest()
        window = request.windowDuration.seconds
        hop = window * (1 - request.overlapFactor)
        analyzer = SNAudioStreamAnalyzer(format: format)
        observer = VoiceResultObserver(labels: VoiceDetector.voiceLabels(for: request), onWindow: onWindow, onError: onError)
        try analyzer.add(request, withObserver: observer)
    }

    /// `position` : rang du premier échantillon du tampon dans l'enregistrement.
    public func analyze(_ buffer: AVAudioPCMBuffer, at position: AVAudioFramePosition) {
        queue.async { [analyzer] in
            analyzer.analyze(buffer, atAudioFramePosition: position)
        }
    }

    /// Termine l'analyse : les dernières fenêtres arrivent avant le retour.
    public func finish() {
        queue.sync {
            analyzer.completeAnalysis()
        }
    }
}

final class VoiceResultObserver: NSObject, SNResultsObserving {
    private let labels: [String]
    private let onWindow: (VoiceWindow) -> Void
    private let onError: (Error) -> Void

    init(labels: [String], onWindow: @escaping (VoiceWindow) -> Void, onError: @escaping (Error) -> Void) {
        self.labels = labels.isEmpty ? ["speech"] : labels
        self.onWindow = onWindow
        self.onError = onError
    }

    func request(_ request: SNRequest, didProduce result: SNResult) {
        guard let result = result as? SNClassificationResult else { return }
        var best = 0.0
        for label in labels {
            if let classification = result.classification(forIdentifier: label) {
                best = max(best, classification.confidence)
            }
        }
        let range = result.timeRange
        onWindow(VoiceWindow(start: range.start.seconds, duration: range.duration.seconds, score: Float(best)))
    }

    func request(_ request: SNRequest, didFailWithError error: Error) {
        onError(error)
    }

    func requestDidComplete(_ request: SNRequest) {}
}

private final class ScoreCollector: @unchecked Sendable {
    private let lock = NSLock()
    private var storage: VoiceScores
    private var failure: Error?

    init(scores: VoiceScores) {
        storage = scores
    }

    var scores: VoiceScores {
        lock.lock()
        defer { lock.unlock() }
        return storage
    }

    var error: Error? {
        lock.lock()
        defer { lock.unlock() }
        return failure
    }

    func add(_ window: VoiceWindow) {
        lock.lock()
        storage.set(score: window.score, atStart: window.start)
        lock.unlock()
    }

    func fail(_ error: Error) {
        lock.lock()
        failure = failure ?? error
        lock.unlock()
    }
}
