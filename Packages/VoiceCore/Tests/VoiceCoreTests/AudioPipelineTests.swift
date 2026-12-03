#if os(macOS)
import AVFoundation
import CryptoKit
import Foundation
import SoundAnalysis
import XCTest
@testable import VoiceCore

/// Tests sur du vrai son : voix de synthèse de macOS (`say`), bruit de machine, pas et frottements.
final class AudioPipelineTests: XCTestCase {
    static let rate = 48_000.0
    private var folder: URL!

    override func setUpWithError() throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("temoin-tests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: folder)
    }

    // MARK: Fabrication des sons

    struct Random {
        var state: UInt64
        mutating func next() -> Float {
            state ^= state << 13
            state ^= state >> 7
            state ^= state << 17
            return Float(state % 2_000_001) / 1_000_000 - 1
        }
    }

    static func silence(_ seconds: Double) -> [Float] {
        [Float](repeating: 0, count: Int(seconds * rate))
    }

    /// Ronronnement de machine : 50 Hz et harmoniques + souffle large bande.
    static func machine(_ seconds: Double, level: Float = 0.03, seed: UInt64 = 7) -> [Float] {
        var random = Random(state: seed)
        var low: Float = 0
        return (0..<Int(seconds * rate)).map { i in
            let t = Float(i) / Float(rate)
            let hum = 0.6 * sinf(2 * .pi * 50 * t) + 0.4 * sinf(2 * .pi * 100 * t) + 0.25 * sinf(2 * .pi * 150 * t)
            low = 0.97 * low + 0.03 * random.next()
            return level * (hum + 4 * low + 0.35 * random.next())
        }
    }

    /// Pas dans une poche : chocs graves amortis toutes les 0,55 s, et frottements de tissu.
    static func footsteps(_ seconds: Double, seed: UInt64 = 11) -> [Float] {
        var random = Random(state: seed)
        var output = silence(seconds)
        let step = Int(0.55 * rate)
        var start = Int(0.1 * rate)
        while start < output.count {
            for i in 0..<Int(0.12 * rate) where start + i < output.count {
                let t = Float(i) / Float(rate)
                let thump = 0.35 * expf(-t / 0.035) * sinf(2 * .pi * 70 * t)
                let rustle = 0.05 * expf(-t / 0.06) * random.next()
                output[start + i] += thump + rustle
            }
            start += step
        }
        return output
    }

    static func mix(_ a: [Float], _ b: [Float]) -> [Float] {
        let count = max(a.count, b.count)
        return (0..<count).map { i in (i < a.count ? a[i] : 0) + (i < b.count ? b[i] : 0) }
    }

    static func rms(_ samples: ArraySlice<Float>) -> Float {
        guard !samples.isEmpty else { return 0 }
        return sqrtf(samples.reduce(0) { $0 + $1 * $1 } / Float(samples.count))
    }

    static func decibels(_ ratio: Float) -> Float {
        20 * log10f(max(ratio, 1e-9))
    }

    /// Voix de synthèse de macOS, à 48 kHz mono.
    func speech(_ text: String) throws -> [Float] {
        let url = folder.appendingPathComponent("say-\(UUID().uuidString).wav")
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/say")
        process.arguments = ["-o", url.path, "--file-format=WAVE", "--data-format=LEI16@48000", text]
        do {
            try process.run()
            process.waitUntilExit()
        } catch {
            throw XCTSkip("Synthèse vocale indisponible : \(error)")
        }
        guard process.terminationStatus == 0, FileManager.default.fileExists(atPath: url.path) else {
            throw XCTSkip("Synthèse vocale indisponible (say a échoué)")
        }
        let reader = try MonoReader(url: url)
        XCTAssertEqual(reader.sampleRate, Self.rate)
        let samples = reader.read(Int(reader.length))
        guard Self.rms(samples[...]) > 0.001 else { throw XCTSkip("Synthèse vocale muette") }
        return samples
    }

    struct Scene {
        var samples: [Float]
        var speech: [ClosedRange<Double>]
        var quiet: [Double]
    }

