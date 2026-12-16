import AVFoundation
import CallKit
import Foundation
import LigneCore
import Observation

/// Annonces vocales du guidage, comme un GPS : la consigne dite à voix haute aux moments clés.
///
/// La voix : une voix naturelle en ligne quand le serveur de l'app en propose (voir `NaturalVoiceClient` : les annonces
/// prévisibles du trajet sont préparées au départ, pour marcher sous terre), sinon la voix la plus naturelle installée
/// sur l'iPhone dans la langue des annonces (« premium », puis « améliorée »), de n'importe quelle région de cette
/// langue, ou celle choisie dans Réglages. Une phrase en ligne qui n'arrive pas à temps est dite par la voix de
/// l'iPhone. Les annonces passent l'une après l'autre ; une consigne urgente coupe celle en cours.
/// La musique ou le podcast en cours baisse le temps de l'annonce, puis reprend.
/// Rien n'est dit pendant un appel téléphonique.
@MainActor
@Observable
final class VoiceGuide: NSObject, AVSpeechSynthesizerDelegate, AVAudioPlayerDelegate {
    static let enabledKey = "voice.enabled"

    /// La voix choisie dans Réglages pour une langue (« voice.identifier.fr ») : une voix naturelle en ligne
    /// (« online:femme », « online:homme »), l'identifiant d'une voix de l'iPhone ; absente : automatique.
    static func chosenKey(_ language: String) -> String { "voice.identifier.\(language)" }
    static let onlinePrefix = "online:"
    private static let onlineKey = "voice.online.available"
    private static let seedKey = "voice.seed"

    var isEnabled: Bool {
        didSet {
            UserDefaults.standard.set(isEnabled, forKey: Self.enabledKey)
            if isEnabled { startPreparing() } else { stop() }
        }
    }
    private(set) var isSpeaking = false

    /// Les voix installées pour la langue des annonces, la plus naturelle d'abord (relues par `refresh()`).
    private(set) var voices: [AVSpeechSynthesisVoice] = []

    /// Les voix naturelles en ligne sont-elles proposées (serveur configuré, budget du jour pas atteint) ? Dernière
    /// réponse du serveur, gardée d'un lancement à l'autre (l'app peut s'ouvrir sous terre).
    private(set) var onlineAvailable: Bool

    /// L'identifiant de la voix choisie dans Réglages ; vide : automatique.
    var chosenVoiceID: String {
        didSet {
            let key = Self.chosenKey(L10n.language)
            if chosenVoiceID.isEmpty {
                UserDefaults.standard.removeObject(forKey: key)
            } else {
                UserDefaults.standard.set(chosenVoiceID, forKey: key)
            }
            // Une autre voix en ligne choisie en plein trajet : ses annonces à préparer aussi.
            startPreparing()
        }
    }

    @ObservationIgnored private var natural: NaturalVoiceClient?
    @ObservationIgnored private let synthesizer = AVSpeechSynthesizer()
    @ObservationIgnored private let calls = CXCallObserver()
    @ObservationIgnored private var lastSpoken: (text: String, at: Date)?
    @ObservationIgnored private var voicesObserver: NSObjectProtocol?

    /// Les phrases en attente, dites l'une après l'autre.
    @ObservationIgnored private var queue: [Line] = []
    /// L'annonce en cours (chargement de la voix en ligne, puis lecture).
    @ObservationIgnored private var current: Task<Void, Never>?
    /// Change à chaque coupure : une annonce coupée ne relance pas la suite.
    @ObservationIgnored private var turn = 0
    @ObservationIgnored private var player: AVAudioPlayer?
    @ObservationIgnored private var utterance: AVSpeechUtterance?
    /// La fin de la lecture en cours (voix en ligne ou de l'iPhone), attendue avant la phrase suivante.
    @ObservationIgnored private var ending: CheckedContinuation<Void, Never>?
    @ObservationIgnored private var endings = 0
    @ObservationIgnored private var preparing: Task<Void, Never>?
    /// Les annonces prévisibles du trajet en cours, à préparer en ligne dès que possible.
    @ObservationIgnored private var wanted: [String] = []

    private struct Line {
        let text: String
        /// Le temps laissé à la voix en ligne pour une phrase pas encore préparée.
        let patience: Duration
    }

