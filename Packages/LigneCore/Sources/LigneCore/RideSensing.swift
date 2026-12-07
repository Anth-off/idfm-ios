import Foundation

// Suivre la rame sans GPS (sous terre) avec les capteurs de l'iPhone.
//
// Méthode éprouvée (SubwayPS, Stockx, Hecht et Schöning, 2014 ; reprise par l'app Transit,
// « GO Underground ») : en marche, une rame vibre et secoue sans arrêt dans tous les sens ;
// à quai, ces petites accélérations retombent presque à zéro. On en déduit « à l'arrêt » ou
// « en marche », puis on compte les stations en comparant la durée de chaque trajet entre deux
// arrêts aux horaires (un arrêt trop tôt est un arrêt en pleine voie, à un signal).
// Seul, l'accéléromètre reconnaît environ 85 % des arrêts ; d'où la fusion avec le temps réel
// PRIM, le podomètre (on descend : on marche) et le GPS dès qu'il revient.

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

// MARK: - Arrêt ou marche, d'après l'accéléromètre

public enum TrainMotionPhase: String, Equatable, Sendable {
    case unknown, stopped, moving
}

public struct TrainMotionEvent: Equatable, Sendable {
    public enum Kind: String, Equatable, Sendable { case stopped, moving }
    public var kind: Kind
    /// Début réel de l'arrêt ou du départ : la détection arrive quelques secondes après.
    public var at: Date
    /// Les mesures étaient interrompues depuis cette heure (iPhone en main, marche) : la rame a pu
    /// partir ou s'arrêter entre-temps sans qu'on le voie ; `at` est alors la reprise des mesures.
    public var gapStart: Date?

    public init(kind: Kind, at: Date, gapStart: Date? = nil) {
        self.kind = kind
        self.at = at
        self.gapStart = gapStart
    }
}

/// Détecte si la rame roule ou est arrêtée à partir de l'accélération de l'iPhone (sans la gravité).
///
/// - moyenne glissante sur 2 s de la norme de l'accélération (comme SubwayPS) ;
/// - à l'arrêt après 5 s sous le seuil, en marche après 6 s au-dessus (hystérésis ±15 %) ;
/// - seuil de départ 0,2 m/s², puis ajusté au voyage : sur les 10 dernières minutes, les niveaux
///   forment deux groupes (à quai, en marche) ; le seuil se place entre les deux (méthode d'Otsu).
///   Les métros sur pneus vibrent moins que les RER, chaque iPhone et chaque poche aussi ;
/// - quand on manipule l'iPhone ou qu'on marche (grands chocs, rotations, pas), on n'en tire rien.
///
/// Une instance n'est pas partagée entre fils d'exécution : l'app la nourrit sur une seule file.
public final class TrainMotionDetector {
    public struct Settings: Sendable {
        public var initialThreshold = 0.2
        public var minThreshold = 0.06
        public var maxThreshold = 0.35
        public var blockDuration: TimeInterval = 0.5
        public var smoothingBlocks = 4
        public var stopDuration: TimeInterval = 5
        public var moveDuration: TimeInterval = 8
        /// Part des demi-secondes au-dessus du seuil pour parler de marche : une rame qui roule vibre
        /// sans arrêt ; des voyageurs qui montent, des valises, la ventilation secouent par à-coups.
        public var movingShare = 0.8
        /// Au-delà, c'est la main ou un pas, pas la rame.
        public var handlingPeak = 3.5
        public var handlingRotation = 1.5
        /// L'iPhone tenu en main s'incline sans cesse de quelques degrés ; posé ou en poche, même dans
        /// une rame qui roule, il ne bouge presque pas. Au-delà de cette inclinaison (degrés par
        /// demi-seconde), les secousses viennent de la main, pas de la rame.
        public var handlingTilt = 1.5
        public var walkingLevel = 1.4
        /// Manipulé (ou en marche) plus longtemps que ça, on ne sait plus si la rame roule ou est à quai.
        public var gapDuration: TimeInterval = 6

        public init() {}
    }

    public let settings: Settings
    public private(set) var phase: TrainMotionPhase = .unknown
    public private(set) var phaseStart: Date?
    /// Niveau de vibration lissé (m/s²).
    public private(set) var level: Double = 0
    public private(set) var threshold: Double
    /// L'utilisateur bouge l'iPhone ou marche : les mesures sont ignorées.
    public private(set) var isUserActive = false