    /// 3 s de machine, une phrase, 7 s de pas + machine, une phrase, 4 s de machine.
    func makeScene() throws -> Scene {
        let first = try speech("Bonjour. Je vous rappelle que la réunion commence à dix heures, ne soyez pas en retard.")
        let second = try speech("Vous n'avez pas le droit de me parler comme ça devant toute l'équipe.")
        let firstStart = 3.0
        let firstEnd = firstStart + Double(first.count) / Self.rate
        let stepsStart = firstEnd
        let stepsEnd = stepsStart + 7
        let secondStart = stepsEnd
        let secondEnd = secondStart + Double(second.count) / Self.rate
        let total = secondEnd + 4

        var voice = Self.silence(firstStart) + first
        voice += Self.footsteps(stepsEnd - stepsStart)
        voice += second + Self.silence(total - secondEnd)
        let scene = Self.mix(voice, Self.machine(total))
        return Scene(
            samples: scene,
            speech: [firstStart...firstEnd, secondStart...secondEnd],
            quiet: [1.0, (stepsStart + stepsEnd) / 2, total - 1]
        )
    }

    func writeOriginal(_ samples: [Float], name: String = "original.aac") throws -> URL {
        let url = folder.appendingPathComponent(name)
        let writer = try AudioFiles.makeAACWriter(url: url, sampleRate: Self.rate, bitRate: 64_000)
        try AudioFiles.write(samples, to: writer)
        return url
    }

    // MARK: Fichier original

    func testOriginalFileSurvivesAbruptStop() throws {
        let url = folder.appendingPathComponent("coupure.aac")
        var writer: AVAudioFile? = try AudioFiles.makeAACWriter(url: url, sampleRate: Self.rate, bitRate: 64_000)
        let tone = (0..<Int(4 * Self.rate)).map { 0.3 * sinf(2 * .pi * 440 * Float($0) / Float(Self.rate)) }
        try AudioFiles.write(tone, to: writer!)

        // Copie pendant que le fichier est encore ouvert : c'est ce qui reste si l'app est tuée maintenant.
        let snapshot = folder.appendingPathComponent("instantane.aac")
        try FileManager.default.copyItem(at: url, to: snapshot)
        writer = nil

        let full = try AudioFiles.duration(of: url)
        XCTAssertEqual(full, 4, accuracy: 0.15)
        let partial = try AudioFiles.duration(of: snapshot)
        print("Fichier ouvert copié : \(partial) s lisibles sur 4 s")
        XCTAssertGreaterThan(partial, 3.0)

        // Fichier tronqué au milieu d'une trame (batterie vide pendant l'écriture).
        let data = try Data(contentsOf: url)
        let truncated = folder.appendingPathComponent("tronque.aac")
        try data.prefix(data.count / 2 + 17).write(to: truncated)
        let half = try AudioFiles.duration(of: truncated)
        // La moitié des octets ne fait pas exactement la moitié de la durée (trames AAC de tailles variables).
        XCTAssertGreaterThan(half, 1.5)
        XCTAssertLessThan(half, 3.2)
        let reader = try MonoReader(url: truncated)
        let samples = reader.read(Int(5 * Self.rate))
        XCTAssertGreaterThan(Double(samples.count) / Self.rate, 1.5)
        XCTAssertGreaterThan(Self.rms(samples[...]), 0.15)
    }

    func testFileHashMatchesCryptoKit() throws {
        let url = try writeOriginal((0..<48_000).map { Float($0 % 100) / 1000 })
        let expected = Data(SHA256.hash(data: try Data(contentsOf: url)))
        XCTAssertEqual(try FileHasher.sha256(of: url), expected)
        XCTAssertEqual(try FileHasher.sha256(of: url).hexString.count, 64)
    }

    // MARK: Détection des voix

