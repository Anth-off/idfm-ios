import Foundation

/// Horodatage certifié RFC 3161 : un organisme tiers signe « cette empreinte SHA-256 existait à telle heure ».
/// Seule l'empreinte (64 caractères) quitte l'iPhone, jamais le son. Le jeton reçu (.tsr) se vérifie
/// par n'importe qui avec OpenSSL : `openssl ts -verify -data fichier -in fichier.tsr -CAfile cert.pem`.
public enum TimestampAuthority: String, Codable, CaseIterable, Sendable {
    case sectigo
    case digicert
    case freetsa

    public var url: URL {
        switch self {
        case .sectigo: return URL(string: "https://timestamp.sectigo.com")!
        case .digicert: return URL(string: "http://timestamp.digicert.com")!
        case .freetsa: return URL(string: "https://freetsa.org/tsr")!
        }
    }

    public var name: String {
        switch self {
        case .sectigo: return "Sectigo"
        case .digicert: return "DigiCert"
        case .freetsa: return "FreeTSA"
        }
    }
}

/// Ce que dit le jeton d'horodatage.
public struct TimestampInfo: Codable, Hashable, Sendable {
    public var authority: TimestampAuthority
    public var time: Date
    public var serialNumber: String
    public var policy: String?
    /// Empreinte SHA-256 horodatée (hexadécimal).
    public var digest: String

    public init(authority: TimestampAuthority, time: Date, serialNumber: String, policy: String?, digest: String) {
        self.authority = authority
        self.time = time
        self.serialNumber = serialNumber
        self.policy = policy
        self.digest = digest
    }
}

public enum RFC3161 {
    static let sha256Algorithm: [UInt8] = [0x30, 0x0D, 0x06, 0x09, 0x60, 0x86, 0x48, 0x01, 0x65, 0x03, 0x04, 0x02, 0x01, 0x05, 0x00]

    /// Requête TimeStampReq (DER) : version 1, empreinte SHA-256, nonce, certificat du signataire demandé.
    public static func request(digest: Data, nonce: Data) -> Data {
        let imprint = DER.sequence([sha256Algorithm, DER.tlv(0x04, [UInt8](digest))])
        return Data(DER.sequence([DER.integer([1]), imprint, DER.integer([UInt8](nonce)), DER.tlv(0x01, [0xFF])]))
    }

    /// Nonce aléatoire de 8 octets, positif.
    public static func makeNonce() -> Data {
        var bytes = (0..<8).map { _ in UInt8.random(in: 0...255) }
        bytes[0] = UInt8.random(in: 1...0x7F)
        return Data(bytes)
    }

    public struct Parsed: Equatable, Sendable {
        public var time: Date
        public var serialNumber: Data
        public var policy: String?
    }

