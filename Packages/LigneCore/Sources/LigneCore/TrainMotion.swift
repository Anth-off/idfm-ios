import Foundation

// MARK: - Arrêt ou marche, d'après les capteurs de mouvement
//
// Réglé sur des trajets enregistrés avec la vérité notée à la main (RER C, métro 5, iPhone en main ; outil :
// scripts/enregistrements.py, extraits anonymes rejoués dans les tests) :
// - une rame qui part pousse : l'accélération horizontale moyenne, dans un repère fixe (la verticale de CoreMotion,
//   pas l'iPhone), monte franchement en 1 à 3 s. Moyennée sur 2 s (métro) ou 4 s (RER), la main qui bouge
//   l'iPhone s'annule presque : elle ne pousse pas longtemps dans le même sens ;
// - à l'arrêt, iOS a absorbé une partie du freinage dans sa gravité et la rend d'un coup : un à-coup, puis une
//   poussée qui part à l'opposé du freinage et s'éteint lentement (une dizaine de secondes). C'est la signature
//   de l'arrêt ; une rame qui roule à vitesse constante, elle, ne la donne jamais (plus d'« arrêté » à tort en
//   pleine marche, comme avec l'ancien seuil de vibrations) ;
// - cette poussée d'après l'arrêt va dans le même sens qu'un départ : un départ ne compte que s'il part d'un creux
//   atteint depuis l'arrêt ;
// - le GPS (positions fraîches, pas figées) confirme : plus de 2 m/s, la rame roule ;
// - en RER, la rame à quai est calme (vibrations, pression stable) ; en métro, iPhone en main et debout, les
//   vibrations à quai valent celles de la marche : seule la poussée y départage.

public enum TrainMotionPhase: String, Equatable, Sendable {
    case unknown, stopped, moving
}

public struct TrainMotionEvent: Equatable, Sendable {
    public enum Kind: String, Equatable, Sendable { case stopped, moving }
    /// Ce qui a fait conclure, pour le journal du trajet et les rejeux.
    public enum Cause: String, Equatable, Sendable {
        case push = "poussée", sustainedPush = "poussée tenue", gps = "GPS", vibration = "vibrations"
        case jolt = "à-coup", still = "calme", pressure = "baromètre", gpsStill = "GPS immobile"
    }
    public var kind: Kind
    /// Début réel de l'arrêt ou du départ : la détection arrive quelques secondes après.
    public var at: Date
    /// Les mesures étaient interrompues depuis cette heure (marche, grands gestes) : la rame a pu partir ou
    /// s'arrêter entre-temps sans qu'on le voie ; `at` est alors la reprise des mesures.
    public var gapStart: Date?
    public var cause: Cause?

    public init(kind: Kind, at: Date, gapStart: Date? = nil, cause: Cause? = nil) {
        self.kind = kind
        self.at = at
        self.gapStart = gapStart
        self.cause = cause
    }
}

/// Une demi-seconde de mesures à 50 Hz, résumée.
public struct MotionBlock: Equatable, Sendable {
    /// Fin du bloc.
    public var time: Date
    /// Norme moyenne de l'accélération sans la gravité (m/s²).
    public var vibration: Double
    /// Plus forte secousse (m/s²) et plus forte rotation (rad/s) du bloc.
    public var peak: Double
    public var rotation: Double
    /// Plus grand basculement de l'iPhone pendant le bloc (degrés).
    public var tilt: Double
    /// Poussée : accélération horizontale moyenne en repère fixe (m/s²).
    public var pushX: Double
    public var pushY: Double

    public init(time: Date, vibration: Double, peak: Double, rotation: Double, tilt: Double, pushX: Double, pushY: Double) {
        self.time = time
        self.vibration = vibration
        self.peak = peak
        self.rotation = rotation
        self.tilt = tilt
        self.pushX = pushX
        self.pushY = pushY
    }
}

public enum LocationBatch {
    /// Après une suspension, plusieurs positions arrivent ensemble. La précision ne départage que les
    /// mesures prises au même instant, sinon une ancienne position à quai peut masquer le départ.
    public static func latestIndex(in fixes: [(at: Date, accuracy: Double)], after previous: Date?) -> Int? {
        fixes.indices.filter { index in
            let fix = fixes[index]
            return fix.accuracy.isFinite && fix.accuracy >= 0 && fix.at > (previous ?? .distantPast)
        }.max { a, b in
            let lhs = fixes[a], rhs = fixes[b]
            return lhs.at == rhs.at ? lhs.accuracy > rhs.accuracy : lhs.at < rhs.at
        }
    }
}

