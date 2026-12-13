import CoreLocation
import EventKit
import LigneCore
import Observation
import UserNotifications

/// Le prochain rendez-vous du Calendrier qui a un lieu : pour dire quand partir.
/// Rien n'est envoyé : l'heure et le lieu servent seulement à chercher l'itinéraire.
@Observable
@MainActor
final class CalendarAssistant {
    struct Meeting: Equatable, Identifiable {
        let id: String
        let title: String
        let start: Date
        let place: Place
    }

    static let enabledKey = "calendar.enabled"

    @ObservationIgnored private let store = EKEventStore()
    private(set) var meeting: Meeting?

    var isEnabled: Bool {
        UserDefaults.standard.bool(forKey: Self.enabledKey) && EKEventStore.authorizationStatus(for: .event) == .fullAccess
    }

    func enable() async {
        let granted = (try? await store.requestFullAccessToEvents()) ?? false
        UserDefaults.standard.set(granted, forKey: Self.enabledKey)
        if granted { await refresh() }
    }

    func disable() {
        UserDefaults.standard.set(false, forKey: Self.enabledKey)
        meeting = nil
    }

    /// Le premier rendez-vous avec un lieu, entre 20 minutes et 10 heures d'ici.
    func refresh() async {
        guard isEnabled else {
            meeting = nil
            return
        }
        let now = Date()
        let predicate = store.predicateForEvents(withStart: now.addingTimeInterval(20 * 60), end: now.addingTimeInterval(10 * 3600), calendars: nil)
        let events = store.events(matching: predicate).filter { !$0.isAllDay }.sorted { $0.startDate < $1.startDate }
        for event in events.prefix(5) {
            if let place = await place(of: event) {
                meeting = Meeting(id: event.eventIdentifier ?? UUID().uuidString, title: event.title ?? String(localized: "Rendez-vous"),
                                  start: event.startDate, place: place)
                return
            }
        }
        meeting = nil
    }

    private func place(of event: EKEvent) async -> Place? {
        let label = event.structuredLocation?.title ?? event.location ?? ""
        let name = label.isEmpty ? (event.title ?? String(localized: "Rendez-vous")) : label
        if let geo = event.structuredLocation?.geoLocation {
            return Self.place(name: name, coordinate: geo.coordinate)
        }
        guard let text = event.location, !text.isEmpty,
              let mark = try? await CLGeocoder().geocodeAddressString(text).first,
              let location = mark.location else { return nil }
        return Self.place(name: name, coordinate: location.coordinate)
    }

    private static func place(name: String, coordinate: CLLocationCoordinate2D) -> Place {
        Place(id: "\(Place.mapsPrefix)rdv-\(coordinate.latitude),\(coordinate.longitude)", name: name, kind: .address,
              coordinate: Coordinate(latitude: coordinate.latitude, longitude: coordinate.longitude))
    }

    /// « Partez dans 5 min pour … » à l'heure de départ conseillée.
    func scheduleReminder(for meeting: Meeting, leaveAt: Date) async {
        let center = UNUserNotificationCenter.current()
        let id = "rdv-\(meeting.id)"
        center.removePendingNotificationRequests(withIdentifiers: [id])
        let fireDate = leaveAt.addingTimeInterval(-5 * 60)
        guard fireDate.timeIntervalSinceNow > 30 else { return }
        let content = UNMutableNotificationContent()
        content.title = String(localized: "Partez dans 5 min")
        content.body = String(localized: "Pour « \(meeting.title) » à \(LigneFormat.time(meeting.start)) : départ conseillé à \(LigneFormat.time(leaveAt)).")
        content.sound = .default
        let trigger = UNTimeIntervalNotificationTrigger(timeInterval: fireDate.timeIntervalSinceNow, repeats: false)
        try? await center.add(UNNotificationRequest(identifier: id, content: content, trigger: trigger))
    }
}
