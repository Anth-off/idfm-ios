import CoreLocation
import LigneCore
import Observation
import UIKit

/// Position de l'utilisateur.
///
/// Hors guidage : une position ponctuelle, précise à ~10 m, pour partir d'où l'on est.
/// Pendant le guidage : GPS à la meilleure précision, mis à jour en continu (même à l'arrêt),
/// avec la boussole pour orienter la flèche vers le quai. Le suivi continue écran verrouillé
/// (mode « location » en arrière-plan) pour garder la Live Activity à jour : c'est la flèche bleue
/// d'iOS, qui disparaît dès que le suivi s'arrête ou que l'app est fermée.
///
/// Jamais de « session d'activité en arrière-plan » (CLBackgroundActivitySession) : son rôle est d'afficher
/// la flèche bleue d'iOS dans la Dynamic Island, et elle restait affichée en permanence, même sans trajet et
/// même avec la localisation refusée. Le suivi classique, lancé app ouverte, continue écran verrouillé
/// pendant le trajet et s'arrête avec lui.
@Observable
final class LocationService: NSObject, CLLocationManagerDelegate {
    private let manager: CLLocationManager

    private(set) var authorization: CLAuthorizationStatus
    private(set) var location: CLLocation?
    /// Cap de l'iPhone en degrés (0 = nord), quand la boussole est disponible.
    private(set) var heading: Double?
    /// Faux si l'utilisateur a désactivé « Position exacte » pour Ligne.
    private(set) var isPrecise: Bool
    private(set) var isGuiding = false
    private var guidanceRequested = false
    /// Dernière position assez bonne pour suivre une rame (± 150 m), même ancienne.
    private(set) var lastGoodFixAt: Date?
    /// La dernière position est celle d'avant, resservie par iOS sans vitesse ni cap (sous terre, en sortie de tunnel) :
    /// elle ne dit pas que la rame est arrêtée. En RER : « à quai » affiché 7 s après le départ.
    private(set) var isFrozen = false

    /// Au-delà, la position GPS n'est pas assez fiable pour guider à pied vers un quai.
    static let maxAccuracy = 50.0

    override init() {
        let manager = CLLocationManager()
        self.manager = manager
        self.authorization = manager.authorizationStatus
        self.isPrecise = manager.accuracyAuthorization == .fullAccuracy
        super.init()
        manager.delegate = self
        manager.desiredAccuracy = kCLLocationAccuracyNearestTenMeters
        // Au lancement, aucun guidage n'est en cours : rien ne doit rester actif d'un lancement précédent.
        // Les versions précédentes demandaient à iOS de relancer Ligne en arrière-plan après sa fermeture
        // (« changements de position importants ») : on annule ces inscriptions et tout suivi resté actif.
        manager.allowsBackgroundLocationUpdates = false
        manager.stopUpdatingLocation()
        manager.stopUpdatingHeading()
        manager.stopMonitoringSignificantLocationChanges()
        manager.stopMonitoringVisits()
        for region in manager.monitoredRegions { manager.stopMonitoring(for: region) }
    }

    /// Hors trajet guidé : plus aucun suivi, rien en arrière-plan (appelé à chaque retour au premier plan
    /// et à chaque passage en arrière-plan quand aucun trajet n'est guidé).
    func releaseAll() {
        guard !isGuiding else { return }
        manager.stopUpdatingLocation()
        manager.stopUpdatingHeading()
        manager.allowsBackgroundLocationUpdates = false
        manager.showsBackgroundLocationIndicator = false
    }

    var isAuthorized: Bool {
        authorization == .authorizedWhenInUse || authorization == .authorizedAlways
    }

    /// « Toujours » : iOS peut relancer l'app pour reprendre le trajet s'il l'a fermée.
    var isAlwaysAuthorized: Bool { authorization == .authorizedAlways }

    /// Demande « Toujours » (iOS ne pose la question qu'une fois ; sinon, Réglages iOS).
    func requestAlwaysAccess() {
        manager.requestAlwaysAuthorization()
    }

    var isDenied: Bool {
        authorization == .denied || authorization == .restricted
    }

    /// Vitesse en m/s (nil si inconnue).
    var speed: Double? {
        guard let location, !isFrozen, location.speed >= 0, -location.timestamp.timeIntervalSinceNow < 20 else { return nil }
        return location.speed
    }

    /// Précision de la vitesse en m/s (nil si inconnue) : dans une station couverte, une rame immobile « roule » à
    /// 1 ou 2 m/s, à ± 2 m/s.
    var speedAccuracy: Double? {
        guard speed != nil, let location, location.speedAccuracy >= 0 else { return nil }
        return location.speedAccuracy
    }

    /// Direction du déplacement en degrés (0 = nord), nil si inconnue.
    var course: Double? {
        guard let location, location.course >= 0, location.speed >= 1 else { return nil }
        return location.course
    }

    /// Précision horizontale de la dernière position, en mètres.
    var accuracy: Double? {
        guard let location, location.horizontalAccuracy >= 0 else { return nil }
        return location.horizontalAccuracy
    }

