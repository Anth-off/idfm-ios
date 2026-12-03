import Foundation

/// Repère entre l'original et l'horloge : l'échantillon `frame` a été enregistré à `date`.
/// Un nouveau repère est posé à chaque reprise (pause, appel, changement de micro).
public struct TimeAnchor: Codable, Hashable, Sendable {
    public var frame: Int64
    public var date: Date

    public init(frame: Int64, date: Date) {
        self.frame = frame
        self.date = date
    }
}

public struct PauseEvent: Codable, Hashable, Sendable {
    public enum Reason: String, Codable, Sendable {
        case user
        case interruption
        case system

        public var label: String {
            switch self {
            case .user: return "pause demandée"
            case .interruption: return "appel ou autre app"
            case .system: return "micro indisponible"
            }
        }
    }

    public var start: Date
    public var end: Date?
    public var reason: Reason

    public init(start: Date, end: Date? = nil, reason: Reason) {
        self.start = start
        self.end = end
        self.reason = reason
    }
}

public struct LocationRecord: Codable, Hashable, Sendable {
    public var latitude: Double
    public var longitude: Double
    public var accuracy: Double
    public var address: String?
    public var date: Date

    public init(latitude: Double, longitude: Double, accuracy: Double, address: String?, date: Date) {
        self.latitude = latitude
        self.longitude = longitude
        self.accuracy = accuracy
        self.address = address
        self.date = date
    }
}

public struct DeviceRecord: Codable, Hashable, Sendable {
    public var model: String
    public var system: String
    public var appVersion: String

    public init(model: String, system: String, appVersion: String) {
        self.model = model
        self.system = system
        self.appVersion = appVersion
    }
}

public enum SessionStatus: String, Codable, Sendable {
    case recording
    case processing
    case ready
    case failed
}

public enum AnalysisSource: String, Codable, Sendable {
    case live
    case file
}

/// Un enregistrement et tout ce qui prouve son intégrité. Enregistré en JSON à côté des fichiers audio.
public struct RecordingSession: Codable, Identifiable, Hashable, Sendable {
    public var id: UUID
    public var title: String
    public var notes: String
    public var startedAt: Date
    public var endedAt: Date?
    public var timeZoneID: String
    public var status: SessionStatus
    /// L'enregistrement s'est arrêté brutalement (batterie, app fermée) et a été récupéré.
    public var recovered: Bool

    public var sampleRate: Double
    public var bitRate: Int
    public var originalFileName: String
    public var originalDuration: Double
    public var anchors: [TimeAnchor]
    public var pauses: [PauseEvent]

    public var analysisSource: AnalysisSource?
    public var analysisComplete: Bool
    public var sensitivity: Sensitivity
    public var margins: MarginLength
    public var segments: [VoiceSegment]

    public var cleaning: CleaningLevel
    public var markers: Bool
    public var cleaningEngine: VoiceCleaner.Engine?
    public var condensedFileName: String?
    public var condensedDuration: Double?
    public var passages: [CondensedPassage]

    public var originalSHA256: String?
    public var condensedSHA256: String?
    public var timestamp: TimestampInfo?
    public var timestampFileName: String?
    public var timestampError: String?

    public var location: LocationRecord?
    public var device: DeviceRecord
    public var processingError: String?

    public init(
        id: UUID = UUID(),
        startedAt: Date,
        timeZoneID: String = TimeZone.current.identifier,
        sampleRate: Double,
        bitRate: Int,
        sensitivity: Sensitivity,
        margins: MarginLength,
        cleaning: CleaningLevel,
        markers: Bool,
        device: DeviceRecord
    ) {
        self.id = id
        title = ""
        notes = ""
        self.startedAt = startedAt
        endedAt = nil
        self.timeZoneID = timeZoneID
        status = .recording
        recovered = false
        self.sampleRate = sampleRate
        self.bitRate = bitRate
        originalFileName = "original.aac"
        originalDuration = 0
        anchors = [TimeAnchor(frame: 0, date: startedAt)]
        pauses = []
        analysisSource = nil
        analysisComplete = false
        self.sensitivity = sensitivity
        self.margins = margins
        segments = []
        self.cleaning = cleaning
        self.markers = markers
        cleaningEngine = nil
        condensedFileName = nil
        condensedDuration = nil
        passages = []
        originalSHA256 = nil
        condensedSHA256 = nil
        timestamp = nil
        timestampFileName = nil
        timestampError = nil
        location = nil
        self.device = device
        processingError = nil
    }

