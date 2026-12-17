import Foundation
import Observation

struct PassAccount: Decodable {
    struct Gift: Decodable, Identifiable {
        let code: String
        let expiresAt: TimeInterval?
        var id: String { code }
        var end: Date? { expiresAt.map { Date(timeIntervalSince1970: $0) } }
    }

    let code: String
    let owner: Bool
    let active: Bool
    let expiresAt: TimeInterval?
    let gifts: [Gift]?

    var end: Date? { expiresAt.map { Date(timeIntervalSince1970: $0) } }
    func valid(at date: Date) -> Bool { active && (end.map { $0 > date } ?? true) }

    static func normalize(_ value: String) -> String {
        value.uppercased().filter { !$0.isWhitespace && $0 != "-" }
    }

    static func display(_ code: String) -> String {
        code.enumerated().map { index, char in
            (index > 0 && index % 4 == 0 ? " " : "") + String(char)
        }.joined()
    }
}

/// Les codes sont de simples identifiants. Le serveur vérifie le rôle à chaque modification.
/// Aucune liste ni aucun rôle n'est conservé sur disque ou repris après un changement de session.
@Observable
@MainActor
final class PassAccess {
    @ObservationIgnored weak var account: AccountService?
    private var session: UUID?
    private var status: PassAccount?
    private var deadline: Date?
    private(set) var unavailable = false
    private(set) var saving = false
    @ObservationIgnored private var revision = 0

    var current: PassAccount? {
        guard let account, account.isSignedIn, account.sessionID == session,
              let deadline, deadline > Date() else { return nil }
        return status
    }

    var checked: Bool { account?.isSignedIn != true || current != nil }
    var hasGift: Bool { current?.valid(at: Date()) == true }
    var isOwner: Bool { hasGift && current?.owner == true }
    var nextCheck: Date? {
        guard let deadline else { return nil }
        if let end = status?.end, status?.active == true { return min(deadline, end) }
        return deadline
    }

    func clearExpired() {
        guard let nextCheck, Date() >= nextCheck else { return }
        status = nil
        deadline = nil
    }

    func refresh() async {
        guard let account, account.isSignedIn else {
            revision &+= 1
            status = nil
            deadline = nil
            session = nil
            unavailable = false
            return
        }
        guard !saving else { return }
        revision &+= 1
        let request = revision
        let id = account.sessionID
        if session != id {
            status = nil
            deadline = nil
            unavailable = false
        }
        do {
            let result: PassAccount = try await account.send("GET", "v1/pass")
            guard account.sessionID == id, revision == request, !Task.isCancelled else { return }
            accept(result, session: id)
        } catch {
            guard account.sessionID == id, revision == request, !Task.isCancelled else { return }
            if case AccountService.AccountError.unauthorized = error {
                status = nil
                deadline = nil
            }
            unavailable = true
        }
    }

    private func accept(_ result: PassAccount, session id: UUID) {
        session = id
        status = result
        // Une courte panne ne coupe pas le bilan en cours. Aucun accès hors ligne permanent.
        deadline = Date().addingTimeInterval(300)
        unavailable = false
    }

    /// Une durée nulle offre un accès à vie. L'absence de durée demande le retrait du cadeau.
    func update(code: String, days: Int?, session id: UUID) async throws {
        guard let account, account.sessionID == id, isOwner, !saving else {
            throw AccountService.AccountError.unauthorized
        }
        struct Change: Encodable {
            let code: String
            let days: Int?
        }
        saving = true
        revision &+= 1
        defer { saving = false }
        let path = days == nil ? "v1/pass/revoke" : "v1/pass/gift"
        let result: PassAccount = try await account.send("POST", path, body: Change(code: code, days: days))
        guard account.sessionID == id, result.owner else { throw CancellationError() }
        accept(result, session: id)
    }
}
