import Foundation

// Suivre la rame sans GPS (sous terre) avec les capteurs de l'iPhone.
//
// Les capteurs disent « à l'arrêt » ou « en marche » (TrainMotionDetector, TrainMotion.swift : la poussée de la rame
// au départ, l'à-coup de fin de freinage à l'arrêt) ; on compte ensuite les stations en comparant la durée de
// chaque trajet entre deux arrêts aux horaires (un arrêt trop tôt est un arrêt en pleine voie, à un signal).
// D'où la fusion avec le temps réel PRIM, le podomètre (on descend : on marche) et le GPS dès qu'il revient.

// MARK: - Recalage du trajet sur ce qu'on observe

extension Journey {
    /// La rame est arrivée (ou arrivera au plus tôt) à l'arrêt `stopIndex` de la section `legIndex` à `time`.
    /// Cet arrêt et les suivants sont décalés d'autant, ainsi que la marche qui suit ;
    /// les arrêts précédents, déjà passés, ne peuvent pas être plus tardifs.
    public func arrived(legIndex: Int, stopIndex: Int, at time: Date) -> Journey {
        guard legs.indices.contains(legIndex), legs[legIndex].kind == .transit,
              legs[legIndex].stops.indices.contains(stopIndex) else { return self }
        let delta = time.timeIntervalSince(legs[legIndex].stops[stopIndex].arrival)
        var copy = abs(delta) >= 1 ? delayed(by: delta, fromLeg: legIndex, stop: stopIndex) : self
        copy.legs[legIndex].clampStops(before: stopIndex, notAfter: time)
        copy.departure = min(copy.departure, copy.legs[legIndex].departure)
        copy.pullEarlierLegs(before: legIndex, notAfter: copy.legs[legIndex].departure)
        return copy
    }

    /// La rame a quitté (ou quittera au plus tôt) l'arrêt `stopIndex` à `time` :
    /// la suite de la section garde ses temps de parcours prévus à partir de là.
    public func departed(legIndex: Int, stopIndex: Int, at time: Date) -> Journey {
        guard legs.indices.contains(legIndex), legs[legIndex].kind == .transit,
              legs[legIndex].stops.indices.contains(stopIndex),
              stopIndex < legs[legIndex].stops.count - 1 else { return self }
        let stop = legs[legIndex].stops[stopIndex]
        let delta = time.timeIntervalSince(stop.departure)
        var copy = abs(delta) >= 1 ? delayed(by: delta, fromLeg: legIndex, stop: stopIndex + 1) : self
        copy.legs[legIndex].stops[stopIndex].departure = time
        copy.legs[legIndex].stops[stopIndex].arrival = min(stop.arrival, time)
        copy.legs[legIndex].clampStops(before: stopIndex, notAfter: time)
        if stopIndex == 0 {
            copy.legs[legIndex].departure = time
        }
        copy.departure = min(copy.departure, copy.legs[legIndex].departure)
        copy.pullEarlierLegs(before: legIndex, notAfter: copy.legs[legIndex].departure)
        return copy
    }

    /// Bouton « Je suis dans le RER B » : les rames d'avant sont quittées, celle-ci est la nôtre.
    /// Départ gardé s'il est proche ; sinon (train plus tôt ou plus tard que prévu) parti maintenant.
    public func boardedManually(legIndex: Int, at time: Date) -> Journey {
        guard legs.indices.contains(legIndex), legs[legIndex].kind == .transit, legs[legIndex].stops.count >= 2 else { return self }
        var copy = self
        for j in legs.indices where j < legIndex && copy.legs[j].kind == .transit
            && !copy.legs[j].stops.isEmpty && copy.legs[j].arrival > time {
            copy = copy.arrived(legIndex: j, stopIndex: copy.legs[j].stops.count - 1, at: time)
        }
        let departure = copy.legs[legIndex].departure
        let keep = departure <= time.addingTimeInterval(60) && departure >= time.addingTimeInterval(-180)
        if keep {
            copy.pullEarlierLegs(before: legIndex, notAfter: departure)
            return copy
        }
        return copy.departed(legIndex: legIndex, stopIndex: 0, at: time)
    }

    /// Passe validé dans un bus qui n'est pas encore parti (terminus, bus en avance à l'arrêt) : ce qui précède est
    /// fini (marche, attente, section d'avant), le bus part à son heure. Monté dans le bus au terminus
    /// 4 min avant son départ, le voyageur restait « à pied » à l'écran jusqu'au départ.
    public func boardedBeforeDeparture(legIndex: Int, at time: Date) -> Journey {
        guard legs.indices.contains(legIndex), legs[legIndex].kind == .transit, legs[legIndex].stops.count >= 2,
              legs[legIndex].departure > time else { return boardedManually(legIndex: legIndex, at: time) }
        var copy = self
        for j in legs.indices where j < legIndex && copy.legs[j].kind == .transit
            && !copy.legs[j].stops.isEmpty && copy.legs[j].arrival > time {
            copy = copy.arrived(legIndex: j, stopIndex: copy.legs[j].stops.count - 1, at: time)
        }
        copy.legs[legIndex] = legs[legIndex]
        copy.pullEarlierLegs(before: legIndex, notAfter: time)
        copy.departure = min(copy.departure, copy.legs.first?.departure ?? time)
        return copy
    }

    /// Bouton « Je suis descendu » : la section se termine maintenant (si on la croyait plus longue).
    public func alightedManually(legIndex: Int, at time: Date) -> Journey {
        guard legs.indices.contains(legIndex), legs[legIndex].kind == .transit, !legs[legIndex].stops.isEmpty,
              legs[legIndex].arrival > time else { return self }
        return arrived(legIndex: legIndex, stopIndex: legs[legIndex].stops.count - 1, at: time)
    }

