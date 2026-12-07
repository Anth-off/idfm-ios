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
        // Un trajet d'une ancienne version (autre appareil) : rattaché à ses passages au portique.
        if trip.source == .guidance && trip.validations == nil { migrateLegacy(onlyTrip: trip.id) }
    }

    /// Le guidage enregistre (ou réenregistre, en route) les trajets d'un trajet guidé, passage par passage au portique.
    /// `previous` : ceux qu'il avait enregistrés ; ceux qui n'ont plus lieu d'être (une section qu'on ne peut plus
    /// prouver) sont retirés. L'arrivée choisie par le voyageur reste, et celle qu'il avait donnée sur la validation
    /// devient celle du trajet.
    func record(_ records: [TripRecord], replacing previous: Set<String>) {
        var changed: [String] = []
        let ids = Set(records.map(\.id))
        for id in previous.subtracting(ids) where trips.contains(where: { $0.id == id }) {
            trips.removeAll { $0.id == id }
            changed.append(id)
        }
        for incoming in records {
            var record = incoming
            let passes = incoming.validations ?? []
            if let old = trips.first(where: { $0.id == incoming.id }), old.exitChosen == true {
                record = incoming.keepingExit(of: old)
            } else if let exit = validations.first(where: { validation in
                validation.isExit != true && passes.contains { abs($0.timeIntervalSince(validation.date)) < 2 }
            })?.exit {
                record = incoming.choosingExit(exit)
            }
            guard trips.first(where: { $0.id == record.id }) != record else { continue }
            trips.removeAll { $0.id == record.id }
            trips.append(record)
            changed.append(record.id)
        }
        guard !changed.isEmpty else { return }
        save()
        for id in changed { onChange?(.trip, id) }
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

    /// Validation à la sortie d'une gare de RER : elle finit le trajet, elle n'en commence pas un.
    func markExit(validationAt date: Date, station: String?) {
        guard let index = validations.firstIndex(where: { abs($0.date.timeIntervalSince(date)) < 5 }) else { return }
        var validation = validations[index]
        validation.isExit = true
        if validation.station == nil { validation.station = station }
        guard validation != validations[index] else { return }
        validations[index] = validation
        save()
        onChange?(.validation, SyncCoding.validationID(validation))
    }

    /// Une validation venue d'un autre appareil : ajoutée, ou mise à jour (station, sortie) si l'iPhone l'a déjà. La
    /// position exacte du portique, gardée sur l'iPhone, reste.
    func merge(_ validation: NavigoValidation) {
        guard let index = validations.firstIndex(where: { abs($0.date.timeIntervalSince(validation.date)) < 5 }) else {
            add(validation)
            return
        }
        var merged = validation
        merged.date = validations[index].date
        merged.coordinate = validations[index].coordinate ?? validation.coordinate
        merged.accuracy = validations[index].accuracy ?? validation.accuracy
        merged.station = validation.station ?? validations[index].station
        merged.lines = validation.lines ?? validations[index].lines
        merged.isExit = validation.isExit ?? validations[index].isExit
        merged.journey = validation.journey ?? validations[index].journey
        guard merged != validations[index] else { return }
        validations[index] = merged
        save()
    }

    /// Le voyageur dit à quel arrêt de la dernière ligne il est descendu (trajet guidé) ; pour une validation, c'est sa
    /// sortie.
    func alight(_ trip: TripRecord, atStop index: Int) {
        if trip.source == .navigo {
            guard let stops = trip.stops, stops.indices.contains(index) else { return }
            alight(trip, named: stops[index].name)
            return
        }
        guard let stored = trips.first(where: { $0.id == trip.id }) else { return }
        add(stored.alighting(atStop: index))
    }

    /// Le voyageur écrit où il est descendu ; pour une validation, c'est sa sortie (vide : on l'oublie).
    func alight(_ trip: TripRecord, named name: String) {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        if trip.source == .navigo {
            guard let index = validations.firstIndex(where: { abs($0.date.timeIntervalSince(trip.start)) < 1 }) else { return }
            validations[index].exit = trimmed.isEmpty ? nil : trimmed
            save()
            onChange?(.validation, SyncCoding.validationID(validations[index]))
        } else if !trimmed.isEmpty, let stored = trips.first(where: { $0.id == trip.id }) {
            add(stored.alighting(named: trimmed))
        }
    }

    /// « Annuler » après avoir changé l'arrivée : le trajet tel qu'il était.
    func revert(to trip: TripRecord) {
        if trip.source == .navigo {
            alight(trip, named: trip.destination)
        } else {
            add(trip)
        }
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
            // Ses passages au portique partent avec lui : sinon ils reviendraient seuls dans la liste.
            let passes = removed.flatMap { $0.validations ?? [] }
            let gone = validations.filter { validation in passes.contains { abs($0.timeIntervalSince(validation.date)) < 2 } }
            validations.removeAll { validation in passes.contains { abs($0.timeIntervalSince(validation.date)) < 2 } }
            save()
            onChange?(.trip, trip.id)
            for validation in gone { onChange?(.validation, SyncCoding.validationID(validation)) }
            return Removal(trips: removed, validations: gone)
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

    /// Les trajets guidés d'avant le découpage par passage au portique : un trajet qui a une ligne qu'aucun passage ne
    /// justifie (le funiculaire du 07/12, jamais pris) laisse la place à ses passages, chacun avec sa ligne. Appelé une
    /// fois la synchronisation branchée, pour que le serveur suive ; `onlyTrip` : un seul trajet, venu d'un autre appareil.
    func migrateLegacy(onlyTrip id: String? = nil) {
        let scope = trips.filter { $0.source == .guidance && $0.validations == nil && (id == nil || $0.id == id) }
        guard !scope.isEmpty else { return }
        let result = TripTimeline.migrate(trips: scope, validations: validations)
        let after = Dictionary(result.trips.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let scoped = Set(scope.map(\.id))
        var kept: [TripRecord] = []
        var changedTrips: [String] = []
        for trip in trips {
            guard scoped.contains(trip.id) else {
                kept.append(trip)
                continue
            }
            if let new = after[trip.id] { kept.append(new) }
            if after[trip.id] != trip { changedTrips.append(trip.id) }
        }
        let changedValidations = result.validations.filter { new in !validations.contains(new) }
        guard !changedTrips.isEmpty || !changedValidations.isEmpty else { return }
        trips = kept
        validations = result.validations
        save()
        for id in changedTrips { onChange?(.trip, id) }
        for validation in changedValidations { onChange?(.validation, SyncCoding.validationID(validation)) }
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
