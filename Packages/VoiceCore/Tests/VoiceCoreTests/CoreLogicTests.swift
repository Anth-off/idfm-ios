import Foundation
import XCTest
@testable import VoiceCore

final class SegmenterTests: XCTestCase {
    private func scores(_ values: [Float], hop: Double = 0.5, window: Double = 1.0) -> VoiceScores {
        var scores = VoiceScores(hop: hop, window: window)
        for (index, value) in values.enumerated() {
            scores.set(score: value, atStart: Double(index) * hop)
        }
        return scores
    }

    func testSilenceGivesNoSegment() {
        let result = VoiceSegmenter.segments(from: scores(Array(repeating: 0.05, count: 40)), totalDuration: 20, parameters: .standard)
        XCTAssertTrue(result.isEmpty)
    }

    func testVoiceIsPaddedAndClamped() {
        var values = [Float](repeating: 0, count: 40)
        values[10] = 0.9 // fenêtre [5 s, 6 s]
        let parameters = SegmentationParameters(threshold: 0.3, preRoll: 1, postRoll: 1.5, mergeGap: 3)
        let result = VoiceSegmenter.segments(from: scores(values), totalDuration: 20, parameters: parameters)
        XCTAssertEqual(result.count, 1)
        XCTAssertEqual(result[0].start, 4, accuracy: 0.001)
        XCTAssertEqual(result[0].end, 7.5, accuracy: 0.001)
        XCTAssertEqual(result[0].peak, 0.9, accuracy: 0.01)

        values[0] = 0.8
        values[39] = 0.8
        let edges = VoiceSegmenter.segments(from: scores(values), totalDuration: 20, parameters: parameters)
        XCTAssertEqual(edges.first?.start, 0)
        XCTAssertEqual(edges.last?.end ?? 0, 20, accuracy: 0.001)
    }

    func testCloseVoicesMergeAndDistantOnesDoNot() {
        var values = [Float](repeating: 0, count: 120)
        values[10] = 0.8 // 5 s
        values[14] = 0.8 // 7 s : écart de 1 s → même passage
        values[60] = 0.8 // 30 s : passage séparé
        let parameters = SegmentationParameters(threshold: 0.3, preRoll: 1, postRoll: 1, mergeGap: 3)
        let result = VoiceSegmenter.segments(from: scores(values), totalDuration: 60, parameters: parameters)
        XCTAssertEqual(result.count, 2)
        XCTAssertEqual(result[0].start, 4, accuracy: 0.001)
        XCTAssertEqual(result[0].end, 9, accuracy: 0.001)
        XCTAssertEqual(result[1].start, 29, accuracy: 0.001)
    }

    func testPaddingMergesOverlappingPassages() {
        var values = [Float](repeating: 0, count: 60)
        values[10] = 0.8 // [5, 6]
        values[19] = 0.8 // [9.5, 10.5] : écart de 3,5 s > mergeGap, mais les marges se touchent
        let parameters = SegmentationParameters(threshold: 0.3, preRoll: 2, postRoll: 2, mergeGap: 3)
        let result = VoiceSegmenter.segments(from: scores(values), totalDuration: 30, parameters: parameters)
        XCTAssertEqual(result.count, 1)
        XCTAssertEqual(result[0].start, 3, accuracy: 0.001)
        XCTAssertEqual(result[0].end, 12.5, accuracy: 0.001)
    }

    func testSensitivityChangesWhatIsKept() {
        var values = [Float](repeating: 0, count: 80)
        values[10] = 0.25 // voix faible
        values[50] = 0.9  // voix nette
        let low = VoiceSegmenter.segments(from: scores(values), totalDuration: 40, parameters: SegmentationParameters(sensitivity: .low, margins: .normal))
        let high = VoiceSegmenter.segments(from: scores(values), totalDuration: 40, parameters: SegmentationParameters(sensitivity: .high, margins: .normal))
        XCTAssertEqual(low.count, 1)
        XCTAssertEqual(high.count, 2)
    }