    /// Les sections avant `index` (marche, attente) se terminent au plus tard à `time`.
    mutating func pullEarlierLegs(before index: Int, notAfter time: Date) {
        for j in legs.indices where j < index && legs[j].arrival > time {
            legs[j] = legs[j].retimed(by: time.timeIntervalSince(legs[j].arrival))
        }
    }
}

extension Leg {
    /// Les arrêts avant `index` sont passés au plus tard à `time`.
    mutating func clampStops(before index: Int, notAfter time: Date) {
        for k in stops.indices where k < index {
            stops[k].arrival = min(stops[k].arrival, time)
            stops[k].departure = min(stops[k].departure, time)
        }
        if index > 0, let first = stops.first { departure = min(departure, first.departure) }
    }
}

// MARK: - Compter les stations

/// Fusionne les arrêts et départs détectés avec les horaires de la section en cours :
/// à quai à quelle station, parti quand, et s'il faut retenir la rame (encore à quai,
/// ou encore en marche alors que l'horaire la voit déjà arrivée).
public struct RideObserver: Equatable, Sendable {
    public enum Update: Equatable, Sendable {
        /// La rame est à quai à cet arrêt depuis `at`.
        case docked(legIndex: Int, stopIndex: Int, at: Date)
        /// La rame a quitté cet arrêt à `at` (ou ne le quittera pas avant `at`).
        case departed(legIndex: Int, stopIndex: Int, at: Date)
        /// La rame roule encore : pas d'arrivée à cet arrêt avant `at`.
        case notBefore(legIndex: Int, stopIndex: Int, at: Date)
    }

    public private(set) var legID: String?
    /// Dernière station où la rame s'est arrêtée (ou qu'elle a quittée).
    public private(set) var station: Int?
    public private(set) var dockedSince: Date?
    public private(set) var departedAt: Date?
    public private(set) var movingSince: Date?
    public private(set) var stoppedSince: Date?
    /// Départ du quai de montée détecté, à confirmer (un escalator vibre aussi quelques secondes).
    public private(set) var pendingBoarding: Date?
    private var holdStarted: Date?
    private var holdLimit: Date?
    private var holdCap: Date?
    /// L'arrêt à quai vient d'une autre source (bouton, Wi-Fi de la station) : pas seulement des capteurs.
    private var confirmed = false
    /// Où en était la rame avant l'arrêt en cours, vu par les seuls capteurs : s'il est trop court pour une station,
    /// on y revient.
    private struct Before: Equatable, Sendable {
        var station: Int?
        var departedAt: Date?
    }
    private var beforeStop: Before?
    /// Station quittée d'après les seuls capteurs (départ senti après un arrêt à quai), jusqu'à l'arrêt suivant.
    private var leftStation: Int?
    /// Un arrêt senti qui n'est pas une station (en pleine voie, ou écarté par le GPS), sans station connue : le départ
    /// qui suit n'est pas celui d'une station.
    private var stopBetweenStations = false
    /// Poussées de la rame (accélération, freinage) pendant qu'elle roule : temps de calme depuis la dernière.
    private var lastTick: Date?
    private var calmTime: TimeInterval = 0
    private var stopSuspected = false


    /// Un arrêt plus tôt que 65 % du temps prévu jusqu'à la station suivante est un arrêt en pleine voie.
    public static let inBetweenRatio = 0.65

    /// RER et trains : leurs horaires sont larges (entre deux gares parisiennes : 2 min 40 prévues, 1 min 38
    /// en vrai, d'après un journal de trajet) ; la limite descend à 50 %.
    public static func inBetweenRatio(_ mode: TransitMode?) -> Double {
        mode == .rer || mode == .train ? 0.5 : inBetweenRatio
    }
    /// Un départ du quai de montée est retenu après 20 s de marche continue.
    public static let boardingConfirmation: TimeInterval = 25

    /// Arrêt le plus court d'une rame à une station : en dessous, vu par les seuls capteurs, c'est un arrêt en pleine voie
    /// (au signal, avant l'entrée en gare). Les rames restent bien plus longtemps à quai d'après les enregistrements ; un
    /// arrêt de quelques secondes au signal, juste avant la station, comptait pour elle : elle s'affichait avant d'y être.
    /// Bus et tram s'arrêtent parfois moins longtemps (et aux feux) : pas de règle.
    public static func minimumDwell(_ mode: TransitMode?) -> TimeInterval? {
        switch mode {
        case .metro?, .rer?, .train?, .other?: return 10
        default: return nil
        }
    }

    /// Calme (pas de poussée) au-delà duquel un arrêt a pu échapper aux capteurs.
    public static let calmBeforeMissedStop: TimeInterval = 15

    /// Avance maximale d'un départ détecté au quai de montée sur l'heure prévue.
    public static func earlyBoarding(_ mode: TransitMode?) -> TimeInterval {
        (mode?.isFrequent ?? false) ? 180 : 45
    }

    public init() {}

    /// Une autre source (baromètre, Wi-Fi des stations, recalage à la main) sait où est la rame :
    /// partie de `stopIndex` à `time`, ou à quai à `stopIndex` depuis `time`.
    public mutating func sync(legID: String, stopIndex: Int, departedAt time: Date?, dockedAt docked: Date? = nil) {
        if self.legID != legID {
            self = RideObserver()
            self.legID = legID
        }
        station = stopIndex
        departedAt = time
        dockedSince = docked
        pendingBoarding = nil
        holdStarted = nil
        holdLimit = nil
        holdCap = nil
        confirmed = docked != nil
        beforeStop = nil
        leftStation = nil
        stopBetweenStations = false
        calmTime = 0
        stopSuspected = false
    }

