import CoreMotion
import Foundation
import LigneCore
import Observation

/// Les capteurs de mouvement de l'iPhone pendant le guidage, pour suivre la rame sans GPS.
///
/// - Accéléromètre et gyroscope à 50 Hz (sans la gravité, calculée par iOS), ramenés dans un repère fixe grâce à
///   l'attitude → la poussée de la rame au départ, l'à-coup de fin de freinage à l'arrêt (TrainMotionDetector).
///   Aucune autorisation n'est demandée pour ces mesures.
/// - Podomètre → on marche (on descend de la rame, on change de quai). Demande l'accès
///   « Mouvements et forme » ; sans lui, les grands mouvements de l'accéléromètre en tiennent lieu.
/// - Baromètre → une pression qui change, c'est une rame qui roule (RER) ; les portes vues au baromètre ne sont
///   plus qu'écrites au journal (en métro, 4 sur 23 seulement tombaient à quai).
///
/// Les mesures sont traitées sur une file à part ; l'app ne reçoit que les arrêts et départs détectés.
/// Le suivi continue écran verrouillé, car l'app reste active pour le GPS du guidage.
@Observable
final class MotionService {
    private(set) var phase: TrainMotionPhase = .unknown
    /// Début de l'état actuel (à l'arrêt ou en marche).
    private(set) var phaseSince: Date?
    /// Vibrations, poussée de la rame et seuil de départ (m/s²), pour le diagnostic.
    private(set) var level: Double = 0
    private(set) var push: Double = 0
    private(set) var threshold: Double = 0
    private(set) var isRunning = false
    /// Dernier pas compté par le podomètre (ou grand mouvement de l'iPhone).
    private(set) var lastStepAt: Date?
    /// Début de la marche en cours.
    private(set) var walkingSince: Date?
    private(set) var isUserActive = false
    /// Pression (hPa), pour le diagnostic.
    private(set) var pressure: Double?

    private let manager = CMMotionManager()
    private let pedometer = CMPedometer()
    private let altimeter = CMAltimeter()
    private let queue: OperationQueue = {
        let queue = OperationQueue()
        queue.name = "ligne.motion"
        queue.maxConcurrentOperationCount = 1
        queue.qualityOfService = .userInitiated
        return queue
    }()
    // Utilisés seulement sur `queue`.
    @ObservationIgnored private var detector = TrainMotionDetector()
    @ObservationIgnored private var doors = DoorPressureDetector()
    @ObservationIgnored private var lastPublished = Date.distantPast
    @ObservationIgnored private var lastStepCount = 0
    // Lus et écrits sur le fil principal.
    @ObservationIgnored private var settings = TrainMotionDetector.Settings.metro
    @ObservationIgnored private var pending: [TrainMotionEvent] = []
    @ObservationIgnored private var pendingDoors: [DoorPressureDetector.Event] = []

    var isAvailable: Bool { manager.isDeviceMotionAvailable }

    /// Marche-t-on en ce moment (pas comptés il y a moins de `window` secondes) ?
    func isWalking(now: Date = Date(), window: TimeInterval = 8) -> Bool {
        guard let lastStepAt else { return false }
        return now.timeIntervalSince(lastStepAt) < window
    }

    /// Depuis combien de temps on marche sans s'arrêter (0 si on ne marche pas).
    func walkingDuration(now: Date = Date()) -> TimeInterval {
        guard isWalking(now: now), let walkingSince else { return 0 }
        return now.timeIntervalSince(walkingSince)
    }

    /// Un pas (podomètre ou, à défaut, grand mouvement) : fil principal.
    private func recordStep(at now: Date) {
        if lastStepAt.map({ now.timeIntervalSince($0) > 6 }) ?? true { walkingSince = now }
        lastStepAt = now
    }

    /// Réglages du détecteur pour la ligne suivie : le RER pousse et freine plus doucement que le métro.
    func use(mode: TransitMode?) {
        let wanted = TrainMotionDetector.Settings.forMode(mode)
        guard wanted != settings else { return }
        settings = wanted
        queue.addOperation { [weak self] in self?.detector.settings = wanted }
    }

    /// Une position GPS assez précise : sa vitesse (m/s) et la précision de celle-ci, et si elle est figée (la même
    /// qu'avant, sans vitesse ni cap : elle ne dit pas que la rame est arrêtée).
    func noteGPS(speed: Double, speedAccuracy: Double?, frozen: Bool, at time: Date) {
        guard isRunning else { return }
        queue.addOperation { [weak self] in
            self?.detector.add(gpsSpeed: speed, frozen: frozen, at: time, speedAccuracy: speedAccuracy)
        }
    }

    /// On sait par ailleurs ce que fait la rame (bouton « Je suis à » : à quai maintenant) : le détecteur repart de là,
    /// et guette le départ.
    func assume(_ phase: TrainMotionPhase, since time: Date) {
        guard isRunning else { return }
        queue.addOperation { [weak self] in self?.detector.assume(phase, since: time) }
    }

