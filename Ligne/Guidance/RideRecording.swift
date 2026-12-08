#if OUTILS || DEBUG
import CoreLocation
import CoreMotion
import Foundation
import LigneCore
import Observation
import UIKit

// Enregistreur de trajets : seulement dans la version de test (TestFlight, drapeau OUTILS) et en développement.
//
// Pendant un trajet guidé, le voyageur lance l'enregistrement et note ce qui se passe vraiment (« à quai », « départ »,
// « arrêt en pleine voie »…). L'app garde tout : capteurs bruts (accéléromètre, gyroscope, magnétomètre à 50 Hz,
// baromètre, podomètre, activité), positions données par iOS, cap, état de l'app, et ce que croit le guidage. De quoi
// mesurer ses erreurs et régler la localisation sur de vrais trajets.
//
// Format (texte, une ligne par mesure, t en secondes depuis le début) :
//   h {json}                         en-tête : appareil, réglages du voyageur, trajet guidé (lignes, arrêts, tracé)
//   m t ax ay az rx ry rz [mx my mz] 50 Hz : accélération sans la gravité (g), rotation (rad/s), magnétomètre brut (µT)
//   o t gx gy gz roll pitch yaw      5 Hz : gravité (g) et attitude (rad)
//   p t hPa altitude                 baromètre : pression et altitude relative (m)
//   g t lat lon précision vitesse précision-vitesse cap précision-cap altitude précision-verticale [étage]
//   c t cap-magnétique cap-vrai précision x y z
//   s t pas distance cadence étages-montés étages-descendus   (-1 : inconnu)
//   a t activités confiance          activités : s immobile, w marche, r course, a véhicule, c vélo, u inconnue
//   l t {json}                       repère du voyageur (vérité terrain)
//   e t {json}                       ce que croit l'app (une fois par seconde, ou à chaque changement)
//   j t texte                        journal du guidage
//   u t texte                        état de l'app (arrière-plan, écran verrouillé, mémoire…)
//   b t horloge batterie état économie thermique   toutes les minutes
// Le texte est découpé en tranches de 5 minutes, compressées (DEFLATE brut, RFC 1951) dès qu'elles sont fermées, puis
// envoyées au serveur sous le compte du voyageur.

// MARK: - Fichiers

enum RecordingFiles {
    /// « 0007 » : le nom d'une tranche.
    static func name(_ part: Int) -> String {
        let digits = String(part)
        return String(repeating: "0", count: max(0, 4 - digits.count)) + digits
    }

    /// Compresse une tranche (DEFLATE brut) puis efface le texte. Vrai si la tranche compressée existe.
    @discardableResult
    static func compress(_ text: URL) -> Bool {
        let target = text.deletingPathExtension().appendingPathExtension("z")
        guard let data = try? Data(contentsOf: text) else {
            return FileManager.default.fileExists(atPath: target.path)
        }
        if data.isEmpty {
            try? FileManager.default.removeItem(at: text)
            return false
        }
        guard let packed = try? (data as NSData).compressed(using: .zlib) as Data else { return false }
        do {
            try packed.write(to: target, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
            try FileManager.default.removeItem(at: text)
            return true
        } catch {
            return false
        }
    }

    private static func parts(in folder: URL, ext: String) -> [(part: Int, url: URL)] {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []
        return names.compactMap { name -> (part: Int, url: URL)? in
            guard name.hasSuffix(".\(ext)"), name.count == 5 + ext.count, let part = Int(name.prefix(4)) else { return nil }
            return (part, folder.appendingPathComponent(name))
        }
        .sorted { $0.part < $1.part }
    }

    /// Les tranches compressées qui attendent d'être envoyées, dans l'ordre.
    static func pending(in folder: URL) -> [(part: Int, url: URL)] { parts(in: folder, ext: "z") }

    /// Les tranches restées en texte (app fermée par iOS pendant un enregistrement).
    static func leftovers(in folder: URL) -> [(part: Int, url: URL)] { parts(in: folder, ext: "txt") }

    /// La taille des tranches en attente (octets).
    static func pendingBytes(in folder: URL) -> Int {
        pending(in: folder).reduce(0) { sum, item in
            sum + ((try? item.url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0)
        }
    }
}

enum RecordingJSON {
    /// Une ligne JSON (clés triées), ou nil si l'objet n'est pas du JSON valable.
    static func string(_ object: [String: Any]) -> String? {
        guard JSONSerialization.isValidJSONObject(object),
              let data = try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys, .withoutEscapingSlashes]) else { return nil }
        return String(data: data, encoding: .utf8)
    }

    /// Un nombre arrondi, ou null s'il est inconnu (nil, infini).
    static func number(_ value: Double?, _ digits: Int = 3) -> Any {
        guard let value, value.isFinite else { return NSNull() }
        let scale = pow(10, Double(digits))
        return (value * scale).rounded() / scale
    }

    static func stop(_ stop: StopTime) -> [String: Any] {
        var item: [String: Any] = ["id": stop.id, "nom": stop.name]
        if let c = stop.coordinate {
            item["lat"] = number(c.latitude, 6)
            item["lon"] = number(c.longitude, 6)
        }
        return item
    }
}

// MARK: - Écriture

/// Les lignes d'un enregistrement, écrites sur une file à part : les capteurs y passent à 50 Hz sans gêner l'app.
/// Sûr depuis n'importe quel fil ; ne fait rien hors enregistrement.
final class RecordingSink: @unchecked Sendable {
    static let shared = RecordingSink()
    /// Une tranche toutes les 5 minutes (moins d'un demi-mégaoctet une fois compressée).
    static let partDuration: TimeInterval = 300

    private let queue = DispatchQueue(label: "ligne.enregistrement", qos: .utility)
    private let lock = NSLock()
    private var active = false

    // Sur `queue` seulement.
    private var folder: URL?
    private var handle: FileHandle?
    private var part = 0
    private var partStart: TimeInterval = 0
    /// Horloge des capteurs (secondes depuis le démarrage de l'iPhone) et heure au début de l'enregistrement.
    private var origin: TimeInterval = 0
    private var originDate = Date()
    private var buffer = ""
    private var bytes = 0
    private var motionCount = 0
    private var onPart: (@Sendable (Int) -> Void)?

    /// Vrai pendant un enregistrement (lu par les files des capteurs).
    var isActive: Bool {
        lock.lock()
        defer { lock.unlock() }
        return active
    }

    private static func clock() -> TimeInterval { ProcessInfo.processInfo.systemUptime }

    private static func f(_ value: Double, _ digits: Int) -> String {
        value.isFinite ? String(format: "%.\(digits)f", value) : "-"
    }