    /// Un arrêt senti par les capteurs dans la section `leg` a été écarté (le GPS voyait la rame lancée, loin de toute
    /// station) : le départ qui suit n'est pas celui d'une station.
    public mutating func noteIgnoredStop(in leg: Leg) {
        follow(leg)
        if station == nil { stopBetweenStations = true }
    }

    /// À quai, d'après les capteurs, à cet arrêt de la section en cours.
    public func dockedStop(in leg: Leg) -> StopTime? {
        guard leg.id == legID, dockedSince != nil, let station, leg.stops.indices.contains(station) else { return nil }
        return leg.stops[station]
    }

    private mutating func follow(_ leg: Leg) {
        guard leg.id != legID else { return }
        self = RideObserver()
        legID = leg.id
    }

    /// `riding` : vrai à bord de la section `legIndex`, faux tant qu'on l'attend sur le quai.
    public mutating func handle(_ event: TrainMotionEvent, journey: Journey, legIndex: Int, riding: Bool) -> Update? {
        guard journey.legs.indices.contains(legIndex) else { return nil }
        let leg = journey.legs[legIndex]
        guard leg.kind == .transit, leg.stops.count >= 2 else { return nil }
        follow(leg)
        let last = leg.stops.count - 1
        let t = event.at
        if event.gapStart != nil {
            // Mesures interrompues (iPhone en main, marche) : ce qu'on savait de la rame est périmé.
            // On repart de l'horaire, qui a continué d'avancer entre-temps.
            station = nil
            dockedSince = nil
            departedAt = nil
            pendingBoarding = nil
            confirmed = false
            beforeStop = nil
            leftStation = nil
            stopBetweenStations = false
        }
        calmTime = 0
        stopSuspected = false

        switch event.kind {
        case .moving:
            movingSince = t
            stoppedSince = nil
            holdStarted = nil
            holdLimit = nil
            holdCap = nil
            // Reparti d'un arrêt en pleine voie (ou écarté par le GPS) : pas d'une station. Vaut pour ce départ seulement.
            let betweenStations = stopBetweenStations
            stopBetweenStations = false
            guard riding else {
                // Sur le quai : la rame part-elle avec nous ? À confirmer dans `tick`.
                // Un RER, un train ou un bus ne part pas en avance (temps réel compris) ; au métro, on a pu
                // prendre la rame d'avant.
                var boarding = t
                // Partie pendant l'interruption, à l'heure prévue ou presque : on garde l'heure prévue.
                if let gap = event.gapStart, leg.departure >= gap.addingTimeInterval(-30), leg.departure <= t {
                    boarding = leg.departure
                }
                let gap = boarding.timeIntervalSince(leg.departure)
                if gap >= -Self.earlyBoarding(leg.line?.mode) && gap <= 600 { pendingBoarding = boarding }
                return nil
            }
            // Repartie pendant l'interruption : on ne sait pas quand. L'horaire reste tel quel.
            guard event.gapStart == nil else { return nil }
            if let s = station, let since = dockedSince {
                dockedSince = nil
                // Arrêt trop court pour une station, vu par les seuls capteurs : arrêté au signal avant la gare. La rame
                // n'y est pas encore : on revient à ce qu'on savait avant, et son arrivée attend.
                if !confirmed, let back = beforeStop, let shortest = Self.minimumDwell(leg.line?.mode),
                   t.timeIntervalSince(since) < shortest {
                    station = back.station
                    departedAt = back.departedAt
                    beforeStop = nil
                    return .notBefore(legIndex: legIndex, stopIndex: s, at: t.addingTimeInterval(10))
                }
                beforeStop = nil
                departedAt = t
                leftStation = s
                return s < last ? .departed(legIndex: legIndex, stopIndex: s, at: t) : nil
            }
            guard station == nil, !betweenStations else { return nil }
            // Premier départ observé : à quelle station étions-nous d'après les horaires ?
            let candidates = leg.stops.indices.filter { k in
                k < last && t >= leg.stops[k].arrival.addingTimeInterval(-90)
                    && t <= TripTracker.dwellEnd(leg.stops[k]).addingTimeInterval(120)
                    && (k > 0 || t >= leg.stops[0].departure.addingTimeInterval(-Self.earlyBoarding(leg.line?.mode)))
            }
            guard let k = candidates.min(by: { abs(t.timeIntervalSince(leg.stops[$0].departure)) < abs(t.timeIntervalSince(leg.stops[$1].departure)) }) else { return nil }
            station = k
            departedAt = t
            return .departed(legIndex: legIndex, stopIndex: k, at: t)

        case .stopped:
            stoppedSince = t
            movingSince = nil
            pendingBoarding = nil
            holdStarted = nil
            holdLimit = nil
            holdCap = nil
            guard riding else { return nil }
            let left = leftStation
            leftStation = nil
            let from: Int
            let leftAt: Date
            let known = station != nil && departedAt != nil
            if let s = station, let departed = departedAt {
                from = s
                leftAt = departed
            } else {
                from = leg.stops.lastIndex(where: { $0.departure <= t }) ?? 0
                leftAt = leg.stops[from].departure
            }
            guard from < last else { return nil }
            let elapsed = t.timeIntervalSince(leftAt)
            let before = known ? Before(station: from, departedAt: leftAt) : Before()
            if elapsed < 20 {
                // Départ vu en retard (iPhone manipulé au moment où la rame partait) : si l'arrêt tombe à
                // l'heure prévue de la station suivante, c'est elle (d'après un journal de trajet).
                let j = from + 1
                guard j <= last, abs(t.timeIntervalSince(leg.stops[j].arrival)) <= 20 else {
                    // RER et trains : repartie de la gare il y a quelques secondes, d'après les seuls capteurs, et déjà
                    // arrêtée, la rame n'en était pas partie. Arrêtée au signal juste avant la gare, assez longtemps pour
                    // passer pour elle, elle vient d'entrer à quai (ou le « départ » était un geste). Elle est à cette
                    // gare, son départ reste à venir ; avant, l'app la voyait repartie, à quai pendant une minute.
                    // Pas au métro : stations proches, une rame arrêtée dans le tunnel juste après son départ, crue
                    // encore à quai, fausserait le compte de la station suivante (temps de trajet trop court).
                    guard left == from, leg.line?.mode == .rer || leg.line?.mode == .train else { return nil }
                    beforeStop = nil
                    stopBetweenStations = false
                    dockedSince = t
                    departedAt = nil
                    return .docked(legIndex: legIndex, stopIndex: from, at: t)
                }
                beforeStop = before
                confirmed = false
                stopBetweenStations = false
                station = j
                dockedSince = t
                departedAt = nil
                return .docked(legIndex: legIndex, stopIndex: j, at: t)
            }
            let plannedStart = leg.stops[from].departure
            var best: (index: Int, score: Double)?
            for j in (from + 1)...last {
                let expected = max(30, leg.stops[j].arrival.timeIntervalSince(plannedStart))
                let ratio = elapsed / expected
                guard ratio >= Self.inBetweenRatio(leg.line?.mode) else { continue }
                let score = abs(log(ratio))
                if best == nil || score < best!.score { best = (j, score) }
            }
            guard let j = best?.index else {
                // Arrêt en pleine voie.
                if station == nil { stopBetweenStations = true }
                return nil
            }
            beforeStop = before
            confirmed = false
            stopBetweenStations = false
            station = j
            dockedSince = t
            departedAt = nil
            // Arrêtée pendant l'interruption : l'heure prévue d'arrivée, si elle y tombe ; sinon la reprise.
            var arrival = t
            if let gap = event.gapStart, leg.stops[j].arrival >= gap, leg.stops[j].arrival <= t {
                arrival = leg.stops[j].arrival
            }
            return .docked(legIndex: legIndex, stopIndex: j, at: arrival)
        }
    }

