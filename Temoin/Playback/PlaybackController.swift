import AVFoundation
import Foundation
import VoiceCore

/// Écoute d'un enregistrement : les voix nettoyées, les mêmes passages sans traitement, ou l'original entier.
/// L'heure réelle du moment écouté est toujours affichée.
@MainActor
@Observable
final class PlaybackController {
    enum Source: String, CaseIterable, Identifiable {
        case cleaned
        case raw
        case original

        var id: String { rawValue }

        var label: String {
            switch self {
            case .cleaned: return "Voix nettoyées"
            case .raw: return "Voix brutes"
            case .original: return "Original"
            }
        }

        var shortLabel: String {
            switch self {
            case .cleaned: return "Nettoyées"
            case .raw: return "Brutes"
            case .original: return "Original"
            }
        }
    }

    private(set) var source: Source = .cleaned
    private(set) var isPlaying = false
    private(set) var currentTime: Double = 0
    private(set) var duration: Double = 0
    private(set) var rate: Float = 1
    private(set) var isLoading = false
    private(set) var problem: String?

    @ObservationIgnored private let player = AVPlayer()
    @ObservationIgnored private var timeObserver: Any?
    @ObservationIgnored private var endObserver: NSObjectProtocol?
    @ObservationIgnored private var session: RecordingSession
    @ObservationIgnored private let store: SessionStore
    /// Pour « Voix brutes » : début de chaque passage dans la suite des passages.
    @ObservationIgnored private var rawStarts: [Double] = []
    @ObservationIgnored private var loadedKey: String?

    init(session: RecordingSession, store: SessionStore) {
        self.session = session
        self.store = store
        player.automaticallyWaitsToMinimizeStalling = false
        timeObserver = player.addPeriodicTimeObserver(
            forInterval: CMTime(seconds: 0.2, preferredTimescale: 600),
            queue: .main
        ) { [weak self] time in
            MainActor.assumeIsolated {
                guard let self, time.isNumeric else { return }
                self.currentTime = time.seconds
            }
        }
        source = session.condensedFileName != nil ? .cleaned : .original
    }

    /// À appeler quand l'écran disparaît.
    func tearDown() {
        player.pause()
        isPlaying = false
        if let timeObserver {
            player.removeTimeObserver(timeObserver)
            self.timeObserver = nil
        }
        if let endObserver {
            NotificationCenter.default.removeObserver(endObserver)
            self.endObserver = nil
        }
        player.replaceCurrentItem(with: nil)
        loadedKey = nil
    }

    /// Le fichier des voix a été refait, ou l'enregistrement a changé.
    func update(session: RecordingSession) {
        let changed = session.condensedSHA256 != self.session.condensedSHA256 || session.segments != self.session.segments
        self.session = session
        if changed {
            player.pause()
            isPlaying = false
            loadedKey = nil
            if source == .cleaned, session.condensedFileName == nil { source = .original }
        }
    }

    var availableSources: [Source] {
        var sources: [Source] = []
        if session.condensedFileName != nil { sources.append(.cleaned) }
        if !session.segments.isEmpty { sources.append(.raw) }
        sources.append(.original)
        return sources
    }

    func select(_ newSource: Source) async {
        guard newSource != source || loadedKey == nil else { return }
        let originalTime = self.originalTime
        let wasPlaying = isPlaying
        player.pause()
        isPlaying = false
        source = newSource
        await load()
        if let originalTime, let time = sourceTime(forOriginal: originalTime) {
            await seek(to: time)
        }
        if wasPlaying { play() }
    }

    func togglePlay() async {
        if isPlaying {
            player.pause()
            isPlaying = false
            return
        }
        if loadedKey == nil { await load() }
        guard player.currentItem != nil else { return }
        if duration > 0, currentTime >= duration - 0.05 { await seek(to: 0) }
        play()
    }

    func pause() {
        player.pause()
        isPlaying = false
    }

    private func play() {
        let audio = AVAudioSession.sharedInstance()
        try? audio.setCategory(.playback, mode: .spokenAudio)
        try? audio.setActive(true)
        player.playImmediately(atRate: rate)
        isPlaying = true
    }

    func setRate(_ newRate: Float) {
        rate = newRate
        if isPlaying { player.rate = newRate }
    }

    func skip(_ delta: Double) async {
        await seek(to: min(max(0, currentTime + delta), max(0, duration - 0.1)))
    }

    func seek(to seconds: Double) async {
        if loadedKey == nil { await load() }
        let time = CMTime(seconds: max(0, seconds), preferredTimescale: 48_000)
        _ = await player.seek(to: time, toleranceBefore: .zero, toleranceAfter: .zero)
        currentTime = max(0, seconds)
    }