public enum FrozenFix {
    /// La même position qu'avant (au centimètre près), sans vitesse ni cap : iOS ressert la dernière (sous terre, en
    /// sortie de tunnel). Elle ne dit pas que la rame est arrêtée : en RER, « à quai » 7 s après le départ.
    public static func isFrozen(previous: Coordinate, current: Coordinate, speed: Double, course: Double) -> Bool {
        abs(previous.latitude - current.latitude) < 1e-7 && abs(previous.longitude - current.longitude) < 1e-7
            && speed <= 0.05 && course < 0
    }
}

public enum MotionFrame {
    /// Un vecteur du repère de l'iPhone dans le repère à verticale fixe de CoreMotion (`xArbitraryZVertical`) :
    /// Rz(lacet)·Rx(tangage)·Ry(roulis), angles de `CMAttitude`. Vérifié sur les enregistrements : la gravité de
    /// l'iPhone y pointe vers (0, 0, −1) à 0,01° près, quelle que soit la façon de le tenir.
    public static func world(_ v: (x: Double, y: Double, z: Double), roll: Double, pitch: Double, yaw: Double) -> (x: Double, y: Double, z: Double) {
        let cr = cos(roll), sr = sin(roll), cp = cos(pitch), sp = sin(pitch), cy = cos(yaw), sy = sin(yaw)
        let x1 = cr * v.x + sr * v.z, y1 = v.y, z1 = -sr * v.x + cr * v.z
        let x2 = x1, y2 = cp * y1 - sp * z1, z2 = sp * y1 + cp * z1
        return (cy * x2 - sy * y2, sy * x2 + cy * y2, z2)
    }
}

