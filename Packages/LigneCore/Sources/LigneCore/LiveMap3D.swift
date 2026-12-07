import Foundation

// Carte en relief (onglet Carte) : l'ambiance du jour (d'après le soleil), le modèle 3D de chaque véhicule, son
// mouvement adouci, et la taille des modèles selon le zoom.

/// L'éclairage de la carte : jour, aube, crépuscule ou nuit (les quatre ambiances du style Mapbox Standard).
public enum MapAmbiance: String, CaseIterable, Sendable {
    case day, dawn, dusk, night

    /// D'après la hauteur du soleil au-dessus de l'horizon : le jour à partir de 3°, la nuit sous −7° (fin du
    /// crépuscule civil), l'aube ou le crépuscule entre les deux, selon que le soleil monte ou descend.
    public static func at(_ date: Date, latitude: Double, longitude: Double) -> MapAmbiance {
        let sun = SunPosition(date: date, latitude: latitude, longitude: longitude)
        if sun.altitude >= 3 { return .day }
        if sun.altitude < -7 { return .night }
        return sun.isMorning ? .dawn : .dusk
    }

    /// Vitres et feux des véhicules allumés.
    public var isDark: Bool { self == .night || self == .dusk }
}

/// La position du soleil (formules simplifiées de l'almanach, précises à mieux qu'un demi-degré).
public struct SunPosition: Sendable {
    /// Hauteur au-dessus de l'horizon, en degrés.
    public let altitude: Double
    /// Avant midi solaire.
    public let isMorning: Bool

    public init(date: Date, latitude: Double, longitude: Double) {
        let rad = Double.pi / 180
        let n = date.timeIntervalSince1970 / 86_400 + 2_440_587.5 - 2_451_545.0
        let meanLongitude = Self.degrees(280.460 + 0.985_647_4 * n)
        let anomaly = Self.degrees(357.528 + 0.985_600_3 * n) * rad
        let eclipticLongitude = (meanLongitude + 1.915 * sin(anomaly) + 0.020 * sin(2 * anomaly)) * rad
        let obliquity = (23.439 - 0.000_000_4 * n) * rad
        let rightAscension = atan2(cos(obliquity) * sin(eclipticLongitude), cos(eclipticLongitude)) / rad
        let declination = asin(sin(obliquity) * sin(eclipticLongitude))
        let siderealHours = (18.697_374_558 + 24.065_709_824_419_08 * n).truncatingRemainder(dividingBy: 24)
        var hourAngle = Self.degrees(siderealHours * 15 + longitude - rightAscension)
        if hourAngle > 180 { hourAngle -= 360 }
        let lat = latitude * rad
        let sine = sin(lat) * sin(declination) + cos(lat) * cos(declination) * cos(hourAngle * rad)
        altitude = asin(max(-1, min(1, sine))) / rad
        isMorning = hourAngle < 0
    }

    private static func degrees(_ value: Double) -> Double {
        let r = value.truncatingRemainder(dividingBy: 360)
        return r < 0 ? r + 360 : r
    }
}

/// Le modèle 3D d'un véhicule (fichiers `<nom>.glb`, `<nom>-nuit.glb`, `<nom>-livree.glb` de l'app, dessinés par
/// scripts/modeles3d.py) et sa longueur en mètres.
public struct LiveVehicleModel: Equatable, Sendable {
    public let name: String
    public let length: Double

    public static let bus = LiveVehicleModel(name: "bus", length: 12.0)
    public static let tram = LiveVehicleModel(name: "tram", length: 32.92)
    public static let metro3 = LiveVehicleModel(name: "metro3", length: 46.3)
    public static let metro5 = LiveVehicleModel(name: "metro5", length: 77.5)
    public static let metro6 = LiveVehicleModel(name: "metro6", length: 93.1)
    public static let metro8 = LiveVehicleModel(name: "metro8", length: 124.3)
    public static let rer = LiveVehicleModel(name: "rer", length: 114.4)
    public static let rerB = LiveVehicleModel(name: "rerb", length: 209.0)
    public static let train = LiveVehicleModel(name: "train", length: 115.0)
    public static let cabin = LiveVehicleModel(name: "cabine", length: 2.2)

    public static let all: [LiveVehicleModel] = [.bus, .tram, .metro3, .metro5, .metro6, .metro8, .rer, .rerB, .train, .cabin]

