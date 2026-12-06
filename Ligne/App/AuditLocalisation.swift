#if DEBUG
import CoreLocation
import Foundation
import ObjectiveC
import UIKit

/// Contrôle de la localisation au simulateur (CI, job « carte ») : chaque fois qu'un gestionnaire de position démarre
/// ou arrête un suivi — celui de l'app ou celui d'une bibliothèque, comme Mapbox —, une ligne est écrite dans
/// Library/Caches/audit-localisation.txt : l'heure, l'app au premier plan ou non, qui le demande (la classe de son
/// délégué) et quoi. La CI lit ce fichier pour vérifier que rien ne suit la position hors de l'onglet Carte ou d'un
/// trajet guidé (scripts/audit_localisation.py). Seulement avec l'argument « -auditLocalisation », et seulement dans
/// les versions de développement : jamais dans une version TestFlight ou App Store.
enum AuditLocalisation {
    static let fileName = "audit-localisation.txt"
    static let isActive = ProcessInfo.processInfo.arguments.contains("-auditLocalisation")

    private final class State: @unchecked Sendable {
        let lock = NSLock()
        var started = false
        var foreground = true
    }

    private static let state = State()
    private static let writer = DispatchQueue(label: "audit-localisation")
    private static let url = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first?
        .appendingPathComponent(fileName)
    private static let clock: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "HH:mm:ss.SSS"
        return formatter
    }()

    /// Au lancement, avant toute carte : les méthodes de suivi de CLLocationManager passent par l'audit.
    static func start() {
        guard isActive else { return }
        state.lock.lock()
        let first = !state.started
        state.started = true
        state.lock.unlock()
        guard first else { return }
        if let url { try? FileManager.default.removeItem(at: url) }
        exchange("startUpdatingLocation", #selector(CLLocationManager.audit_startUpdatingLocation))
        exchange("stopUpdatingLocation", #selector(CLLocationManager.audit_stopUpdatingLocation))
        exchange("requestLocation", #selector(CLLocationManager.audit_requestLocation))
        exchange("startUpdatingHeading", #selector(CLLocationManager.audit_startUpdatingHeading))
        exchange("stopUpdatingHeading", #selector(CLLocationManager.audit_stopUpdatingHeading))
        exchange("startMonitoringSignificantLocationChanges", #selector(CLLocationManager.audit_startMonitoringSignificantLocationChanges))
        exchange("stopMonitoringSignificantLocationChanges", #selector(CLLocationManager.audit_stopMonitoringSignificantLocationChanges))
        exchange("startMonitoringVisits", #selector(CLLocationManager.audit_startMonitoringVisits))
        exchange("stopMonitoringVisits", #selector(CLLocationManager.audit_stopMonitoringVisits))
        exchange("startMonitoringForRegion:", #selector(CLLocationManager.audit_startMonitoring(for:)))
        exchange("stopMonitoringForRegion:", #selector(CLLocationManager.audit_stopMonitoring(for:)))
        exchange("setAllowsBackgroundLocationUpdates:", #selector(CLLocationManager.audit_setAllowsBackgroundLocationUpdates(_:)))
        exchange("requestWhenInUseAuthorization", #selector(CLLocationManager.audit_requestWhenInUseAuthorization))
        exchange("requestAlwaysAuthorization", #selector(CLLocationManager.audit_requestAlwaysAuthorization))
        let center = NotificationCenter.default
        center.addObserver(forName: UIApplication.didEnterBackgroundNotification, object: nil, queue: .main) { _ in
            setForeground(false)
            note("app en arrière-plan")
        }
        center.addObserver(forName: UIApplication.willEnterForegroundNotification, object: nil, queue: .main) { _ in
            setForeground(true)
            note("app au premier plan")
        }
        note("début du contrôle")
    }

    /// Un repère dans le fichier (onglet ouvert, app au premier plan…), avec l'autorisation de localisation du moment :
    /// sans elle, le contrôle ne prouve rien.
    static func note(_ text: String) {
        guard isActive else { return }
        let authorization = Thread.isMainThread ? " (autorisation : \(authorizationName()))" : ""
        write("\(clock.string(from: Date())) | \(context()) | app | note | \(text)\(authorization)")
    }

    /// Un gestionnaire qui ne fait que lire l'autorisation (il ne suit rien).
    private static let reader = CLLocationManager()

    private static func authorizationName() -> String {
        switch reader.authorizationStatus {
        case .notDetermined: return "pas encore demandée"
        case .restricted: return "restreinte"
        case .denied: return "refusée"
        case .authorizedAlways: return "toujours"
        case .authorizedWhenInUse: return "pendant l'utilisation"
        @unknown default: return "inconnue"
        }
    }

    /// Un appel de suivi : qui (la classe du délégué), quoi, et l'état du gestionnaire à ce moment-là.
    static func record(_ manager: CLLocationManager, _ action: String) {
        let owner: String
        if let delegate = manager.delegate, let type = object_getClass(delegate as AnyObject) {
            owner = NSStringFromClass(type)
        } else {
            owner = "sans délégué"
        }
        let id = String(UInt(bitPattern: ObjectIdentifier(manager).hashValue), radix: 16)
        write("\(clock.string(from: Date())) | \(context()) | \(owner) | \(action) | gestionnaire \(id)")
    }

    private static func context() -> String {
        state.lock.lock()
        defer { state.lock.unlock() }
        return state.foreground ? "premier plan" : "arrière-plan"
    }

    private static func setForeground(_ foreground: Bool) {
        state.lock.lock()
        state.foreground = foreground
        state.lock.unlock()
    }

    private static func write(_ line: String) {
        guard let url else { return }
        writer.async {
            let data = Data((line + "\n").utf8)
            if let handle = try? FileHandle(forWritingTo: url) {
                defer { try? handle.close() }
                _ = try? handle.seekToEnd()
                try? handle.write(contentsOf: data)
            } else {
                try? data.write(to: url)
            }
        }
    }

    private static func exchange(_ name: String, _ replacement: Selector) {
        guard let original = class_getInstanceMethod(CLLocationManager.self, NSSelectorFromString(name)),
              let audited = class_getInstanceMethod(CLLocationManager.self, replacement) else {
            note("méthode introuvable : \(name)")
            return
        }
        method_exchangeImplementations(original, audited)
    }
}

// Les remplaçantes : une ligne d'audit, puis la méthode d'origine (les implémentations sont échangées, donc
// appeler `audit_…` depuis `audit_…` appelle l'originale).
extension CLLocationManager {
    @objc func audit_startUpdatingLocation() {
        AuditLocalisation.record(self, "startUpdatingLocation (en arrière-plan permis : \(allowsBackgroundLocationUpdates ? "oui" : "non"))")
        audit_startUpdatingLocation()
    }

    @objc func audit_stopUpdatingLocation() {
        AuditLocalisation.record(self, "stopUpdatingLocation")
        audit_stopUpdatingLocation()
    }

    @objc func audit_requestLocation() {
        AuditLocalisation.record(self, "requestLocation")
        audit_requestLocation()
    }

    @objc func audit_startUpdatingHeading() {
        AuditLocalisation.record(self, "startUpdatingHeading")
        audit_startUpdatingHeading()
    }

    @objc func audit_stopUpdatingHeading() {
        AuditLocalisation.record(self, "stopUpdatingHeading")
        audit_stopUpdatingHeading()
    }

    @objc func audit_startMonitoringSignificantLocationChanges() {
        AuditLocalisation.record(self, "startMonitoringSignificantLocationChanges")
        audit_startMonitoringSignificantLocationChanges()
    }

    @objc func audit_stopMonitoringSignificantLocationChanges() {
        AuditLocalisation.record(self, "stopMonitoringSignificantLocationChanges")
        audit_stopMonitoringSignificantLocationChanges()
    }

    @objc func audit_startMonitoringVisits() {
        AuditLocalisation.record(self, "startMonitoringVisits")
        audit_startMonitoringVisits()
    }

    @objc func audit_stopMonitoringVisits() {
        AuditLocalisation.record(self, "stopMonitoringVisits")
        audit_stopMonitoringVisits()
    }

    @objc func audit_startMonitoring(for region: CLRegion) {
        AuditLocalisation.record(self, "startMonitoringForRegion")
        audit_startMonitoring(for: region)
    }

    @objc func audit_stopMonitoring(for region: CLRegion) {
        AuditLocalisation.record(self, "stopMonitoringForRegion")
        audit_stopMonitoring(for: region)
    }

    @objc func audit_setAllowsBackgroundLocationUpdates(_ allows: Bool) {
        AuditLocalisation.record(self, "allowsBackgroundLocationUpdates = \(allows ? "oui" : "non")")
        audit_setAllowsBackgroundLocationUpdates(allows)
    }

    @objc func audit_requestWhenInUseAuthorization() {
        AuditLocalisation.record(self, "requestWhenInUseAuthorization")
        audit_requestWhenInUseAuthorization()
    }

    @objc func audit_requestAlwaysAuthorization() {
        AuditLocalisation.record(self, "requestAlwaysAuthorization")
        audit_requestAlwaysAuthorization()
    }
}
#endif
