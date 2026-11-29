import Foundation

/// Les portes de la rame vues par le baromètre (méthode M-Loc, Ye, Gu, Tao et Lu, 2014) : dans une rame
/// ventilée ou climatisée, la pression de la voiture diffère de celle du quai. À l'ouverture des portes
/// elle saute d'environ 0,3 à 0,4 hPa en une ou deux secondes, reste stable, puis revient à la fermeture.
/// Ils trouvent ainsi 96 % des arrêts (contre 85 % avec l'accéléromètre seul).
///
/// Bouger l'iPhone de quelques dizaines de centimètres ne change la pression que de quelques centièmes
/// de hPa : contrairement aux secousses, ça marche iPhone en main. Un escalier ou un escalator change
/// la pression lentement (pas en 3 s) ; une rame qui croise la nôtre, par une onde qui retombe aussitôt.
public final class DoorPressureDetector {
    public struct Settings: Sendable {
        /// Saut minimal (hPa) pour une ouverture ou une fermeture de portes.
        public var minStep = 0.2
        /// Le saut se fait en moins de 3 s.
        public var stepWindow: TimeInterval = 3
        /// Pression stable avant et après le saut, sur 4 s (écart max-min en hPa) : la rame repart
        /// 2 à 5 s après la fermeture des portes, la pression recommence alors à changer.
        public var calmWindow: TimeInterval = 4
        public var calmSpread = 0.08
        /// Portes ouvertes au moins 8 s, au plus 2 min.
        public var minOpen: TimeInterval = 8
        public var maxOpen: TimeInterval = 120
        public init() {}
    }

    public enum Event: Equatable, Sendable {
        /// Portes probablement ouvertes à `at` (à confirmer par leur fermeture).
        case opened(at: Date)
        /// Portes ouvertes de `open` à `close` : la rame était à quai.
        case cycle(open: Date, close: Date)
    }

    public let settings: Settings
    private var samples: [(time: Date, value: Double)] = []
    private var lastStepAt: Date?
    private var openStep: (time: Date, size: Double)?
    private var events: [Event] = []

    public init(settings: Settings = Settings()) {
        self.settings = settings
    }

    /// Une mesure de pression (hPa), environ une fois par seconde.
    public func add(pressure: Double, at time: Date) {
        samples.append((time, pressure))
        let keep = settings.calmWindow * 2 + settings.stepWindow + 4
        if let first = samples.first, time.timeIntervalSince(first.time) > keep {
            samples.removeAll { time.timeIntervalSince($0.time) > keep }
        }
        detectStep(now: time)
        if let open = openStep, time.timeIntervalSince(open.time) > settings.maxOpen + settings.calmWindow + settings.stepWindow {
            openStep = nil
        }
    }

    public func drainEvents() -> [Event] {
        defer { events.removeAll() }
        return events
    }

    /// Un saut net, encadré de deux périodes calmes, au milieu de la fenêtre qui se termine maintenant.
    private func detectStep(now: Date) {
        let half = settings.stepWindow / 2
        let center = now.addingTimeInterval(-settings.calmWindow - half)
        if let last = lastStepAt, center.timeIntervalSince(last) < settings.calmWindow + settings.stepWindow { return }
        let before = samples.filter { $0.time >= center.addingTimeInterval(-half - settings.calmWindow) && $0.time <= center.addingTimeInterval(-half) }.map(\.value)
        let after = samples.filter { $0.time >= center.addingTimeInterval(half) && $0.time <= now }.map(\.value)
        guard before.count >= 3, after.count >= 3,
              let b0 = before.min(), let b1 = before.max(), b1 - b0 <= settings.calmSpread,
              let a0 = after.min(), let a1 = after.max(), a1 - a0 <= settings.calmSpread else { return }
        let size = Self.median(after) - Self.median(before)
        guard abs(size) >= settings.minStep else { return }
        lastStepAt = center
        if let open = openStep {
            let duration = center.timeIntervalSince(open.time)
            let ratio = abs(size) / abs(open.size)
            if size * open.size < 0, ratio >= 0.5, ratio <= 2, duration >= settings.minOpen, duration <= settings.maxOpen {
                events.append(.cycle(open: open.time, close: center))
                openStep = nil
                return
            }
        }
        // Une nouvelle ouverture (ou un saut qui ne referme pas le précédent).
        openStep = (center, size)
        events.append(.opened(at: center))
    }

    static func median(_ values: [Double]) -> Double {
        let sorted = values.sorted()
        return sorted[sorted.count / 2]
    }
}

extension Journey {
    /// La station de la section `legIndex` où la rame était à quai vers `time`, d'après l'horaire (qui a pu
    /// dériver) : l'arrêt le plus proche dans le temps, s'il l'est assez pour ne pas confondre avec ses voisins.
    public func stopIndex(dockedAt time: Date, legIndex: Int) -> Int? {
        guard legs.indices.contains(legIndex) else { return nil }
        let stops = legs[legIndex].stops
        guard stops.count >= 2 else { return nil }
        func gap(_ k: Int) -> TimeInterval {
            let s = stops[k]
            if time < s.arrival { return s.arrival.timeIntervalSince(time) }
            if time > s.departure { return time.timeIntervalSince(s.departure) }
            return 0
        }
        guard let k = stops.indices.min(by: { gap($0) < gap($1) }) else { return nil }
        var limit = 150.0
        if k > 0 { limit = min(limit, 0.45 * stops[k].arrival.timeIntervalSince(stops[k - 1].departure)) }
        if k + 1 < stops.count { limit = min(limit, 0.45 * stops[k + 1].arrival.timeIntervalSince(stops[k].departure)) }
        return gap(k) <= max(20, limit) ? k : nil
    }

    /// Les portes se sont ouvertes à `open` et refermées à `close` à la station `stopIndex` (baromètre) :
    /// arrivée quelques secondes avant l'ouverture, départ quelques secondes après la fermeture.
    public func doorCycle(legIndex: Int, stopIndex k: Int, open: Date, close: Date) -> Journey {
        guard legs.indices.contains(legIndex), legs[legIndex].stops.indices.contains(k) else { return self }
        let last = legs[legIndex].stops.count - 1
        var copy = self
        if k > 0 { copy = copy.arrived(legIndex: legIndex, stopIndex: k, at: open.addingTimeInterval(-3)) }
        if k < last { copy = copy.departed(legIndex: legIndex, stopIndex: k, at: close.addingTimeInterval(3)) }
        return copy
    }
}