    public static func of(_ line: LiveLine) -> LiveVehicleModel {
        of(mode: line.transitMode, code: line.code)
    }

    /// Métro : 3 voitures (3bis, 7bis), 6 (1, 4), 8 (14), 5 sinon. RER B : un niveau, 8 voitures ; les autres RER à
    /// deux niveaux. Câble 1 : une cabine.
    public static func of(mode: TransitMode, code: String) -> LiveVehicleModel {
        let code = code.uppercased()
        switch mode {
        case .metro:
            switch code {
            case "3B", "3BIS", "7B", "7BIS": return .metro3
            case "1", "4": return .metro6
            case "14": return .metro8
            default: return .metro5
            }
        case .rer: return code == "B" ? .rerB : .rer
        case .train: return .train
        case .tram: return .tram
        case .cable: return .cabin
        case .bus, .other: return .bus
        }
    }
}

extension LiveMapPolicy {
    /// En deçà de ce zoom (Mapbox), les véhicules sont des points ; puis des pastilles ; puis, de près, en relief.
    public static let badgeMinZoom = 12.5
    public static let modelMinZoom = 15.0

    /// Mètres par point d'écran au zoom `zoom` (tuiles de 512 points), à la latitude donnée.
    public static func metersPerPoint(zoom: Double, latitude: Double) -> Double {
        40_075_016.686 * cos(latitude * .pi / 180) / (512 * pow(2, zoom))
    }

    /// La largeur de la carte, en degrés de longitude, vue d'aplomb au zoom `zoom`.
    public static func flatSpan(zoom: Double, widthPoints: Double) -> Double {
        360 * widthPoints / (512 * pow(2, zoom))
    }

    /// Les petits véhicules grossissent quand on s'éloigne, pour mesurer au moins 28 points à l'écran (au plus
    /// 2,5 fois leur taille) : un bus de 12 m ne ferait sinon que quelques points au zoom 15. Les longues rames
    /// gardent leur taille réelle.
    public static func modelScale(zoom: Double, length: Double, latitude: Double) -> Double {
        let points = length / metersPerPoint(zoom: zoom, latitude: latitude)
        return max(1, min(2.5, 28 / max(points, 0.1)))
    }

    /// Le pas de l'animation des véhicules (secondes) : 30 images par seconde de près, quand ils sont en relief
    /// (ou quand la carte suit l'un d'eux) ; 4 par seconde pour les pastilles ; une par seconde pour les points.
    /// Deux fois moins en effets réduits.
    public static func frameInterval(zoom: Double, models: Bool, following: Bool, reduced: Bool) -> TimeInterval {
        let base: TimeInterval
        if (models && zoom >= modelMinZoom) || following {
            base = 1.0 / 30
        } else if zoom >= badgeMinZoom {
            base = 0.25
        } else {
            base = 1
        }
        return reduced ? base * 2 : base
    }

    /// La zone visible d'une carte inclinée va jusqu'à l'horizon : on n'en garde, autour du centre, qu'un carré de
    /// six fois la largeur de la carte vue d'aplomb (plafonné à 0,4°), pour une réponse du serveur raisonnable.
    public static func cappedSpan(visibleLongitudeSpan: Double, visibleLatitudeSpan: Double, zoom: Double,
                                  widthPoints: Double, latitude: Double) -> (longitude: Double, latitude: Double) {
        let flat = 360 * widthPoints / (512 * pow(2, zoom))
        let cap = min(0.4, max(0.004, flat * 6))
        let latitudeCap = cap * cos(latitude * .pi / 180)
        return (min(visibleLongitudeSpan, cap), min(visibleLatitudeSpan, latitudeCap))
    }
}

extension LiveTrack {
    /// La position à `date`, adoucie : la trajectoire (un point toutes les 10 s) est suivie par une courbe qui passe
    /// par chaque point avec la vitesse du moment, et freine jusqu'à l'arrêt quand le véhicule s'arrête (en station),
    /// puis repart en accélérant. Hors de la trajectoire : comme `position(at:)`.
    public func smoothPosition(at date: Date) -> Coordinate? {
        // Le tracé exact est déjà suivi en douceur.
        if let path { return path.position(at: date.timeIntervalSince1970) }
        guard let segment = segment(at: date) else { return position(at: date) }
        let (p0, p1, p2, p3, u) = segment
        let u2 = u * u
        let u3 = u2 * u
        let h00 = 2 * u3 - 3 * u2 + 1
        let h10 = u3 - 2 * u2 + u
        let h01 = -2 * u3 + 3 * u2
        let h11 = u3 - u2
        let (m1, m2) = tangents(p0, p1, p2, p3)
        return Coordinate(latitude: h00 * p1.latitude + h10 * m1.latitude + h01 * p2.latitude + h11 * m2.latitude,
                          longitude: h00 * p1.longitude + h10 * m1.longitude + h01 * p2.longitude + h11 * m2.longitude)
    }

