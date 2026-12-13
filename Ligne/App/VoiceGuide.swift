import AVFoundation
import CallKit
import Foundation
import LigneCore
import Observation

/// Annonces vocales du guidage, comme un GPS : la consigne dite à voix haute aux moments clés.
///
/// Apple ne prête pas la voix de Siri aux apps : on prend la voix la plus naturelle installée dans la langue des
/// annonces (« premium », puis « améliorée »), de n'importe quelle région de cette langue (un anglais américain
/// premium passe avant un anglais britannique standard), ou celle choisie dans Réglages. Les voix premium se
/// téléchargent dans Réglages › Accessibilité › Contenu énoncé › Voix ; une voix téléchargée est prise toute seule.
/// La musique ou le podcast en cours baisse le temps de l'annonce, puis reprend.
/// Rien n'est dit pendant un appel téléphonique.
@MainActor
@Observable
final class VoiceGuide: NSObject, AVSpeechSynthesizerDelegate {
    static let enabledKey = "voice.enabled"

    /// La voix choisie dans Réglages pour une langue (« voice.identifier.fr ») ; absente : la plus naturelle.
    static func chosenKey(_ language: String) -> String { "voice.identifier.\(language)" }

    var isEnabled: Bool {
        didSet {
            UserDefaults.standard.set(isEnabled, forKey: Self.enabledKey)
            if !isEnabled { stop() }
        }
    }
    private(set) var isSpeaking = false

    /// Les voix installées pour la langue des annonces, la plus naturelle d'abord (relues par `refresh()`).
    private(set) var voices: [AVSpeechSynthesisVoice] = []

    /// L'identifiant de la voix choisie dans Réglages ; vide : la plus naturelle, automatiquement.
    var chosenVoiceID: String {
        didSet {
            let key = Self.chosenKey(L10n.language)
            if chosenVoiceID.isEmpty {
                UserDefaults.standard.removeObject(forKey: key)
            } else {
                UserDefaults.standard.set(chosenVoiceID, forKey: key)
            }
        }
    }

    @ObservationIgnored private let synthesizer = AVSpeechSynthesizer()
    @ObservationIgnored private let calls = CXCallObserver()
    @ObservationIgnored private var lastSpoken: (text: String, at: Date)?
    @ObservationIgnored private var voicesObserver: NSObjectProtocol?

    override init() {
        isEnabled = UserDefaults.standard.object(forKey: Self.enabledKey) as? Bool ?? true
        chosenVoiceID = UserDefaults.standard.string(forKey: Self.chosenKey(L10n.language)) ?? ""
        super.init()
        synthesizer.delegate = self
        // Une voix téléchargée (ou supprimée) dans Réglages iOS pendant que l'app tourne.
        voicesObserver = NotificationCenter.default.addObserver(
            forName: AVSpeechSynthesizer.availableVoicesDidChangeNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.refresh() }
        }
    }

    /// La langue des annonces : celle de l'app (français, anglais, espagnol, allemand ou italien), avec sa région.
    static var language: String { L10n.regionalIdentifier }

    /// La voix des annonces : celle choisie dans Réglages si elle est encore installée, sinon la plus naturelle.
    var voice: AVSpeechSynthesisVoice? {
        let installed = Self.installedVoices(for: Self.language)
        if !chosenVoiceID.isEmpty, let chosen = installed.first(where: { $0.identifier == chosenVoiceID }) {
            return chosen
        }
        return installed.first ?? AVSpeechSynthesisVoice(language: Self.language)
    }

    /// Une voix réaliste (premium ou améliorée) est-elle installée pour la langue des annonces ?
    var hasNaturalVoice: Bool { voices.contains { $0.quality != .default } }

    /// Relit les voix installées (à l'ouverture des Réglages, ou quand iOS en ajoute une).
    func refresh() {
        voices = Self.installedVoices(for: Self.language)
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

    /// Dit une phrase. `interrupt` : coupe l'annonce en cours (consigne urgente). Une phrase en plusieurs variantes
    /// (français fun, séparées par « ‖ ») : l'une d'elles, au hasard.
    func say(_ text: String, interrupt: Bool = false) {
        guard isEnabled, !text.isEmpty, !isOnCall else { return }
        // Pas deux fois la même phrase à moins de 20 s d'écart.
        if let last = lastSpoken, last.text == text, Date().timeIntervalSince(last.at) < 20 { return }
        lastSpoken = (text, Date())
        if interrupt, synthesizer.isSpeaking { synthesizer.stopSpeaking(at: .word) }
        activateAudio()
        let utterance = AVSpeechUtterance(string: L10n.spokenVariant(text))
        utterance.voice = voice
        utterance.rate = AVSpeechUtteranceDefaultSpeechRate * 1.02
        utterance.preUtteranceDelay = 0.1
        utterance.postUtteranceDelay = 0.2
        synthesizer.speak(utterance)
        isSpeaking = true
    }

    func stop() {
        synthesizer.stopSpeaking(at: .immediate)
    }

    private func activateAudio() {
        let session = AVAudioSession.sharedInstance()
        try? session.setCategory(.playback, mode: .voicePrompt, options: [.duckOthers, .interruptSpokenAudioAndMixWithOthers])
        try? session.setActive(true)
    }

    private func deactivateAudio() {
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
    }

    // MARK: AVSpeechSynthesizerDelegate

    nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didFinish utterance: AVSpeechUtterance) {
        Task { @MainActor in self.finished() }
    }

    nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didCancel utterance: AVSpeechUtterance) {
        Task { @MainActor in self.finished() }
    }

    private func finished() {
        guard !synthesizer.isSpeaking else { return }
        isSpeaking = false
        deactivateAudio()
    }
}