    func testClassifierSetup() throws {
        let request = try VoiceDetector.makeRequest()
        let constraint = request.windowDurationConstraint
        let labels = VoiceDetector.voiceLabels(for: request)
        let kind: String
        if case .enumeratedDurations = constraint { kind = "énumérée" } else { kind = "plage" }
        print("Classifieur : \(request.knownClassifications.count) sons connus, fenêtre \(request.windowDuration.seconds) s, contrainte \(kind)")
        print("Catégories de voix utilisées : \(labels.sorted().joined(separator: ", "))")
        XCTAssertTrue(labels.contains("speech"))
        XCTAssertGreaterThan(request.windowDuration.seconds, 0.2)
        XCTAssertLessThan(request.windowDuration.seconds, 3.1)
    }

    func testDetectsVoicesAndDropsMachinesAndFootsteps() throws {
        let scene = try makeScene()
        let url = try writeOriginal(scene.samples)
        let duration = try AudioFiles.duration(of: url)
        let scores = try VoiceDetector.analyzeFile(at: url)
        print("Scores (×10) : " + scores.values.map { String(Int((Float($0) / 255 * 9).rounded())) }.joined())

        let segments = VoiceSegmenter.segments(from: scores, totalDuration: duration, parameters: .standard)
        print("Passages : " + segments.map { String(format: "%.1f–%.1f (%.2f)", $0.start, $0.end, $0.peak) }.joined(separator: ", "))
        print("Voix attendues : " + scene.speech.map { String(format: "%.1f–%.1f", $0.lowerBound, $0.upperBound) }.joined(separator: ", "))

        func covered(_ time: Double) -> Bool { segments.contains { $0.start <= time && time <= $0.end } }
        for range in scene.speech {
            let middle = (range.lowerBound + range.upperBound) / 2
            XCTAssertTrue(covered(middle), "voix à \(middle) s non gardée")
            XCTAssertTrue(covered(range.lowerBound + 0.3), "début de phrase coupé à \(range.lowerBound) s")
            XCTAssertTrue(covered(range.upperBound - 0.3), "fin de phrase coupée à \(range.upperBound) s")
        }
        for time in scene.quiet {
            XCTAssertFalse(covered(time), "bruit sans voix gardé à \(time) s")
        }
        let kept = VoiceSegmenter.totalDuration(of: segments)
        print(String(format: "Gardé : %.1f s sur %.1f s", kept, duration))
        XCTAssertLessThan(kept, duration * 0.8)
    }

    func testLiveDetectionMatchesFileDetection() throws {
        let scene = try makeScene()
        let collected = LockedScores(hop: 0.5, window: 1)
        let format = AudioFiles.workingFormat()
        let detector = try LiveVoiceDetector(format: format, onWindow: { window in
            collected.add(window)
        }, onError: { error in
            print("Erreur d'analyse : \(error)")
        })
        collected.configure(hop: detector.hop, window: detector.window)
        var position: Int64 = 0
        let chunk = 4_800
        while Int(position) < scene.samples.count {
            let end = min(Int(position) + chunk, scene.samples.count)
            let buffer = AudioFiles.buffer(from: Array(scene.samples[Int(position)..<end]))!
            detector.analyze(buffer, at: position)
            position = Int64(end)
        }
        detector.finish()
        let live = collected.scores
        let duration = Double(scene.samples.count) / Self.rate
        let segments = VoiceSegmenter.segments(from: live, totalDuration: duration, parameters: .standard)
        print("Passages en direct : " + segments.map { String(format: "%.1f–%.1f", $0.start, $0.end) }.joined(separator: ", "))
        for range in scene.speech {
            let middle = (range.lowerBound + range.upperBound) / 2
            XCTAssertTrue(segments.contains { $0.start <= middle && middle <= $0.end })
        }
        XCTAssertFalse(segments.contains { $0.start <= 1.0 && 1.0 <= $0.end })
    }

    // MARK: Nettoyage

