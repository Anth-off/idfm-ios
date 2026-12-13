import CryptoKit
import Foundation

/// Les voix naturelles, en ligne : le serveur de l'app fait dire la phrase par une voix de synthèse réaliste et renvoie
/// un MP3, gardé sur l'iPhone (une phrase déjà dite ne repart jamais). Seuls partent le texte de l'annonce, sa langue,
/// le ton (normal ou fun) et la voix choisie : ni compte, ni position, ni identifiant de l'iPhone. Les annonces
/// prévisibles d'un trajet sont préparées au départ, pour les avoir sous terre ; une phrase qui n'arrive pas à temps
/// (pas de réseau, serveur muet) est dite par la voix de l'iPhone.
actor NaturalVoiceClient {
    /// Les deux voix proposées (le serveur choisit la meilleure voix de chaque genre).
    enum Voice: String, CaseIterable, Sendable {
        case femme, homme
    }

    /// Une phrase à dire, telle que le serveur la reçoit.
    struct Request: Hashable, Sendable, Encodable {
        let text: String
        /// « fr », « en », « es », « de » ou « it ».
        let lang: String
        /// « normal » ou « fun » (français fun : le ton qui chambre).
        let style: String
        let voice: String

        init(text: String, lang: String, style: String, voice: Voice) {
            self.text = text
            self.lang = lang
            self.style = style
            self.voice = voice.rawValue
        }

        /// Le nom du fichier gardé sur l'iPhone.
        var key: String {
            let digest = SHA256.hash(data: Data("\(voice)|\(style)|\(lang)|\(text)".utf8))
            return digest.map { String(format: "%02x", $0) }.joined()
        }
    }

    let baseURL: URL
    let directory: URL
    private let token: String?
    private let session: URLSession
    private var pending: [String: Task<URL?, Never>] = [:]
    /// Le serveur a dit non (voix pas configurées, budget du jour atteint, trop de demandes) : plus rien avant cette heure.
    private var pausedUntil: Date?

    /// Au plus 80 Mo de phrases gardées (environ 2 000) ; au-delà, les moins récemment dites partent.
    static let maxBytes = 80 * 1024 * 1024

    init(baseURL: URL, token: String?, session: URLSession = .shared) {
        self.baseURL = baseURL
        self.token = token?.isEmpty == true ? nil : token
        self.session = session
        let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        directory = caches.appendingPathComponent("voix", isDirectory: true)
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let directory = directory
        Task.detached(priority: .background) { Self.trim(directory) }
    }

    /// Le fichier de cette phrase s'il est déjà sur l'iPhone.
    nonisolated func cachedFile(for request: Request) -> URL? {
        let file = directory.appendingPathComponent(request.key + ".mp3")
        return FileManager.default.fileExists(atPath: file.path) ? file : nil
    }

    /// Le serveur propose-t-il les voix naturelles (nil : pas de réponse, réseau absent) ?
    func status() async -> Bool? {
        var request = URLRequest(url: baseURL.appendingPathComponent("v1/voice"), timeoutInterval: 8)
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        if let token { request.setValue(token, forHTTPHeaderField: "X-Ligne-Token") }
        guard let (data, response) = try? await session.data(for: request),
              (response as? HTTPURLResponse)?.statusCode == 200 else { return nil }
        struct Body: Decodable { let enabled: Bool }
        guard let enabled = (try? JSONDecoder().decode(Body.self, from: data))?.enabled else { return nil }
        if enabled { pausedUntil = nil }
        return enabled
    }

    /// Le MP3 de cette phrase : déjà là, ou demandé au serveur. Nil s'il n'est pas arrivé à temps (il arrivera quand
    /// même, pour la prochaine fois) ou si le serveur ne peut pas.
    func audio(for request: Request, waitingAtMost timeout: Duration) async -> URL? {
        if let file = cachedFile(for: request) {
            Self.touch(file)
            return file
        }
        guard !isPaused else { return nil }
        let pendingFile = download(request)
        // La première réponse gagne : le fichier, la fin de l'attente ou l'annonce coupée. Le téléchargement, lui,
        // continue (la phrase sera prête la prochaine fois).
        let answer = FirstAnswer()
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                answer.wait(continuation)
                Task.detached { answer.give(await pendingFile.value) }
                Task.detached {
                    try? await Task.sleep(for: timeout)
                    answer.give(nil)
                }
            }
        } onCancel: {
            answer.give(nil)
        }
    }

    /// Prépare ces phrases, trois à la fois, dans l'ordre (la première section du trajet d'abord). S'arrête si la
    /// tâche est annulée (trajet changé) ou si le serveur refuse.
    func prepare(_ requests: [Request]) async {
        let missing = requests.filter { cachedFile(for: $0) == nil }
        var start = 0
        while start < missing.count, !Task.isCancelled, !isPaused {
            let batch = missing[start..<min(start + 3, missing.count)].map { download($0) }
            await withTaskGroup(of: Void.self) { group in
                for pendingFile in batch {
                    group.addTask { _ = await pendingFile.value }
                }
            }
            start += 3
        }
    }

    private var isPaused: Bool {
        guard let pausedUntil else { return false }
        return pausedUntil > Date()
    }

    /// Une seule demande à la fois pour une même phrase.
    private func download(_ request: Request) -> Task<URL?, Never> {
        if let task = pending[request.key] { return task }
        let task = Task { await self.fetch(request) }
        pending[request.key] = task
        return task
    }

    private func fetch(_ request: Request) async -> URL? {
        defer { pending[request.key] = nil }
        guard !isPaused, let body = try? JSONEncoder().encode(request) else { return nil }
        var http = URLRequest(url: baseURL.appendingPathComponent("v1/voice"), timeoutInterval: 25)
        http.httpMethod = "POST"
        http.setValue("application/json", forHTTPHeaderField: "Content-Type")
        http.setValue("audio/mpeg", forHTTPHeaderField: "Accept")
        if let token { http.setValue(token, forHTTPHeaderField: "X-Ligne-Token") }
        http.httpBody = body
        guard let (data, response) = try? await session.data(for: http),
              let reply = response as? HTTPURLResponse else { return nil }
        guard reply.statusCode == 200, data.count > 64 else {
            pause(after: reply)
            return nil
        }
        let file = directory.appendingPathComponent(request.key + ".mp3")
        do {
            try data.write(to: file, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
            return file
        } catch {
            return nil
        }
    }

    /// Refus du serveur : on le laisse tranquille un moment (la voix de l'iPhone parle en attendant).
    private func pause(after response: HTTPURLResponse) {
        let seconds: TimeInterval
        switch response.statusCode {
        case 401, 403: seconds = 3600
        case 429: seconds = 60
        case 503: seconds = response.value(forHTTPHeaderField: "Retry-After").flatMap(TimeInterval.init) ?? 300
        default: return
        }
        pausedUntil = Date().addingTimeInterval(min(max(seconds, 30), 3600))
    }

    /// La première réponse d'une course entre plusieurs tâches ; les suivantes sont ignorées.
    private final class FirstAnswer: @unchecked Sendable {
        private let lock = NSLock()
        private var continuation: CheckedContinuation<URL?, Never>?
        private var answer: URL??

        func wait(_ continuation: CheckedContinuation<URL?, Never>) {
            lock.lock()
            if let answer {
                lock.unlock()
                continuation.resume(returning: answer)
                return
            }
            self.continuation = continuation
            lock.unlock()
        }

        func give(_ url: URL?) {
            lock.lock()
            guard answer == nil else {
                lock.unlock()
                return
            }
            answer = .some(url)
            let continuation = self.continuation
            self.continuation = nil
            lock.unlock()
            continuation?.resume(returning: url)
        }
    }

    /// Une phrase dite : elle redevient récente (les plus anciennes partent en premier).
    private static func touch(_ file: URL) {
        try? FileManager.default.setAttributes([.modificationDate: Date()], ofItemAtPath: file.path)
    }

    /// Les phrases pas dites depuis 90 jours partent ; au-delà de `maxBytes`, les moins récentes aussi.
    private static func trim(_ directory: URL) {
        let keys: Set<URLResourceKey> = [.contentModificationDateKey, .fileSizeKey]
        guard let files = try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: Array(keys)) else { return }
        let old = Date().addingTimeInterval(-90 * 86_400)
        var kept: [(file: URL, date: Date, size: Int)] = []
        for file in files {
            let values = try? file.resourceValues(forKeys: keys)
            let date = values?.contentModificationDate ?? .distantPast
            if date < old || file.pathExtension != "mp3" {
                try? FileManager.default.removeItem(at: file)
            } else {
                kept.append((file, date, values?.fileSize ?? 0))
            }
        }
        var total = kept.reduce(0) { $0 + $1.size }
        guard total > maxBytes else { return }
        for entry in kept.sorted(by: { $0.date < $1.date }) where total > maxBytes * 3 / 4 {
            try? FileManager.default.removeItem(at: entry.file)
            total -= entry.size
        }
    }
}
