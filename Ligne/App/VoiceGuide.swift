import AVFoundation
import CallKit
import Foundation
import Observation

/// Annonces vocales du guidage, comme un GPS : la consigne dite à voix haute aux moments clés.
///
/// Apple ne prête pas la voix de Siri aux apps : on prend la meilleure voix française installée
/// (« premium », puis « améliorée »), téléchargeable dans Réglages › Accessibilité › Contenu énoncé › Voix.
/// La musique ou le podcast en cours baisse le temps de l'annonce, puis reprend.
/// Rien n'est dit pendant un appel téléphonique.
@MainActor
@Observable
final class VoiceGuide: NSObject, AVSpeechSynthesizerDelegate {
    static let enabledKey = "voice.enabled"

    var isEnabled: Bool {
        didSet {
            UserDefaults.standard.set(isEnabled, forKey: Self.enabledKey)
            if !isEnabled { stop() }
        }
    }
    private(set) var isSpeaking = false

    @ObservationIgnored private let synthesizer = AVSpeechSynthesizer()
    @ObservationIgnored private let calls = CXCallObserver()
    @ObservationIgnored private var lastSpoken: (text: String, at: Date)?

    override init() {
        isEnabled = UserDefaults.standard.object(forKey: Self.enabledKey) as? Bool ?? true
        super.init()
        synthesizer.delegate = self
    }

    /// La voix utilisée : la meilleure voix française disponible sur l'iPhone.
    /// La langue des annonces : celle de l'app (anglais si l'iPhone est en anglais, français sinon).
    static var language: String {
        Bundle.main.preferredLocalizations.first?.hasPrefix("en") == true ? "en-GB" : "fr-FR"
    }

    var voice: AVSpeechSynthesisVoice? {
        let language = Self.language
        let voices = AVSpeechSynthesisVoice.speechVoices().filter { $0.language == language }
        return voices.max { rank($0) < rank($1) } ?? AVSpeechSynthesisVoice(language: language)
    }

    var voiceDescription: String {
        guard let voice else { return String(localized: "Voix française") }
        switch voice.quality {
        case .premium: return String(localized: "\(voice.name) · premium")
        case .enhanced: return String(localized: "\(voice.name) · améliorée")
        default: return String(localized: "\(voice.name) · standard")
        }
    }

    private func rank(_ voice: AVSpeechSynthesisVoice) -> Int {
        switch voice.quality {
        case .premium: return 3
        case .enhanced: return 2
        default: return 1
        }
    }

    private var isOnCall: Bool { calls.calls.contains { !$0.hasEnded } }

    /// Dit une phrase. `interrupt` : coupe l'annonce en cours (consigne urgente).
    func say(_ text: String, interrupt: Bool = false) {
        guard isEnabled, !text.isEmpty, !isOnCall else { return }
        // Pas deux fois la même phrase à moins de 20 s d'écart.
        if let last = lastSpoken, last.text == text, Date().timeIntervalSince(last.at) < 20 { return }
        lastSpoken = (text, Date())
        if interrupt, synthesizer.isSpeaking { synthesizer.stopSpeaking(at: .word) }
        activateAudio()
        let utterance = AVSpeechUtterance(string: text)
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