    /// `origin` : `ProcessInfo.systemUptime` au début ; `onPart` reçoit le numéro de chaque tranche fermée et compressée.
    func start(folder: URL, origin: TimeInterval, originDate: Date, header: String, onPart: @escaping @Sendable (Int) -> Void) {
        lock.lock()
        active = true
        lock.unlock()
        queue.async {
            self.folder = folder
            self.origin = origin
            self.originDate = originDate
            self.part = 0
            self.partStart = 0
            self.bytes = 0
            self.motionCount = 0
            self.buffer = ""
            self.onPart = onPart
            self.openPart()
            self.append("h " + header)
            self.flush()
        }
    }

    /// Fin : la dernière tranche est compressée ; `done` reçoit le nombre de tranches et d'octets écrits (non compressés).
    func stop(done: @escaping @Sendable (_ parts: Int, _ bytes: Int) -> Void) {
        lock.lock()
        active = false
        lock.unlock()
        queue.async {
            guard self.folder != nil else {
                done(0, 0)
                return
            }
            self.closePart(notify: false)
            let parts = self.part + 1
            let bytes = self.bytes
            self.folder = nil
            self.onPart = nil
            done(parts, bytes)
        }
    }

    /// Toutes les 10 secondes : les lignes en attente sont écrites, la tranche change au bout de 5 minutes.
    func tick(stats: @escaping @Sendable (_ bytes: Int) -> Void) {
        queue.async {
            guard self.folder != nil else { return }
            self.rotateIfNeeded()
            self.flush()
            stats(self.bytes + self.buffer.utf8.count)
        }
    }

    // MARK: Mesures

    func motion(_ motion: CMDeviceMotion, magnetometer: CMMagnetometerData?) {
        guard isActive else { return }
        let a = motion.userAcceleration, r = motion.rotationRate, g = motion.gravity
        let roll = motion.attitude.roll, pitch = motion.attitude.pitch, yaw = motion.attitude.yaw
        let stamp = motion.timestamp
        let field = magnetometer?.magneticField
        queue.async {
            guard self.folder != nil else { return }
            let t = stamp - self.origin
            var line = "m \(Self.f(t, 3)) \(Self.f(a.x, 4)) \(Self.f(a.y, 4)) \(Self.f(a.z, 4)) \(Self.f(r.x, 4)) \(Self.f(r.y, 4)) \(Self.f(r.z, 4))"
            if let field { line += " \(Self.f(field.x, 2)) \(Self.f(field.y, 2)) \(Self.f(field.z, 2))" }
            self.append(line)
            self.motionCount += 1
            if self.motionCount % 10 == 1 {
                self.append("o \(Self.f(t, 3)) \(Self.f(g.x, 4)) \(Self.f(g.y, 4)) \(Self.f(g.z, 4)) \(Self.f(roll, 4)) \(Self.f(pitch, 4)) \(Self.f(yaw, 4))")
            }
        }
    }

    func pressure(_ data: CMAltitudeData) {
        guard isActive else { return }
        let stamp = data.timestamp
        let hPa = data.pressure.doubleValue * 10
        let altitude = data.relativeAltitude.doubleValue
        queue.async {
            guard self.folder != nil else { return }
            self.append("p \(Self.f(stamp - self.origin, 3)) \(Self.f(hPa, 3)) \(Self.f(altitude, 2))")
        }
    }

    func steps(_ data: CMPedometerData) {
        guard isActive else { return }
        let end = data.endDate
        let steps = data.numberOfSteps.intValue
        let distance = data.distance?.doubleValue ?? -1
        let cadence = data.currentCadence?.doubleValue ?? -1
        let up = data.floorsAscended?.intValue ?? -1
        let down = data.floorsDescended?.intValue ?? -1
        queue.async {
            guard self.folder != nil else { return }
            let t = end.timeIntervalSince(self.originDate)
            self.append("s \(Self.f(t, 3)) \(steps) \(Self.f(distance, 1)) \(Self.f(cadence, 2)) \(up) \(down)")
        }
    }

    func activity(_ activity: CMMotionActivity) {
        guard isActive else { return }
        var kinds = ""
        if activity.stationary { kinds += "s" }
        if activity.walking { kinds += "w" }
        if activity.running { kinds += "r" }
        if activity.automotive { kinds += "a" }
        if activity.cycling { kinds += "c" }
        if activity.unknown { kinds += "u" }
        if kinds.isEmpty { kinds = "-" }
        let confidence = activity.confidence.rawValue
        let stamp = activity.timestamp
        queue.async {
            guard self.folder != nil else { return }
            self.append("a \(Self.f(stamp - self.origin, 3)) \(kinds) \(confidence)")
        }
    }

    func locations(_ locations: [CLLocation]) {
        guard isActive, !locations.isEmpty else { return }
        let fixes = locations.map { l in
            (date: l.timestamp, lat: l.coordinate.latitude, lon: l.coordinate.longitude, h: l.horizontalAccuracy,
             speed: l.speed, speedAcc: l.speedAccuracy, course: l.course, courseAcc: l.courseAccuracy,
             alt: l.altitude, v: l.verticalAccuracy, floor: l.floor?.level)
        }
        queue.async {
            guard self.folder != nil else { return }
            for x in fixes {
                var line = "g \(Self.f(x.date.timeIntervalSince(self.originDate), 3)) \(Self.f(x.lat, 7)) \(Self.f(x.lon, 7)) \(Self.f(x.h, 1)) \(Self.f(x.speed, 2)) \(Self.f(x.speedAcc, 2)) \(Self.f(x.course, 1)) \(Self.f(x.courseAcc, 1)) \(Self.f(x.alt, 1)) \(Self.f(x.v, 1))"
                if let floor = x.floor { line += " \(floor)" }
                self.append(line)
            }
        }
    }

    func heading(_ heading: CLHeading) {
        guard isActive else { return }
        let date = heading.timestamp
        let values = [heading.magneticHeading, heading.trueHeading, heading.headingAccuracy, heading.x, heading.y, heading.z]
        queue.async {
            guard self.folder != nil else { return }
            let t = date.timeIntervalSince(self.originDate)
            self.append("c \(Self.f(t, 3)) " + values.map { Self.f($0, 2) }.joined(separator: " "))
        }
    }

    /// Repère du voyageur (`l`) ou état de l'app (`e`).
    func json(_ kind: String, _ payload: [String: Any]) {
        guard isActive, let text = RecordingJSON.string(payload) else { return }
        let now = Self.clock()
        queue.async {
            guard self.folder != nil else { return }
            self.append("\(kind) \(Self.f(now - self.origin, 3)) \(text)")
        }
    }