    func testDenoiserKeepsLengthAndAlignment() {
        // Salves de 1 kHz (200 ms sur 500 ms) dans un léger souffle : le signal doit ressortir intact et aligné.
        var random = Random(state: 3)
        let input: [Float] = (0..<Int(4 * Self.rate)).map { i in
            let t = Double(i) / Self.rate
            let on = t.truncatingRemainder(dividingBy: 0.5) < 0.2
            return (on ? 0.3 * sinf(2 * .pi * 1000 * Float(t)) : 0) + 0.002 * random.next()
        }
        let denoiser = SpectralDenoiser(reduction: 15)
        var output: [Float] = []
        var offset = 0
        for size in [1_000, 7_777, 48_000, 100] + Array(repeating: 9_600, count: 20) where offset < input.count {
            let end = min(offset + size, input.count)
            output += denoiser.process(Array(input[offset..<end]))
            offset = end
        }
        if offset < input.count { output += denoiser.process(Array(input[offset...])) }
        output += denoiser.flush()
        XCTAssertEqual(output.count, input.count)

        let start = Int(1 * Self.rate)
        var dot: Float = 0
        var energy: Float = 0
        for i in start..<input.count {
            dot += input[i] * output[i]
            energy += input[i] * input[i]
        }
        print("Corrélation entrée/sortie : \(dot / energy)")
        XCTAssertGreaterThan(dot / energy, 0.8)
    }

    func testCleaningReducesNoiseButKeepsVoices() throws {
        let scene = try makeScene()
        let rate = Self.rate
        func region(_ samples: [Float], _ from: Double, _ to: Double) -> ArraySlice<Float> {
            samples[Int(from * rate)..<min(samples.count, Int(to * rate))]
        }
        for (level, minimumReduction) in [(CleaningLevel.light, Float(5)), (.strong, Float(8))] {
            let cleaner = VoiceCleaner(level: level, sampleRate: rate, allowAppleIsolation: false)
            var output = try cleaner.process(scene.samples)
            output += try cleaner.flush()
            XCTAssertEqual(output.count, scene.samples.count)
            XCTAssertFalse(output.contains { !$0.isFinite })
            XCTAssertLessThanOrEqual(output.map(abs).max() ?? 0, 0.9)

            // Bruit seul (machine) entre 0,5 et 2,5 s, comparé au niveau des voix.
            let noiseBefore = Self.rms(region(scene.samples, 0.5, 2.5))
            let noiseAfter = Self.rms(region(output, 0.5, 2.5))
            let voice = scene.speech[0]
            let voiceBefore = Self.rms(region(scene.samples, voice.lowerBound, voice.upperBound))
            let voiceAfter = Self.rms(region(output, voice.lowerBound, voice.upperBound))
            let before = Self.decibels(voiceBefore / noiseBefore)
            let after = Self.decibels(voiceAfter / noiseAfter)
            print(String(format: "%@ : écart voix/bruit %.1f dB → %.1f dB", level.label, before, after))
            XCTAssertGreaterThan(after - before, minimumReduction)
            XCTAssertGreaterThan(voiceAfter, voiceBefore * 0.35)
        }
    }

    func testAppleVoiceIsolationWhenAvailable() throws {
        guard AppleVoiceIsolation.isAvailable else {
            throw XCTSkip("AUSoundIsolation absent sur ce Mac")
        }
        let scene = try makeScene()
        let isolation: AppleVoiceIsolation
        do {
            isolation = try AppleVoiceIsolation(sampleRate: Self.rate)
        } catch {
            throw XCTSkip("AUSoundIsolation ne démarre pas ici : \(error)")
        }
        var output = try isolation.process(scene.samples)
        output += try isolation.flush()
        XCTAssertEqual(output.count, scene.samples.count)
        XCTAssertFalse(output.contains { !$0.isFinite })
        let noise = Self.rms(scene.samples[Int(0.5 * Self.rate)..<Int(2.5 * Self.rate)])
        let cleaned = Self.rms(output[Int(0.5 * Self.rate)..<Int(2.5 * Self.rate)])
        print(String(format: "Isolation de la voix d'Apple : bruit de machine %.1f dB", Self.decibels(cleaned / noise)))
    }