    /// Le cap (degrés, 0 = nord) de la courbe adoucie à `date` ; à l'arrêt, celui du prochain déplacement.
    public func smoothHeading(at date: Date) -> Double? {
        if let path { return path.heading(at: date.timeIntervalSince1970) }
        guard let segment = segment(at: date) else { return heading(at: date) }
        let (p0, p1, p2, p3, u) = segment
        let (m1, m2) = tangents(p0, p1, p2, p3)
        let d00 = 6 * u * u - 6 * u
        let d10 = 3 * u * u - 4 * u + 1
        let d01 = -6 * u * u + 6 * u
        let d11 = 3 * u * u - 2 * u
        let dLat = d00 * p1.latitude + d10 * m1.latitude + d01 * p2.latitude + d11 * m2.latitude
        let dLon = d00 * p1.longitude + d10 * m1.longitude + d01 * p2.longitude + d11 * m2.longitude
        let dx = dLon * cos(p1.latitude * .pi / 180)
        if abs(dx) + abs(dLat) < 2e-6 { return heading(at: date) }
        return (atan2(dx, dLat) * 180 / .pi + 360).truncatingRemainder(dividingBy: 360)
    }

    /// Les quatre points autour de `date` (le précédent, les deux qui l'encadrent, le suivant) et la fraction
    /// parcourue entre les deux du milieu ; nil hors de la trajectoire ou à l'arrêt.
    private func segment(at date: Date) -> (Coordinate, Coordinate, Coordinate, Coordinate, Double)? {
        guard points.count >= 2 else { return nil }
        let index = (date.timeIntervalSince1970 - t0) / step
        let lastIndex = Double(points.count - 1)
        guard index > 0, index < lastIndex else { return nil }
        let low = Int(index)
        let p1 = points[low]
        let p2 = points[low + 1]
        guard Self.moves(p1, p2) else { return nil }
        // Aux bouts de la trajectoire, le véhicule roule : on prolonge le segment plutôt que de le faire freiner.
        let p0 = low > 0 ? points[low - 1] : Coordinate(latitude: 2 * p1.latitude - p2.latitude, longitude: 2 * p1.longitude - p2.longitude)
        let p3 = low + 2 < points.count ? points[low + 2] : Coordinate(latitude: 2 * p2.latitude - p1.latitude, longitude: 2 * p2.longitude - p1.longitude)
        return (p0, p1, p2, p3, index - Double(low))
    }

    /// Vitesse aux deux bouts du segment : nulle à côté d'un arrêt, sinon celle des points voisins.
    private func tangents(_ p0: Coordinate, _ p1: Coordinate, _ p2: Coordinate, _ p3: Coordinate) -> (Coordinate, Coordinate) {
        let zero = Coordinate(latitude: 0, longitude: 0)
        let m1 = Self.moves(p0, p1) ? Coordinate(latitude: (p2.latitude - p0.latitude) / 2, longitude: (p2.longitude - p0.longitude) / 2) : zero
        let m2 = Self.moves(p2, p3) ? Coordinate(latitude: (p3.latitude - p1.latitude) / 2, longitude: (p3.longitude - p1.longitude) / 2) : zero
        return (m1, m2)
    }

    /// Plus de ~1,5 m entre deux points (10 s) : le véhicule roule.
    static func moves(_ a: Coordinate, _ b: Coordinate) -> Bool {
        abs(b.latitude - a.latitude) + abs(b.longitude - a.longitude) * cos(a.latitude * .pi / 180) > 1.4e-5
    }
}

extension LiveLine {
    /// La couleur de la ligne au format « #RRGGBB » pour le style de la carte (gris si elle est illisible).
    public var cssColor: String {
        Self.css(color)
    }

    static func css(_ hex: String) -> String {
        let clean = hex.hasPrefix("#") ? String(hex.dropFirst()) : hex
        guard clean.count == 6, UInt32(clean, radix: 16) != nil else { return "#8A93A3" }
        return "#" + clean.uppercased()
    }

