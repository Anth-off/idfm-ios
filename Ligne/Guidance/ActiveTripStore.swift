import Foundation
import LigneCore

/// Le trajet en cours de guidage, gardé sur l'iPhone pour reprendre le suivi
/// après une mise à jour de l'app, un redémarrage ou une fermeture forcée.
enum ActiveTripStore {
    struct Trip: Codable {
        var journey: Journey
        var plannedArrival: Date
        var share: TripShareClient.Created?
        var followers: [GuidanceSession.Follower]?
        var lastSentArrival: Date?
        /// Le trajet guidé dans « Mes trajets » (voir `GuidanceSession`).
        var recordKey: String?
        var savedAt = Date()
    }

    private static let key = "activeTrip"

    static func save(_ trip: Trip) {
        guard let data = try? JSONEncoder().encode(trip) else { return }
        UserDefaults.standard.set(data, forKey: key)
    }

    /// Le trajet à reprendre, s'il n'est pas terminé depuis plus de 10 minutes.
    static func load(now: Date = Date()) -> Trip? {
        guard let data = UserDefaults.standard.data(forKey: key),
              let trip = try? JSONDecoder().decode(Trip.self, from: data) else { return nil }
        guard trip.journey.arrival > now.addingTimeInterval(-600) else {
            clear()
            return nil
        }
        return trip
    }

    static func clear() {
        UserDefaults.standard.removeObject(forKey: key)
    }
}