    func start() {
        guard !isRunning, manager.isDeviceMotionAvailable else { return }
        isRunning = true
        let settings = self.settings
        queue.addOperation { [weak self] in
            self?.detector = TrainMotionDetector(settings: settings)
            self?.doors = DoorPressureDetector()
            self?.lastStepCount = 0
        }
        manager.deviceMotionUpdateInterval = 1.0 / 50
        manager.startDeviceMotionUpdates(using: .xArbitraryZVertical, to: queue) { [weak self] motion, _ in
            guard let self, let motion else { return }
            #if OUTILS || DEBUG
            // Enregistreur de trajets (version de test) : chaque mesure brute, avec le magnétomètre.
            if RecordingSink.shared.isActive {
                RecordingSink.shared.motion(motion, magnetometer: self.manager.isMagnetometerActive ? self.manager.magnetometerData : nil)
            }
            #endif
            let a = motion.userAcceleration
            let r = motion.rotationRate
            let g = motion.gravity
            let attitude = motion.attitude
            // Heure de la mesure (pas de son traitement, qui peut prendre du retard).
            let at = Date(timeIntervalSinceNow: motion.timestamp - ProcessInfo.processInfo.systemUptime)
            self.process(acceleration: (a.x * 9.81, a.y * 9.81, a.z * 9.81), rotation: (r.x * r.x + r.y * r.y + r.z * r.z).squareRoot(),
                         gravity: (g.x, g.y, g.z), attitude: (attitude.roll, attitude.pitch, attitude.yaw), at: at)
        }
        if CMAltimeter.isRelativeAltitudeAvailable() {
            altimeter.startRelativeAltitudeUpdates(to: queue) { [weak self] data, _ in
                guard let self, let data else { return }
                #if OUTILS || DEBUG
                RecordingSink.shared.pressure(data)
                #endif
                let hPa = data.pressure.doubleValue * 10
                let now = Date()
                self.detector.add(pressure: hPa, at: now)
                self.doors.add(pressure: hPa, at: now)
                let events = self.doors.drainEvents()
                DispatchQueue.main.async {
                    guard self.isRunning else { return }
                    self.pressure = hPa
                    self.pendingDoors.append(contentsOf: events)
                }
            }
        }
        if CMPedometer.isStepCountingAvailable() {
            pedometer.startUpdates(from: Date()) { [weak self] data, _ in
                guard let self, let data else { return }
                #if OUTILS || DEBUG
                RecordingSink.shared.steps(data)
                #endif
                let steps = data.numberOfSteps.intValue
                self.queue.addOperation {
                    guard steps > self.lastStepCount else { return }
                    self.lastStepCount = steps
                    let now = Date()
                    self.detector.userIsWalking(at: now, for: 4)
                    DispatchQueue.main.async { self.recordStep(at: now) }
                }
            }
        }
    }

    func stop() {
        guard isRunning else { return }
        isRunning = false
        manager.stopDeviceMotionUpdates()
        #if OUTILS || DEBUG
        manager.stopMagnetometerUpdates()
        #endif
        pedometer.stopUpdates()
        altimeter.stopRelativeAltitudeUpdates()
        pressure = nil
        pendingDoors.removeAll()
        phase = .unknown
        phaseSince = nil
        lastStepAt = nil
        walkingSince = nil
        pending.removeAll()
    }

    /// Arrêts et départs détectés depuis le dernier appel (fil principal).
    func drainEvents() -> [TrainMotionEvent] {
        defer { pending.removeAll() }
        return pending
    }

    /// Portes ouvertes et refermées (baromètre) depuis le dernier appel (fil principal).
    func drainDoorEvents() -> [DoorPressureDetector.Event] {
        defer { pendingDoors.removeAll() }
        return pendingDoors
    }

    private func process(acceleration: (x: Double, y: Double, z: Double), rotation: Double, gravity: (x: Double, y: Double, z: Double),
                         attitude: (roll: Double, pitch: Double, yaw: Double), at time: Date) {
        detector.add(acceleration: acceleration, rotation: rotation, gravity: gravity,
                     roll: attitude.roll, pitch: attitude.pitch, yaw: attitude.yaw, at: time)
        let events = detector.drainEvents()
        let now = Date()
        // Publie l'état 2 fois par seconde au plus, et tout de suite à chaque arrêt ou départ.
        guard !events.isEmpty || now.timeIntervalSince(lastPublished) >= 0.5 else { return }
        lastPublished = now
        let phase = detector.phase, since = detector.phaseStart, level = detector.level, threshold = detector.threshold
        let push = detector.push
        let active = detector.isUserActive
        DispatchQueue.main.async { [weak self] in
            guard let self, self.isRunning else { return }
            self.pending.append(contentsOf: events)
            if self.phase != phase {
                self.phase = phase
                self.phaseSince = since
            }
            self.level = level
            self.push = push
            self.threshold = threshold
            if self.isUserActive != active {
                self.isUserActive = active
                if active && !CMPedometer.isStepCountingAvailable() { self.recordStep(at: now) }
            }
        }
    }
}

#if OUTILS || DEBUG
extension MotionService {
    var hasMagnetometer: Bool { manager.isMagnetometerAvailable }

    /// Enregistreur de trajets (version de test) : le magnétomètre brut, lu avec chaque mesure à 50 Hz (les moteurs de
    /// la rame le font bouger quand elle accélère ou freine).
    func setRecording(_ on: Bool) {
        guard manager.isMagnetometerAvailable else { return }
        if on {
            manager.magnetometerUpdateInterval = 1.0 / 50
            manager.startMagnetometerUpdates()
        } else {
            manager.stopMagnetometerUpdates()
        }
    }
}
#endif