    private var blockStart: Date?
    private var blockSum = 0.0
    private var blockCount = 0
    private var blockPeak = 0.0
    private var blockRotation = 0.0
    private var blockGravityStart: (x: Double, y: Double, z: Double)?
    private var blockTilt = 0.0
    private var recent: [Double] = []
    private var lowSince: Date?
    private var highSince: Date?
    /// Pour chaque demi-seconde récente (vibrations au-dessus du seuil ?), et leur heure.
    private var highFlags: [(above: Bool, time: Date)] = []
    private var userActiveUntil: Date?
    /// Début de la manipulation en cours, et de l'interruption des mesures qu'elle a causée.
    private var activeSince: Date?
    private var gapStart: Date?
    /// Niveaux récents (logarithme), pour placer le seuil entre le calme et les vibrations.
    private var history: [Double] = []
    private var blocksSinceLearning = 0
    private var events: [TrainMotionEvent] = []

    public init(settings: Settings = Settings()) {
        self.settings = settings
        self.threshold = settings.initialThreshold
    }

    /// Une mesure : norme de l'accélération sans la gravité (m/s²) et vitesse de rotation (rad/s).
    /// `gravity` : direction de la gravité vue par l'iPhone (sert à voir s'il est tenu en main).
    public func add(acceleration: Double, rotation: Double = 0, gravity: (x: Double, y: Double, z: Double)? = nil, at time: Date) {
        if blockStart == nil { blockStart = time }
        if let gravity {
            if blockGravityStart == nil { blockGravityStart = gravity }
            if let start = blockGravityStart {
                blockTilt = max(blockTilt, Self.angle(start, gravity))
            }
        }
        blockSum += acceleration
        blockCount += 1
        blockPeak = max(blockPeak, acceleration)
        blockRotation = max(blockRotation, rotation)
        if let start = blockStart, time.timeIntervalSince(start) >= settings.blockDuration {
            closeBlock(at: time)
        }
    }

    /// Le podomètre a compté des pas : on marche, les vibrations ne disent rien de la rame.
    public func userIsWalking(at time: Date, for duration: TimeInterval = 3) {
        let until = time.addingTimeInterval(duration)
        userActiveUntil = max(userActiveUntil ?? until, until)
    }

    /// Angle (degrés) entre deux directions de la gravité.
    static func angle(_ a: (x: Double, y: Double, z: Double), _ b: (x: Double, y: Double, z: Double)) -> Double {
        let na = (a.x * a.x + a.y * a.y + a.z * a.z).squareRoot()
        let nb = (b.x * b.x + b.y * b.y + b.z * b.z).squareRoot()
        guard na > 0, nb > 0 else { return 0 }
        let cosine = max(-1, min(1, (a.x * b.x + a.y * b.y + a.z * b.z) / (na * nb)))
        return acos(cosine) * 180 / .pi
    }

    /// Arrêts et départs détectés depuis le dernier appel.
    public func drainEvents() -> [TrainMotionEvent] {
        defer { events.removeAll() }
        return events
    }

    private func closeBlock(at time: Date) {
        let mean = blockCount > 0 ? blockSum / Double(blockCount) : 0
        let peak = blockPeak, rotation = blockRotation, tilt = blockTilt
        blockGravityStart = nil
        blockTilt = 0
        blockStart = time
        blockSum = 0
        blockCount = 0
        blockPeak = 0
        blockRotation = 0

        recent.append(mean)
        if recent.count > settings.smoothingBlocks { recent.removeFirst(recent.count - settings.smoothingBlocks) }
        let smoothed = recent.reduce(0, +) / Double(recent.count)
        level = smoothed

        if peak > settings.handlingPeak || rotation > settings.handlingRotation || smoothed > settings.walkingLevel {
            userIsWalking(at: time, for: 2)
        }
        if tilt > settings.handlingTilt {
            // iPhone en main : on attend qu'il soit reposé (3 s) avant de croire aux vibrations.
            userIsWalking(at: time, for: 3)
        }
        isUserActive = (userActiveUntil ?? .distantPast) > time
        if isUserActive {
            // Rien de fiable pendant qu'on bouge. Un coup d'œil (quelques secondes) met les compteurs en
            // pause ; au-delà (voir plus bas), on oublie tout et on recommence à compter après.
            if activeSince == nil { activeSince = time }
            // Plusieurs secondes sans mesure : la rame a pu partir ou s'arrêter. L'état d'avant n'est plus
            // sûr (« à quai » resterait affiché pendant que la rame roule) ; la prochaine décision le dira.
            if let since = activeSince, time.timeIntervalSince(since) >= settings.gapDuration {
                lowSince = nil
                highSince = nil
                if phase != .unknown {
                    phase = .unknown
                    phaseStart = nil
                    gapStart = since
                }
            }
            return
        }
        activeSince = nil

        // Le lissage sur 2 s retarde la détection d'environ 1 s.
        let lag = settings.blockDuration * Double(settings.smoothingBlocks) / 2
        let start = time.addingTimeInterval(-lag)
        if smoothed < threshold * 0.85 {
            lowSince = lowSince ?? start
            highSince = nil
        } else if smoothed > threshold * 1.15 {
            if highSince == nil {
                highSince = start
                highFlags.removeAll()
            }
            lowSince = nil
        }
        if highSince != nil {
            highFlags.append((mean > threshold, time))
            let window = Int(settings.moveDuration / settings.blockDuration)
            if highFlags.count > window { highFlags.removeFirst(highFlags.count - window) }
        }

        if phase != .stopped, let since = lowSince, time.timeIntervalSince(since) >= settings.stopDuration {
            phase = .stopped
            phaseStart = since
            events.append(TrainMotionEvent(kind: .stopped, at: since, gapStart: gapStart))
            gapStart = nil
        } else if phase != .moving, let since = highSince, time.timeIntervalSince(since) >= settings.moveDuration,
                  highFlags.count >= Int(settings.moveDuration / settings.blockDuration),
                  Double(highFlags.filter(\.above).count) >= Double(highFlags.count) * settings.movingShare {
            // Début des vibrations continues (pas celui des premières secousses).
            let begin = max(since, (highFlags.first?.time ?? since).addingTimeInterval(-lag))
            phase = .moving
            phaseStart = begin
            events.append(TrainMotionEvent(kind: .moving, at: begin, gapStart: gapStart))
            gapStart = nil
        }
        learn(smoothed)
    }