    public var parameters: SegmentationParameters {
        SegmentationParameters(sensitivity: sensitivity, margins: margins)
    }

    public var voiceDuration: Double {
        VoiceSegmenter.totalDuration(of: segments)
    }

    public var timeZone: TimeZone {
        TimeZone(identifier: timeZoneID) ?? .current
    }

    /// Heure réelle d'un instant de l'original (en tenant compte des pauses).
    public func date(atOriginalTime seconds: Double) -> Date {
        guard sampleRate > 0 else { return startedAt.addingTimeInterval(seconds) }
        let frame = Int64(seconds * sampleRate)
        let anchor = anchors.last { $0.frame <= frame } ?? anchors.first ?? TimeAnchor(frame: 0, date: startedAt)
        return anchor.date.addingTimeInterval(Double(frame - anchor.frame) / sampleRate)
    }

    /// Titre affiché : celui donné par l'utilisateur, sinon la date.
    public var displayTitle: String {
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? TemoinFormat.dayAndTime(startedAt, timeZone: timeZone) : trimmed
    }
}

/// Mise en forme en français.
public enum TemoinFormat {
    public static let locale = Locale(identifier: "fr_FR")

    private static func formatter(_ format: String, timeZone: TimeZone) -> DateFormatter {
        let formatter = DateFormatter()
        formatter.locale = locale
        formatter.timeZone = timeZone
        formatter.dateFormat = format
        return formatter
    }

    /// « mar. 3 déc. 2026 · 08:32 »
    public static func dayAndTime(_ date: Date, timeZone: TimeZone = .current) -> String {
        formatter("EEE d MMM yyyy '·' HH:mm", timeZone: timeZone).string(from: date)
    }

    /// « mardi 3 décembre 2026 »
    public static func longDay(_ date: Date, timeZone: TimeZone = .current) -> String {
        formatter("EEEE d MMMM yyyy", timeZone: timeZone).string(from: date)
    }

    /// « 08:32:05 »
    public static func clock(_ date: Date, timeZone: TimeZone = .current) -> String {
        formatter("HH:mm:ss", timeZone: timeZone).string(from: date)
    }

    /// « 03/12/2026 08:32:05 (UTC+01:00) »
    public static func full(_ date: Date, timeZone: TimeZone = .current) -> String {
        formatter("dd/MM/yyyy HH:mm:ss '(UTC'xxx')'", timeZone: timeZone).string(from: date)
    }

    /// « 2026-12-03_08h32 » pour les noms de fichiers.
    public static func fileStamp(_ date: Date, timeZone: TimeZone = .current) -> String {
        formatter("yyyy-MM-dd_HH'h'mm", timeZone: timeZone).string(from: date)
    }

    /// « 1 h 05 min », « 12 min 30 s », « 45 s »
    public static func duration(_ seconds: Double) -> String {
        let total = Int(max(0, seconds).rounded())
        let hours = total / 3600
        let minutes = (total % 3600) / 60
        let secs = total % 60
        if hours > 0 { return String(format: "%d h %02d min", hours, minutes) }
        if minutes > 0 { return secs == 0 ? "\(minutes) min" : "\(minutes) min \(secs) s" }
        return "\(secs) s"
    }

    /// « 1:05:12 » ou « 05:12 »
    public static func timer(_ seconds: Double) -> String {
        let total = Int(max(0, seconds))
        let hours = total / 3600
        let minutes = (total % 3600) / 60
        let secs = total % 60
        return hours > 0 ? String(format: "%d:%02d:%02d", hours, minutes, secs) : String(format: "%02d:%02d", minutes, secs)
    }

    /// « 28,4 Mo »
    public static func size(_ bytes: Int64) -> String {
        let formatter = ByteCountFormatter()
        formatter.allowedUnits = [.useKB, .useMB, .useGB]
        formatter.countStyle = .file
        return formatter.string(fromByteCount: bytes)
    }
}
