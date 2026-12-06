import ActivityKit
import Foundation

/// Un véhicule suivi sur l'écran verrouillé et dans la Dynamic Island (bouton de sa fiche, onglet Carte) : d'où il vient,
/// son prochain arrêt et le temps qu'il reste, son retard. Le serveur de l'app la met à jour (notifications de Live
/// Activity), même l'app fermée, jusqu'au terminus. Les heures sont en secondes depuis 1970, telles que le serveur
/// les écrit.
struct VehicleActivityAttributes: ActivityAttributes {
    struct ContentState: Codable, Hashable {
        /// Le dernier arrêt passé (ou celui d'où il part), et son heure.
        var previous: String?
        var previousAt: Double?
        /// Le prochain arrêt et l'heure d'arrivée prévue (temps réel).
        var next: String?
        var nextAt: Double?
        /// À quai au prochain arrêt (arrivé, ou au terminus d'où il part) : l'heure de son départ ; nil sinon.
        var departAt: Double?
        /// Les deux arrêts d'après.
        var later: [String]
        /// Retard en secondes (négatif : en avance) ; nil si inconnu.
        var delay: Int?
        /// Au terminus (ou perdu de vue) : la Live Activity se ferme peu après.
        var done: Bool

        init(previous: String?, previousAt: Double?, next: String?, nextAt: Double?, departAt: Double? = nil,
             later: [String], delay: Int?, done: Bool) {
            self.previous = previous
            self.previousAt = previousAt
            self.next = next
            self.nextAt = nextAt
            self.departAt = departAt
            self.later = later
            self.delay = delay
            self.done = done
        }

        // Une clé absente ou nulle ne fait pas rejeter la mise à jour.
        init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            previous = try container.decodeIfPresent(String.self, forKey: .previous)
            previousAt = try container.decodeIfPresent(Double.self, forKey: .previousAt)
            next = try container.decodeIfPresent(String.self, forKey: .next)
            nextAt = try container.decodeIfPresent(Double.self, forKey: .nextAt)
            departAt = try? container.decodeIfPresent(Double.self, forKey: .departAt)
            later = (try? container.decodeIfPresent([String].self, forKey: .later)) ?? []
            if let seconds = try? container.decodeIfPresent(Int.self, forKey: .delay) {
                delay = seconds
            } else {
                delay = (try? container.decodeIfPresent(Double.self, forKey: .delay)).map { Int($0.rounded()) }
            }
            done = (try? container.decodeIfPresent(Bool.self, forKey: .done)) ?? false
        }

        var previousDate: Date? { previousAt.map { Date(timeIntervalSince1970: $0) } }
        var nextDate: Date? { nextAt.map { Date(timeIntervalSince1970: $0) } }
        var departDate: Date? { departAt.map { Date(timeIntervalSince1970: $0) } }
        /// À quai au prochain arrêt, à l'instant `now` : arrivé, pas encore reparti.
        func docked(at now: Date) -> Bool {
            guard !done, let next = nextDate, next <= now else { return false }
            return departDate.map { $0 > now } ?? true
        }
    }

    var vehicleID: String
    var lineCode: String
    var lineColorHex: String
    var lineTextColorHex: String
    /// Métro : pastille ronde ; RER, train, tram, bus : carré arrondi.
    var lineIsRound: Bool
    /// Symbole du mode (« tram.fill », « bus.fill »…).
    var modeSymbol: String
    var destination: String

    /// Toucher la Live Activity ouvre la carte sur ce véhicule.
    var url: URL? {
        var components = URLComponents()
        components.scheme = "ligne"
        components.host = "carte"
        components.queryItems = [URLQueryItem(name: "vehicule", value: vehicleID)]
        return components.url
    }
}
