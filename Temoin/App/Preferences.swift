import Foundation
import VoiceCore

enum RecordingQuality: String, Codable, CaseIterable, Identifiable {
    case economy
    case standard
    case high

    var id: String { rawValue }

    var bitRate: Int {
        switch self {
        case .economy: return 48_000
        case .standard: return 64_000
        case .high: return 96_000
        }
    }

    var label: String {
        switch self {
        case .economy: return "Économie"
        case .standard: return "Standard"
        case .high: return "Haute"
        }
    }

    /// « ≈ 29 Mo par heure »
    var sizePerHour: String {
        let megabytes = Double(bitRate) / 8 * 3600 / 1_000_000
        return "≈ \(Int(megabytes.rounded())) Mo par heure"
    }
}

enum MicrophoneChoice: String, Codable, CaseIterable, Identifiable {
    case iPhone
    case automatic

    var id: String { rawValue }

    var label: String {
        switch self {
        case .iPhone: return "Micro de l'iPhone"
        case .automatic: return "Automatique"
        }
    }

    var explanation: String {
        switch self {
        case .iPhone: return "Toujours le micro de l'iPhone, même avec des écouteurs Bluetooth : il capte toute la pièce."
        case .automatic: return "Le micro choisi par iOS (filaire, USB…). Un micro d'écouteurs ne capte que votre voix."
        }
    }
}

/// Réglages de l'app, enregistrés dans les préférences de l'iPhone.
struct Preferences: Codable, Equatable {
    var sensitivity: Sensitivity = .normal
    var margins: MarginLength = .normal
    var cleaning: CleaningLevel = .strong
    var markers = true
    var quality: RecordingQuality = .standard
    var microphone: MicrophoneChoice = .iPhone
    var vibrate = true
    var timestamping = true
    var location = false
    var faceIDLock = false
    var discreetOnStart = false
    var onboardingDone = false

    init() {}

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let defaults = Preferences()
        sensitivity = (try? container.decodeIfPresent(Sensitivity.self, forKey: .sensitivity)) ?? defaults.sensitivity
        margins = (try? container.decodeIfPresent(MarginLength.self, forKey: .margins)) ?? defaults.margins
        cleaning = (try? container.decodeIfPresent(CleaningLevel.self, forKey: .cleaning)) ?? defaults.cleaning
        markers = (try? container.decodeIfPresent(Bool.self, forKey: .markers)) ?? defaults.markers
        quality = (try? container.decodeIfPresent(RecordingQuality.self, forKey: .quality)) ?? defaults.quality
        microphone = (try? container.decodeIfPresent(MicrophoneChoice.self, forKey: .microphone)) ?? defaults.microphone
        vibrate = (try? container.decodeIfPresent(Bool.self, forKey: .vibrate)) ?? defaults.vibrate
        timestamping = (try? container.decodeIfPresent(Bool.self, forKey: .timestamping)) ?? defaults.timestamping
        location = (try? container.decodeIfPresent(Bool.self, forKey: .location)) ?? defaults.location
        faceIDLock = (try? container.decodeIfPresent(Bool.self, forKey: .faceIDLock)) ?? defaults.faceIDLock
        discreetOnStart = (try? container.decodeIfPresent(Bool.self, forKey: .discreetOnStart)) ?? defaults.discreetOnStart
        onboardingDone = (try? container.decodeIfPresent(Bool.self, forKey: .onboardingDone)) ?? defaults.onboardingDone
    }

    private static let key = "temoin.preferences"

    static func load() -> Preferences {
        guard let data = UserDefaults.standard.data(forKey: key),
              let prefs = try? JSONDecoder().decode(Preferences.self, from: data) else { return Preferences() }
        return prefs
    }

    func save() {
        if let data = try? JSONEncoder().encode(self) {
            UserDefaults.standard.set(data, forKey: Self.key)
        }
    }
}