    /// Appelé régulièrement : confirme un départ du quai de montée, retient la rame à quai
    /// tant qu'elle ne repart pas, et en marche tant qu'elle n'est pas arrivée.
    /// `pushing` : les capteurs sentent la rame accélérer ou freiner (vrai), rien (faux), ou ne mesurent pas (nil).
    public mutating func tick(now: Date, journey: Journey, legIndex: Int, riding: Bool, phase: TrainMotionPhase,
                              pushing: Bool? = nil) -> Update? {
        guard journey.legs.indices.contains(legIndex) else { return nil }
        let leg = journey.legs[legIndex]
        guard leg.kind == .transit, leg.stops.count >= 2 else { return nil }
        follow(leg)
        let last = leg.stops.count - 1
        let dt = lastTick.map { min(5, max(0, now.timeIntervalSince($0))) } ?? 0
        lastTick = now
        switch pushing {
        case true?:
            calmTime = 0
        case false?, nil:
            // Calme, ou rien de mesuré (iPhone en main, marche) : 15 s sans poussée, un arrêt a pu échapper aux capteurs.
            // Un geste bref ne suffit pas : il coupait l'attente, et une rame qui se traînait entre deux gares passait
            // pour arrivée bien avant d'y être.
            calmTime += dt
            if calmTime >= Self.calmBeforeMissedStop { stopSuspected = true }
        }

        // Départ du quai de montée confirmé, même si l'horaire (la retenue au quai) fait déjà rouler la rame : c'est
        // l'heure vue qui compte.
        if let boarding = pendingBoarding, phase == .moving, station == nil,
           now.timeIntervalSince(boarding) >= Self.boardingConfirmation {
            pendingBoarding = nil
            station = 0
            departedAt = boarding
            dockedSince = nil
            return .departed(legIndex: legIndex, stopIndex: 0, at: boarding)
        }
        if !riding { return nil }

        // Toujours à quai alors que l'horaire la fait repartir (jusqu'à 5 min).
        // Par pas de 10 s, pour ne pas recaler le trajet à chaque mesure.
        if phase == .stopped, let s = station, let since = dockedSince, s < last,
           now >= leg.stops[s].departure.addingTimeInterval(-2), now.timeIntervalSince(since) <= 300 {
            return .departed(legIndex: legIndex, stopIndex: s, at: now.addingTimeInterval(10))
        }

        // Toujours en marche alors que l'horaire la voit arrivée : on attend l'arrêt,
        // dans la limite de 60 % du temps de parcours prévu (un arrêt a pu nous échapper).
        if phase == .moving, let s = station, let left = departedAt, s < last {
            let next = leg.stops[s + 1]
            guard now >= next.arrival.addingTimeInterval(-2) else { return nil }
            if holdStarted == nil {
                holdStarted = now
                let run = max(30, next.arrival.timeIntervalSince(left))
                holdLimit = now.addingTimeInterval(max(45, run * 0.6))
                holdCap = now.addingTimeInterval(max(120, run * 1.5))
            }
            // La rame accélère ou freine encore, sans 15 s sans poussée mesurée depuis (calme ou iPhone en main : un arrêt
            // aurait pu nous échapper) : elle roule, on l'attend plus longtemps. Rame ralentie entre deux gares (plus du
            // double du temps prévu) : la gare passait pour atteinte bien avant que la rame y soit.
            if pushing == true, !stopSuspected, let limit = holdLimit, let cap = holdCap {
                holdLimit = min(cap, max(limit, now.addingTimeInterval(20)))
            }
            guard let limit = holdLimit, now < limit else { return nil }
            return .notBefore(legIndex: legIndex, stopIndex: s + 1, at: now.addingTimeInterval(10))
        }
        return nil
    }
}