    /// Place le seuil entre les deux groupes de niveaux mesurés (calme à quai, vibrations en marche).
    private func learn(_ value: Double) {
        history.append(log(max(0.005, value)))
        if history.count > 1200 { history.removeFirst(history.count - 1200) }
        blocksSinceLearning += 1
        guard blocksSinceLearning >= 20, history.count >= 60 else { return }
        blocksSinceLearning = 0
        if let split = Self.otsu(history) {
            threshold = min(settings.maxThreshold, max(settings.minThreshold, split))
        }
    }

    /// Seuil d'Otsu sur les logarithmes : `nil` si les niveaux ne forment pas deux groupes nets.
    static func otsu(_ values: [Double]) -> Double? {
        let sorted = values.sorted()
        let n = Double(sorted.count)
        let total = sorted.reduce(0, +)
        var below = 0.0
        var best: (score: Double, low: Double, high: Double, share: Double)?
        for i in 0..<(sorted.count - 1) {
            below += sorted[i]
            let w0 = Double(i + 1) / n
            let m0 = below / Double(i + 1)
            let m1 = (total - below) / (n - Double(i + 1))
            let score = w0 * (1 - w0) * (m1 - m0) * (m1 - m0)
            if best == nil || score > best!.score { best = (score, m0, m1, w0) }
        }
        guard let best, best.share >= 0.15, best.share <= 0.85, best.high - best.low >= log(2.5) else { return nil }
        return exp((best.low + best.high) / 2)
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

    /// Un arrêt plus tôt que 65 % du temps prévu jusqu'à la station suivante est un arrêt en pleine voie.
    public static let inBetweenRatio = 0.65

    /// RER et trains : leurs horaires sont larges (Austerlitz → Bibliothèque : 2 min 40 prévues, 1 min 38
    /// en vrai, d'après un journal de trajet) ; la limite descend à 50 %.
    public static func inBetweenRatio(_ mode: TransitMode?) -> Double {
        mode == .rer || mode == .train ? 0.5 : inBetweenRatio
    }
    /// Un départ du quai de montée est retenu après 20 s de marche continue.
    public static let boardingConfirmation: TimeInterval = 25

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
        }