    /// L'ordre d'affichage sur la carte : RER et trains au-dessus, puis métros, trams et câble, puis bus.
    public var mapPriority: Int {
        switch transitMode {
        case .rer, .train: return 4
        case .metro: return 3
        case .tram, .cable: return 2
        case .bus, .other: return 1
        }
    }

    /// Le rayon du point qui représente le véhicule de loin (points d'écran).
    public var mapDotRadius: Double {
        switch transitMode {
        case .rer, .train: return 6.5
        case .metro: return 5.5
        case .tram, .cable: return 5
        case .bus, .other: return 4
        }
    }
}

extension Coordinate {
    /// Le point situé à `meters` mètres dans la direction `bearing` (degrés, 0 = nord) ; approximation plane,
    /// juste à l'échelle d'un véhicule ou d'un quartier.
    public func offset(meters: Double, bearing: Double) -> Coordinate {
        let rad = bearing * .pi / 180
        let north = meters * cos(rad)
        let east = meters * sin(rad)
        return Coordinate(latitude: latitude + north / 111_320,
                          longitude: longitude + east / (111_320 * cos(latitude * .pi / 180)))
    }
}

/// Quel véhicule a été touché : de près, le long de sa caisse (un segment de l'arrière à l'avant, à l'écran) ;
/// de loin, sa pastille.
public enum LiveMapHitTest {
    /// Distance (points) du point `p` au segment `a`–`b`.
    public static func distance(_ p: (x: Double, y: Double), toSegment a: (x: Double, y: Double),
                                _ b: (x: Double, y: Double)) -> Double {
        let dx = b.x - a.x
        let dy = b.y - a.y
        let length2 = dx * dx + dy * dy
        var t = 0.0
        if length2 > 0 { t = max(0, min(1, ((p.x - a.x) * dx + (p.y - a.y) * dy) / length2)) }
        let x = a.x + t * dx - p.x
        let y = a.y + t * dy - p.y
        return (x * x + y * y).squareRoot()
    }

    /// Parmi les candidats (identifiant, distance en points, priorité), le plus proche à moins de `tolerance` ;
    /// à distance presque égale, le plus prioritaire (un RER plutôt que le bus qui passe dessous).
    public static func best(_ candidates: [(id: String, distance: Double, priority: Int)], tolerance: Double) -> String? {
        candidates
            .filter { $0.distance <= tolerance }
            .min { a, b in
                if abs(a.distance - b.distance) > 4 { return a.distance < b.distance }
                if a.priority != b.priority { return a.priority > b.priority }
                return a.distance < b.distance
            }?.id
    }
}

/// Le temps qu'il fait à Paris, pour la carte (serveur de l'app, d'après Open-Meteo) : pluie, neige ou brume, et
/// leur intensité, de 0 (à peine) à 1 (forte).
public struct MapWeather: Codable, Equatable, Sendable {
    public enum Kind: String, Codable, Sendable {
        case clear, rain, snow, fog
    }

    public var kind: Kind
    public var intensity: Double
    public var temperature: Double?

    public init(kind: Kind, intensity: Double, temperature: Double? = nil) {
        self.kind = kind
        self.intensity = max(0, min(1, intensity))
        self.temperature = temperature
    }

    /// Un temps inconnu (nouvelle valeur du serveur) se lit comme un temps sec.
    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let raw = (try? container.decode(String.self, forKey: .kind)) ?? ""
        kind = Kind(rawValue: raw) ?? .clear
        intensity = max(0, min(1, (try? container.decode(Double.self, forKey: .intensity)) ?? 0.5))
        temperature = try? container.decode(Double.self, forKey: .temperature)
    }

    /// Il pleut, il neige ou il y a de la brume : quelque chose à montrer sur la carte.
    public var isVisible: Bool { kind != .clear && intensity > 0.05 }
}

/// Suivre un véhicule sur l'écran verrouillé : ce que le serveur a répondu.
public enum FollowError: Error, Equatable {
    /// Le véhicule a fini sa course (ou n'est plus sur la carte).
    case vehicleGone
    /// Le serveur ne peut pas mettre la Live Activity à jour (pas de clé Apple, pas encore à jour, en panne).
    case unavailable
}

