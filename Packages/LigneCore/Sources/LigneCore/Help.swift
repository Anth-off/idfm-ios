import Foundation

// Aider les voyageurs au-delà de l'itinéraire : alerter en cas de danger à bord, rentrer le soir, justifier un retard.

// MARK: - Sécurité à bord

/// Le 3117 : appel gratuit, 24 h/24, pour signaler une agression, un harcèlement ou tout danger, sur tout le réseau
/// francilien (SNCF et RATP) ; le SMS au 31177 quand on ne peut pas parler. Ils ne remplacent pas le 17, le 15, le
/// 18 ou le 112. Le message est prérempli avec ce qui aide les agents à intervenir : ligne, direction, train, arrêts.
public enum SafetyAlert {
    public static let callNumber = "3117"
    public static let smsNumber = "31177"

    /// « RER B direction Aéroport CDG, train PAKO12, entre Châtelet et Gare du Nord. Situation : »
    public static func message(leg: Leg?, nextStop: StopTime?) -> String {
        guard let leg, let line = leg.line else { return "Situation : " }
        var parts = [line.displayName]
        let direction = line.shortDirection
        if !direction.isEmpty { parts[0] += " direction \(direction)" }
        if let trip = leg.tripName, !trip.isEmpty { parts.append("train \(trip)") }
        if let next = nextStop {
            if let index = leg.stops.firstIndex(where: { $0.id == next.id }), index > 0 {
                parts.append("entre \(LigneFormat.shortName(leg.stops[index - 1].name)) et \(LigneFormat.shortName(next.name))")
            } else {
                parts.append("avant \(LigneFormat.shortName(next.name))")
            }
        }
        return parts.joined(separator: ", ") + ". Situation : "
    }

    /// Le SMS prérempli (iOS : « sms:NUMÉRO&body=TEXTE »).
    public static func smsURL(message: String) -> URL? {
        var allowed = CharacterSet.urlQueryAllowed
        allowed.remove(charactersIn: "&=+?#")
        guard let body = message.addingPercentEncoding(withAllowedCharacters: allowed) else { return nil }
        return URL(string: "sms:\(smsNumber)&body=\(body)")
    }

    public static func phoneURL(_ number: String) -> URL? {
        URL(string: "tel:\(number)")
    }
}

// MARK: - Le soir

extension LastDeparture {
    public static let reminderPrefix = "ligne.lasttrain."

    /// « Je rentre ce soir » : des rappels à heure fixe avant le dernier départ (jamais de localisation).
    public static func reminders(for journey: Journey, now: Date, leads: [TimeInterval] = [1800, 600]) -> [PlannedAlert] {
        guard let first = journey.transitLegs.first, let line = first.line else { return [] }
        let from = LigneFormat.shortName(first.boardingStop?.name ?? journey.origin?.name ?? "")
        return leads.compactMap { lead -> PlannedAlert? in
            let date = journey.departure.addingTimeInterval(-lead)
            guard date > now.addingTimeInterval(30) else { return nil }
            let minutes = Int((lead / 60).rounded())
            return PlannedAlert(
                id: "\(reminderPrefix)\(minutes)",
                date: date,
                title: tr("Dernier départ pour rentrer dans %@ min", minutes),
                body: tr("%@ à %@ depuis %@, arrivée %@. Après, plus rien jusqu'au matin.", line.displayName, LigneFormat.time(first.departure), from, LigneFormat.time(journey.arrival))
            )
        }
    }
}

/// Le bus le soir : depuis 22 h, on peut demander au conducteur de descendre entre deux arrêts, partout en
/// Île-de-France.
public enum NightBus {
    public static var advice: String { tr("Après 22 h, vous pouvez demander au conducteur de vous laisser entre deux arrêts, sur le trajet de la ligne : prévenez-le au moins un arrêt avant. Il choisit l'endroit le plus sûr.") }

    /// Une section en bus entre 22 h et 6 h (heure de Paris).
    public static func offersStopOnRequest(_ leg: Leg, calendar: Calendar = Expenses.calendar) -> Bool {
        guard leg.kind == .transit, leg.line?.mode == .bus else { return false }
        let hour = calendar.component(.hour, from: leg.departure)
        return hour >= 22 || hour < 6
    }
}

// MARK: - Justificatif de retard

/// Le justificatif de retard (pour un employeur, une école) : chaque transporteur a son formulaire officiel. L'app
/// donne le bon lien et les renseignements à y reporter (ligne, date, heures, retard).
public enum DelayCertificate {
    public enum Operator: String, Sendable {
        case ratp, sncf, other

        public var name: String {
            switch self {
            case .ratp: return "RATP"
            case .sncf: return "SNCF"
            case .other: return "Île-de-France Mobilités"
            }
        }

