import Foundation

/// La carte du guidage pendant le trajet à bord (Mapbox) : en 3D de côté entre deux arrêts, la caméra inclinée qui
/// regarde la rame par son flanc, la rame qui avance vers la droite de l'écran ; vue du dessus à l'approche de
/// l'arrêt où descendre, la rame et l'arrêt à l'écran, de plus en plus près. Le relief n'est montré que là où il aide
/// sans gêner : à pied, sur le quai et en correspondance, la carte reste à plat (il faut y lire son chemin).
public enum RideMapPolicy {
    public enum View: Equatable, Sendable {
        /// En 3D, de côté : la caméra inclinée regarde la rame par son flanc ; elle avance vers la droite de l'écran.
        case relief
        /// Vue du dessus : la rame qui arrive et l'arrêt où descendre.
        case approach
    }

    /// À moins de cette distance de l'arrêt où descendre (mètres), la carte passe en vue du dessus...
    public static let approachDistance = 600.0
    /// ... et n'en sort qu'au-delà de celle-ci : un GPS qui tremble au seuil ne fait pas basculer la carte sans cesse.
    public static let approachExitDistance = 900.0
    /// ... ou à moins de ce temps de l'arrivée (secondes), seulement quand la position est estimée (sans GPS fiable) :
    /// un GPS qui voit la rame encore loin (en retard) a raison contre l'horaire.
    public static let approachLead: TimeInterval = 45
    /// Durée du passage d'une vue à l'autre (secondes).
    public static let transitionDuration: TimeInterval = 2.4
    /// Inclinaison de la caméra en 3D (degrés).
    public static let reliefPitch = 62.0
    /// Zooms de la vue du dessus : du plus loin (l'arrêt encore loin) au plus près (la rame à quai).
    public static let approachZoomRange = 14.2...17.4

    /// La vue de la carte à bord ; nil hors d'une rame (marche, quai, correspondance : la carte à plat). `current` :
    /// la vue montrée jusque-là (pour ne pas basculer sans cesse au seuil de la vue du dessus).
    public static func view(for progress: TripProgress, stopState: StopState, position: Coordinate?,
                            positionIsEstimated: Bool, now: Date, current: View? = nil) -> View? {
        guard progress.phase == .riding, let leg = progress.leg, leg.kind == .transit else { return nil }
        return view(alighting: leg.alightingStop, stopsRemaining: progress.stopsRemaining, stopState: stopState,
                    position: position, positionIsEstimated: positionIsEstimated, now: now, current: current)
    }

    /// Vue du dessus quand la rame arrive à l'arrêt où descendre (ou y est) : c'est le prochain arrêt, et elle en est
    /// à moins de 600 m ; sans GPS fiable, aussi à moins de 45 s de l'heure d'arrivée. En 3D de côté sinon : la vue
    /// du dessus, centrée entre la rame et l'arrêt, ne doit jamais faire sortir la rame de l'écran (RER C, 07/12 : en
    /// retard, la rame était encore à des kilomètres de Dourdan à l'heure prévue).
    public static func view(alighting: StopTime?, stopsRemaining: Int?, stopState: StopState, position: Coordinate?,
                            positionIsEstimated: Bool, now: Date, current: View? = nil) -> View {
        guard let alighting else { return .relief }
        if stopState.stop?.id == alighting.id { return .approach }
        guard let remaining = stopsRemaining, remaining <= 1 else { return .relief }
        if let position, let stop = alighting.coordinate {
            let limit = current == .approach ? approachExitDistance : approachDistance
            if position.distance(to: stop) <= limit { return .approach }
            if !positionIsEstimated { return .relief }
        }
        return alighting.arrival.timeIntervalSince(now) <= approachLead ? .approach : .relief
    }

    /// Le cap de la caméra en 3D de côté : à angle droit du sens de marche, la rame avance vers la droite de l'écran.
    public static func sideBearing(heading: Double) -> Double {
        normalized(heading - 90)
    }

    /// Le zoom en 3D de côté : la rame entière à l'écran, de plus loin pour un RER ou un train (225 m de long), de
    /// plus près pour un bus ou un tram.
    public static func reliefZoom(for mode: TransitMode) -> Double {
        switch mode {
        case .rer, .train: return 15.6
        case .metro: return 16.1
        case .tram, .cable: return 16.5
        case .bus, .other: return 16.7
        }
    }