extension VehicleClient {
    /// Le serveur met la Live Activity de ce jeton à jour (prochain arrêt, retard) jusqu'au terminus.
    /// `environment` : « sandbox » (version de développement) ou « production ».
    public func follow(vehicle: String, token: String, environment: String) async throws {
        let (status, data) = try await send("POST", "v1/follow", body: ["vehicle": vehicle, "token": token, "environment": environment])
        switch status {
        case 200..<300: return
        case 401: throw TransitError.unauthorized
        // « Introuvable » tout court : un serveur qui ne connaît pas encore le suivi.
        case 404: throw Self.errorCode(in: data) == "vehicle_gone" ? FollowError.vehicleGone : FollowError.unavailable
        default: throw FollowError.unavailable
        }
    }

    /// Fin du suivi (Live Activity fermée).
    public func unfollow(token: String) async throws {
        _ = try await send("DELETE", "v1/follow", body: ["token": token])
    }

    private static func errorCode(in data: Data) -> String? {
        struct Envelope: Decodable {
            struct Failure: Decodable { let code: String }
            let error: Failure
        }
        return (try? JSONDecoder().decode(Envelope.self, from: data))?.error.code
    }

    /// Le temps qu'il fait à Paris (gardé dix minutes par le serveur).
    public func weather() async throws -> MapWeather {
        try await fetch("v1/weather")
    }
}

/// La progression d'un véhicule, pour sa fiche sur la carte : l'arrêt d'où il vient, les prochains (le premier est
/// celui où il va), et où il en est entre les deux d'après les heures de passage.
public struct LiveVehicleProgress: Equatable, Sendable {
    public struct Stop: Equatable, Sendable {
        public let name: String
        /// Le passage (le départ, l'heure des horaires).
        public let at: Date
        /// L'arrivée à quai, quand le véhicule y reste avant de repartir à `at` (RER, trains).
        public let arrival: Date?
        public let delay: Int?

        public init(name: String, at: Date, arrival: Date? = nil, delay: Int? = nil) {
            self.name = name
            self.at = at
            self.arrival = arrival
            self.delay = delay
        }

        /// L'heure à annoncer pour cet arrêt : l'arrivée à quai, sinon le passage.
        public var arrivesAt: Date { arrival ?? at }
    }

    public let previous: Stop?
    public let upcoming: [Stop]
    /// La part du chemin faite entre l'arrêt d'où il vient et le prochain (0 à 1). Sans arrêt d'où il vient, estimée
    /// d'après le temps qu'il lui reste jusqu'au prochain ; nil sans prochain arrêt.
    public let fraction: Double?
    /// À quai au prochain arrêt : arrivé, pas encore reparti (RER et trains en gare, ou au terminus d'où il part).
    /// Son départ est alors `upcoming.first?.at`.
    public let docked: Bool

    /// Un arrêt est derrière le véhicule une fois quitté : à son départ quand le véhicule y reste à quai (son arrivée
    /// est connue à part), sinon 30 s après son heure de passage.
    public init(vehicle: LiveVehicle, detail: LiveVehicleDetail?, now: Date, limit: Int = 3) {
        let calls = detail?.calls ?? []
        let date = { (seconds: Int) in Date(timeIntervalSince1970: TimeInterval(seconds)) }
        let isBehind = { (call: LiveVehicleDetail.Call) in
            date(call.at) <= (call.arr != nil ? now : now.addingTimeInterval(-30))
        }
        let stop = { (call: LiveVehicleDetail.Call) in
            Stop(name: call.name, at: date(call.at), arrival: call.arr.map(date), delay: call.delay)
        }
        var ahead = calls.filter { !isBehind($0) }.map(stop)
        if ahead.isEmpty, !vehicle.next.isEmpty, date(vehicle.nextAt) > now.addingTimeInterval(-30) {
            ahead = [Stop(name: vehicle.next, at: date(vehicle.nextAt), delay: vehicle.delay)]
        }
        // D'où il vient : le dernier arrêt quitté de la liste, sinon celui que le serveur a retenu.
        var previous: Stop?
        if let passed = calls.last(where: isBehind), passed.at >= (detail?.prev?.at ?? .min) {
            previous = Stop(name: passed.name, at: date(passed.at), delay: passed.delay)
        } else if let prev = detail?.prev {
            previous = Stop(name: prev.name, at: date(prev.at))
        }
        if let first = ahead.first, previous?.name == first.name { previous = nil }
        self.previous = previous
        upcoming = Array(ahead.prefix(limit))
        docked = ahead.first?.arrival.map { $0 <= now } ?? false
        if let next = ahead.first {
            if docked {
                fraction = 1
            } else if let previous, next.arrivesAt > previous.at {
                fraction = max(0, min(1, now.timeIntervalSince(previous.at) / next.arrivesAt.timeIntervalSince(previous.at)))
            } else {
                // Sans arrêt d'où il vient : le trajet jusqu'au prochain dure à peu près autant que le suivant (2 min
                // sans lui) ; la barre se remplit à mesure que l'arrivée approche.
                var leg: TimeInterval = 120
                if ahead.count > 1 {
                    let following = ahead[1].arrivesAt.timeIntervalSince(next.at)
                    if following > 0 { leg = following }
                }
                leg = max(60, min(600, leg))
                fraction = max(0, min(1, 1 - next.arrivesAt.timeIntervalSince(now) / leg))
            }
        } else {
            fraction = nil
        }
    }

