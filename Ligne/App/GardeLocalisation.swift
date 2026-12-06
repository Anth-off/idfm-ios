import CoreLocation
import Foundation
import ObjectiveC

/// Garde-fou de la localisation, dans toutes les versions : la règle de l'app — jamais de localisation hors d'un
/// trajet guidé, sauf l'onglet Carte à l'écran — vaut aussi pour le SDK de la carte en relief, quoi qu'il fasse.
///
/// Le contrôle au simulateur (job « carte » de la CI, scripts/audit_localisation.py) a montré qu'avec Mapbox :
/// - MapboxCommon (« MBXCLDeviceLocationProvider ») démarre son propre suivi de position dès que la carte s'affiche,
///   ses statistiques d'usage pourtant coupées, et ne l'arrête jamais (voir aussi mapbox-maps-ios, ticket 2460) ;
/// - le suivi de MapboxMaps (la pastille de position) continue quand on passe à un autre onglet.
/// Donc : MapboxCommon n'obtient aucun suivi (la carte n'en a pas besoin : la pastille vient de MapboxMaps) ;
/// MapboxMaps est mis en pause dès que l'onglet Carte n'est plus à l'écran, et repris à son retour ; aucun des deux
/// n'obtient l'arrière-plan, les changements de position importants, les visites, les zones ni « Toujours ».
/// Les gestionnaires de l'app et d'iOS (cartes d'Apple du guidage, par exemple) ne sont pas touchés.
enum GardeLocalisation {
    enum Owner {
        /// L'app, ou iOS : rien n'est changé.
        case other
        /// MapboxMaps : la pastille de position de la carte en relief, seulement onglet Carte à l'écran.
        case map
        /// MapboxCommon : aucun suivi.
        case library
    }

    private final class State: @unchecked Sendable {
        let lock = NSLock()
        var installed = false
        var mapVisible = false
        /// Les gestionnaires de la carte qui suivent la position (ou le cap), et ceux mis en pause hors de l'onglet.
        let location = NSHashTable<CLLocationManager>.weakObjects()
        let pausedLocation = NSHashTable<CLLocationManager>.weakObjects()
        let heading = NSHashTable<CLLocationManager>.weakObjects()
        let pausedHeading = NSHashTable<CLLocationManager>.weakObjects()
    }

    private static let state = State()