    /// Une ligne du journal du guidage (`j`) ou un changement d'état de l'app (`u`).
    func text(_ kind: String, _ text: String) {
        guard isActive else { return }
        let now = Self.clock()
        let clean = text.replacingOccurrences(of: "\n", with: " ")
        queue.async {
            guard self.folder != nil else { return }
            self.append("\(kind) \(Self.f(now - self.origin, 3)) \(clean)")
        }
    }

    func journal(_ text: String) { self.text("j", text) }

    func app(_ text: String) { self.text("u", text) }

    func battery(level: Double, state: String, lowPower: Bool, thermal: String) {
        guard isActive else { return }
        let now = Self.clock()
        let wall = Date()
        queue.async {
            guard self.folder != nil else { return }
            // L'horloge murale à côté de celle des capteurs : on voit si elles dérivent l'une de l'autre.
            self.append("b \(Self.f(now - self.origin, 3)) \(Self.f(wall.timeIntervalSince(self.originDate), 3)) \(Self.f(level, 2)) \(state) \(lowPower ? 1 : 0) \(thermal)")
        }
    }

    // MARK: Tranches (sur `queue`)

    private func append(_ line: String) {
        guard folder != nil else { return }
        rotateIfNeeded()
        buffer += line
        buffer += "\n"
        if buffer.utf8.count >= 32_768 { flush() }
    }

    private func flush() {
        guard !buffer.isEmpty else { return }
        let data = Data(buffer.utf8)
        buffer = ""
        bytes += data.count
        try? handle?.write(contentsOf: data)
    }

    private func rotateIfNeeded() {
        let now = Self.clock() - origin
        guard now - partStart >= Self.partDuration else { return }
        closePart(notify: true)
        part += 1
        partStart = now
        openPart()
    }

    private func textURL(_ part: Int) -> URL? {
        folder?.appendingPathComponent(RecordingFiles.name(part) + ".txt")
    }

    private func openPart() {
        guard let url = textURL(part) else { return }
        if !FileManager.default.fileExists(atPath: url.path) {
            FileManager.default.createFile(atPath: url.path, contents: nil,
                                           attributes: [.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication])
        }
        handle = try? FileHandle(forWritingTo: url)
        _ = try? handle?.seekToEnd()
    }

    private func closePart(notify: Bool) {
        flush()
        try? handle?.close()
        handle = nil
        guard let url = textURL(part) else { return }
        let compressed = RecordingFiles.compress(url)
        if notify && compressed {
            let closed = part
            onPart?(closed)
        }
    }
}

// MARK: - Enregistrements gardés et envoi

/// Ce que l'app sait d'un enregistrement (`info.json` dans son dossier).
struct RecordingInfo: Codable, Identifiable, Equatable {
    var id: String
    var startedAt: Date
    var endedAt: Date?
    var title: String
    /// Tranches écrites (la dernière peut être vide, donc absente).
    var parts: Int
    /// Tranches reçues par le serveur.
    var sent: [Int]
    var sentBytes: Int
    var labels: Int
    /// Octets écrits avant compression.
    var rawBytes: Int
    var endReason: String?

    init(id: String, startedAt: Date, title: String) {
        self.id = id
        self.startedAt = startedAt
        self.endedAt = nil
        self.title = title
        self.parts = 0
        self.sent = []
        self.sentBytes = 0
        self.labels = 0
        self.rawBytes = 0
        self.endReason = nil
    }
}

/// Les enregistrements de l'iPhone, et leur envoi au serveur (sous le compte connecté) : chaque tranche part dès
/// qu'elle est fermée, et n'est effacée de l'iPhone qu'une fois reçue.
@MainActor
@Observable
final class RecordingStore {
    static let shared = RecordingStore()

    private(set) var recordings: [RecordingInfo] = []
    /// Tranches en attente d'envoi, par enregistrement.
    private(set) var pendingParts: [String: Int] = [:]
    private(set) var pendingBytes: [String: Int] = [:]
    private(set) var isUploading = false
    /// Le souci du dernier envoi (pas connecté, plus de place, pas de réseau) ; nil si tout est parti.
    private(set) var problem: String?
    @ObservationIgnored private var host: String?
    @ObservationIgnored private var appToken: String?
    @ObservationIgnored private var uploadAgain = false