    /// Lit la réponse et vérifie qu'elle porte bien sur notre empreinte (et notre nonce).
    public static func parse(response: Data, digest: Data, nonce: Data?) throws -> Parsed {
        let bytes = [UInt8](response)
        guard let top = try DER.parse(bytes[...]).first, top.tag == 0x30 else {
            throw VoiceCoreError.timestamp("Réponse d'horodatage illisible.")
        }
        let parts = try top.children()
        guard let statusInfo = parts.first, statusInfo.tag == 0x30,
              let statusNode = try statusInfo.children().first, statusNode.tag == 0x02 else {
            throw VoiceCoreError.timestamp("Réponse d'horodatage illisible.")
        }
        let status = statusNode.content.reduce(0) { $0 << 8 | Int($1) }
        guard status == 0 || status == 1 else {
            throw VoiceCoreError.timestamp("Horodatage refusé par le serveur (statut \(status)).")
        }
        guard parts.count > 1 else { throw VoiceCoreError.timestamp("Réponse sans jeton d'horodatage.") }

        // ContentInfo → [0] SignedData → encapContentInfo → [0] OCTET STRING (TSTInfo)
        let contentInfo = try parts[1].children()
        guard contentInfo.count > 1, contentInfo[1].tag == 0xA0,
              let signedData = try contentInfo[1].children().first, signedData.tag == 0x30 else {
            throw VoiceCoreError.timestamp("Jeton d'horodatage illisible.")
        }
        guard let encapsulated = try signedData.children().first(where: { $0.tag == 0x30 }) else {
            throw VoiceCoreError.timestamp("Jeton d'horodatage illisible.")
        }
        let encapsulatedParts = try encapsulated.children()
        guard encapsulatedParts.count > 1, encapsulatedParts[1].tag == 0xA0,
              let octets = try encapsulatedParts[1].children().first else {
            throw VoiceCoreError.timestamp("Jeton d'horodatage illisible.")
        }
        let tstBytes: [UInt8]
        if octets.tag == 0x04 {
            tstBytes = Array(octets.content)
        } else if octets.tag == 0x24 {
            tstBytes = try octets.children().flatMap { Array($0.content) }
        } else {
            throw VoiceCoreError.timestamp("Jeton d'horodatage illisible.")
        }
        guard let tstInfo = try DER.parse(tstBytes[...]).first, tstInfo.tag == 0x30 else {
            throw VoiceCoreError.timestamp("Jeton d'horodatage illisible.")
        }
        let fields = try tstInfo.children()
        guard fields.count >= 5, fields[1].tag == 0x06, fields[2].tag == 0x30, fields[3].tag == 0x02, fields[4].tag == 0x18 else {
            throw VoiceCoreError.timestamp("Jeton d'horodatage illisible.")
        }
        let imprint = try fields[2].children()
        guard imprint.count == 2, imprint[1].tag == 0x04, Array(imprint[1].content) == [UInt8](digest) else {
            throw VoiceCoreError.timestamp("Le jeton ne porte pas sur l'empreinte de ce fichier.")
        }
        if let nonce, let echoed = fields.dropFirst(5).first(where: { $0.tag == 0x02 }) {
            guard DER.trimmedInteger(Array(echoed.content)) == DER.trimmedInteger([UInt8](nonce)) else {
                throw VoiceCoreError.timestamp("Réponse d'horodatage inattendue (nonce).")
            }
        }
        guard let time = DER.generalizedTime(Array(fields[4].content)) else {
            throw VoiceCoreError.timestamp("Heure d'horodatage illisible.")
        }
        return Parsed(
            time: time,
            serialNumber: Data(DER.trimmedInteger(Array(fields[3].content))),
            policy: DER.objectIdentifier(Array(fields[1].content))
        )
    }
}

/// Demande un horodatage aux serveurs, l'un après l'autre jusqu'au premier qui répond.
public struct TimestampClient: Sendable {
    public var authorities: [TimestampAuthority]
    public var timeout: TimeInterval

    public init(authorities: [TimestampAuthority] = TimestampAuthority.allCases, timeout: TimeInterval = 20) {
        self.authorities = authorities
        self.timeout = timeout
    }

    public func timestamp(digest: Data) async throws -> (token: Data, info: TimestampInfo) {
        var lastError: Error = VoiceCoreError.timestamp("Aucun serveur d'horodatage n'a répondu.")
        for authority in authorities {
            do {
                return try await timestamp(digest: digest, authority: authority)
            } catch {
                lastError = error
            }
        }
        throw lastError
    }

    public func timestamp(digest: Data, authority: TimestampAuthority) async throws -> (token: Data, info: TimestampInfo) {
        let nonce = RFC3161.makeNonce()
        var request = URLRequest(url: authority.url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: timeout)
        request.httpMethod = "POST"
        request.setValue("application/timestamp-query", forHTTPHeaderField: "Content-Type")
        request.setValue("application/timestamp-reply", forHTTPHeaderField: "Accept")
        request.httpBody = RFC3161.request(digest: digest, nonce: nonce)
        let (data, response) = try await URLSession.shared.data(for: request)
        guard let http = response as? HTTPURLResponse, http.statusCode == 200 else {
            throw VoiceCoreError.timestamp("\(authority.name) n'a pas répondu correctement.")
        }
        let parsed = try RFC3161.parse(response: data, digest: digest, nonce: nonce)
        let info = TimestampInfo(
            authority: authority,
            time: parsed.time,
            serialNumber: parsed.serialNumber.hexString,
            policy: parsed.policy,
            digest: digest.hexString
        )
        return (data, info)
    }
}