    private static let swaps: [(String, Selector)] = [
        ("startUpdatingLocation", #selector(CLLocationManager.garde_startUpdatingLocation)),
        ("stopUpdatingLocation", #selector(CLLocationManager.garde_stopUpdatingLocation)),
        ("requestLocation", #selector(CLLocationManager.garde_requestLocation)),
        ("startUpdatingHeading", #selector(CLLocationManager.garde_startUpdatingHeading)),
        ("stopUpdatingHeading", #selector(CLLocationManager.garde_stopUpdatingHeading)),
        ("startMonitoringSignificantLocationChanges", #selector(CLLocationManager.garde_startMonitoringSignificantLocationChanges)),
        ("startMonitoringVisits", #selector(CLLocationManager.garde_startMonitoringVisits)),
        ("startMonitoringForRegion:", #selector(CLLocationManager.garde_startMonitoring(for:))),
        ("setAllowsBackgroundLocationUpdates:", #selector(CLLocationManager.garde_setAllowsBackgroundLocationUpdates(_:))),
        ("requestAlwaysAuthorization", #selector(CLLocationManager.garde_requestAlwaysAuthorization)),
    ]

    /// Au lancement, avant toute carte. Tout ou rien : si une méthode manque, rien n'est échangé.
    static func install() {
        state.lock.lock()
        defer { state.lock.unlock() }
        guard !state.installed else { return }
        let methods = swaps.map { (class_getInstanceMethod(CLLocationManager.self, NSSelectorFromString($0.0)),
                                   class_getInstanceMethod(CLLocationManager.self, $0.1)) }
        guard methods.allSatisfy({ $0.0 != nil && $0.1 != nil }) else { return }
        for case let (original?, guarded?) in methods { method_exchangeImplementations(original, guarded) }
        state.installed = true
    }

    /// Qui demande : la classe du délégué du gestionnaire.
    static func owner(of manager: CLLocationManager) -> Owner {
        guard let delegate = manager.delegate, let type = object_getClass(delegate as AnyObject) else { return .other }
        let name = NSStringFromClass(type)
        if name.hasPrefix("MBX") { return .library }
        if name.hasPrefix("MapboxMaps.") || name.hasPrefix("_TtC10MapboxMaps") { return .map }
        return .other
    }

    /// L'onglet Carte est à l'écran, app au premier plan, ou non. Hors de l'écran, les suivis de la carte s'arrêtent ;
    /// au retour, ceux qui étaient en cours reprennent.
    @MainActor
    static func setMapVisible(_ visible: Bool) {
        state.lock.lock()
        guard state.installed, state.mapVisible != visible else {
            state.lock.unlock()
            return
        }
        state.mapVisible = visible
        let from = visible ? (state.pausedLocation, state.pausedHeading) : (state.location, state.heading)
        let to = visible ? (state.location, state.heading) : (state.pausedLocation, state.pausedHeading)
        let locations = from.0.allObjects
        let headings = from.1.allObjects
        from.0.removeAllObjects()
        from.1.removeAllObjects()
        locations.forEach { to.0.add($0) }
        headings.forEach { to.1.add($0) }
        state.lock.unlock()
        // Les méthodes `garde_…` appellent maintenant celles d'iOS : sans repasser par le garde-fou.
        for manager in locations {
            if visible { manager.garde_startUpdatingLocation() } else { manager.garde_stopUpdatingLocation() }
        }
        for manager in headings {
            if visible { manager.garde_startUpdatingHeading() } else { manager.garde_stopUpdatingHeading() }
        }
    }

    /// La carte veut suivre la position (ou le cap) : permis si l'onglet Carte est à l'écran ; sinon, noté pour
    /// reprendre à son retour.
    fileprivate static func admit(_ manager: CLLocationManager, heading: Bool) -> Bool {
        state.lock.lock()
        defer { state.lock.unlock() }
        let (running, paused) = heading ? (state.heading, state.pausedHeading) : (state.location, state.pausedLocation)
        if state.mapVisible {
            paused.remove(manager)
            running.add(manager)
            return true
        }
        running.remove(manager)
        paused.add(manager)
        return false
    }

    /// La carte arrête d'elle-même : plus rien à reprendre.
    fileprivate static func release(_ manager: CLLocationManager, heading: Bool) {
        state.lock.lock()
        defer { state.lock.unlock() }
        (heading ? state.heading : state.location).remove(manager)
        (heading ? state.pausedHeading : state.pausedLocation).remove(manager)
    }

    fileprivate static var isMapVisible: Bool {
        state.lock.lock()
        defer { state.lock.unlock() }
        return state.mapVisible
    }

    fileprivate static func blocked(_ manager: CLLocationManager, _ action: String) {
        #if DEBUG
        AuditLocalisation.record(manager, "bloqué : \(action)")
        #endif
    }
}

// Les implémentations sont échangées avec celles d'iOS : depuis une méthode `garde_…`, appeler `garde_…` appelle la
// méthode d'origine.
extension CLLocationManager {
    @objc func garde_startUpdatingLocation() {
        switch GardeLocalisation.owner(of: self) {
        case .library:
            GardeLocalisation.blocked(self, "startUpdatingLocation")
        case .map:
            if GardeLocalisation.admit(self, heading: false) {
                garde_startUpdatingLocation()
            } else {
                GardeLocalisation.blocked(self, "startUpdatingLocation (onglet Carte pas à l'écran, en attente)")
            }
        case .other:
            garde_startUpdatingLocation()
        }
    }

    @objc func garde_stopUpdatingLocation() {
        if GardeLocalisation.owner(of: self) == .map { GardeLocalisation.release(self, heading: false) }
        garde_stopUpdatingLocation()
    }

    @objc func garde_requestLocation() {
        switch GardeLocalisation.owner(of: self) {
        case .library:
            GardeLocalisation.blocked(self, "requestLocation")
        case .map where !GardeLocalisation.isMapVisible:
            GardeLocalisation.blocked(self, "requestLocation (onglet Carte pas à l'écran)")
        default:
            garde_requestLocation()
        }
    }

    @objc func garde_startUpdatingHeading() {
        switch GardeLocalisation.owner(of: self) {
        case .library:
            GardeLocalisation.blocked(self, "startUpdatingHeading")
        case .map:
            if GardeLocalisation.admit(self, heading: true) {
                garde_startUpdatingHeading()
            } else {
                GardeLocalisation.blocked(self, "startUpdatingHeading (onglet Carte pas à l'écran, en attente)")
            }
        case .other:
            garde_startUpdatingHeading()
        }
    }

    @objc func garde_stopUpdatingHeading() {
        if GardeLocalisation.owner(of: self) == .map { GardeLocalisation.release(self, heading: true) }
        garde_stopUpdatingHeading()
    }

    @objc func garde_startMonitoringSignificantLocationChanges() {
        guard GardeLocalisation.owner(of: self) == .other else {
            return GardeLocalisation.blocked(self, "startMonitoringSignificantLocationChanges")
        }
        garde_startMonitoringSignificantLocationChanges()
    }

    @objc func garde_startMonitoringVisits() {
        guard GardeLocalisation.owner(of: self) == .other else {
            return GardeLocalisation.blocked(self, "startMonitoringVisits")
        }
        garde_startMonitoringVisits()
    }

    @objc func garde_startMonitoring(for region: CLRegion) {
        guard GardeLocalisation.owner(of: self) == .other else {
            return GardeLocalisation.blocked(self, "startMonitoringForRegion")
        }
        garde_startMonitoring(for: region)
    }

    @objc func garde_setAllowsBackgroundLocationUpdates(_ allows: Bool) {
        guard !allows || GardeLocalisation.owner(of: self) == .other else {
            return GardeLocalisation.blocked(self, "allowsBackgroundLocationUpdates = oui")
        }
        garde_setAllowsBackgroundLocationUpdates(allows)
    }

    @objc func garde_requestAlwaysAuthorization() {
        guard GardeLocalisation.owner(of: self) == .other else {
            return GardeLocalisation.blocked(self, "requestAlwaysAuthorization")
        }
        garde_requestAlwaysAuthorization()
    }
}