// MARK: - Arrêt senti alors que le GPS voyait la rame lancée

public enum SensorStopCheck {
    /// Le GPS voyait la rame lancée (`speed` m/s à `fixAt`, en `position` à ± `accuracy` m) peu avant un arrêt senti par
    /// les capteurs (commencé à `stopAt`) : cet arrêt peut-il être une station ? Oui si une station de la section est à
    /// portée dans le temps écoulé (vitesse vue, plus l'accélération typique, sans dépasser la vitesse la plus haute du
    /// mode), et pas trop près pour freiner. Sinon c'est une rame qui file sans secousses (« à quai » en pleine vitesse,
    /// loin de la gare), ou un arrêt en pleine voie.
    ///
    /// GPS lent (moins de 3 m/s : la rame freine, ou est déjà à quai) ou ancien (plus de 2 min) : il ne dit rien contre
    /// l'arrêt. Avant, 30 s de refus à partir de la dernière vitesse vue : une rame entrée vite dans une gare couverte n'y
    /// était jamais « à quai », ni une rame vue au pas tout près de la station.
    public static func gpsAllowsStop(leg: Leg, position: Coordinate, accuracy: Double, speed: Double, fixAt: Date, stopAt: Date) -> Bool {
        guard speed >= 3, leg.kind == .transit else { return true }
        let elapsed = stopAt.timeIntervalSince(fixAt)
        // Le GPS la voyait rouler quand l'arrêt aurait commencé.
        guard elapsed >= -3 else { return false }
        guard elapsed <= 120 else { return true }
        let track = leg.path.count >= 2 ? leg.path : leg.stops.compactMap(\.coordinate)
        guard track.count >= 2 else { return true }
        let mode = leg.line?.mode ?? .other
        let cum = PolylineMath.cumulative(track)
        let here = PolylineMath.project(position, onto: track, cumulative: cum)
        let t = max(0, elapsed)
        let reach = min(speed * t + 0.5 * mode.typicalAcceleration * t * t, max(speed, highestSpeed(mode)) * t)
        // Freinage d'urgence (1,5 m/s²) : plus près, la rame ne peut pas s'y arrêter.
        let braking = speed * speed / 3
        let margin = max(0, accuracy) + mode.platformLength / 2 + 30
        return leg.stops.contains { stop in
            guard let c = stop.coordinate else { return false }
            let ahead = PolylineMath.project(c, onto: track, cumulative: cum) - here
            return ahead >= braking - margin && ahead <= reach + margin
        }
    }

    /// Vitesse la plus haute d'une rame (m/s), large : on ne refuse un arrêt que s'il est vraiment hors de portée.
    static func highestSpeed(_ mode: TransitMode) -> Double {
        switch mode {
        case .rer, .train: return 40
        case .metro, .other, .bus: return 25
        case .tram: return 20
        case .cable: return 10
        }
    }
}

// MARK: - Sur le quai : les capteurs ont-ils senti la rame partir ?

/// Sur le quai sans GPS (sous terre) : les capteurs écoutaient-ils quand la rame devait partir, sans rien sentir partir ?
/// Une rame qui part pousse (TrainMotionDetector) ; 15 s d'écoute d'affilée dès l'heure de départ sans départ senti, c'est
/// qu'on est resté sur le quai. Une rame bondée laissée passer : l'app suivait celle partie sans nous, en avance sur la
/// suivante, qu'on avait prise.
public struct PlatformListening: Equatable, Sendable {
    struct Span: Equatable, Sendable {
        var from: Date
        var to: Date
    }

    private(set) var spans: [Span] = []
    /// Dernier départ senti (début de la poussée).
    public private(set) var lastDeparture: Date?

    /// Écoute nécessaire, d'affilée, à partir de l'heure de départ.
    public static let needed: TimeInterval = 15

    public init() {}

    /// Les capteurs mesurent-ils (pas de geste, pas de marche) en ce moment ? Appelé environ chaque seconde.
    public mutating func note(listening: Bool, at now: Date) {
        spans.removeAll { now.timeIntervalSince($0.to) > 900 }
        guard listening else { return }
        if let last = spans.last, now.timeIntervalSince(last.to) <= 2.5, now >= last.to {
            spans[spans.count - 1].to = now
        } else {
            spans.append(Span(from: now, to: now))
        }
    }

    /// Un départ de rame senti par les capteurs, commencé à `time`.
    public mutating func noteDeparture(at time: Date) {
        lastDeparture = max(lastDeparture ?? time, time)
    }

    /// La rame devait partir à `departure` : les capteurs écoutaient à ce moment-là (5 s près) et encore 15 s après, sans
    /// sentir de départ depuis (30 s avant l'heure, une rame en avance), et écoutent encore (ou depuis moins de 30 s).
    public func stayedOnPlatform(departure: Date, now: Date) -> Bool {
        if let felt = lastDeparture, felt >= departure.addingTimeInterval(-30) { return false }
        guard let last = spans.last, now.timeIntervalSince(last.to) <= 30 else { return false }
        return spans.contains { span in
            span.from <= departure.addingTimeInterval(5)
                && span.to.timeIntervalSince(max(span.from, departure)) >= Self.needed
        }
    }
}

extension Journey {
    /// Applique une observation des capteurs au trajet.
    public func applying(_ update: RideObserver.Update) -> Journey {
        switch update {
        case .docked(let leg, let stop, let at):
            return arrived(legIndex: leg, stopIndex: stop, at: at)
        case .notBefore(let leg, let stop, let at):
            guard legs.indices.contains(leg), legs[leg].stops.indices.contains(stop),
                  legs[leg].stops[stop].arrival < at else { return self }
            return arrived(legIndex: leg, stopIndex: stop, at: at)
        case .departed(let leg, let stop, let at):
            return departed(legIndex: leg, stopIndex: stop, at: at)
        }
    }
}