        /// Le formulaire en ligne (RATP : métro, RER A et B, tramways RATP ; SNCF : RER C, D, E, Transilien ; les
        /// autres lignes renvoient vers Île-de-France Mobilités).
        public var url: URL {
            switch self {
            case .ratp: return URL(string: "https://www.ratp.fr/attestation-de-retard")!
            case .sncf: return URL(string: "https://www.sncf-connect.com/aide/le-bulletin-de-retard")!
            case .other: return URL(string: "https://www.iledefrance-mobilites.fr/aide-et-contacts")!
            }
        }
    }

    /// Le transporteur d'une ligne, pour son justificatif.
    public static func `operator`(of line: LineInfo) -> Operator {
        let code = line.code.uppercased()
        let network = (line.network ?? "").uppercased()
        switch line.mode {
        case .metro:
            return .ratp
        case .rer:
            return code == "A" || code == "B" ? .ratp : .sncf
        case .train:
            return .sncf
        case .tram:
            let number = code.hasPrefix("T") ? String(code.dropFirst()) : code
            if ["4", "11", "12", "13"].contains(number) { return .sncf }
            if ["9", "10"].contains(number) { return .other }
            return .ratp
        case .bus:
            return network.contains("RATP") ? .ratp : .other
        case .cable, .other:
            return network.contains("RATP") ? .ratp : (network.contains("SNCF") ? .sncf : .other)
        }
    }

    /// Les renseignements à reporter dans le formulaire.
    public static func summary(of trip: TripRecord, calendar: Calendar = Expenses.calendar) -> String {
        let day = DateFormatter()
        day.calendar = calendar
        day.timeZone = calendar.timeZone
        day.locale = Locale(identifier: "fr_FR")
        day.dateFormat = "dd/MM/yyyy"
        var text = "Trajet du \(day.string(from: trip.start)) : \(trip.lines.map(\.displayName).joined(separator: ", puis "))"
        text += ", de \(trip.origin) (départ \(LigneFormat.time(trip.start))) à \(trip.destination)"
        if let planned = trip.plannedArrival {
            text += " (arrivée prévue \(LigneFormat.time(planned)), réelle \(LigneFormat.time(trip.end))"
            if let delay = trip.arrivalDelay, delay >= 60 { text += " : \(Int((delay / 60).rounded())) min de retard" }
            text += ")"
        } else {
            text += " (arrivée \(LigneFormat.time(trip.end)))"
        }
        return text + "."
    }
}

// MARK: - Sorties de gare

/// L'entrée et la sortie de gare par où passe l'itinéraire (PRIM choisit la plus proche de là où l'on va), et la
/// voiture où monter pour sortir au plus près.
public enum StationExits {
    /// La sortie à prendre en descendant de la section `index` (la marche qui suit, avant la ligne suivante).
    public static func exit(after index: Int, in journey: Journey) -> StationAccess? {
        guard journey.legs.indices.contains(index), index + 1 < journey.legs.count else { return nil }
        for leg in journey.legs[(index + 1)...] {
            if leg.kind == .transit { return nil }
            if leg.kind == .walk, let access = leg.access { return access }
        }
        return nil
    }

    /// L'entrée à prendre pour monter dans la section `index` (la marche d'avant, depuis la ligne précédente).
    public static func entrance(before index: Int, in journey: Journey) -> StationAccess? {
        guard journey.legs.indices.contains(index), index > 0 else { return nil }
        for leg in journey.legs[..<index].reversed() {
            if leg.kind == .transit { return nil }
            if leg.kind == .walk, let access = leg.access { return access }
        }
        return nil
    }

    /// Où monter dans la rame pour sortir au plus près : l'accès est-il vers l'avant du train (dans le sens de
    /// marche), vers l'arrière, ou à hauteur du milieu du quai ? nil quand on ne peut pas le dire (bus, tracé ou
    /// position de l'accès inconnus, accès à plus de 500 m).
    public static func boardingPosition(for leg: Leg, toward access: StationAccess) -> BoardingPosition? {
        guard let stop = leg.alightingStop?.coordinate, let target = access.coordinate, let mode = leg.line?.mode,
              mode != .bus, leg.path.count >= 2, stop.distance(to: target) <= 500,
              let direction = PolylineMath.direction(at: stop, on: leg.path) else { return nil }
        // En mètres autour de l'arrêt.
        let kx = 111_320 * cos(stop.latitude * .pi / 180)
        let ky = 110_540.0
        let dx = (direction.to.longitude - direction.from.longitude) * kx
        let dy = (direction.to.latitude - direction.from.latitude) * ky
        let norm = (dx * dx + dy * dy).squareRoot()
        guard norm > 1 else { return nil }
        let along = ((target.longitude - stop.longitude) * kx * dx + (target.latitude - stop.latitude) * ky * dy) / norm
        let half = mode.platformLength / 2
        if abs(along) < half / 3 { return .milieu }
        return along > 0 ? .tete : .queue
    }
}