// MARK: - DER minimal

struct DERNode {
    let tag: UInt8
    let content: ArraySlice<UInt8>

    var isConstructed: Bool { tag & 0x20 != 0 }

    func children() throws -> [DERNode] {
        guard isConstructed else { return [] }
        return try DER.parse(content)
    }
}

enum DER {
    static func parse(_ bytes: ArraySlice<UInt8>) throws -> [DERNode] {
        var nodes: [DERNode] = []
        var index = bytes.startIndex
        while index < bytes.endIndex {
            let tag = bytes[index]
            guard tag & 0x1F != 0x1F else { throw VoiceCoreError.invalidData("DER") }
            index += 1
            guard index < bytes.endIndex else { throw VoiceCoreError.invalidData("DER") }
            let first = bytes[index]
            index += 1
            var length = 0
            if first < 0x80 {
                length = Int(first)
            } else {
                let count = Int(first & 0x7F)
                guard count > 0, count <= 4, index + count <= bytes.endIndex else { throw VoiceCoreError.invalidData("DER") }
                for _ in 0..<count {
                    length = length << 8 | Int(bytes[index])
                    index += 1
                }
            }
            guard length >= 0, index + length <= bytes.endIndex else { throw VoiceCoreError.invalidData("DER") }
            nodes.append(DERNode(tag: tag, content: bytes[index..<(index + length)]))
            index += length
        }
        return nodes
    }

    static func length(_ count: Int) -> [UInt8] {
        if count < 0x80 { return [UInt8(count)] }
        var bytes: [UInt8] = []
        var value = count
        while value > 0 {
            bytes.insert(UInt8(value & 0xFF), at: 0)
            value >>= 8
        }
        return [0x80 | UInt8(bytes.count)] + bytes
    }

    static func tlv(_ tag: UInt8, _ content: [UInt8]) -> [UInt8] {
        [tag] + length(content.count) + content
    }

    static func sequence(_ parts: [[UInt8]]) -> [UInt8] {
        tlv(0x30, parts.flatMap { $0 })
    }

    /// Entier positif en encodage minimal.
    static func integer(_ bytes: [UInt8]) -> [UInt8] {
        var value = trimmedInteger(bytes)
        if value.isEmpty { value = [0] }
        if value[0] & 0x80 != 0 { value.insert(0, at: 0) }
        return tlv(0x02, value)
    }

    static func trimmedInteger(_ bytes: [UInt8]) -> [UInt8] {
        var value = bytes
        while value.count > 1, value[0] == 0 { value.removeFirst() }
        return value
    }

    static func objectIdentifier(_ bytes: [UInt8]) -> String? {
        guard let first = bytes.first else { return nil }
        var parts = [Int(first) / 40, Int(first) % 40]
        var value = 0
        for byte in bytes.dropFirst() {
            value = value << 7 | Int(byte & 0x7F)
            if byte & 0x80 == 0 {
                parts.append(value)
                value = 0
            }
        }
        return parts.map(String.init).joined(separator: ".")
    }

    /// « AAAAMMJJhhmmss[.fff]Z » → date UTC.
    static func generalizedTime(_ bytes: [UInt8]) -> Date? {
        guard let text = String(bytes: bytes, encoding: .ascii), text.hasSuffix("Z"), text.count >= 15 else { return nil }
        let characters = Array(text)
        func number(_ from: Int, _ count: Int) -> Int? { Int(String(characters[from..<(from + count)])) }
        guard let year = number(0, 4), let month = number(4, 2), let day = number(6, 2),
              let hour = number(8, 2), let minute = number(10, 2), let second = number(12, 2) else { return nil }
        var components = DateComponents()
        components.year = year
        components.month = month
        components.day = day
        components.hour = hour
        components.minute = minute
        components.second = second
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        guard var date = calendar.date(from: components) else { return nil }
        if characters.count > 15, characters[14] == "." {
            let digits = String(characters[15..<(characters.count - 1)])
            if let fraction = Double("0." + digits) { date += fraction }
        }
        return date
    }
}