/// Détecte si la rame roule ou est arrêtée (voir l'en-tête du fichier).
///
/// Une instance n'est pas partagée entre fils d'exécution : l'app la nourrit sur une seule file.
public final class TrainMotionDetector {
    public struct Settings: Equatable, Sendable {
        public var blockDuration: TimeInterval = 0.5
        /// Poussée moyennée sur ce nombre de blocs (4 : 2 s en métro ; 8 : 4 s en RER, qui accélère moins fort).
        public var pushBlocks = 4
        /// Départ : la poussée atteint ce seuil (m/s²)…
        public var departurePush = 0.35
        /// … en partant d'un creux au plus à ce niveau, atteint depuis l'arrêt.
        public var calmPush = 0.18
        /// À-coup de fin de freinage : écart (m/s²) entre la poussée de la dernière seconde et celle d'avant.
        public var jolt = 0.40
        /// L'à-coup est jugé sur ce temps (s) : poussée opposée au freinage, de direction stable, qui décroît.
        public var confirmation: TimeInterval = 4
        /// Plus forte poussée attendue juste après l'arrêt (m/s²).
        public var artefactMin = 0.3
        /// Freinage assez net pour vérifier que la poussée d'après l'arrêt lui est opposée (m/s²).
        public var brakingMin = 0.06
        /// Écart maximal (degrés) à l'opposé du freinage, puis entre les directions de la poussée qui s'éteint.
        public var oppositeAngle = 60.0
        public var stableAngle = 35.0
        /// Au bout de `confirmation`, la poussée ne vaut plus que cette part de son maximum.
        public var decay = 0.9
        /// Juste après un départ, la rame accélère : pas d'arrêt avant ce délai (s).
        public var guardAfterDeparture: TimeInterval = 12
        /// RER : à quai, les vibrations restent sous ce niveau (m/s², seules les fortes en sont exclues) et la
        /// pression bouge à moins de ce rythme (hPa/s) ; nil : pas de condition (métro : la foule, la main et l'effet
        /// de piston à l'entrée en station font vibrer et changer la pression autant qu'en marche).
        public var calmVibration: Double?
        public var calmPressureRate: Double?
        /// Sans à-coup vu (iPhone manipulé à ce moment-là) : un long calme de la poussée dit aussi l'arrêt.
        public var stillPush = 0.12
        public var stillDuration: TimeInterval = 25
        /// RER : des vibrations doublées par rapport au quai, 4 s durant, sans geste, avec une poussée d'au moins
        /// `vibrationPush`, disent aussi le départ (rame qui démarre en douceur). Sans poussée, c'est l'iPhone pris en
        /// main : d'après les enregistrements, les départs vus aux seules vibrations l'étaient tous à tort, rame à quai.
        public var vibrationDeparture = false
        public var vibrationPush = 0.1
        /// Vitesse GPS (m/s) au-delà de laquelle la rame roule.
        public var gpsMovingSpeed = 2.0
        /// Grands gestes : au-delà, c'est la main, pas la rame (mesures ignorées 2 s). Tenu en main normalement,
        /// l'iPhone bascule de quelques degrés sans cesse : ça ne gêne pas la poussée moyennée.
        public var handlingPeak = 4.0
        public var handlingRotation = 2.0
        public var handlingTilt = 25.0
        /// Marche ou gestes plus longtemps que ça : on ne sait plus si la rame roule ou est à quai.
        public var gapDuration: TimeInterval = 6
        /// À quai d'après le voyageur (« Je suis à »), sans creux de la poussée vu depuis (iPhone en main) : une poussée
        /// tenue `sustainedPush` secondes est le départ, mais pas avant ce délai, le temps que s'éteigne la poussée
        /// d'après l'arrêt (jusqu'à 12 s en RER, d'après les enregistrements).
        public var assumedStopGuard: TimeInterval = 15
        public var sustainedPush: TimeInterval = 2
        /// RER : arrêt sans à-coup ni long calme de la poussée (freinage très doux, poussée d'après l'arrêt qui traîne,
        /// iPhone en main) : peu après un freinage, la pression ne bouge plus (moins de `flatPressureRange` hPa sur
        /// `flatPressureSpan` s), les vibrations sont basses et la poussée retombée, `flatDuration` secondes durant.
        /// nil : pas de règle (métro : l'effet de piston à l'entrée en station fait bouger la pression).
        public var flatPressureSpan: TimeInterval?
        public var flatPressureRange = 0.006
        public var flatVibration = 0.45
        public var flatPush = 0.15
        public var flatDuration: TimeInterval = 5
        /// … dans les `flatAfterBraking` secondes qui suivent une poussée d'au moins `brakingPush` (le freinage).
        public var brakingPush = 0.3
        public var flatAfterBraking: TimeInterval = 30

        public init() {}

        public static let metro = Settings()

        public static let rer: Settings = {
            var s = Settings()
            s.pushBlocks = 8
            s.departurePush = 0.15
            s.calmPush = 0.07
            s.jolt = 0.30
            s.artefactMin = 0.25
            s.brakingMin = 0.05
            s.calmVibration = 0.64
            s.calmPressureRate = 0.01
            s.stillPush = 0.05
            s.stillDuration = 20
            s.vibrationDeparture = true
            s.flatPressureSpan = 4
            return s
        }()

        /// RER et trains accélèrent et freinent plus doucement que le métro, le tram ou le bus.
        public static func forMode(_ mode: TransitMode?) -> Settings {
            switch mode {
            case .rer?, .train?: return .rer
            default: return .metro
            }
        }
    }

    public var settings: Settings
    public private(set) var phase: TrainMotionPhase = .unknown
    public private(set) var phaseStart: Date?
    /// Vibrations des 2 dernières secondes (m/s²), pour le diagnostic.
    public private(set) var level: Double = 0
    /// Poussée actuelle (m/s²) et seuil de départ, pour le diagnostic.
    public private(set) var push: Double = 0
    public var threshold: Double { settings.departurePush }
    /// L'utilisateur marche ou fait un grand geste : les mesures sont ignorées.
    public private(set) var isUserActive = false

    private struct Block {
        var t: TimeInterval
        var vibration: Double
        var pushX: Double
        var pushY: Double
        var active: Bool
        /// Poussée moyennée sur `pushBlocks` (nil : fenêtre incomplète ou troublée par un geste).
        var push: Double?
    }