    override init() {
        isEnabled = UserDefaults.standard.object(forKey: Self.enabledKey) as? Bool ?? true
        chosenVoiceID = UserDefaults.standard.string(forKey: Self.chosenKey(L10n.language)) ?? ""
        onlineAvailable = UserDefaults.standard.bool(forKey: Self.onlineKey)
        // Le tirage des variantes fun du trajet en cours (repris après une fermeture de l'app) : les annonces déjà
        // préparées en ligne restent celles qui seront dites.
        if let seed = UserDefaults.standard.string(forKey: Self.seedKey).flatMap(UInt64.init) {
            L10n.spokenSeed = seed
        }
        super.init()
        synthesizer.delegate = self
        // Une voix téléchargée (ou supprimée) dans Réglages iOS pendant que l'app tourne.
        voicesObserver = NotificationCenter.default.addObserver(
            forName: AVSpeechSynthesizer.availableVoicesDidChangeNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.refresh() }
        }
    }

    /// Branche les voix naturelles du serveur de l'app (au lancement).
    func configure(natural client: NaturalVoiceClient) {
        natural = client
        refreshOnline()
    }

    /// La langue des annonces : celle de l'app (français, anglais, espagnol, allemand ou italien), avec sa région.
    static var language: String { L10n.regionalIdentifier }

    /// La voix de l'iPhone pour les annonces : celle choisie dans Réglages si elle est encore installée, sinon la plus
    /// naturelle.
    var voice: AVSpeechSynthesisVoice? {
        let installed = Self.installedVoices(for: Self.language)
        if !chosenVoiceID.isEmpty, let chosen = installed.first(where: { $0.identifier == chosenVoiceID }) {
            return chosen
        }
        return installed.first ?? AVSpeechSynthesisVoice(language: Self.language)
    }

    /// La voix naturelle en ligne des annonces, ou nil (voix de l'iPhone choisie, ou serveur sans voix naturelles).
    var onlineVoice: NaturalVoiceClient.Voice? {
        guard natural != nil, onlineAvailable else { return nil }
        if chosenVoiceID.isEmpty { return .femme }
        guard chosenVoiceID.hasPrefix(Self.onlinePrefix) else { return nil }
        return NaturalVoiceClient.Voice(rawValue: String(chosenVoiceID.dropFirst(Self.onlinePrefix.count))) ?? .femme
    }

    /// Le choix montré dans Réglages : la voix choisie si elle est encore proposée, sinon « Automatique ».
    var selection: String {
        if chosenVoiceID.hasPrefix(Self.onlinePrefix) { return natural != nil && onlineAvailable ? chosenVoiceID : "" }
        return voices.contains { $0.identifier == chosenVoiceID } ? chosenVoiceID : ""
    }

    /// « Automatique · Naturelle · féminine (en ligne) », « Automatique · Thomas · premium ».
    var automaticLabel: String {
        if natural != nil, onlineAvailable { return String(localized: "Automatique · \(Self.describe(.femme))") }
        return voices.first.map { String(localized: "Automatique · \(Self.describe($0))") } ?? String(localized: "Automatique")
    }

    /// Les voix naturelles en ligne proposées dans Réglages.
    var onlineVoices: [NaturalVoiceClient.Voice] {
        natural != nil && onlineAvailable ? NaturalVoiceClient.Voice.allCases : []
    }

    /// Une voix réaliste (premium ou améliorée) est-elle installée pour la langue des annonces ?
    var hasNaturalVoice: Bool { voices.contains { $0.quality != .default } }

    /// Relit les voix installées et demande au serveur si les voix naturelles sont proposées (à l'ouverture des
    /// Réglages, ou quand iOS ajoute une voix).
    func refresh() {
        voices = Self.installedVoices(for: Self.language)
        refreshOnline()
    }

    private func refreshOnline() {
        guard let natural else { return }
        Task { [weak self] in
            guard let available = await natural.status(), let self else { return }
            let was = onlineAvailable
            onlineAvailable = available
            UserDefaults.standard.set(available, forKey: Self.onlineKey)
            // Voix en ligne de retour (ou pas encore connue au départ du trajet) : on prépare ce qui manque.
            if available && !was { startPreparing() }
        }
    }

    /// Un nouveau trajet : un autre tirage des variantes fun (les mêmes tout le long du trajet, celles qu'on prépare).
    func newTrip() {
        let seed = UInt64.random(in: .min ... .max)
        L10n.spokenSeed = seed
        UserDefaults.standard.set(String(seed), forKey: Self.seedKey)
        refreshOnline()
    }

    /// Prépare en ligne les annonces prévisibles du trajet (voix naturelles), pour les avoir même sous terre.
    func prepare(_ phrases: [String]) {
        wanted = phrases
        startPreparing()
    }

    /// La fermeture du guidage arrête aussi la phrase en cours et les consignes encore en attente.
    func tripEnded() {
        if isSpeaking { stop() }
        lastSpoken = nil
        wanted = []
        preparing?.cancel()
        preparing = nil
    }

    private func startPreparing() {
        guard isEnabled, !wanted.isEmpty, let natural, let voice = onlineVoice else { return }
        let requests = wanted.map { request(for: L10n.spokenVariant($0), voice: voice) }
        preparing?.cancel()
        preparing = Task { await natural.prepare(requests) }
    }

    private func request(for text: String, voice: NaturalVoiceClient.Voice) -> NaturalVoiceClient.Request {
        NaturalVoiceClient.Request(text: text, lang: L10n.language, style: L10n.isFun ? "fun" : "normal", voice: voice)
    }

    /// « Thomas · premium », et la région quand ce n'est pas celle des annonces (« Samantha · premium · États-Unis »).
    static func describe(_ voice: AVSpeechSynthesisVoice, withRegion: Bool = false) -> String {
        let quality: String
        switch voice.quality {
        case .premium: quality = String(localized: "\(voice.name) · premium")
        case .enhanced: quality = String(localized: "\(voice.name) · améliorée")
        default: quality = String(localized: "\(voice.name) · standard")
        }
        let region = Locale(identifier: voice.language).region?.identifier
        guard withRegion, let region, region != Locale(identifier: language).region?.identifier,
              let name = L10n.locale.localizedString(forRegionCode: region) else { return quality }
        return String(localized: "\(quality) · \(name)")
    }

    /// « Naturelle · féminine (en ligne) ».
    static func describe(_ voice: NaturalVoiceClient.Voice) -> String {
        switch voice {
        case .femme: return String(localized: "Naturelle · féminine (en ligne)")
        case .homme: return String(localized: "Naturelle · masculine (en ligne)")
        }
    }

    /// Les voix installées pour une langue (« fr-FR ») : toutes les régions de cette langue, sans les voix
    /// fantaisie (cloches, robots…), la plus naturelle d'abord, puis celles de la région demandée.
    static func installedVoices(for language: String) -> [AVSpeechSynthesisVoice] {
        let base = Self.base(of: language)
        return AVSpeechSynthesisVoice.speechVoices()
            .filter { Self.base(of: $0.language) == base && !$0.voiceTraits.contains(.isNoveltyVoice) }
            .sorted { a, b in
                if rank(a) != rank(b) { return rank(a) > rank(b) }
                if (a.language == language) != (b.language == language) { return a.language == language }
                return a.name.localizedStandardCompare(b.name) == .orderedAscending
            }
    }

    private static func base(of language: String) -> Substring {
        language.prefix { $0 != "-" && $0 != "_" }
    }

    private static func rank(_ voice: AVSpeechSynthesisVoice) -> Int {
        switch voice.quality {
        case .premium: return 3
        case .enhanced: return 2
        default: return 1
        }
    }

    private var isOnCall: Bool { calls.calls.contains { !$0.hasEnded } }

    /// Dit une phrase, après celles en attente. `interrupt` : coupe l'annonce en cours et oublie les suivantes
    /// (consigne urgente). Une phrase en plusieurs variantes (français fun, séparées par « ‖ ») : l'une d'elles,
    /// tirée au sort pour le trajet.
    func say(_ text: String, interrupt: Bool = false) {
        guard isEnabled, !text.isEmpty, !isOnCall else { return }
        // Pas deux fois la même phrase à moins de 20 s d'écart.
        if let last = lastSpoken, last.text == text, Date().timeIntervalSince(last.at) < 20 { return }
        lastSpoken = (text, Date())
        if interrupt { cutShort() }
        // Une consigne urgente n'attend pas longtemps la voix en ligne.
        queue.append(Line(text: L10n.spokenVariant(text), patience: interrupt ? .milliseconds(1500) : .milliseconds(3500)))
        isSpeaking = true
        sayNext()
    }

    /// « Écouter un exemple » (Réglages) : la voix choisie, quitte à attendre un peu la voix en ligne ; en français
    /// fun, une autre vanne à chaque fois.
    func sample(_ text: String) {
        guard isEnabled, !isOnCall else { return }
        cutShort()
        lastSpoken = nil
        queue.append(Line(text: L10n.spokenVariants(text).randomElement() ?? text, patience: .seconds(10)))
        isSpeaking = true
        sayNext()
    }

    func stop() {
        cutShort()
        isSpeaking = false
        deactivateAudio()
    }

    /// Lance la phrase suivante, s'il y en a une et que rien n'est en cours.
    private func sayNext() {
        guard current == nil else { return }
        guard !queue.isEmpty else {
            isSpeaking = false
            deactivateAudio()
            return
        }
        let line = queue.removeFirst()
        let ticket = turn
        current = Task { [weak self] in
            await self?.speak(line, turn: ticket)
            guard let self, self.turn == ticket else { return }
            self.current = nil
            self.sayNext()
        }
    }

    /// Coupe l'annonce en cours et vide la file.
    private func cutShort() {
        turn += 1
        queue.removeAll()
        current?.cancel()
        current = nil
        player?.stop()
        player = nil
        utterance = nil
        if synthesizer.isSpeaking { synthesizer.stopSpeaking(at: .immediate) }
        finishWaiting()
    }

    /// Une phrase : la voix naturelle en ligne (déjà préparée, ou demandée maintenant, le temps de `patience`), sinon
    /// la voix de l'iPhone. Rien pendant un appel.
    private func speak(_ line: Line, turn: Int) async {
        guard self.turn == turn, !Task.isCancelled, !isOnCall else { return }
        if let natural, let voice = onlineVoice {
            let file = await natural.audio(for: request(for: line.text, voice: voice), waitingAtMost: line.patience)
            guard self.turn == turn, !Task.isCancelled, !isOnCall else { return }
            if let file, await play(file) { return }
            guard self.turn == turn, !Task.isCancelled else { return }
        }
        await speakWithDevice(line.text)
    }

    /// Joue le MP3 d'une voix naturelle jusqu'au bout ; faux s'il est illisible (il est alors effacé).
    private func play(_ file: URL) async -> Bool {
        guard let player = try? AVAudioPlayer(contentsOf: file) else {
            try? FileManager.default.removeItem(at: file)
            return false
        }
        player.delegate = self
        activateAudio()
        guard player.prepareToPlay(), player.play() else { return false }
        self.player = player
        await waitForEnd(atMost: player.duration + 2)
        // Pas fini à temps (appel, coupure du son) : on passe à la suite sans la laisser reprendre par-dessus.
        if self.player === player {
            player.stop()
            self.player = nil
        }
        return true
    }

    /// Dit la phrase avec la voix de l'iPhone, jusqu'au bout.
    private func speakWithDevice(_ text: String) async {
        activateAudio()
        let utterance = AVSpeechUtterance(string: text)
        utterance.voice = voice
        utterance.rate = AVSpeechUtteranceDefaultSpeechRate * 1.02
        utterance.preUtteranceDelay = 0.1
        utterance.postUtteranceDelay = 0.2
        self.utterance = utterance
        synthesizer.speak(utterance)
        // Au plus le temps de la dire lentement : un appel qui l'interrompt ne bloque pas la suite.
        await waitForEnd(atMost: Double(text.count) / 8 + 5)
        if self.utterance === utterance {
            self.utterance = nil
            synthesizer.stopSpeaking(at: .immediate)
        }
    }

    /// Attend la fin de la lecture en cours (signalée par le lecteur ou la synthèse), au plus `seconds`.
    private func waitForEnd(atMost seconds: TimeInterval) async {
        endings += 1
        let id = endings
        let deadline = Task { [weak self] in
            try? await Task.sleep(for: .seconds(seconds))
            guard !Task.isCancelled, let self, self.endings == id else { return }
            self.finishWaiting()
        }
        await withCheckedContinuation { continuation in
            ending = continuation
        }
        deadline.cancel()
    }

    private func finishWaiting() {
        let continuation = ending
        ending = nil
        continuation?.resume()
    }

    private func activateAudio() {
        let session = AVAudioSession.sharedInstance()
        try? session.setCategory(.playback, mode: .voicePrompt, options: [.duckOthers, .interruptSpokenAudioAndMixWithOthers])
        try? session.setActive(true)
    }

    private func deactivateAudio() {
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
    }

    // MARK: Fins de lecture

    nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didFinish utterance: AVSpeechUtterance) {
        let id = ObjectIdentifier(utterance)
        Task { @MainActor in self.ended(utterance: id) }
    }

    nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didCancel utterance: AVSpeechUtterance) {
        let id = ObjectIdentifier(utterance)
        Task { @MainActor in self.ended(utterance: id) }
    }

    nonisolated func audioPlayerDidFinishPlaying(_ player: AVAudioPlayer, successfully flag: Bool) {
        let id = ObjectIdentifier(player)
        Task { @MainActor in self.ended(player: id) }
    }

    nonisolated func audioPlayerDecodeErrorDidOccur(_ player: AVAudioPlayer, error: Error?) {
        let id = ObjectIdentifier(player)
        Task { @MainActor in self.ended(player: id) }
    }

    private func ended(utterance id: ObjectIdentifier) {
        guard let utterance, ObjectIdentifier(utterance) == id else { return }
        self.utterance = nil
        finishWaiting()
    }

    private func ended(player id: ObjectIdentifier) {
        guard let player, ObjectIdentifier(player) == id else { return }
        self.player = nil
        finishWaiting()
    }
}