    /// Écoute le passage n° `index` (dans `session.segments`) avec la source choisie.
    func play(passage index: Int) async {
        guard session.segments.indices.contains(index) else { return }
        if loadedKey == nil { await load() }
        let segment = session.segments[index]
        if let time = sourceTime(forOriginal: segment.start + 0.001) {
            await seek(to: max(0, time - 0.001))
        }
        play()
    }

    // MARK: Correspondance des temps

    /// Position dans l'original de ce qui est écouté (nil sur un bip de coupure).
    var originalTime: Double? {
        originalTime(forSource: currentTime)
    }

    /// Heure réelle de ce qui est écouté.
    var realDate: Date? {
        originalTime.map { session.date(atOriginalTime: $0) }
    }

    /// Le passage en cours d'écoute.
    var currentPassage: Int? {
        guard let original = originalTime else { return nil }
        return session.segments.firstIndex { original >= $0.start - 0.01 && original <= $0.end + 0.01 }
    }

    private func originalTime(forSource time: Double) -> Double? {
        switch source {
        case .original:
            return time
        case .cleaned:
            guard let passage = session.passages.first(where: { time >= $0.condensedStart && time <= $0.condensedEnd }) else { return nil }
            return passage.originalStart + (time - passage.condensedStart)
        case .raw:
            guard let index = rawStarts.lastIndex(where: { $0 <= time }), session.segments.indices.contains(index) else { return nil }
            let segment = session.segments[index]
            return min(segment.end, segment.start + (time - rawStarts[index]))
        }
    }

    private func sourceTime(forOriginal time: Double) -> Double? {
        switch source {
        case .original:
            return time
        case .cleaned:
            if let passage = session.passages.first(where: { time >= $0.originalStart && time <= $0.originalEnd }) {
                return passage.condensedStart + (time - passage.originalStart)
            }
            return session.passages.first { $0.originalStart >= time }?.condensedStart
        case .raw:
            guard !rawStarts.isEmpty else { return nil }
            if let index = session.segments.firstIndex(where: { time >= $0.start && time <= $0.end }) {
                return rawStarts[index] + (time - session.segments[index].start)
            }
            if let index = session.segments.firstIndex(where: { $0.start >= time }) {
                return rawStarts[index]
            }
            return nil
        }
    }

    // MARK: Chargement

    private func load() async {
        let key = "\(source.rawValue)-\(session.condensedSHA256 ?? "")-\(session.segments.count)"
        guard loadedKey != key else { return }
        isLoading = true
        problem = nil
        defer { isLoading = false }
        do {
            let item = try await makeItem()
            if let endObserver { NotificationCenter.default.removeObserver(endObserver) }
            endObserver = NotificationCenter.default.addObserver(
                forName: AVPlayerItem.didPlayToEndTimeNotification,
                object: item,
                queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.isPlaying = false
                }
            }
            player.replaceCurrentItem(with: item)
            let loaded = try await item.asset.load(.duration)
            duration = loaded.isNumeric ? loaded.seconds : 0
            currentTime = 0
            loadedKey = key
        } catch {
            problem = "Lecture impossible : \(error.localizedDescription)"
            player.replaceCurrentItem(with: nil)
            duration = 0
            loadedKey = nil
        }
    }

    private func makeItem() async throws -> AVPlayerItem {
        let options = [AVURLAssetPreferPreciseDurationAndTimingKey: true]
        switch source {
        case .cleaned:
            guard let url = store.condensedURL(for: session) else { throw VoiceCoreError.invalidData("voix.m4a") }
            return AVPlayerItem(asset: AVURLAsset(url: url, options: options))
        case .original:
            guard let url = store.originalURL(for: session) else { throw VoiceCoreError.invalidData("original.aac") }
            return AVPlayerItem(asset: AVURLAsset(url: url, options: options))
        case .raw:
            guard let url = store.originalURL(for: session) else { throw VoiceCoreError.invalidData("original.aac") }
            let asset = AVURLAsset(url: url, options: options)
            guard let track = try await asset.loadTracks(withMediaType: .audio).first else {
                throw VoiceCoreError.audio("Piste audio introuvable.")
            }
            let assetDuration = try await asset.load(.duration)
            let composition = AVMutableComposition()
            guard let output = composition.addMutableTrack(withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid) else {
                throw VoiceCoreError.audio("Montage impossible.")
            }
            var cursor = CMTime.zero
            var starts: [Double] = []
            for segment in session.segments {
                let start = CMTime(seconds: segment.start, preferredTimescale: 48_000)
                let end = CMTimeMinimum(CMTime(seconds: segment.end, preferredTimescale: 48_000), assetDuration)
                guard end > start else {
                    starts.append(cursor.seconds)
                    continue
                }
                let range = CMTimeRange(start: start, end: end)
                starts.append(cursor.seconds)
                try output.insertTimeRange(range, of: track, at: cursor)
                cursor = cursor + range.duration
            }
            rawStarts = starts
            return AVPlayerItem(asset: composition)
        }
    }
}