// MARK: - Vitesse entre deux arrêts

/// Trajet entre deux arrêts : accélération, vitesse de croisière, freinage.
/// Donne une position et une vitesse plus réalistes qu'une avance à vitesse constante.
public enum RunProfile {
    /// Distance parcourue (m) et vitesse (m/s) après `elapsed` secondes d'un trajet de `length` mètres en `duration` secondes.
    public static func state(elapsed: TimeInterval, duration: TimeInterval, length: Double, acceleration: Double) -> (distance: Double, speed: Double) {
        guard duration > 0, length > 0 else { return (elapsed >= duration ? length : 0, 0) }
        let t = min(duration, max(0, elapsed))
        var a = max(0.1, acceleration)
        // Trajet trop court pour atteindre une vitesse de croisière : accélérer puis freiner aussitôt.
        if a * duration * duration / 4 <= length { a = 4 * length / (duration * duration) }
        let disc = max(0, a * a * duration * duration - 4 * a * length)
        let cruise = (a * duration - disc.squareRoot()) / 2
        let t1 = cruise / a
        if t < t1 { return (0.5 * a * t * t, a * t) }
        if t <= duration - t1 { return (0.5 * a * t1 * t1 + cruise * (t - t1), cruise) }
        let remaining = duration - t
        return (length - 0.5 * a * remaining * remaining, a * remaining)
    }
}

extension TransitMode {
    /// Accélération et freinage typiques (m/s²).
    public var typicalAcceleration: Double {
        switch self {
        case .metro: return 1.0
        case .rer, .train: return 0.7
        case .tram: return 0.9
        case .bus: return 0.9
        case .cable: return 0.5
        case .other: return 0.8
        }
    }
}

// MARK: - Sous terre ?

public enum Underground {
    /// Le tronçon est-il probablement souterrain ? Le métro, presque partout ; le RER et le train,
    /// dans Paris et sous La Défense ; le tram, le bus et le câble, jamais.
    /// Ne sert qu'à nommer la perte du GPS : on ne dit « sous terre » que si le GPS est vraiment perdu.
    public static func isLikely(mode: TransitMode?, at position: Coordinate?) -> Bool {
        switch mode {
        case .metro: return true
        case .rer, .train:
            guard let position else { return false }
            return contains(paris, position) || position.distance(to: laDefense) < 900
        default: return false
        }
    }

    static let laDefense = Coordinate(latitude: 48.8919, longitude: 2.2384)

    /// Le boulevard périphérique, à grands traits.
    static let paris: [Coordinate] = [
        (48.8781, 2.2825), (48.8946, 2.3133), (48.8983, 2.3593), (48.8977, 2.3860),
        (48.8885, 2.3925), (48.8645, 2.4085), (48.8470, 2.4105), (48.8337, 2.4024),
        (48.8215, 2.3693), (48.8190, 2.3595), (48.8233, 2.3254), (48.8323, 2.2877),
        (48.8379, 2.2570), (48.8478, 2.2585), (48.8605, 2.2690),
    ].map { Coordinate(latitude: $0.0, longitude: $0.1) }

    static func contains(_ polygon: [Coordinate], _ point: Coordinate) -> Bool {
        var inside = false
        var j = polygon.count - 1
        for i in polygon.indices {
            let a = polygon[i], b = polygon[j]
            if (a.latitude > point.latitude) != (b.latitude > point.latitude) {
                let x = (b.longitude - a.longitude) * (point.latitude - a.latitude) / (b.latitude - a.latitude) + a.longitude
                if point.longitude < x { inside.toggle() }
            }
            j = i
        }
        return inside
    }
}

// MARK: - Descente

public enum Alighting {
    /// Le GPS revient (sortie de la gare) et montre qu'on est descendu : au quai d'arrivée sans rouler,
    /// ou déjà sur le chemin à pied qui suit, loin de la voie.
    public static func byGPS(leg: Leg, next: Leg?, position: Coordinate, speed: Double?, now: Date) -> Bool {
        guard leg.kind == .transit, let alight = leg.alightingStop, let mode = leg.line?.mode,
              (speed ?? 0) < 3, now >= alight.arrival.addingTimeInterval(-600) else { return false }
        // Bus, tram : arrêté pour de bon (portes ouvertes), pas au pas derrière un feu ou dans la gare routière.
        // En bus : « descendu » à 58 m de l'arrêt, le bus roulant encore à 2,5 m/s ; il s'est arrêté 14 s plus
        // tard, à 35 m du point de l'arrêt. Une rame, elle, ne roule pas au pas le long du quai.
        let stopped = !mode.sharesTheRoad || (speed ?? 0) < 1
        if stopped, let stop = alight.coordinate, position.distance(to: stop) <= mode.atStopTolerance + 30 { return true }
        guard let next, next.kind != .transit, next.path.count >= 2,
              let stop = alight.coordinate, position.distance(to: stop) <= 800 else { return false }
        let track = leg.path.count >= 2 ? leg.path : leg.stops.compactMap(\.coordinate)
        return PolylineMath.distance(from: position, to: next.path) <= 40
            && PolylineMath.distance(from: position, to: track) >= 120
    }