    fileprivate init(previous: Stop?, upcoming: [Stop], fraction: Double?, docked: Bool) {
        self.previous = previous
        self.upcoming = upcoming
        self.fraction = fraction
        self.docked = docked
    }

    /// Le temps avant le prochain arrêt (voir `eta`), « à quai » dès que la barre y est arrivée, même si son heure a
    /// reculé depuis (voir `LiveProgressHold`).
    public func nextETA(now: Date) -> String? {
        guard let next = upcoming.first else { return nil }
        if (fraction ?? 0) >= 1 { return tr("à quai") }
        return Self.eta(next.arrivesAt, now: now)
    }

    /// Le temps avant un passage, en peu de mots : « à quai » une fois l'heure venue, « à l'approche » dans les 30
    /// dernières secondes, sinon « 2 min » (au-delà d'une heure, l'heure seule suffit, l'appelant l'affiche). Comme
    /// la barre et la carte : le véhicule est à quai à l'heure d'arrivée, pas avant.
    public static func eta(_ date: Date, now: Date) -> String? {
        let seconds = date.timeIntervalSince(now)
        if seconds <= 0 { return tr("à quai") }
        if seconds < 30 { return tr("à l'approche") }
        if seconds >= 3600 { return nil }
        return tr("%@ min", max(1, Int((seconds / 60).rounded())))
    }
}

/// La fiche d'un véhicule ne recule pas : un retard qui grandit d'une réponse à l'autre ferait revenir la barre en
/// arrière (le bus 4451 « à quai » à Rue de Châteaudun à 14 h 28, puis « à l'approche » à 14 h 29, le 7 décembre 2026).
/// En route vers le même arrêt, la barre garde où elle en était (pleine : « à quai » jusqu'au départ) ; un arrêt déjà
/// quitté qui revient en tête (son heure a reculé) reste derrière. Gardée par la fiche le temps qu'elle est ouverte :
/// une classe, que la mettre à jour pendant l'affichage ne redessine pas.
public final class LiveProgressHold: @unchecked Sendable {
    private var vehicleID: String?
    private var passed: Set<String> = []
    private var next: String?
    private var fraction = 0.0

    public init() {}

    /// `progress`, sans retour en arrière depuis le dernier appel pour ce véhicule.
    public func apply(_ progress: LiveVehicleProgress, vehicleID: String) -> LiveVehicleProgress {
        if vehicleID != self.vehicleID {
            self.vehicleID = vehicleID
            passed = []
            next = nil
        }
        var previous = progress.previous
        var upcoming = progress.upcoming
        var fraction = progress.fraction
        var docked = progress.docked
        while upcoming.count > 1, let first = upcoming.first, passed.contains(first.name) {
            previous = LiveVehicleProgress.Stop(name: first.name, at: first.at, delay: first.delay)
            upcoming.removeFirst()
            fraction = 0
            docked = false
        }
        if let name = previous?.name { passed.insert(name) }
        guard let first = upcoming.first, let current = fraction else {
            next = nil
            return LiveVehicleProgress(previous: previous, upcoming: upcoming, fraction: fraction, docked: docked)
        }
        if first.name == next, self.fraction > current {
            fraction = self.fraction
        } else {
            next = first.name
            self.fraction = current
        }
        return LiveVehicleProgress(previous: previous, upcoming: upcoming, fraction: fraction, docked: docked)
    }
}