    func testScoresKeepStrongestAndRoundTrip() throws {
        var scores = VoiceScores(hop: 0.5, window: 1)
        scores.set(score: 0.2, atStart: 1.0)
        scores.set(score: 0.7, atStart: 1.01)
        scores.set(score: 2, atStart: 3)
        scores.set(score: .nan, atStart: 4)
        XCTAssertEqual(scores.values.count, 9)
        XCTAssertEqual(scores.score(at: 2), Float(VoiceScores.quantize(0.7)) / 255, accuracy: 0.001)
        XCTAssertEqual(scores.score(at: 6), 1)
        XCTAssertEqual(scores.score(at: 8), 0)
        XCTAssertEqual(scores.analyzedDuration, 5, accuracy: 0.001)

        let decoded = try VoiceScores(data: scores.encoded())
        XCTAssertEqual(decoded, scores)
        XCTAssertThrowsError(try VoiceScores(data: Data("abc".utf8)))
    }
}

final class TimestampTests: XCTestCase {
    func testRequestMatchesOpenSSL() {
        let request = RFC3161.request(digest: TimestampFixtures.digest, nonce: TimestampFixtures.nonce)
        XCTAssertEqual(request.hexString, TimestampFixtures.opensslRequest)
    }

    func testNonceIsPositiveAndEightBytes() {
        for _ in 0..<50 {
            let nonce = RFC3161.makeNonce()
            XCTAssertEqual(nonce.count, 8)
            XCTAssertTrue((1...0x7F).contains(nonce[0]))
        }
        let highBit = DER.integer([0x80, 0x01])
        XCTAssertEqual(highBit, [0x02, 0x03, 0x00, 0x80, 0x01])
    }

    func testParsesRealSectigoAndDigiCertTokens() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!

        let sectigo = try RFC3161.parse(response: TimestampFixtures.sectigo, digest: TimestampFixtures.digest, nonce: TimestampFixtures.nonce)
        XCTAssertEqual(sectigo.time, calendar.date(from: DateComponents(year: 2026, month: 12, day: 3, hour: 8, minute: 34, second: 3)))
        XCTAssertEqual(sectigo.serialNumber.hexString, "65bb0abe87118ea329c45600ea3fa52f31f1c876")
        XCTAssertEqual(sectigo.policy, "1.3.6.1.4.1.6449.2.1.1")

        let digicert = try RFC3161.parse(response: TimestampFixtures.digicert, digest: TimestampFixtures.digest, nonce: TimestampFixtures.nonce)
        XCTAssertEqual(digicert.time, calendar.date(from: DateComponents(year: 2026, month: 12, day: 3, hour: 8, minute: 33, second: 38)))
        XCTAssertEqual(digicert.policy, "2.16.840.1.114412.7.1")
    }

    func testRejectsTokenForAnotherFile() {
        var other = TimestampFixtures.digest
        other[0] ^= 0xFF
        XCTAssertThrowsError(try RFC3161.parse(response: TimestampFixtures.sectigo, digest: other, nonce: nil))
        XCTAssertThrowsError(try RFC3161.parse(response: TimestampFixtures.sectigo, digest: TimestampFixtures.digest, nonce: Data([1, 2, 3])))
        XCTAssertThrowsError(try RFC3161.parse(response: Data([0x30, 0x03, 0x02, 0x01]), digest: TimestampFixtures.digest, nonce: nil))
    }

    func testGeneralizedTimeWithFraction() {
        let date = DER.generalizedTime(Array("20261203083338.250Z".utf8))
        XCTAssertNotNil(date)
        XCTAssertEqual(date!.timeIntervalSince1970.truncatingRemainder(dividingBy: 1), 0.25, accuracy: 0.001)
        XCTAssertNil(DER.generalizedTime(Array("2026".utf8)))
    }

    func testHexRoundTrip() {
        let data = Data([0x00, 0x7F, 0xAB, 0xFF])
        XCTAssertEqual(data.hexString, "007fabff")
        XCTAssertEqual(Data(hexString: "007FABff"), data)
        XCTAssertNil(Data(hexString: "abc"))
        XCTAssertNil(Data(hexString: "zz"))
    }

    /// Vrai appel réseau, seulement si TEMOIN_NETWORK_TESTS=1 (CI).
    func testLiveTimestampWhenNetworkAllowed() async throws {
        guard ProcessInfo.processInfo.environment["TEMOIN_NETWORK_TESTS"] == "1" else {
            throw XCTSkip("Tests réseau désactivés")
        }
        let digest = FileHasher.sha256(Data("Témoin \(Date())".utf8))
        let (token, info) = try await TimestampClient(timeout: 30).timestamp(digest: digest)
        XCTAssertFalse(token.isEmpty)
        XCTAssertEqual(info.digest, digest.hexString)
        XCTAssertLessThan(abs(info.time.timeIntervalSinceNow), 300)
        print("Horodatage réel : \(info.authority.name) \(info.time) n° \(info.serialNumber)")
    }
}