    /// Passe validé alors qu'on croit être dans ce bus ou ce tram : est-ce la sortie (descendu, entrée de la ligne
    /// suivante) ? On ne valide jamais en descendant d'un bus : il faut que le GPS montre qu'on n'y est plus, à pied ou
    /// arrêté près de l'arrêt de descente ou de la montée suivante. Sans GPS, tout près de l'arrivée seulement : le
    /// dernier arrêt à venir, ou moins de 2 min.
    ///
    /// Bus de 3 arrêts : « les deux derniers arrêts » couvraient tout le trajet, et la validation en montant (à un autre
    /// arrêt que prévu) passait pour la montée dans le bus suivant, à 2,5 km de son arrêt.
    public static func validationLeavesRide(leg: Leg, next: Leg?, position: Coordinate?, accuracy: Double?, speed: Double?,
                                            stopsRemaining: Int?, now: Date) -> Bool {
        if let position, let accuracy, accuracy >= 0, accuracy <= 65 {
            // À la vitesse d'un véhicule : on y est encore.
            if (speed ?? 0) >= 3 { return false }
            let mode = leg.line?.mode ?? .bus
            if let stop = leg.alightingStop?.coordinate, position.distance(to: stop) <= mode.atStopTolerance + 200 { return true }
            if let next, let boarding = next.boardingStop?.coordinate,
               position.distance(to: boarding) <= (next.line?.mode ?? .bus).atStopTolerance + 150 { return true }
            return false
        }
        return (stopsRemaining ?? 99) <= 1 || leg.arrival.timeIntervalSince(now) < 120
    }

    /// En surface (métro aérien, RER en banlieue), le GPS voit la rame encore lancée
    /// avant l'arrêt de descente : elle n'y sera pas avant l'heure renvoyée (vitesse actuelle, puis freinage).
    /// `nil` si elle est à quai ou presque, trop lente, loin de la ligne, ou si le GPS est imprécis.
    public static func earliestArrival(leg: Leg, position: Coordinate, accuracy: Double, speed: Double?, now: Date) -> Date? {
        guard leg.kind == .transit, let speed, speed >= 3, accuracy <= 65,
              let stop = leg.alightingStop?.coordinate else { return nil }
        let track = leg.path.count >= 2 ? leg.path : leg.stops.compactMap(\.coordinate)
        guard track.count >= 2 else { return nil }
        let cum = PolylineMath.cumulative(track)
        // Sur une ligne droite tirée faute de géométrie, la voie passe parfois à des kilomètres : la distance restante,
        // mesurée sur la droite (plus courte que la voie), donne encore une arrivée « au plus tôt ».
        guard let fit = PolylineMath.fit(position, onto: track, cumulative: cum), fit.fits(max(80, accuracy + 30)) else { return nil }
        let along = fit.along
        // PRIM place l'arrêt vers le milieu du quai ; en queue de rame, on s'arrête jusqu'à 0,4 longueur de rame avant
        // (en RER : voiture de tête 90 m après le point de l'arrêt, voiture de queue 85 m avant). Au plus tôt,
        // c'est la queue qui compte.
        let rear = 0.4 * (leg.line?.mode ?? .other).platformLength
        let remaining = PolylineMath.project(stop, onto: track, cumulative: cum) - along - rear
        guard remaining > 40 else { return nil }
        let a = max(0.5, (leg.line?.mode ?? .other).typicalAcceleration)
        return now.addingTimeInterval(remaining / speed + speed / (2 * a))
    }

    /// Arrêtée ou lente (feu rouge, arrêt intermédiaire, bouchon), la rame est encore nettement avant l'arrêt de
    /// descente d'après un GPS précis : elle n'y sera pas avant l'heure renvoyée, même à sa vitesse la plus haute.
    /// Bus arrêté à l'arrêt d'avant, à 450 m de celui où descendre, 3 min en retard : l'horaire décrétait la
    /// descente et l'app passait à la correspondance. `nil` près de l'arrêt, loin de la ligne, ou GPS imprécis.
    ///
    /// Bus et tram : dès 60 m. Bus arrêté au feu à 82 m de son terminus : l'horaire
    /// finissait le bus, l'écran passait au RER, puis revenait au bus quand il repartait.
    /// Au moins 10 s : une retenue plus courte expirait entre deux mises à jour (l'écran clignotait).
    public static func stillBefore(leg: Leg, position: Coordinate, accuracy: Double, now: Date) -> Date? {
        guard leg.kind == .transit, accuracy <= 50, let mode = leg.line?.mode,
              let stop = leg.alightingStop?.coordinate else { return nil }
        let margin = mode.sharesTheRoad ? max(60, mode.atStopTolerance + 30) : max(150, mode.atStopTolerance + 100)
        // À vol d'oiseau aussi : une ligne qui repasse près de l'arrêt ne fait pas croire qu'on en est loin.
        guard position.distance(to: stop) > margin * 0.8 else { return nil }
        let track = leg.path.count >= 2 ? leg.path : leg.stops.compactMap(\.coordinate)
        guard track.count >= 2 else { return nil }
        let cum = PolylineMath.cumulative(track)
        guard let fit = PolylineMath.fit(position, onto: track, cumulative: cum), fit.fits(max(60, accuracy + 25)) else { return nil }
        let along = fit.along
        let remaining = PolylineMath.project(stop, onto: track, cumulative: cum) - along
        guard remaining > margin else { return nil }
        return now.addingTimeInterval(max(10, remaining / topSpeed(mode)))
    }

    /// La vitesse la plus haute d'une rame de ce mode (m/s) : pour une arrivée « au plus tôt ».
    static func topSpeed(_ mode: TransitMode) -> Double {
        switch mode {
        case .rer, .train: return 36
        case .metro: return 22
        case .tram: return 17
        case .cable: return 8
        case .bus, .other: return 14
        }
    }

