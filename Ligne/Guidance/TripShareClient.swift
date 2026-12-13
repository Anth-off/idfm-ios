import Foundation
import LigneCore

/// Publie l'état du trajet sur le relais pour la page web suivie par un proche.
struct TripShareClient: Sendable {
    struct Created: Equatable, Codable {
        let id: String
        let editKey: String
        let url: URL
    }

    let baseURL: URL
    let token: String?

    private struct CreatedResponse: Decodable {
        let id: String
        let editKey: String
        let url: String
    }

    private struct ErrorResponse: Decodable {
        let message: String?
    }

    func create(_ snapshot: TripShareSnapshot) async throws -> Created {
        var request = URLRequest(url: baseURL.appendingPathComponent("share"), timeoutInterval: 15)
        request.httpMethod = "POST"
        if let token { request.setValue(token, forHTTPHeaderField: "X-Ligne-Token") }
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try Self.encoder.encode(snapshot)
        let data = try await send(request, expecting: 201)
        let body = try JSONDecoder().decode(CreatedResponse.self, from: data)
        guard let url = URL(string: body.url) else { throw TransitError.decoding }
        return Created(id: body.id, editKey: body.editKey, url: url)
    }

    func update(_ share: Created, with snapshot: TripShareSnapshot) async throws {
        var request = URLRequest(url: baseURL.appendingPathComponent("share/\(share.id)"), timeoutInterval: 15)
        request.httpMethod = "PUT"
        request.setValue(share.editKey, forHTTPHeaderField: "X-Share-Key")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try Self.encoder.encode(snapshot)
        _ = try await send(request, expecting: 200)
    }

    func stop(_ share: Created) async throws {
        var request = URLRequest(url: baseURL.appendingPathComponent("share/\(share.id)"), timeoutInterval: 15)
        request.httpMethod = "DELETE"
        request.setValue(share.editKey, forHTTPHeaderField: "X-Share-Key")
        _ = try await send(request, expecting: 204)
    }

    private func send(_ request: URLRequest, expecting status: Int) async throws -> Data {
        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await URLSession.shared.data(for: request)
        } catch {
            throw TransitError.network
        }
        let code = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard code == status else {
            // Le relais s'explique en français : dans une autre langue, le message de l'app.
            let message = L10n.language == "fr" ? (try? JSONDecoder().decode(ErrorResponse.self, from: data))?.message : nil
            throw TransitError.server(message ?? String(localized: "Le partage a échoué (\(code))."))
        }
        return data
    }

    private static let encoder: JSONEncoder = {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        return encoder
    }()
}