    /// Position récente et assez précise pour guider à pied ; sinon l'app estime la position.
    var coordinate: Coordinate? {
        guard isPrecise, let location, location.horizontalAccuracy >= 0,
              location.horizontalAccuracy <= Self.maxAccuracy,
              -location.timestamp.timeIntervalSinceNow < (isGuiding ? 20 : 120) else { return nil }
        return Coordinate(latitude: location.coordinate.latitude, longitude: location.coordinate.longitude)
    }

    /// Vraie position GPS (avec une vitesse mesurée). Sous terre, iOS donne encore des positions
    /// Wi-Fi ou antennes, sans vitesse, qui restent collées à la gare pendant que la rame roule.
    var hasGPSSpeed: Bool {
        guard let location, !isFrozen else { return false }
        return location.speed >= 0 && -location.timestamp.timeIntervalSinceNow < 15
    }

    /// Dans une rame : un GPS imprécis (jusqu'à ± 150 m) reste utile une fois recalé sur la voie,
    /// mais seulement un vrai GPS (une position Wi-Fi figée à la gare ferait croire la rame arrêtée).
    var vehicleFix: (coordinate: Coordinate, accuracy: Double)? {
        guard isPrecise, let location, !isFrozen, location.horizontalAccuracy >= 0, location.horizontalAccuracy <= 150,
              location.speed >= 0, -location.timestamp.timeIntervalSinceNow < 15 else { return nil }
        return (Coordinate(latitude: location.coordinate.latitude, longitude: location.coordinate.longitude), location.horizontalAccuracy)
    }

    /// La dernière vitesse mesurée, pour les capteurs de mouvement : avec la position, sa précision, celle de la vitesse
    /// (nil si inconnue), son heure, et si la position est figée (alors elle ne dit rien de la rame).
    var speedFix: (speed: Double, speedAccuracy: Double?, coordinate: Coordinate, accuracy: Double, at: Date, frozen: Bool)? {
        guard let location, location.speed >= 0, location.horizontalAccuracy >= 0 else { return nil }
        return (location.speed, location.speedAccuracy >= 0 ? location.speedAccuracy : nil,
                Coordinate(latitude: location.coordinate.latitude, longitude: location.coordinate.longitude),
                location.horizontalAccuracy, location.timestamp, isFrozen)
    }

    /// Position approximative mais récente (Wi-Fi ou antennes dans une gare, à ± 1 km au pire),
    /// faute de mieux pour partir d'où l'on est.
    var approximateCoordinate: Coordinate? {
        guard let location, location.horizontalAccuracy >= 0, location.horizontalAccuracy <= 1000,
              -location.timestamp.timeIntervalSinceNow < 1800 else { return nil }
        return Coordinate(latitude: location.coordinate.latitude, longitude: location.coordinate.longitude)
    }

    /// La dernière position donnée par iOS, quelle qu'en soit la source (GPS, Wi-Fi, antennes), avec sa
    /// précision et son heure : sous terre, le Wi-Fi et les antennes des stations situent encore la rame.
    var lastFix: (coordinate: Coordinate, accuracy: Double, at: Date)? {
        guard isPrecise, let location, location.horizontalAccuracy >= 0 else { return nil }
        return (Coordinate(latitude: location.coordinate.latitude, longitude: location.coordinate.longitude),
                location.horizontalAccuracy, location.timestamp)
    }

    /// Le GPS est-il perdu (sous terre, dans un tunnel) depuis au moins `seconds` secondes ?
    func hasLostSignal(for seconds: TimeInterval = 20) -> Bool {
        guard isAuthorized else { return false }
        guard let lastGoodFixAt else { return true }
        return -lastGoodFixAt.timeIntervalSinceNow >= seconds
    }