    func testLimiterAndLeveler() {
        let limiter = PeakLimiter(sampleRate: Self.rate)
        let loud = (0..<48_000).map { 2 * sinf(2 * .pi * 300 * Float($0) / 48_000) }
        XCTAssertLessThanOrEqual(limiter.process(loud).map(abs).max() ?? 0, 0.891)

        // Voix lointaine : salves faibles (300 ms de son, 200 ms de calme).
        let leveler = SpeechLeveler(sampleRate: Self.rate)
        let quiet: [Float] = (0..<Int(4 * Self.rate)).map { i in
            let t = Double(i) / Self.rate
            let on = t.truncatingRemainder(dividingBy: 0.5) < 0.3
            return on ? 0.02 * sinf(2 * .pi * 220 * Float(t)) : 0.0005 * sinf(2 * .pi * 3000 * Float(t))
        }
        let raised = leveler.process(quiet)
        let before = Self.rms(quiet[Int(3 * Self.rate)...])
        let after = Self.rms(raised[Int(3 * Self.rate)...])
        print(String(format: "Voix lointaine : %.1f dB de plus", Self.decibels(after / before)))
        XCTAssertGreaterThan(after, before * 3)
        XCTAssertLessThan(after, 0.15)

        // Un bruit de fond constant n'est pas remonté.
        let steady = SpeechLeveler(sampleRate: Self.rate)
        let hum = (0..<Int(3 * Self.rate)).map { 0.01 * sinf(2 * .pi * 120 * Float($0) / 48_000) }
        let kept = steady.process(hum)
        XCTAssertEqual(Self.rms(kept[Int(2 * Self.rate)...]), Self.rms(hum[Int(2 * Self.rate)...]), accuracy: 0.001)
    }

    // MARK: Fichier « voix »

    func testCondensedFileHoldsOnlyVoicePassages() throws {
        let scene = try makeScene()
        let original = try writeOriginal(scene.samples)
        let duration = try AudioFiles.duration(of: original)
        let segments = VoiceSegmenter.segments(from: try VoiceDetector.analyzeFile(at: original), totalDuration: duration, parameters: .standard)
        XCTAssertFalse(segments.isEmpty)

        for level in CleaningLevel.allCases {
            let output = folder.appendingPathComponent("voix-\(level.rawValue).m4a")
            var lastProgress = 0.0
            let result = try Condenser.condense(
                original: original, segments: segments, output: output, cleaning: level, markers: true,
                allowAppleIsolation: true, progress: { lastProgress = $0 }
            )
            let marker = Double(Condenser.markerSamples(sampleRate: Self.rate).count) / Self.rate
            let expected = VoiceSegmenter.totalDuration(of: segments) + marker * Double(max(0, segments.count - 1))
            let actual = try AudioFiles.duration(of: output)
            print(String(format: "%@ (%@) : %.2f s attendues, %.2f s écrites, %.2f s dans le fichier", level.label, result.engine.rawValue, expected, result.duration, actual))
            XCTAssertEqual(result.duration, expected, accuracy: 0.05)
            XCTAssertEqual(actual, expected, accuracy: 0.15)
            XCTAssertEqual(result.passages.count, segments.count)
            XCTAssertEqual(lastProgress, 1)
            for (passage, segment) in zip(result.passages, segments) {
                XCTAssertEqual(passage.originalStart, segment.start, accuracy: 0.01)
                XCTAssertEqual(passage.originalEnd, segment.end, accuracy: 0.05)
            }
            for pair in zip(result.passages, result.passages.dropFirst()) {
                XCTAssertLessThan(pair.0.condensedEnd, pair.1.condensedStart)
            }
        }
    }
}

private final class LockedScores: @unchecked Sendable {
    private let lock = NSLock()
    private var storage: VoiceScores

    init(hop: Double, window: Double) {
        storage = VoiceScores(hop: hop, window: window)
    }

    var scores: VoiceScores {
        lock.lock()
        defer { lock.unlock() }
        return storage
    }

    func configure(hop: Double, window: Double) {
        lock.lock()
        storage = VoiceScores(hop: hop, window: window)
        lock.unlock()
    }

    func add(_ window: VoiceWindow) {
        lock.lock()
        storage.set(score: window.score, atStart: window.start)
        lock.unlock()
    }
}
#endif