final class SessionModelTests: XCTestCase {
    private func makeSession() -> RecordingSession {
        RecordingSession(
            startedAt: Date(timeIntervalSince1970: 1_800_000_000),
            timeZoneID: "Europe/Paris",
            sampleRate: 48_000,
            bitRate: 64_000,
            sensitivity: .normal,
            margins: .normal,
            cleaning: .strong,
            markers: true,
            device: DeviceRecord(model: "iPhone16,1", system: "iOS 26.1", appVersion: "1.0 (1)")
        )
    }

    func testWallClockFollowsAnchorsAcrossPauses() {
        var session = makeSession()
        let start = session.startedAt
        // 60 s enregistrées, pause de 10 min, puis reprise.
        session.anchors.append(TimeAnchor(frame: 60 * 48_000, date: start.addingTimeInterval(660)))
        XCTAssertEqual(session.date(atOriginalTime: 30), start.addingTimeInterval(30))
        XCTAssertEqual(session.date(atOriginalTime: 90), start.addingTimeInterval(690))
    }

    func testJSONRoundTrip() throws {
        var session = makeSession()
        session.title = "Réunion"
        session.segments = [VoiceSegment(start: 1, end: 3, peak: 0.8)]
        session.passages = [CondensedPassage(originalStart: 1, originalEnd: 3, condensedStart: 0, condensedEnd: 2)]
        session.timestamp = TimestampInfo(authority: .sectigo, time: Date(timeIntervalSince1970: 1_800_000_100), serialNumber: "ab", policy: "1.2", digest: "00")
        session.cleaningEngine = .appleIsolation
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let decoded = try decoder.decode(RecordingSession.self, from: encoder.encode(session))
        XCTAssertEqual(decoded, session)
        XCTAssertEqual(decoded.voiceDuration, 2)
        XCTAssertEqual(decoded.displayTitle, "Réunion")
    }

    func testFrenchFormatting() {
        XCTAssertEqual(TemoinFormat.duration(3_900), "1 h 05 min")
        XCTAssertEqual(TemoinFormat.duration(750), "12 min 30 s")
        XCTAssertEqual(TemoinFormat.duration(600), "10 min")
        XCTAssertEqual(TemoinFormat.duration(42), "42 s")
        XCTAssertEqual(TemoinFormat.timer(3_725), "1:02:05")
        XCTAssertEqual(TemoinFormat.timer(65), "01:05")
        let paris = TimeZone(identifier: "Europe/Paris")!
        let date = Date(timeIntervalSince1970: 1_796_283_120) // 3 déc. 2026, 08:32 à Paris
        XCTAssertEqual(TemoinFormat.clock(date, timeZone: paris), "08:32:00")
        XCTAssertEqual(TemoinFormat.fileStamp(date, timeZone: paris), "2026-12-03_08h32")
        XCTAssertTrue(TemoinFormat.full(date, timeZone: paris).hasPrefix("03/12/2026 08:32:00 (UTC+01:00)"))
        XCTAssertTrue(TemoinFormat.dayAndTime(date, timeZone: paris).contains("déc."))
    }
}
