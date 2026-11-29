import XCTest
@testable import LigneCore

final class PlaceSearchTests: XCTestCase {
    private let me = Coordinate(latitude: 48.8530, longitude: 2.3499)          // Saint-Michel

    private func poi(_ name: String, _ lat: Double, _ lon: Double, category: String = "MKPOICategoryStore") -> Place {
        Place(id: "\(Place.mapsPrefix)\(lat),\(lon):\(name)", name: name, label: "Magasin", kind: .poi,
              coordinate: Coordinate(latitude: lat, longitude: lon), category: category)
    }

    /// « Centre commercial » : le plus proche d'abord, puis les autres de proche en proche.
    func testPlacesAreSortedFromTheNearest() {
        let far = poi("Westfield Les 4 Temps", 48.8918, 2.2380)
        let near = poi("Westfield Forum des Halles", 48.8622, 2.3466)
        let middle = poi("Beaugrenelle", 48.8487, 2.2828)
        let results = PlaceSearch.merge(query: "centre commercial", transit: [], nearby: [far, middle, near], around: me)
        XCTAssertEqual(results.places.map(\.name), ["Westfield Forum des Halles", "Beaugrenelle", "Westfield Les 4 Temps"])
        XCTAssertEqual(results.order.first, .places)

        // Autour d'un autre lieu (là où l'on veut aller) : La Défense.
        let defense = Coordinate(latitude: 48.8919, longitude: 2.2384)
        let there = PlaceSearch.merge(query: "centre commercial", transit: [], nearby: [far, middle, near], around: defense)
        XCTAssertEqual(there.places.first?.name, "Westfield Les 4 Temps")
    }

    /// Une gare connue de PRIM et de Plans n'apparaît qu'une fois : celle de PRIM.
    func testStationsAreNotDuplicated() {
        let station = Place(id: "stop_area:IDFM:71673", name: "Gare de Lyon (Paris)", kind: .stopArea,
                            coordinate: Coordinate(latitude: 48.8443, longitude: 2.3744))
        let fromMaps = poi("Gare de Lyon", 48.8448, 2.3735, category: "MKPOICategoryPublicTransport")
        let cafe = poi("Le Train Bleu", 48.8446, 2.3740, category: "MKPOICategoryRestaurant")
        let results = PlaceSearch.merge(query: "gare de lyon", transit: [station], nearby: [fromMaps, cafe], around: me)
        XCTAssertEqual(results.stations.map(\.id), [station.id])
        XCTAssertEqual(results.places.map(\.name), ["Le Train Bleu"])
        XCTAssertEqual(results.order.first, .stations, "on cherche la gare")
    }

    func testAddressesFirstForAStreetNumber() {
        let navitia = Place(id: "2.35;48.86", name: "12 Rue de Rivoli (Paris)", kind: .address, coordinate: Coordinate(latitude: 48.8556, longitude: 2.3600))
        let maps = Place(id: "\(Place.mapsPrefix)x", name: "12 Rue de Rivoli", kind: .address, coordinate: Coordinate(latitude: 48.8557, longitude: 2.3601))
        let results = PlaceSearch.merge(query: "12 rue de rivoli", transit: [navitia], nearby: [maps], around: me)
        XCTAssertEqual(results.addresses.count, 1, "la même adresse une seule fois")
        XCTAssertEqual(results.order.first, .addresses)
    }

    func testIleDeFrance() {
        XCTAssertTrue(PlaceSearch.isInIleDeFrance(me))
        XCTAssertTrue(PlaceSearch.isInIleDeFrance(Coordinate(latitude: 49.0097, longitude: 2.5479)), "Roissy")
        XCTAssertFalse(PlaceSearch.isInIleDeFrance(Coordinate(latitude: 45.7640, longitude: 4.8357)), "Lyon")
    }

    /// Un lieu de Plans garde son nom jusqu'au guidage (PRIM le nommerait d'après l'adresse voisine).
    func testJourneyKeepsTheChosenName() throws {
        let journey = try XCTUnwrap(DemoService.decodeJourneys(Fixture.data("journeys")).first)
        let mall = poi("Westfield Les 4 Temps", 48.8918, 2.2380, category: "MKPOICategoryStore")
        let named = journey.naming(origin: nil, destination: mall)
        XCTAssertEqual(named.destination?.name, "Westfield Les 4 Temps")
        XCTAssertEqual(named.destination?.category, "MKPOICategoryStore")
        XCTAssertEqual(named.destination?.coordinate, journey.destination?.coordinate, "là où PRIM fait arriver le trajet")
        let station = Place(id: "stop_area:IDFM:1", name: "Autre nom", kind: .stopArea, coordinate: nil)
        XCTAssertEqual(journey.naming(origin: station, destination: station), journey, "les lieux de PRIM gardent leur nom")
    }

    /// Anciens favoris et récents enregistrés sans catégorie : ils se relisent.
    func testPlacesSavedBeforeCategoriesStillDecode() throws {
        let json = #"{"id":"stop_area:1","name":"Châtelet","label":"Châtelet (Paris)","kind":"stopArea"}"#
        let place = try JSONDecoder().decode(Place.self, from: Data(json.utf8))
        XCTAssertNil(place.category)
        XCTAssertEqual(place.name, "Châtelet")
    }
}
