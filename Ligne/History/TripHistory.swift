import CoreLocation
import Foundation
import LigneCore
import MapKit
import Observation

/// L'historique des trajets et des validations Navigo, gardé sur l'iPhone (un an au plus).
@Observable
@MainActor
final class TripHistory {
    static let shared = TripHistory()

    private(set) var trips: [TripRecord] = []
    private(set) var validations: [NavigoValidation] = []
    /// Prévenu à chaque ajout, modification ou suppression (synchronisation du profil).
    @ObservationIgnored var onChange: ((SyncKind, String) -> Void)?

    private struct Stored: Codable {
        var trips: [TripRecord]
        var validations: [NavigoValidation]
    }

    private static var url: URL {
        let folder = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder.appendingPathComponent("historique-trajets.json")
    }

    private init() {
        load()
    }

    /// Les trajets guidés et ceux déduits des validations qu'aucun trajet guidé ne couvre.
    var allTrips: [TripRecord] {
        (trips + Expenses.trips(from: validations, besides: trips)).sorted { $0.start > $1.start }
    }

    func add(_ trip: TripRecord) {
        // Le même trajet (reprise du guidage) remplace l'ancien.
        trips.removeAll { $0.id == trip.id }
        trips.append(trip)
        save()
        onChange?(.trip, trip.id)
    }

    func add(_ validation: NavigoValidation) {
        guard !validations.contains(where: { abs($0.date.timeIntervalSince(validation.date)) < 5 }) else { return }
        validations.append(validation)
        save()
        onChange?(.validation, SyncCoding.validationID(validation))
    }

    /// Le guidage sait où l'on a validé (la station de la ligne qu'on va prendre) : on la note.
    func name(validationAt date: Date, station: String) {
        guard let index = validations.firstIndex(where: { abs($0.date.timeIntervalSince(date)) < 5 }),
              validations[index].station == nil else { return }
        validations[index].station = station
        save()
        onChange?(.validation, SyncCoding.validationID(validations[index]))
    }

    /// Les validations dont on connaît la position mais pas la station : la station la plus proche (Plans).
    func resolveStations() async {
        for validation in validations where validation.station == nil {
            guard let c = validation.coordinate else { continue }
            let request = MKLocalPointsOfInterestRequest(center: c.cl, radius: max(150, min(600, (validation.accuracy ?? 150) + 100)))
            request.pointOfInterestFilter = MKPointOfInterestFilter(including: [.publicTransport])
            guard let item = (try? await MKLocalSearch(request: request).start())?.mapItems.min(by: {
                c.distance(to: Coordinate(latitude: $0.placemark.coordinate.latitude, longitude: $0.placemark.coordinate.longitude))
                    < c.distance(to: Coordinate(latitude: $1.placemark.coordinate.latitude, longitude: $1.placemark.coordinate.longitude))
            }), let station = item.name else { continue }
            name(validationAt: validation.date, station: station)
        }
    }

    /// Ce qu'une suppression a retiré : « Annuler » le remet.
    struct Removal {
        var trips: [TripRecord] = []
        var validations: [NavigoValidation] = []
    }

    /// Supprimer un trajet de l'historique (un trajet guidé, ou la validation d'où il vient).
    @discardableResult
    func remove(_ trip: TripRecord) -> Removal {
        if trip.source == .navigo {
            let removed = validations.filter { abs($0.date.timeIntervalSince(trip.start)) < 1 }
            validations.removeAll { abs($0.date.timeIntervalSince(trip.start)) < 1 }
            save()
            for validation in removed { onChange?(.validation, SyncCoding.validationID(validation)) }
            return Removal(validations: removed)
        } else {
            let removed = trips.filter { $0.id == trip.id }
            trips.removeAll { $0.id == trip.id }
            save()
            onChange?(.trip, trip.id)
            return Removal(trips: removed)
        }
    }

    /// Remettre ce qu'une suppression a retiré.
    func restore(_ removal: Removal) {
        for trip in removal.trips { add(trip) }
        for validation in removal.validations { add(validation) }
    }

    /// Supprimé sur un autre appareil.
    func removeTrip(id: String) {
        trips.removeAll { $0.id == id }
        save()
    }

    /// Supprimée sur un autre appareil.
    func removeValidation(syncID: String) {
        validations.removeAll { SyncCoding.validationID($0) == syncID }
        save()
    }

    func clear() {
        let removed = trips.map { (SyncKind.trip, $0.id) } + validations.map { (SyncKind.validation, SyncCoding.validationID($0)) }
        trips = []
        validations = []
        save()
        for (kind, id) in removed { onChange?(kind, id) }
    }

    private func load() {
        guard let data = try? Data(contentsOf: Self.url),
              let stored = try? JSONDecoder().decode(Stored.self, from: data) else { return }
        trips = stored.trips
        validations = stored.validations
    }

    private func save() {
        // Un an au plus.
        let limit = Date().addingTimeInterval(-366 * 86400)
        trips.removeAll { $0.start < limit }
        validations.removeAll { $0.date < limit }
        guard let data = try? JSONEncoder().encode(Stored(trips: trips, validations: validations)) else { return }
        try? data.write(to: Self.url, options: .atomic)
    }
}