    // Blocs récents (une minute au plus) ; `firstIndex` est le numéro du premier.
    private var blocks: [Block] = []
    private var firstIndex = 0
    private var candidate: (t: TimeInterval, index: Int)?
    private var lowest = Double.infinity
    private var calmSince: TimeInterval?
    private var flatSince: TimeInterval?
    private var strongPushAt = -Double.infinity
    private var stopVibrations: [Double] = []
    private var pressures: [(t: TimeInterval, hPa: Double)] = []
    private var gpsMovingAt = -Double.infinity
    private var gpsStillSince: TimeInterval?
    private var gpsLast = -Double.infinity
    private var userActiveUntil = -Double.infinity
    private var activeSince: TimeInterval?
    private var gapStart: TimeInterval?
    /// « Je suis à » : à quai depuis cette heure, d'après le voyageur.
    private var assumedStopAt: TimeInterval?
    /// Début de la suite de blocs, sans geste, où la poussée dépasse le seuil de départ.
    private var strongSince: TimeInterval?
    private var events: [TrainMotionEvent] = []

    // Bloc en cours (mesures à 50 Hz).
    private var sampleStart: Date?
    private var sampleCount = 0
    private var sampleSum = 0.0
    private var samplePeak = 0.0
    private var sampleRotation = 0.0
    private var samplePushX = 0.0
    private var samplePushY = 0.0
    private var sampleGravity: (x: Double, y: Double, z: Double)?
    private var sampleTilt = 0.0

    public init(settings: Settings = .metro) {
        self.settings = settings
    }

    // MARK: Entrées

    /// Une mesure à 50 Hz : accélération sans la gravité dans le repère de l'iPhone (m/s²), vitesse de rotation
    /// (rad/s), gravité vue par l'iPhone et attitude (radians) dans le repère à verticale fixe.
    public func add(acceleration a: (x: Double, y: Double, z: Double), rotation: Double, gravity: (x: Double, y: Double, z: Double),
                    roll: Double, pitch: Double, yaw: Double, at time: Date) {
        let w = MotionFrame.world(a, roll: roll, pitch: pitch, yaw: yaw)
        let norm = (a.x * a.x + a.y * a.y + a.z * a.z).squareRoot()
        if sampleStart == nil { sampleStart = time }
        if sampleGravity == nil { sampleGravity = gravity }
        if let first = sampleGravity { sampleTilt = max(sampleTilt, Self.angle(first, gravity)) }
        sampleCount += 1
        sampleSum += norm
        samplePeak = max(samplePeak, norm)
        sampleRotation = max(sampleRotation, rotation)
        samplePushX += w.x
        samplePushY += w.y
        if let start = sampleStart, time.timeIntervalSince(start) >= settings.blockDuration {
            let n = Double(sampleCount)
            let block = MotionBlock(time: time, vibration: sampleSum / n, peak: samplePeak, rotation: sampleRotation,
                                    tilt: sampleTilt, pushX: samplePushX / n, pushY: samplePushY / n)
            sampleStart = time
            sampleCount = 0
            sampleSum = 0
            samplePeak = 0
            sampleRotation = 0
            samplePushX = 0
            samplePushY = 0
            sampleGravity = nil
            sampleTilt = 0
            add(block)
        }
    }

    /// Le podomètre a compté des pas : on marche, les mesures ne disent rien de la rame.
    public func userIsWalking(at time: Date, for duration: TimeInterval = 4) {
        userActiveUntil = max(userActiveUntil, time.timeIntervalSinceReferenceDate + duration)
    }

    /// Pression du baromètre (hPa).
    public func add(pressure hPa: Double, at time: Date) {
        let t = time.timeIntervalSinceReferenceDate
        pressures.append((t, hPa))
        if let first = pressures.first, t - first.t > 20 {
            pressures.removeAll { t - $0.t > 12 }
        }
    }

    /// Une position GPS assez précise : sa vitesse (m/s). `frozen` : la même position qu'avant, sans vitesse ni cap
    /// (iOS ressert la dernière sous terre) ; elle ne dit pas que la rame est arrêtée. `speedAccuracy` : précision de la
    /// vitesse (m/s) ; dans une gare couverte, iOS donne 1 à 2 m/s à ± 2 m/s à une rame à quai, ce n'est pas une marche.
    public func add(gpsSpeed speed: Double, frozen: Bool, at time: Date, speedAccuracy: Double? = nil) {
        guard !frozen, speed >= 0 else { return }
        let t = time.timeIntervalSinceReferenceDate
        let noisy = speedAccuracy.map { $0 >= 0 && speed - $0 < 0.5 } ?? false
        if speed >= settings.gpsMovingSpeed, !noisy { gpsMovingAt = t }
        if speed < 0.3 {
            if gpsStillSince == nil || t - gpsLast > 3 { gpsStillSince = t }
        } else {
            gpsStillSince = nil
        }
        gpsLast = t
    }