    /// Des pas après un arrêt vu : la rame est à quai à l'arrêt de descente (ou arrêtée tout près de l'heure
    /// d'arrivée), on marche, on est descendu.
    ///
    /// Sans arrêt vu (rame en marche, ou plus mesurée pendant qu'on marche), il faut une vraie marche : on se lève et
    /// on va vers les portes avant l'arrêt. En métro : trajet clos 15 s avant le terminus, rame encore en marche.
    public static func byWalking(leg: Leg, dockedStop: Int?, motion: TrainMotionPhase, walkingFor: TimeInterval = 0, now: Date) -> Bool {
        guard leg.kind == .transit, leg.stops.count >= 2 else { return false }
        let last = leg.stops.count - 1
        if dockedStop == last { return true }
        if let docked = dockedStop, docked < last - 1 { return false }
        let arrival = leg.stops[last].arrival
        if motion == .stopped {
            let window: TimeInterval = dockedStop == last - 1 ? 60 : 150
            return now >= arrival.addingTimeInterval(-window)
        }
        return walkingFor >= walkOff && now >= arrival.addingTimeInterval(-60)
    }

    /// Marche continue qui dit, sans arrêt vu, qu'on est descendu : aller vers les portes prend moins de temps.
    public static let walkOff: TimeInterval = 20
}

// MARK: - Station repérée par le Wi-Fi ou les antennes

/// Sous terre, iOS place souvent l'iPhone grâce au Wi-Fi et aux antennes 4G des stations (tout le
/// métro parisien est couvert) : quand la rame entre dans une station, la position saute dessus.
/// C'est indépendant des capteurs, donc ça marche aussi iPhone en main.
///
/// Piège connu : une position peut rester collée à une gare pendant que la rame roule. On ne réagit
/// donc qu'à un saut de position vers une nouvelle station, plus loin sur la ligne ; un grand écart
/// avec l'horaire doit être confirmé par une deuxième position.
public struct StationFixTracker: Equatable, Sendable {
    public private(set) var legID: String?
    /// Dernière station reconnue, et quand.
    public private(set) var station: Int?
    public private(set) var seenAt: Date?
    private var lastFix: Coordinate?
    private var lastFixAt: Date?
    /// Station vue une fois, en attente de confirmation (grand recalage).
    private var pending: (station: Int, at: Date)?

    public init() {}

    public static func == (a: StationFixTracker, b: StationFixTracker) -> Bool {
        a.legID == b.legID && a.station == b.station && a.seenAt == b.seenAt
            && a.lastFix == b.lastFix && a.lastFixAt == b.lastFixAt
            && a.pending?.station == b.pending?.station && a.pending?.at == b.pending?.at
    }

    /// La station de la section où se trouve une position Wi-Fi ou antennes, s'il n'y a pas de doute.
    public static func station(near fix: Coordinate, accuracy: Double, in leg: Leg) -> Int? {
        guard accuracy >= 0, accuracy <= 150 else { return nil }
        let distances = leg.stops.enumerated().compactMap { k, stop in stop.coordinate.map { (k, fix.distance(to: $0)) } }
        guard let best = distances.min(by: { $0.1 < $1.1 }), best.1 <= max(150, accuracy + 50) else { return nil }
        // Une autre station presque aussi proche : on ne sait pas laquelle.
        if let second = distances.filter({ $0.0 != best.0 }).map(\.1).min(), second < max(best.1 * 2, best.1 + 250) {
            return nil
        }
        return best.0
    }

    /// La station repérée est désormais `k` (recalage à la main, par exemple).
    public mutating func set(station k: Int, legID id: String, at time: Date) {
        if legID != id { self = StationFixTracker() }
        legID = id
        station = k
        seenAt = time
        pending = nil
    }

    /// Une position iOS (Wi-Fi ou antennes, `accuracy` en mètres, datée `time`) pendant la section
    /// `legIndex`, à bord ou sur le quai : à une nouvelle station, la rame y est.
    public mutating func observe(fix: Coordinate, accuracy: Double, at time: Date, journey: Journey, legIndex: Int, now: Date) -> RideObserver.Update? {
        guard journey.legs.indices.contains(legIndex) else { return nil }
        let leg = journey.legs[legIndex]
        guard leg.kind == .transit, leg.stops.count >= 2 else { return nil }
        if legID != leg.id {
            self = StationFixTracker()
            legID = leg.id
        }
        // Une position déjà vue, ou trop vieille (iOS redonne parfois la dernière connue).
        guard now.timeIntervalSince(time) <= 15, lastFixAt.map({ time > $0 }) ?? true else { return nil }
        let previous = lastFix
        lastFix = fix
        lastFixAt = time
        // La station de montée ne dit rien (la position y reste souvent collée après le départ).
        guard let k = Self.station(near: fix, accuracy: accuracy, in: leg), k > 0 else { return nil }
        // Jamais en arrière, ni deux fois la même station.
        if let station, k <= station { return nil }
        // Il faut un saut de position vers cette station (une position immobile est peut-être collée
        // à une gare), ou la confirmation, quelques secondes plus tard, d'un saut déjà vu.
        let jumped = previous.map { $0.distance(to: fix) >= 80 } ?? false
        let confirming = pending.map { $0.station == k && time.timeIntervalSince($0.at) >= 5 && time.timeIntervalSince($0.at) <= 45 } ?? false
        guard jumped || confirming else { return nil }
        let gap = time.timeIntervalSince(leg.stops[k].arrival)
        // Plus de 6 min d'écart avec l'horaire : une position fausse plutôt qu'une rame si décalée.
        guard abs(gap) <= 360 else { return nil }
        // Gros recalage (plus de 2 min 30) : confirmé par une deuxième position sur la même station.
        if abs(gap) > 150 && !confirming {
            pending = (k, time)
            return nil
        }
        pending = nil
        station = k
        seenAt = time
        // Déjà à l'heure à cette station : rien à recaler.
        guard abs(gap) > 30 else { return nil }
        return .docked(legIndex: legIndex, stopIndex: k, at: time)
    }
}