    /// Demande une position et l'attend quelques secondes (précise de préférence, approximative sinon).
    @MainActor
    func waitForCoordinate(timeout: TimeInterval = 6) async -> Coordinate? {
        if let coordinate { return coordinate }
        guard isAuthorized else { return nil }
        if !isGuiding { manager.requestLocation() }
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            do { try await Task.sleep(nanoseconds: 300_000_000) } catch { return nil }
            guard isAuthorized else { return nil }
            if let coordinate { return coordinate }
        }
        return approximateCoordinate
    }

    func requestAccess() {
        switch authorization {
        case .notDetermined: manager.requestWhenInUseAuthorization()
        case .authorizedAlways, .authorizedWhenInUse: manager.requestLocation()
        default: break
        }
    }

    func startGuidance() {
        guidanceRequested = true
        guard isAuthorized else { return }
        isGuiding = true
        manager.desiredAccuracy = kCLLocationAccuracyBestForNavigation
        manager.distanceFilter = kCLDistanceFilterNone
        manager.activityType = .otherNavigation
        manager.pausesLocationUpdatesAutomatically = false
        manager.allowsBackgroundLocationUpdates = true
        manager.showsBackgroundLocationIndicator = true
        if manager.accuracyAuthorization == .reducedAccuracy {
            // Demande « Position exacte » le temps du trajet (texte dans Info.plist, clé « Guidage »).
            manager.requestTemporaryFullAccuracyAuthorization(withPurposeKey: "Guidage")
        }
        manager.startUpdatingLocation()
        // Le suivi continue en arrière-plan (flèche bleue d'iOS) tant que le trajet dure, puis s'arrête.
        // Pas d'inscription aux « changements de position importants » : elle faisait relancer Ligne par iOS
        // en arrière-plan après qu'on l'avait fermée (flèche bleue toujours là). Fermée, Ligne reste fermée.
        if CLLocationManager.headingAvailable() {
            manager.headingFilter = 3
            manager.startUpdatingHeading()
            headingActive = true
        }
    }

    /// GPS en veille (sous terre, où il cherche sans rien capter) : précision « centaine de mètres »,
    /// assurée par le Wi-Fi et les antennes, qui situent encore les stations.
    private(set) var isSavingPower = false
    private var headingActive = false

    func setPowerSaving(_ on: Bool) {
        guard isGuiding, on != isSavingPower else { return }
        isSavingPower = on
        manager.desiredAccuracy = on ? kCLLocationAccuracyHundredMeters : kCLLocationAccuracyBestForNavigation
    }

    /// La boussole ne sert qu'à pied (flèche vers le quai) : coupée dans la rame.
    func setHeadingNeeded(_ needed: Bool) {
        guard isGuiding, CLLocationManager.headingAvailable(), needed != headingActive else { return }
        headingActive = needed
        if needed {
            manager.startUpdatingHeading()
        } else {
            manager.stopUpdatingHeading()
            heading = nil
        }
    }

    /// Arrête tout suivi : fin du guidage, ou guidage arrêté de lui-même (trajet non suivi).
    func stopGuidance() {
        guidanceRequested = false
        stopTracking()
    }

    private func stopTracking() {
        isGuiding = false
        isSavingPower = false
        headingActive = false
        manager.stopUpdatingLocation()
        manager.stopMonitoringSignificantLocationChanges()
        manager.stopUpdatingHeading()
        manager.allowsBackgroundLocationUpdates = false
        manager.showsBackgroundLocationIndicator = false
        manager.desiredAccuracy = kCLLocationAccuracyNearestTenMeters
        manager.distanceFilter = 10
        heading = nil
    }

    // MARK: CLLocationManagerDelegate

    func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        authorization = manager.authorizationStatus
        isPrecise = manager.accuracyAuthorization == .fullAccuracy
        guard isAuthorized else {
            if isGuiding { stopTracking() }
            location = nil
            lastGoodFixAt = nil
            isFrozen = false
            return
        }
        // L'autorisation peut être accordée après le lancement du guidage, ou rétablie dans Réglages.
        if guidanceRequested && !isGuiding { startGuidance() }
        // Une position prête pour l'écran d'accueil, seulement app ouverte (pas quand l'automatisation Navigo
        // la lance en arrière-plan au portique).
        let foreground = Thread.isMainThread && MainActor.assumeIsolated { UIApplication.shared.applicationState != .background }
        if isAuthorized && !isGuiding && foreground { manager.requestLocation() }
    }

    func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        guard isAuthorized else { return }
        #if OUTILS || DEBUG
        // Enregistreur de trajets (version de test) : toutes les positions reçues, même imprécises.
        RecordingSink.shared.locations(locations)
        #endif
        let fixes = locations.map { (at: $0.timestamp, accuracy: $0.horizontalAccuracy) }
        if let index = LocationBatch.latestIndex(in: fixes, after: location?.timestamp) {
            let best = locations[index]
            let frozen = location.map {
                FrozenFix.isFrozen(previous: Coordinate(latitude: $0.coordinate.latitude, longitude: $0.coordinate.longitude),
                                   current: Coordinate(latitude: best.coordinate.latitude, longitude: best.coordinate.longitude),
                                   speed: best.speed, course: best.course)
            } ?? false
            location = best
            isFrozen = frozen
            // Un vrai GPS (avec une vitesse) : les positions Wi-Fi ou antennes, sous terre, ne comptent pas, ni une
            // position figée.
            if best.horizontalAccuracy <= 150 && best.speed >= 0 && !frozen { lastGoodFixAt = best.timestamp }
        }
    }

    func locationManager(_ manager: CLLocationManager, didUpdateHeading newHeading: CLHeading) {
        #if OUTILS || DEBUG
        RecordingSink.shared.heading(newHeading)
        #endif
        guard newHeading.headingAccuracy >= 0 else { return }
        heading = newHeading.trueHeading >= 0 ? newHeading.trueHeading : newHeading.magneticHeading
    }

    func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {
        #if OUTILS || DEBUG
        RecordingSink.shared.app("localisation-erreur \((error as NSError).code)")
        #endif
        // Une erreur ponctuelle (sous terre, intérieur) n'empêche pas le guidage :
        // la position est alors estimée à partir des horaires.
    }
}