    /// On sait par ailleurs ce que fait la rame (bouton « Je suis à », tests, reprise). L'état est connu : une coupure
    /// d'avant ne compte plus (départ vu juste après le bouton, mais marqué « après coupure » et ignoré).
    public func assume(_ phase: TrainMotionPhase, since time: Date) {
        self.phase = phase
        phaseStart = time
        candidate = nil
        calmSince = nil
        flatSince = nil
        lowest = .infinity
        stopVibrations.removeAll()
        gapStart = nil
        strongSince = nil
        assumedStopAt = phase == .stopped ? time.timeIntervalSinceReferenceDate : nil
    }

    /// Arrêts et départs détectés depuis le dernier appel.
    public func drainEvents() -> [TrainMotionEvent] {
        defer { events.removeAll() }
        return events
    }

    /// Angle (degrés) entre deux directions.
    static func angle(_ a: (x: Double, y: Double, z: Double), _ b: (x: Double, y: Double, z: Double)) -> Double {
        let na = (a.x * a.x + a.y * a.y + a.z * a.z).squareRoot()
        let nb = (b.x * b.x + b.y * b.y + b.z * b.z).squareRoot()
        guard na > 0, nb > 0 else { return 0 }
        let cosine = max(-1, min(1, (a.x * b.x + a.y * b.y + a.z * b.z) / (na * nb)))
        return acos(cosine) * 180 / .pi
    }

    /// Écart (degrés, 0 à 180) entre deux directions du plan.
    static func planeAngle(_ ax: Double, _ ay: Double, _ bx: Double, _ by: Double) -> Double {
        let d = (atan2(ay, ax) - atan2(by, bx)) * 180 / .pi
        let wrapped = (d + 180).truncatingRemainder(dividingBy: 360)
        return abs((wrapped < 0 ? wrapped + 360 : wrapped) - 180)
    }

    // MARK: Décision, une demi-seconde à la fois