        switch event.kind {
        case .moving:
            movingSince = t
            stoppedSince = nil
            holdStarted = nil
            holdLimit = nil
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
            if let s = station, dockedSince != nil {
                dockedSince = nil
                departedAt = t
                return s < last ? .departed(legIndex: legIndex, stopIndex: s, at: t) : nil
            }
            guard station == nil else { return nil }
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
            guard riding else { return nil }
            let from: Int
            let leftAt: Date
            if let s = station, let departed = departedAt {
                from = s
                leftAt = departed
            } else {
                from = leg.stops.lastIndex(where: { $0.departure <= t }) ?? 0
                leftAt = leg.stops[from].departure
            }
            guard from < last else { return nil }
            let elapsed = t.timeIntervalSince(leftAt)
            if elapsed < 20 {
                // Départ vu en retard (iPhone manipulé au moment où la rame partait) : si l'arrêt tombe à
                // l'heure prévue de la station suivante, c'est elle (Saint-Marcel, d'après un journal).
                let j = from + 1
                guard j <= last, abs(t.timeIntervalSince(leg.stops[j].arrival)) <= 20 else { return nil }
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
            guard let j = best?.index else { return nil }  // arrêt en pleine voie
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
    public mutating func tick(now: Date, journey: Journey, legIndex: Int, riding: Bool, phase: TrainMotionPhase) -> Update? {
        guard journey.legs.indices.contains(legIndex) else { return nil }
        let leg = journey.legs[legIndex]
        guard leg.kind == .transit, leg.stops.count >= 2 else { return nil }
        follow(leg)
        let last = leg.stops.count - 1

        if !riding {
            guard let boarding = pendingBoarding, phase == .moving,
                  now.timeIntervalSince(boarding) >= Self.boardingConfirmation else { return nil }
            pendingBoarding = nil
            station = 0
            departedAt = boarding
            dockedSince = nil
            return .departed(legIndex: legIndex, stopIndex: 0, at: boarding)
        }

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
            }
            guard let limit = holdLimit, now < limit else { return nil }
            return .notBefore(legIndex: legIndex, stopIndex: s + 1, at: now.addingTimeInterval(10))
        }
        return nil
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
        if let stop = alight.coordinate, position.distance(to: stop) <= mode.atStopTolerance + 30 { return true }
        guard let next, next.kind != .transit, next.path.count >= 2,
              let stop = alight.coordinate, position.distance(to: stop) <= 800 else { return false }
        let track = leg.path.count >= 2 ? leg.path : leg.stops.compactMap(\.coordinate)
        return PolylineMath.distance(from: position, to: next.path) <= 40
            && PolylineMath.distance(from: position, to: track) >= 120
    }

    /// En surface (viaduc de la ligne 5 avant Austerlitz, RER en banlieue), le GPS voit la rame encore lancée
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
        let remaining = PolylineMath.project(stop, onto: track, cumulative: cum) - along
        guard remaining > 40 else { return nil }
        let a = max(0.5, (leg.line?.mode ?? .other).typicalAcceleration)
        return now.addingTimeInterval(remaining / speed + speed / (2 * a))
    }

    /// Arrêtée ou lente (feu rouge, arrêt intermédiaire, bouchon), la rame est encore nettement avant l'arrêt de
    /// descente d'après un GPS précis : elle n'y sera pas avant l'heure renvoyée, même à sa vitesse la plus haute.
    /// Bus 4451 arrêté à Hôpital, à 450 m de Gare de Dourdan, 3 min en retard (07/12) : l'horaire décrétait la
    /// descente et l'app passait à la correspondance. `nil` près de l'arrêt, loin de la ligne, ou GPS imprécis.
    public static func stillBefore(leg: Leg, position: Coordinate, accuracy: Double, now: Date) -> Date? {
        guard leg.kind == .transit, accuracy <= 50, let mode = leg.line?.mode,
              let stop = leg.alightingStop?.coordinate else { return nil }
        let margin = max(150, mode.atStopTolerance + 100)
        // À vol d'oiseau aussi : une ligne qui repasse près de l'arrêt ne fait pas croire qu'on en est loin.
        guard position.distance(to: stop) > margin * 0.8 else { return nil }
        let track = leg.path.count >= 2 ? leg.path : leg.stops.compactMap(\.coordinate)
        guard track.count >= 2 else { return nil }
        let cum = PolylineMath.cumulative(track)
        guard let fit = PolylineMath.fit(position, onto: track, cumulative: cum), fit.fits(max(60, accuracy + 25)) else { return nil }
        let along = fit.along
        let remaining = PolylineMath.project(stop, onto: track, cumulative: cum) - along
        guard remaining > margin else { return nil }
        return now.addingTimeInterval(remaining / topSpeed(mode))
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

    /// On marche alors que la rame est à quai à l'arrêt de descente
    /// (ou arrêtée tout près de l'heure d'arrivée) : on est descendu.
    ///
    /// Pendant qu'on marche, l'accéléromètre ne dit plus rien de la rame (on se lève souvent avant
    /// l'arrêt) : une marche d'au moins 12 s à l'heure d'arrivée suffit alors.
    public static func byWalking(leg: Leg, dockedStop: Int?, motion: TrainMotionPhase, walkingFor: TimeInterval = 0, now: Date) -> Bool {
        guard leg.kind == .transit, leg.stops.count >= 2 else { return false }
        let last = leg.stops.count - 1
        if dockedStop == last { return true }
        if let docked = dockedStop, docked < last - 1 { return false }
        let arrival = leg.stops[last].arrival
        if motion == .moving {
            return walkingFor >= 12 && now >= arrival.addingTimeInterval(-45)
        }
        let window: TimeInterval = dockedStop == last - 1 ? 60 : 150
        return now >= arrival.addingTimeInterval(-window)
    }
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