    static var root: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Enregistrements", isDirectory: true)
    }

    static func folder(_ id: String) -> URL { root.appendingPathComponent(id, isDirectory: true) }

    private static func manifestURL(_ id: String) -> URL { folder(id).appendingPathComponent("info.json") }

    private static let encoder: JSONEncoder = {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        return encoder
    }()

    private static let decoder: JSONDecoder = {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }()

    /// Au lancement : le serveur, puis les tranches restées en texte (app fermée pendant un enregistrement) sont
    /// compressées et envoyées.
    func configure(host: String?, appToken: String?) {
        self.host = host
        self.appToken = appToken
        reload()
        recoverLeftovers()
    }

    func reload() {
        let ids = (try? FileManager.default.contentsOfDirectory(atPath: Self.root.path)) ?? []
        recordings = ids.compactMap { id in
            guard let data = try? Data(contentsOf: Self.manifestURL(id)) else { return nil }
            return try? Self.decoder.decode(RecordingInfo.self, from: data)
        }
        .sorted { $0.startedAt > $1.startedAt }
        refreshPending()
    }

    private func refreshPending() {
        var parts: [String: Int] = [:]
        var bytes: [String: Int] = [:]
        for info in recordings {
            let folder = Self.folder(info.id)
            parts[info.id] = RecordingFiles.pending(in: folder).count
            bytes[info.id] = RecordingFiles.pendingBytes(in: folder)
        }
        pendingParts = parts
        pendingBytes = bytes
    }

    private func save(_ info: RecordingInfo) {
        guard let data = try? Self.encoder.encode(info) else { return }
        try? data.write(to: Self.manifestURL(info.id), options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
    }

    private func update(_ id: String, _ change: (inout RecordingInfo) -> Void) {
        guard let index = recordings.firstIndex(where: { $0.id == id }) else { return }
        change(&recordings[index])
        save(recordings[index])
    }

    func add(_ info: RecordingInfo) {
        recordings.insert(info, at: 0)
        save(info)
    }

    /// Une tranche fermée pendant l'enregistrement : elle part tout de suite.
    func partClosed(id: String, part: Int) {
        update(id) { $0.parts = max($0.parts, part + 1) }
        refreshPending()
        upload()
    }

    func finish(id: String, parts: Int, rawBytes: Int, labels: Int, reason: String) {
        update(id) { info in
            info.parts = max(info.parts, parts)
            info.rawBytes = rawBytes
            info.labels = labels
            info.endedAt = Date()
            info.endReason = reason
        }
        refreshPending()
        upload()
    }

    private func recoverLeftovers() {
        let active = RideRecorder.shared.recordingID
        let stale = recordings.filter { $0.id != active && ($0.endedAt == nil || !RecordingFiles.leftovers(in: Self.folder($0.id)).isEmpty) }
        guard !stale.isEmpty else {
            upload()
            return
        }
        let folders = stale.map { (id: $0.id, folder: Self.folder($0.id), startedAt: $0.startedAt) }
        Task.detached(priority: .utility) {
            var recovered: [(id: String, parts: Int, endedAt: Date)] = []
            for item in folders {
                var last = item.startedAt
                var highest = -1
                for text in RecordingFiles.leftovers(in: item.folder) {
                    if let date = (try? text.url.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate {
                        last = max(last, date)
                    }
                    if RecordingFiles.compress(text.url) { highest = max(highest, text.part) }
                }
                recovered.append((id: item.id, parts: highest + 1, endedAt: last))
            }
            await RecordingStore.shared.recovered(recovered)
        }
    }

    private func recovered(_ items: [(id: String, parts: Int, endedAt: Date)]) {
        for item in items {
            update(item.id) { info in
                info.parts = max(info.parts, item.parts)
                if info.endedAt == nil {
                    info.endedAt = item.endedAt
                    info.endReason = "app fermée pendant l'enregistrement"
                }
            }
        }
        refreshPending()
        upload()
    }

    /// Envoie tout ce qui attend (une seule fois à la fois ; un appel pendant l'envoi le relance à la fin).
    func upload() {
        guard !isUploading else {
            uploadAgain = true
            return
        }
        Task { await uploadAll() }
    }

    private func makeRequest(_ method: String, path: String, query: [URLQueryItem]) -> URLRequest? {
        guard let host, var components = URLComponents(string: "https://\(host)/\(path)") else {
            problem = "Serveur non configuré dans cette version."
            return nil
        }
        guard let token = AccountService.sessionToken else {
            problem = "Connectez-vous (Réglages › Compte) : les enregistrements partiront tout seuls."
            return nil
        }
        components.queryItems = query
        guard let url = components.url else { return nil }
        var request = URLRequest(url: url, timeoutInterval: 60)
        request.httpMethod = method
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        if let appToken { request.setValue(appToken, forHTTPHeaderField: "X-Ligne-Token") }
        return request
    }

    private func uploadAll() async {
        guard !isUploading else { return }
        isUploading = true
        uploadAgain = false
        // Le temps de finir l'envoi si l'app passe en arrière-plan.
        let background = BackgroundTask.begin("Envoi des enregistrements")
        defer {
            background.end()
            isUploading = false
            refreshPending()
            if uploadAgain { upload() }
        }
        // Les plus anciens d'abord.
        for info in recordings.reversed() {
            for item in RecordingFiles.pending(in: Self.folder(info.id)) {
                guard let body = try? Data(contentsOf: item.url) else { continue }
                guard var request = makeRequest("POST", path: "v1/recordings",
                                                query: [URLQueryItem(name: "id", value: info.id), URLQueryItem(name: "part", value: String(item.part))])
                else { return }
                request.setValue("application/octet-stream", forHTTPHeaderField: "Content-Type")
                do {
                    let (_, response) = try await URLSession.shared.upload(for: request, from: body)
                    let status = (response as? HTTPURLResponse)?.statusCode ?? 0
                    switch status {
                    case 200..<300:
                        try? FileManager.default.removeItem(at: item.url)
                        update(info.id) { saved in
                            if !saved.sent.contains(item.part) {
                                saved.sent.append(item.part)
                                saved.sentBytes += body.count
                            }
                        }
                    case 401:
                        problem = "Session expirée : reconnectez-vous (Réglages › Compte)."
                        return
                    case 507:
                        problem = "Plus de place sur le serveur : effacez d'anciens enregistrements."
                        return
                    case 429:
                        problem = "Trop d'envois d'un coup : nouvel essai à la prochaine tranche."
                        return
                    default:
                        problem = "Le serveur a refusé une tranche (code \(status)) : nouvel essai plus tard."
                        return
                    }
                } catch {
                    problem = "Pas de réseau : l'envoi reprendra tout seul."
                    return
                }
            }
        }
        problem = nil
    }

    /// Efface un enregistrement de l'iPhone et du serveur. Faux s'il n'a pas pu être effacé du serveur.
    func delete(_ info: RecordingInfo) async -> Bool {
        guard info.id != RideRecorder.shared.recordingID else { return false }
        if !info.sent.isEmpty {
            guard let request = makeRequest("DELETE", path: "v1/recordings", query: [URLQueryItem(name: "id", value: info.id)]) else { return false }
            do {
                let (_, response) = try await URLSession.shared.data(for: request)
                let status = (response as? HTTPURLResponse)?.statusCode ?? 0
                guard (200..<300).contains(status) else {
                    problem = status == 401 ? "Session expirée : reconnectez-vous pour l'effacer du serveur."
                        : "Le serveur n'a pas pu l'effacer (code \(status)) : réessayez."
                    return false
                }
            } catch {
                problem = "Pas de réseau : réessayez pour l'effacer aussi du serveur."
                return false
            }
        }
        try? FileManager.default.removeItem(at: Self.folder(info.id))
        recordings.removeAll { $0.id == info.id }
        refreshPending()
        return true
    }
}

// MARK: - Enregistrement en cours

/// L'enregistrement en cours : réglages du voyageur, vérité terrain (où est vraiment la rame) et repères.
@MainActor
@Observable
final class RideRecorder {
    static let shared = RideRecorder()

    enum Car: String, CaseIterable, Identifiable, Codable {
        case tete, milieu, queue, inconnue
        var id: String { rawValue }
        var title: String {
            switch self {
            case .tete: return "Tête"
            case .milieu: return "Milieu"
            case .queue: return "Queue"
            case .inconnue: return "?"
            }
        }
    }

    enum Spot: String, CaseIterable, Identifiable, Codable {
        case portes, milieu, bout
        var id: String { rawValue }
        var title: String {
            switch self {
            case .portes: return "Près des portes"
            case .milieu: return "Entre deux portes"
            case .bout: return "Au bout de la voiture"
            }
        }
    }

    enum Phone: String, CaseIterable, Identifiable, Codable {
        case main
        case pochePantalon = "poche-pantalon"
        case pocheVeste = "poche-veste"
        case sac
        case pose
        var id: String { rawValue }
        var title: String {
            switch self {
            case .main: return "En main"
            case .pochePantalon: return "Poche de pantalon"
            case .pocheVeste: return "Poche de veste"
            case .sac: return "Dans un sac"
            case .pose: return "Posé (siège, tablette)"
            }
        }
    }

    enum Posture: String, CaseIterable, Identifiable, Codable {
        case debout, assis
        var id: String { rawValue }
        var title: String { self == .debout ? "Debout" : "Assis" }
    }

    struct Setup: Codable, Equatable {
        var car: Car = .milieu
        var spot: Spot = .portes
        var phone: Phone = .main
        var posture: Posture = .debout
        var note = ""

        var json: [String: Any] {
            ["voiture": car.rawValue, "place": spot.rawValue, "telephone": phone.rawValue, "posture": posture.rawValue, "note": note]
        }
    }

    /// Où est vraiment le voyageur (ce qu'il a dit en dernier).
    enum Ground: String, CaseIterable, Identifiable {
        /// Sur le quai, la rame pas encore là (ou descendu pour une correspondance).
        case quai
        /// À bord, rame à quai.
        case aQuai = "a-quai"
        /// À bord, rame en marche.
        case enMarche = "en-marche"
        /// À bord, rame arrêtée entre deux gares.
        case arretVoie = "arret-voie"
        /// Descendu de la rame.
        case descendu
        var id: String { rawValue }
        var title: String {
            switch self {
            case .quai: return "J'attends sur le quai"
            case .aQuai: return "À bord, la rame est à quai"
            case .enMarche: return "À bord, la rame roule"
            case .arretVoie: return "À bord, arrêt en pleine voie"
            case .descendu: return "Descendu"
            }
        }
    }

    /// Les mots des boutons selon le mode : un RER est « à quai » en gare, un métro à quai en station, un tram « à la
    /// station », un bus « à l'arrêt » (il peut aussi passer un arrêt sans s'arrêter), une cabine du câble « en station ».
    struct Words {
        private enum Kind { case rail, metro, tram, bus, cable }
        private let kind: Kind

        init(_ mode: TransitMode?) {
            switch mode ?? .other {
            case .rer, .train: kind = .rail
            // Orlyval, CDGVAL : des stations et des rames, comme le métro.
            case .metro, .other: kind = .metro
            case .tram: kind = .tram
            case .bus: kind = .bus
            case .cable: kind = .cable
            }
        }

        /// « À quai », « À la station », « À l'arrêt », « En station ».
        var docked: String {
            switch kind {
            case .rail, .metro: return "À quai"
            case .tram: return "À la station"
            case .bus: return "À l'arrêt"
            case .cable: return "En station"
            }
        }

        /// « gare », « station », « arrêt ».
        var stop: String {
            switch kind {
            case .rail: return "gare"
            case .metro, .tram, .cable: return "station"
            case .bus: return "arrêt"
            }
        }

        /// « la rame », « le tram », « le bus », « la cabine ».
        var vehicle: String {
            switch kind {
            case .rail, .metro: return "la rame"
            case .tram: return "le tram"
            case .bus: return "le bus"
            case .cable: return "la cabine"
            }
        }

        private var moving: String { kind == .cable ? "avance" : "roule" }
        private var onTrack: Bool { kind == .rail || kind == .metro }

        var stopTitle: String { Self.capitalized(stop) }
        var lastStop: String { kind == .bus ? "Dernier arrêt passé" : "Dernière \(stop) quittée" }
        var otherStop: String { "Autre \(stop)…" }
        var corrected: String { kind == .bus ? "Arrêt corrigé" : "\(stopTitle) corrigée" }
        var inside: String { "Dans \(vehicle)" }

        /// Arrêt entre deux arrêts : en pleine voie (rame), au feu (tram), au feu ou dans un bouchon (bus).
        var stoppedBetween: String {
            switch kind {
            case .rail, .metro: return "Arrêt en pleine voie"
            case .tram: return "Arrêt au feu"
            case .bus: return "Feu ou bouchon"
            case .cable: return "Arrêt en ligne"
            }
        }

        /// Voiture et place dans le véhicule (pas pour une cabine du câble).
        var hasCars: Bool { kind != .cable }
        /// Le bus passe les arrêts où personne n'attend ni ne descend.
        var skipsStops: Bool { kind == .bus }

        var carTitle: String { kind == .bus ? "Où dans le bus" : "Voiture" }
        var carHint: String {
            switch kind {
            case .bus: return "Avant : près du conducteur. Bus articulé : l'arrière commence après le soufflet."
            case .cable: return ""
            default: return "Voiture de tête : celle du conducteur, à l'avant dans le sens de la marche."
            }
        }

        func title(_ ground: Ground) -> String {
            switch ground {
            case .quai: return onTrack ? "J'attends sur le quai" : "J'attends \(docked.lowercased())"
            case .aQuai: return "À bord, \(vehicle) est \(docked.lowercased())"
            case .enMarche: return "À bord, \(vehicle) \(moving)"
            case .arretVoie: return onTrack ? "À bord, arrêt en pleine voie" : "À bord, arrêt entre deux \(stop)s"
            case .descendu: return "Descendu"
            }
        }

        func title(_ car: Car) -> String {
            guard kind == .bus else { return car.title }
            switch car {
            case .tete: return "Avant"
            case .milieu: return "Milieu"
            case .queue: return "Arrière"
            case .inconnue: return "?"
            }
        }

        func title(_ spot: Spot) -> String {
            guard kind == .bus, spot == .bout else { return spot.title }
            return "Tout au fond ou tout devant"
        }

        func title(_ mistake: Mistake) -> String {
            switch mistake {
            case .enRetard: return "\(Self.capitalized(vehicle)) est plus loin que l'app"
            case .enAvance: return "L'app est en avance sur \(vehicle)"
            case .fauxQuai: return "L'app dit \(docked.lowercased()), on \(moving)"
            case .fauxDepart: return "L'app dit qu'on \(moving), on est \(docked.lowercased())"
            case .mauvaiseGare: return kind == .bus ? "Mauvais arrêt affiché" : "Mauvaise \(stop) affichée"
            case .carte, .autre: return mistake.title
            }
        }

        private static func capitalized(_ text: String) -> String {
            text.prefix(1).uppercased() + text.dropFirst()
        }
    }

    /// « L'app se trompe » : ce qui ne va pas.
    enum Mistake: String, CaseIterable, Identifiable {
        case enRetard = "en-retard"
        case enAvance = "en-avance"
        case fauxQuai = "faux-quai"
        case fauxDepart = "faux-depart"
        case mauvaiseGare = "mauvaise-gare"
        case carte
        case autre
        var id: String { rawValue }
        var title: String {
            switch self {
            case .enRetard: return "La rame est plus loin que l'app"
            case .enAvance: return "L'app est en avance sur la rame"
            case .fauxQuai: return "L'app dit à quai, on roule"
            case .fauxDepart: return "L'app dit qu'on roule, on est à quai"
            case .mauvaiseGare: return "Mauvaise gare affichée"
            case .carte: return "Position fausse sur la carte"
            case .autre: return "Autre souci"
            }
        }
    }

    private(set) var isRecording = false
    private(set) var recordingID: String?
    private(set) var startedAt: Date?
    private(set) var setup = Setup()
    private(set) var ground: Ground = .quai
    /// Section (du trajet guidé) et dernière gare de la vérité terrain.
    private(set) var legID: String?
    private(set) var station: StopTime?
    private(set) var labelCount = 0
    private(set) var lastLabel: String?
    private(set) var lastLabelAt: Date?
    /// Octets écrits (non compressés), pour l'affichage.
    private(set) var rawBytes = 0
    /// Le guidage croit le trajet fini : l'enregistrement s'arrêtera tout seul 10 minutes après.
    private(set) var appArrivedAt: Date?

    private struct Snapshot {
        let ground: Ground
        let legID: String?
        let station: StopTime?
        let index: Int
        let at: Date
    }

    @ObservationIgnored private var undoSnapshot: Snapshot?
    @ObservationIgnored private weak var session: GuidanceSession?
    @ObservationIgnored private weak var motion: MotionService?
    @ObservationIgnored private var observers: [NSObjectProtocol] = []
    @ObservationIgnored private var ticker: Task<Void, Never>?
    @ObservationIgnored private var arrivalTimer: Task<Void, Never>?
    @ObservationIgnored private var sensorRelease: (@MainActor () -> Void)?
    @ObservationIgnored private var stateKey = ""
    @ObservationIgnored private var stateAt: TimeInterval = 0
    private let activityManager = CMMotionActivityManager()
    private let activityQueue: OperationQueue = {
        let queue = OperationQueue()
        queue.name = "ligne.enregistrement.activite"
        queue.maxConcurrentOperationCount = 1
        return queue
    }()

    /// « Annuler » reste possible 15 secondes après un repère.
    static let undoDelay: TimeInterval = 15
    /// Après l'arrivée annoncée par l'app, l'enregistrement (et donc la localisation) continue au plus 10 minutes.
    static let arrivalHold: TimeInterval = 600

    nonisolated static let setupKey = "enregistrement.reglages"

    /// Les derniers réglages choisis, repris au prochain enregistrement.
    nonisolated static var defaultSetup: Setup {
        guard let data = UserDefaults.standard.data(forKey: setupKey),
              var setup = try? JSONDecoder().decode(Setup.self, from: data) else { return Setup() }
        setup.note = ""
        return setup
    }

    // MARK: Début et fin

    func start(session: GuidanceSession, setup: Setup, ground: Ground, leg: Leg?, station: StopTime?) {
        guard !isRecording else { return }
        let id = UUID().uuidString.lowercased()
        let folder = RecordingStore.folder(id)
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        } catch {
            return
        }
        let now = Date()
        let origin = ProcessInfo.processInfo.systemUptime
        self.session = session
        self.motion = session.motion
        self.recordingID = id
        self.startedAt = now
        self.setup = setup
        self.ground = ground
        self.legID = leg?.id
        self.station = station
        self.labelCount = 0
        self.lastLabel = nil
        self.lastLabelAt = nil
        self.rawBytes = 0
        self.appArrivedAt = nil
        self.undoSnapshot = nil
        self.stateKey = ""
        self.isRecording = true
        if let data = try? JSONEncoder().encode(setup) { UserDefaults.standard.set(data, forKey: Self.setupKey) }

        RecordingStore.shared.add(RecordingInfo(id: id, startedAt: now, title: Self.title(session.journey, leg: leg)))
        let headerText = RecordingJSON.string(makeHeader(id: id, at: now, session: session)) ?? "{}"
        RecordingSink.shared.start(folder: folder, origin: origin, originDate: now, header: headerText) { part in
            Task { @MainActor in RecordingStore.shared.partClosed(id: id, part: part) }
        }
        session.motion.setRecording(true)
        startActivity()
        observeApp()
        startTicker()
        writeBattery()
        RecordingSink.shared.app(UIApplication.shared.applicationState == .active ? "active" : "arriere-plan")
        label("debut", station: station, leg: leg, extra: ["setup": setup.json])
        TripJournal.shared.log("enregistrement du trajet démarré")
    }

    /// Fin de l'enregistrement : la dernière tranche est compressée puis tout part au serveur.
    func stop(reason: String) {
        guard isRecording, let id = recordingID else { return }
        label("fin", extra: ["raison": reason])
        TripJournal.shared.log("enregistrement du trajet terminé (\(reason))")
        isRecording = false
        motion?.setRecording(false)
        activityManager.stopActivityUpdates()
        for observer in observers { NotificationCenter.default.removeObserver(observer) }
        observers.removeAll()
        ticker?.cancel()
        ticker = nil
        arrivalTimer?.cancel()
        arrivalTimer = nil
        UIDevice.current.isBatteryMonitoringEnabled = false
        let labels = labelCount
        RecordingSink.shared.stop { parts, bytes in
            Task { @MainActor in
                RecordingStore.shared.finish(id: id, parts: parts, rawBytes: bytes, labels: labels, reason: reason)
            }
        }
        recordingID = nil
        session = nil
        motion = nil
        undoSnapshot = nil
        appArrivedAt = nil
        let release = sensorRelease
        sensorRelease = nil
        release?()
    }

    /// Le guidage s'arrête (trajet fermé, abandonné, app fermée) : l'enregistrement aussi.
    func guidanceEnded() {
        stop(reason: "fin du guidage")
    }

    /// L'app croit le trajet fini (peut-être trop tôt) : localisation et capteurs restent allumés jusqu'à la fin de
    /// l'enregistrement, 10 minutes au plus, pour noter la vraie arrivée. Vrai si l'enregistreur les garde ; `release`
    /// les arrête.
    func holdSensorsAtArrival(release: @escaping @MainActor () -> Void) -> Bool {
        guard isRecording else { return false }
        label("app-arrivee", undoable: false)
        appArrivedAt = Date()
        sensorRelease = release
        arrivalTimer?.cancel()
        arrivalTimer = Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(Self.arrivalHold * 1_000_000_000))
            guard !Task.isCancelled else { return }
            self?.stop(reason: "10 minutes après l'arrivée annoncée par l'app")
        }
        return true
    }

    // MARK: Repères (vérité terrain)

    /// « Je monte » : dans la rame, à quai.
    func boarded(leg: Leg?, at stop: StopTime?) {
        remember()
        if let leg { legID = leg.id }
        if let stop { station = stop }
        ground = .aQuai
        label("montee", station: station, leg: leg)
    }

    /// « Départ » : les portes sont fermées, la rame quitte la gare.
    func departed() {
        remember()
        ground = .enMarche
        label("depart", station: station)
    }

    /// « À quai » : la rame est arrêtée en gare (la suivante, ou celle choisie).
    func docked(at stop: StopTime?, leg: Leg? = nil) {
        remember()
        if let leg { legID = leg.id }
        if let stop { station = stop }
        ground = .aQuai
        label("quai", station: stop, leg: leg)
    }

    /// « Passé sans s'arrêter » : le bus passe un arrêt où personne n'attend (il devient la dernière gare passée).
    func passed(_ stop: StopTime?) {
        remember()
        if let stop { station = stop }
        ground = .enMarche
        label("passe", station: stop)
    }

    /// « Arrêt en pleine voie » (ou au feu, dans un bouchon) : le véhicule s'arrête entre deux arrêts.
    func stoppedOnTrack() {
        remember()
        ground = .arretVoie
        label("arret-voie", station: station)
    }

    /// « Repart » après un arrêt en pleine voie.
    func restarted() {
        remember()
        ground = .enMarche
        label("repart-voie", station: station)
    }

    /// « Je descends » : sur le quai de la gare actuelle.
    func alighted() {
        remember()
        ground = .descendu
        label("descente", station: station)
    }

    /// « Gare… » : la vraie gare, choisie dans la liste (gare sautée, oubli d'un repère).
    func pick(_ stop: StopTime, leg: Leg?) {
        if ground == .enMarche || ground == .arretVoie {
            docked(at: stop, leg: leg)
            return
        }
        remember()
        if let leg { legID = leg.id }
        station = stop
        label("gare", station: stop, leg: leg)
    }

    /// « L'app se trompe » : l'instant et la raison ; l'état de l'app y est joint.
    func mistake(_ mistake: Mistake) {
        label("erreur", undoable: false, extra: ["raison": mistake.rawValue])
    }

    /// « Changer de place » en cours de route.
    func changePlace(_ setup: Setup) {
        guard isRecording else { return }
        self.setup = setup
        if let data = try? JSONEncoder().encode(setup) { UserDefaults.standard.set(data, forKey: Self.setupKey) }
        label("place", undoable: false, extra: ["setup": setup.json])
    }

    /// « Annuler » est-il encore possible ?
    func canUndo(at date: Date) -> Bool {
        guard let undoSnapshot else { return false }
        return date.timeIntervalSince(undoSnapshot.at) < Self.undoDelay
    }

    /// Annule le dernier repère (moins de 15 secondes) : la vérité terrain revient à l'état d'avant.
    func undo() {
        guard isRecording, let snapshot = undoSnapshot, canUndo(at: Date()) else { return }
        undoSnapshot = nil
        ground = snapshot.ground
        legID = snapshot.legID
        station = snapshot.station
        label("annule", undoable: false, extra: ["annule": snapshot.index])
    }

    private func remember() {
        undoSnapshot = Snapshot(ground: ground, legID: legID, station: station, index: labelCount, at: Date())
    }

    private func label(_ kind: String, station: StopTime? = nil, leg: Leg? = nil, undoable: Bool = true, extra: [String: Any] = [:]) {
        guard isRecording else { return }
        var payload: [String: Any] = ["i": labelCount, "k": kind, "verite": ground.rawValue]
        if let station { payload["gare"] = RecordingJSON.stop(station) }
        // La dernière gare de la vérité terrain après ce repère (aussi pour « annule », « erreur »…).
        if let current = self.station { payload["gareVerite"] = current.id }
        let line = (leg ?? session.flatMap { currentLeg(in: $0.journey) })?.line
        if let line {
            payload["ligne"] = line.code
            payload["mode"] = line.mode.rawValue
        }
        if let session, let legID, let index = session.journey.legs.firstIndex(where: { $0.id == legID }) {
            payload["section"] = index
        }
        if let session { payload["app"] = session.recordingState() }
        for (key, value) in extra { payload[key] = value }
        if !undoable { undoSnapshot = nil }
        RecordingSink.shared.json("l", payload)
        labelCount += 1
        lastLabel = Self.labelText(kind, station: station, extra: extra, words: Words(line?.mode))
        lastLabelAt = Date()
    }

    private static func labelText(_ kind: String, station: StopTime?, extra: [String: Any], words: Words) -> String {
        let name = station.map { LigneFormat.shortName($0.name) }
        switch kind {
        case "debut": return "Enregistrement lancé"
        case "montee": return name.map { "Monté à \($0)" } ?? "Monté"
        case "depart": return name.map { "Départ de \($0)" } ?? "Départ"
        case "quai": return name.map { "\(words.docked) · \($0)" } ?? words.docked
        case "passe": return name.map { "Passé sans s'arrêter · \($0)" } ?? "Passé sans s'arrêter"
        case "arret-voie": return words.stoppedBetween
        case "repart-voie": return "Repart"
        case "descente": return name.map { "Descendu à \($0)" } ?? "Descendu"
        case "gare": return name.map { "\(words.corrected) : \($0)" } ?? words.corrected
        case "erreur":
            let reason = (extra["raison"] as? String).flatMap(Mistake.init(rawValue:))
            return reason.map { "Noté : \(words.title($0).lowercased())" } ?? "Erreur notée"
        case "place": return "Nouvelle place notée"
        case "annule": return "Dernier repère annulé"
        case "app-arrivee": return "L'app annonce l'arrivée"
        default: return kind
        }
    }

    // MARK: Ce que croit l'app

    /// Appelé à chaque calcul du guidage (5 fois par seconde) : écrit l'état une fois par seconde, ou dès qu'il change.
    func noteState(key: String, build: () -> [String: Any]) {
        guard isRecording else { return }
        let now = ProcessInfo.processInfo.systemUptime
        guard key != stateKey || now - stateAt >= 1 else { return }
        stateKey = key
        stateAt = now
        RecordingSink.shared.json("e", build())
    }

    // MARK: Gares de la vérité terrain

    /// La section suivie dans le trajet actuel (le trajet peut avoir été recalculé).
    func currentLeg(in journey: Journey) -> Leg? {
        if let legID, let leg = journey.legs.first(where: { $0.id == legID }) { return leg }
        if let station {
            if let leg = journey.transitLegs.first(where: { $0.stops.contains { $0.id == station.id } }) { return leg }
            if let leg = journey.transitLegs.first(where: { $0.stops.contains { $0.name == station.name } }) { return leg }
        }
        return journey.transitLegs.first
    }

    /// La prochaine gare après la dernière quittée (nil au terminus de la section).
    func nextStation(in journey: Journey) -> StopTime? {
        guard let leg = currentLeg(in: journey) else { return nil }
        guard let station,
              let index = leg.stops.firstIndex(where: { $0.id == station.id }) ?? leg.stops.firstIndex(where: { $0.name == station.name })
        else { return leg.stops.first }
        return index + 1 < leg.stops.count ? leg.stops[index + 1] : nil
    }

    /// La section d'après (correspondance), pour « Je monte » après une descente.
    func nextLeg(in journey: Journey) -> Leg? {
        let transit = journey.transitLegs
        guard let leg = currentLeg(in: journey), let index = transit.firstIndex(where: { $0.id == leg.id }) else { return transit.first }
        return index + 1 < transit.count ? transit[index + 1] : nil
    }

    // MARK: Contexte

    private static func title(_ journey: Journey, leg: Leg?) -> String {
        let lines = journey.transitLegs.compactMap(\.line)
        guard let first = (leg?.line ?? lines.first) else { return "Trajet" }
        let others = lines.filter { $0.code != first.code || $0.mode != first.mode }.map(\.displayName)
        let main = "\(first.displayName) dir. \(first.shortDirection)"
        return others.isEmpty ? main : ([main] + others).joined(separator: " + ")
    }

    private func makeHeader(id: String, at date: Date, session: GuidanceSession) -> [String: Any] {
        let formatter = ISO8601DateFormatter()
        formatter.timeZone = TimeZone.current
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        let legs: [[String: Any]] = session.journey.legs.map { leg in
            var item: [String: Any] = [
                "id": leg.id,
                "type": leg.kind.rawValue,
                "depart": leg.departure.timeIntervalSince(date).rounded(),
                "arrivee": leg.arrival.timeIntervalSince(date).rounded(),
                "tempsReel": leg.isRealtime,
            ]
            if let line = leg.line {
                item["ligne"] = ["id": line.id ?? "", "code": line.code, "mode": line.mode.rawValue, "nom": line.displayName,
                                 "direction": line.direction, "reseau": line.network ?? ""]
            }
            if let trip = leg.vehicleJourneyID { item["course"] = trip }
            item["arrets"] = leg.stops.map { stop -> [String: Any] in
                var value = RecordingJSON.stop(stop)
                value["arrivee"] = stop.arrival.timeIntervalSince(date).rounded()
                value["depart"] = stop.departure.timeIntervalSince(date).rounded()
                return value
            }
            item["trace"] = leg.path.map { [RecordingJSON.number($0.latitude, 6), RecordingJSON.number($0.longitude, 6)] }
            return item
        }
        var header: [String: Any] = [
            "v": 1,
            "id": id,
            "debut": formatter.string(from: date),
            "debutEpoch": RecordingJSON.number(date.timeIntervalSince1970, 3),
            "fuseau": TimeZone.current.identifier,
            "app": AppInfo.version,
            "appareil": Self.machine(),
            "ios": UIDevice.current.systemVersion,
            "setup": setup.json,
            "verite": ground.rawValue,
            // Les heures du trajet sont en secondes depuis le début de l'enregistrement.
            "trajet": legs,
            "capteurs": [
                "mouvement": session.motion.isAvailable,
                "magnetometre": session.motion.hasMagnetometer,
                "barometre": CMAltimeter.isRelativeAltitudeAvailable(),
                "podometre": CMPedometer.isStepCountingAvailable(),
                "activite": CMMotionActivityManager.isActivityAvailable() && CMMotionActivityManager.authorizationStatus() == .authorized,
            ],
            "format": "voir Ligne/Guidance/RideRecording.swift",
        ]
        if let station { header["gare"] = RecordingJSON.stop(station) }
        return header
    }

    private static func machine() -> String {
        var info = utsname()
        uname(&info)
        return withUnsafePointer(to: &info.machine) { pointer in
            pointer.withMemoryRebound(to: CChar.self, capacity: 1) { String(cString: $0) }
        }
    }

    // MARK: Capteurs en plus, app et batterie

    private func startActivity() {
        guard CMMotionActivityManager.isActivityAvailable(), CMMotionActivityManager.authorizationStatus() == .authorized else { return }
        activityManager.startActivityUpdates(to: activityQueue) { activity in
            guard let activity else { return }
            RecordingSink.shared.activity(activity)
        }
    }

    private func observeApp() {
        let events: [(Notification.Name, String)] = [
            (UIApplication.didBecomeActiveNotification, "active"),
            (UIApplication.willResignActiveNotification, "inactive"),
            (UIApplication.didEnterBackgroundNotification, "arriere-plan"),
            (UIApplication.willEnterForegroundNotification, "premier-plan"),
            (UIApplication.protectedDataWillBecomeUnavailableNotification, "verrouille"),
            (UIApplication.protectedDataDidBecomeAvailableNotification, "deverrouille"),
            (UIApplication.didReceiveMemoryWarningNotification, "memoire"),
            (ProcessInfo.thermalStateDidChangeNotification, "thermique"),
            (Notification.Name.NSProcessInfoPowerStateDidChange, "economie-energie"),
        ]
        for (name, text) in events {
            let observer = NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { _ in
                RecordingSink.shared.app(text)
            }
            observers.append(observer)
        }
    }

    private func startTicker() {
        ticker?.cancel()
        ticker = Task { [weak self] in
            var count = 0
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 10_000_000_000)
                guard !Task.isCancelled, let self, self.isRecording else { return }
                count += 1
                RecordingSink.shared.tick { bytes in
                    Task { @MainActor in RideRecorder.shared.showBytes(bytes) }
                }
                if count % 6 == 0 { self.writeBattery() }
            }
        }
    }

    private func showBytes(_ bytes: Int) {
        if isRecording { rawBytes = bytes }
    }

    private func writeBattery() {
        let device = UIDevice.current
        device.isBatteryMonitoringEnabled = true
        let state: String
        switch device.batteryState {
        case .charging: state = "charge"
        case .full: state = "pleine"
        case .unplugged: state = "batterie"
        default: state = "inconnu"
        }
        let thermal: String
        switch ProcessInfo.processInfo.thermalState {
        case .nominal: thermal = "normal"
        case .fair: thermal = "tiede"
        case .serious: thermal = "chaud"
        case .critical: thermal = "critique"
        @unknown default: thermal = "inconnu"
        }
        RecordingSink.shared.battery(level: Double(device.batteryLevel), state: state,
                                     lowPower: ProcessInfo.processInfo.isLowPowerModeEnabled, thermal: thermal)
    }
}
#endif