    public func add(_ block: MotionBlock) {
        let s = settings
        let t = block.time.timeIntervalSinceReferenceDate
        if block.peak > s.handlingPeak || block.rotation > s.handlingRotation || block.tilt > s.handlingTilt {
            userActiveUntil = max(userActiveUntil, t + 2)
        }
        let active = userActiveUntil > t
        isUserActive = active
        blocks.append(Block(t: t, vibration: block.vibration, pushX: block.pushX, pushY: block.pushY, active: active, push: nil))
        if blocks.count > 120 {
            blocks.removeFirst()
            firstIndex += 1
        }
        let recent = blocks.suffix(4)
        level = recent.map(\.vibration).reduce(0, +) / Double(recent.count)
        if active {
            flatSince = nil
            if activeSince == nil { activeSince = t }
            // Plusieurs secondes sans mesure : la rame a pu partir ou s'arrêter. L'état d'avant n'est plus sûr.
            if let since = activeSince, t - since >= s.gapDuration, phase != .unknown {
                gapStart = since
                phase = .unknown
                phaseStart = nil
                candidate = nil
                calmSince = nil
            }
            return
        }
        activeSince = nil

        let window = blocks.suffix(s.pushBlocks)
        var currentPush: Double?
        if window.count == s.pushBlocks, !window.contains(where: \.active) {
            let n = Double(s.pushBlocks)
            currentPush = hypot(window.map(\.pushX).reduce(0, +) / n, window.map(\.pushY).reduce(0, +) / n)
        }
        blocks[blocks.count - 1].push = currentPush
        push = currentPush ?? 0
        if let p = currentPush, p >= s.departurePush {
            if strongSince == nil { strongSince = t }
        } else {
            strongSince = nil
        }
        if let p = currentPush, p >= s.brakingPush { strongPushAt = t }
        let pressureRate = self.pressureRate()
        let gpsMoving = t - gpsMovingAt < 6

        if phase == .stopped || phase == .unknown {
            if phase == .stopped { stopVibrations.append(block.vibration) }
            if let p = currentPush, p < lowest { lowest = p }
            // Départ : la poussée monte franchement depuis un creux atteint depuis l'arrêt. État inconnu (après une
            // coupure) avec un à-coup en cours d'examen : c'est peut-être un arrêt, dont la poussée ressemble à un
            // départ ; on attend le verdict.
            if let p = currentPush, p >= s.departurePush, lowest <= s.calmPush, phase == .stopped || candidate == nil {
                var onset = t - s.blockDuration * Double(s.pushBlocks)
                for previous in blocks.dropLast().reversed() {
                    if let q = previous.push, q <= s.calmPush {
                        onset = previous.t - s.blockDuration * Double(s.pushBlocks) * 0.5
                        break
                    }
                }
                emit(.moving, at: max(onset, t - s.blockDuration * Double(s.pushBlocks) - 2), cause: .push)
                return
            }
            // « Je suis à » touché iPhone en main, la rame part avant qu'on l'ait reposé : pas de creux vu depuis le bouton.
            // Une poussée tenue, une fois éteinte celle d'après l'arrêt, est le départ ; il date du début de la poussée.
            // Rame partie quelques secondes après le bouton, vue seulement au freinage suivant.
            if phase == .stopped, let assumed = assumedStopAt, lowest > s.calmPush, let strong = strongSince,
               t - assumed >= s.assumedStopGuard, t - strong >= s.sustainedPush {
                emit(.moving, at: max(assumed, strong - s.blockDuration * Double(s.pushBlocks) / 2), cause: .sustainedPush)
                return
            }
            if gpsMoving {
                emit(.moving, at: t - 2, cause: .gps)
                return
            }
            if s.vibrationDeparture, phase == .stopped, stopVibrations.count >= 12 {
                let sorted = stopVibrations.sorted()
                let quay = sorted[sorted.count / 2]
                let last = blocks.suffix(8)
                if last.count == 8, !last.contains(where: \.active), last.allSatisfy({ $0.vibration >= max(2 * quay, 0.12) }),
                   last.contains(where: { ($0.push ?? 0) >= s.vibrationPush }) {
                    emit(.moving, at: t - 4, cause: .vibration)
                    return
                }
            }
        }
        guard phase == .moving || phase == .unknown else { return }

        // À-coup de fin de freinage : la poussée de la dernière seconde s'écarte de celle d'avant.
        if blocks.count >= 4, !blocks.suffix(4).contains(where: \.active) {
            let n = blocks.count
            let jx = (blocks[n - 1].pushX + blocks[n - 2].pushX - blocks[n - 3].pushX - blocks[n - 4].pushX) / 2
            let jy = (blocks[n - 1].pushY + blocks[n - 2].pushY - blocks[n - 3].pushY - blocks[n - 4].pushY) / 2
            let afterDeparture = phase == .moving && (phaseStart.map { t - $0.timeIntervalSinceReferenceDate < s.guardAfterDeparture } ?? false)
            if hypot(jx, jy) >= s.jolt, !afterDeparture, candidate.map({ t - $0.t > 3 }) ?? true {
                candidate = (t - s.blockDuration, firstIndex + n - 1)
            }
        }
        var calm = !gpsMoving
        if let limit = s.calmPressureRate, let rate = pressureRate { calm = calm && rate <= limit }
        if let limit = s.calmVibration { calm = calm && level <= limit }
        if let c = candidate, t - c.t >= s.confirmation + s.blockDuration {
            candidate = nil
            if calm, hasStopSignature(from: c.index) {
                emit(.stopped, at: c.t, cause: .jolt)
                return
            }
        }
        // Sans à-coup vu : un long calme.
        if calm, let p = currentPush, p <= s.stillPush {
            let since = calmSince ?? t
            calmSince = since
            if t - since >= s.stillDuration {
                emit(.stopped, at: since, cause: .still)
                return
            }
        } else {
            calmSince = nil
        }
        // Sans à-coup ni long calme de la poussée (freinage très doux, poussée d'après l'arrêt qui traîne) : peu après un
        // freinage, la pression ne bouge plus, les vibrations sont basses et la poussée est retombée.
        if let span = s.flatPressureSpan, calm, level <= s.flatVibration, let p = currentPush, p <= s.flatPush,
           t - strongPushAt <= s.flatAfterBraking, let range = pressureRange(span: span, at: t), range <= s.flatPressureRange {
            let since = flatSince ?? t
            flatSince = since
            if t - since >= s.flatDuration {
                // La pression était déjà plate `span` secondes avant : la rame s'est arrêtée là, après le freinage.
                emit(.stopped, at: max(strongPushAt, since - span), cause: .pressure)
                return
            }
        } else {
            flatSince = nil
        }
        // Le GPS (positions fraîches) voit la rame immobile depuis 6 s, depuis le dernier départ.
        if let still = gpsStillSince, t - gpsLast <= 3, t - still >= 6, calm,
           phaseStart.map({ still > $0.timeIntervalSinceReferenceDate }) ?? true {
            emit(.stopped, at: still, cause: .gpsStill)
        }
    }