    /// Le zoom de la vue du dessus, centrée entre la rame et l'arrêt où descendre : les deux tiennent dans la partie
    /// visible de la carte (marges comprises), vue tournée de `bearing` degrés. La caméra se rapproche à mesure que
    /// la rame arrive, jusqu'au plus près quand elle est à quai.
    public static func approachZoom(vehicle: Coordinate, stop: Coordinate, bearing: Double,
                                    visibleWidth: Double, visibleHeight: Double) -> Double {
        let latitude = (vehicle.latitude + stop.latitude) / 2
        let east = (stop.longitude - vehicle.longitude) * metersPerDegree * cos(latitude * .pi / 180)
        let north = (stop.latitude - vehicle.latitude) * metersPerDegree
        let b = bearing * .pi / 180
        // Dans le repère de l'écran : en travers et dans la hauteur (le haut de l'écran regarde vers `bearing`).
        let across = abs(east * cos(b) - north * sin(b))
        let along = abs(east * sin(b) + north * cos(b))
        let width = max(80, visibleWidth - 112)
        let height = max(80, visibleHeight - 150)
        let needed = max(across / width, along / height)
        guard needed > 0 else { return approachZoomRange.upperBound }
        let zoom = log2(40_075_016.686 * cos(latitude * .pi / 180) / (512 * needed))
        return min(approachZoomRange.upperBound, max(approachZoomRange.lowerBound, zoom))
    }

    /// La vue du dessus : son zoom (voir approachZoom) et son centre, le milieu de la rame et de l'arrêt où descendre
    /// quand les deux tiennent à l'écran ; sinon le point le plus proche de ce milieu qui garde la rame à l'écran,
    /// marges comprises. La rame ne sort jamais du cadre, même encore loin de l'arrêt.
    public static func approachFrame(vehicle: Coordinate, stop: Coordinate, bearing: Double,
                                     visibleWidth: Double, visibleHeight: Double) -> (center: Coordinate, zoom: Double) {
        let zoom = approachZoom(vehicle: vehicle, stop: stop, bearing: bearing,
                                visibleWidth: visibleWidth, visibleHeight: visibleHeight)
        let latitude = (vehicle.latitude + stop.latitude) / 2
        let metersPerPoint = 40_075_016.686 * cos(latitude * .pi / 180) / (512 * pow(2, zoom))
        let east = (stop.longitude - vehicle.longitude) * metersPerDegree * cos(latitude * .pi / 180)
        let north = (stop.latitude - vehicle.latitude) * metersPerDegree
        let b = bearing * .pi / 180
        let across = abs(east * cos(b) - north * sin(b))
        let along = abs(east * sin(b) + north * cos(b))
        let halfWidth = max(20, visibleWidth / 2 - 56) * metersPerPoint
        let halfHeight = max(20, visibleHeight / 2 - 75) * metersPerPoint
        var t = 0.5
        if across > 0 { t = min(t, halfWidth / across) }
        if along > 0 { t = min(t, halfHeight / along) }
        let center = Coordinate(latitude: vehicle.latitude + (stop.latitude - vehicle.latitude) * t,
                                longitude: vehicle.longitude + (stop.longitude - vehicle.longitude) * t)
        return (center, zoom)
    }

    /// Le milieu de deux points : le centre de la vue du dessus.
    public static func midpoint(_ a: Coordinate, _ b: Coordinate) -> Coordinate {
        Coordinate(latitude: (a.latitude + b.latitude) / 2, longitude: (a.longitude + b.longitude) / 2)
    }

    /// Le cap de la caméra rejoint en douceur celui de la rame (`target`), par le plus court chemin : une courbe ne
    /// fait pas tourner la carte d'un coup. `timeConstant` : le temps pour en faire les deux tiers.
    public static func smoothedBearing(current: Double, target: Double, elapsed: TimeInterval,
                                       timeConstant: TimeInterval = 1.4) -> Double {
        guard elapsed > 0 else { return normalized(current) }
        let k = 1 - exp(-elapsed / max(0.01, timeConstant))
        return normalized(current + shortestTurn(from: current, to: target) * k)
    }

    /// L'angle (degrés, entre −180 et 180) pour tourner de `from` à `to` par le plus court chemin.
    public static func shortestTurn(from: Double, to: Double) -> Double {
        var delta = (to - from).truncatingRemainder(dividingBy: 360)
        if delta > 180 { delta -= 360 }
        if delta < -180 { delta += 360 }
        return delta
    }

    /// Un cap ramené entre 0 et 360 degrés.
    public static func normalized(_ bearing: Double) -> Double {
        let value = bearing.truncatingRemainder(dividingBy: 360)
        return value < 0 ? value + 360 : value
    }

    /// L'avancement adouci d'une transition (0 au début, 1 à la fin) : lent au départ et à l'arrivée.
    public static func ease(_ t: Double) -> Double {
        let x = min(1, max(0, t))
        return x < 0.5 ? 4 * x * x * x : 1 - pow(-2 * x + 2, 3) / 2
    }

    private static let metersPerDegree = 111_195.0
}
