#if DEBUG
import Foundation
import VoiceCore

/// Captures d'écran de la CI : l'app est lancée sur le simulateur avec `-TemoinDemo <écran>`
/// (onboarding, home, recording, detail, settings, guide, legal).
/// Rien de tout cela n'est compilé dans l'app envoyée sur TestFlight.
enum DemoContent {
    static let screen: String? = {
        let arguments = ProcessInfo.processInfo.arguments
        guard let index = arguments.firstIndex(of: "-TemoinDemo"), arguments.indices.contains(index + 1) else { return nil }
        return arguments[index + 1]
    }()

    static func sessions() -> [RecordingSession] {
        let device = DeviceRecord(model: "iPhone17,1", system: "iOS 26.1", appVersion: "1.0 (1)")
        let paris = "Europe/Paris"
        let now = Date()

        var meeting = RecordingSession(
            startedAt: now.addingTimeInterval(-3 * 3600),
            timeZoneID: paris,
            sampleRate: 48_000,
            bitRate: 64_000,
            sensitivity: .normal,
            margins: .normal,
            cleaning: .strong,
            markers: true,
            device: device
        )
        meeting.title = "Entretien avec le responsable"
        meeting.notes = "Bureau du responsable, porte fermée. Présents : le responsable d'équipe et moi."
        meeting.originalDuration = 2_710
        meeting.endedAt = meeting.startedAt.addingTimeInterval(2_710 + 140)
        meeting.pauses = [
            PauseEvent(
                start: meeting.startedAt.addingTimeInterval(800),
                end: meeting.startedAt.addingTimeInterval(940),
                reason: .interruption
            ),
        ]
        meeting.anchors.append(TimeAnchor(frame: Int64(800 * 48_000), date: meeting.startedAt.addingTimeInterval(940)))
        meeting.status = .ready
        meeting.analysisSource = .live
        meeting.analysisComplete = true
        meeting.segments = [
            VoiceSegment(start: 12, end: 95, peak: 0.9),
            VoiceSegment(start: 410, end: 702, peak: 0.95),
            VoiceSegment(start: 1_240, end: 1_318, peak: 0.7),
            VoiceSegment(start: 2_050, end: 2_490, peak: 0.92),
        ]
        var cursor = 0.0
        var passages: [CondensedPassage] = []
        for segment in meeting.segments {
            if !passages.isEmpty { cursor += 0.62 }
            passages.append(CondensedPassage(
                originalStart: segment.start,
                originalEnd: segment.end,
                condensedStart: cursor,
                condensedEnd: cursor + segment.duration
            ))
            cursor += segment.duration
        }
        meeting.passages = passages
        meeting.condensedFileName = "voix.m4a"
        meeting.condensedDuration = cursor
        meeting.cleaningEngine = .appleIsolation
        meeting.originalSHA256 = "9f2c6a0e4b7d13c58e21f0a96d3b7c4e5f8a1b2c3d4e5f60718293a4b5c6d7e8"
        meeting.condensedSHA256 = "1c0b9a8f7e6d5c4b3a29180f7e6d5c4b3a2918f0e1d2c3b4a59687f6e5d4c3b2"
        meeting.timestamp = TimestampInfo(
            authority: .sectigo,
            time: meeting.endedAt!.addingTimeInterval(3),
            serialNumber: "65bb0abe87118ea329c45600ea3fa52f31f1c876",
            policy: "1.3.6.1.4.1.6449.2.1.1",
            digest: meeting.originalSHA256!
        )
        meeting.timestampFileName = "horodatage.tsr"

        var workshop = RecordingSession(
            startedAt: now.addingTimeInterval(-26 * 3600),
            timeZoneID: paris,
            sampleRate: 48_000,
            bitRate: 64_000,
            sensitivity: .normal,
            margins: .normal,
            cleaning: .strong,
            markers: true,
            device: device
        )
        workshop.originalDuration = 3 * 3600 + 420
        workshop.endedAt = workshop.startedAt.addingTimeInterval(workshop.originalDuration)
        workshop.status = .processing
        workshop.originalSHA256 = "ab12cd34ef56ab12cd34ef56ab12cd34ef56ab12cd34ef56ab12cd34ef56ab12"

        var quiet = RecordingSession(
            startedAt: now.addingTimeInterval(-4 * 86_400),
            timeZoneID: paris,
            sampleRate: 48_000,
            bitRate: 64_000,
            sensitivity: .normal,
            margins: .normal,
            cleaning: .light,
            markers: true,
            device: device
        )
        quiet.title = "Vestiaire"
        quiet.originalDuration = 640
        quiet.endedAt = quiet.startedAt.addingTimeInterval(640)
        quiet.status = .ready
        quiet.analysisComplete = true
        quiet.timestampError = "Pas de connexion Internet : l'horodatage sera demandé dès que possible."

        return [meeting, workshop, quiet]
    }
}
#endif