    /// Après l'à-coup (bloc numéro `index`) : la poussée part à l'opposé du freinage, garde sa direction et décroît.
    private func hasStopSignature(from index: Int) -> Bool {
        let s = settings
        let k = index - firstIndex
        guard k >= 0, k < blocks.count else { return false }
        let pre = blocks[max(0, k - 12)..<max(0, k - 3)]
        guard pre.count >= 4, !blocks[k...].contains(where: \.active) else { return false }
        let preX = pre.map(\.pushX).reduce(0, +) / Double(pre.count)
        let preY = pre.map(\.pushY).reduce(0, +) / Double(pre.count)
        // Poussée sur 2 s, bloc par bloc depuis l'à-coup.
        let post: [(x: Double, y: Double)] = (k..<blocks.count).map { i in
            let w = blocks[max(0, i - 3)...i]
            return (w.map(\.pushX).reduce(0, +) / Double(w.count), w.map(\.pushY).reduce(0, +) / Double(w.count))
        }
        let magnitudes = post.map { hypot($0.x, $0.y) }
        guard let top = (0..<min(post.count, 6)).max(by: { magnitudes[$0] < magnitudes[$1] }) else { return false }
        let peak = magnitudes[top], direction = post[top]
        guard peak >= s.artefactMin else { return false }
        if hypot(preX, preY) >= s.brakingMin,
           Self.planeAngle(direction.x, direction.y, -preX, -preY) > s.oppositeAngle { return false }
        for i in top..<post.count {
            if magnitudes[i] >= 0.1, Self.planeAngle(post[i].x, post[i].y, direction.x, direction.y) > s.stableAngle { return false }
            if magnitudes[i] > peak + 0.06 { return false }
        }
        return (magnitudes.last ?? peak) <= s.decay * peak
    }

    /// Variation de la pression sur 4 s (hPa/s) ; nil s'il manque des mesures.
    private func pressureRate(span: TimeInterval = 4) -> Double? {
        guard pressures.count >= 2, let last = pressures.last else { return nil }
        var i = pressures.count - 1
        while i > 0, last.t - pressures[i].t < span { i -= 1 }
        let dt = last.t - pressures[i].t
        guard dt >= span * 0.6 else { return nil }
        return abs(last.hPa - pressures[i].hPa) / dt
    }

    /// Écart entre la plus haute et la plus basse pression des `span` dernières secondes (hPa) ; nil avec moins de 3 mesures.
    private func pressureRange(span: TimeInterval, at t: TimeInterval) -> Double? {
        var high = -Double.infinity, low = Double.infinity, count = 0
        for p in pressures.reversed() {
            if p.t > t { continue }
            if t - p.t > span { break }
            high = max(high, p.hPa)
            low = min(low, p.hPa)
            count += 1
        }
        return count >= 3 ? high - low : nil
    }

    private func emit(_ kind: TrainMotionEvent.Kind, at time: TimeInterval, cause: TrainMotionEvent.Cause) {
        phase = kind == .stopped ? .stopped : .moving
        let at = Date(timeIntervalSinceReferenceDate: time)
        phaseStart = at
        events.append(TrainMotionEvent(kind: kind, at: at, gapStart: gapStart.map { Date(timeIntervalSinceReferenceDate: $0) }, cause: cause))
        gapStart = nil
        assumedStopAt = nil
        if kind == .stopped { stopVibrations.removeAll() }
        candidate = nil
        calmSince = nil
        flatSince = nil
        lowest = .infinity
    }
}
