import LigneCore
import MapKit

/// Les lieux de Plans d'Apple (commerces, centres commerciaux, restaurants, pharmacies… et adresses)
/// en Île-de-France, autour d'un point : vous, ou l'endroit où vous voulez aller.
@MainActor
enum NearbySearch {
    static func places(matching text: String, around center: Coordinate?) async -> [Place] {
        let reference = center.flatMap { PlaceSearch.isInIleDeFrance($0) ? $0 : nil } ?? PlaceSearch.parisCenter
        var items = await search(text, around: reference, meters: 12_000)
        // Peu de lieux tout près (une enseigne rare, une grande surface), ou aucun qui porte le nom cherché (le lieu est
        // plus loin, et Plans proposait seulement ce qui s'en approche autour de vous) : toute l'Île-de-France.
        let named = items.contains { PlaceSearch.nameMatches($0.name ?? "", query: text) }
        if items.filter({ $0.pointOfInterestCategory != nil }).count < 4 || !named {
            items += await search(text, around: reference, meters: 90_000)
        }
        var seen = Set<String>()
        return items.compactMap(place(from:)).filter { place in
            guard let c = place.coordinate, PlaceSearch.isInIleDeFrance(c) else { return false }
            return seen.insert(place.id).inserted
        }
    }

    private static func search(_ text: String, around center: Coordinate, meters: Double) async -> [MKMapItem] {
        let request = MKLocalSearch.Request()
        request.naturalLanguageQuery = text
        request.resultTypes = [.pointOfInterest, .address]
        request.region = MKCoordinateRegion(center: center.cl, latitudinalMeters: meters, longitudinalMeters: meters)
        return (try? await MKLocalSearch(request: request).start())?.mapItems ?? []
    }

    static func place(from item: MKMapItem) -> Place? {
        let placemark = item.placemark
        let c = placemark.coordinate
        guard CLLocationCoordinate2DIsValid(c), c.latitude != 0 || c.longitude != 0 else { return nil }
        let street = [placemark.subThoroughfare, placemark.thoroughfare].compactMap { $0 }.joined(separator: " ")
        let city = placemark.locality ?? placemark.subAdministrativeArea
        let name = item.name ?? (street.isEmpty ? city : street) ?? ""
        guard !name.isEmpty else { return nil }
        let category = item.pointOfInterestCategory
        // Une adresse : pas de catégorie, et le nom est la rue (ou la ville).
        let isAddress = category == nil && (name == street || name == city || name.first?.isNumber == true)
        var parts: [String] = []
        if let category, let label = PlaceCategory.label(category) { parts.append(label) }
        let address = [street.isEmpty || street == name ? nil : street, city == name ? nil : city]
            .compactMap { $0 }.joined(separator: ", ")
        if !address.isEmpty { parts.append(address) }
        let id = "\(Place.mapsPrefix)\(String(format: "%.5f,%.5f", c.latitude, c.longitude))|\(name)"
        return Place(id: id, name: name, label: parts.isEmpty ? name : parts.joined(separator: " · "),
                     kind: isAddress ? .address : .poi,
                     coordinate: Coordinate(latitude: c.latitude, longitude: c.longitude),
                     category: category?.rawValue)
    }
}

/// Nom et icône des catégories de lieux de Plans.
enum PlaceCategory {
    private static let table: [MKPointOfInterestCategory: (label: String, symbol: String)] = [
        .airport: (String(localized: "Aéroport"), "airplane"),
        .amusementPark: (String(localized: "Parc d'attractions"), "sparkles"),
        .aquarium: (String(localized: "Aquarium"), "fish"),
        .atm: (String(localized: "Distributeur"), "creditcard"),
        .bakery: (String(localized: "Boulangerie"), "basket"),
        .bank: (String(localized: "Banque"), "banknote"),
        .beach: (String(localized: "Plage"), "beach.umbrella"),
        .brewery: (String(localized: "Brasserie"), "mug"),
        .cafe: (String(localized: "Café"), "cup.and.saucer"),
        .campground: (String(localized: "Camping"), "tent"),
        .carRental: (String(localized: "Location de voitures"), "car"),
        .evCharger: (String(localized: "Borne de recharge"), "bolt.car"),
        .fireStation: (String(localized: "Pompiers"), "flame"),
        .fitnessCenter: (String(localized: "Salle de sport"), "dumbbell"),
        .foodMarket: (String(localized: "Alimentation"), "cart"),
        .gasStation: (String(localized: "Station-service"), "fuelpump"),
        .hospital: (String(localized: "Hôpital"), "cross"),
        .hotel: (String(localized: "Hôtel"), "bed.double"),
        .laundry: (String(localized: "Laverie"), "washer"),
        .library: (String(localized: "Bibliothèque"), "books.vertical"),
        .marina: (String(localized: "Port de plaisance"), "sailboat"),
        .movieTheater: (String(localized: "Cinéma"), "film"),
        .museum: (String(localized: "Musée"), "building.columns"),
        .nationalPark: (String(localized: "Parc naturel"), "mountain.2"),
        .nightlife: (String(localized: "Bar, vie nocturne"), "wineglass"),
        .park: (String(localized: "Parc"), "tree"),
        .parking: (String(localized: "Parking"), "parkingsign"),
        .pharmacy: (String(localized: "Pharmacie"), "cross.case"),
        .police: (String(localized: "Police"), "shield"),
        .postOffice: (String(localized: "Bureau de poste"), "envelope"),
        .publicTransport: (String(localized: "Transports"), "tram"),
        .restaurant: (String(localized: "Restaurant"), "fork.knife"),
        .restroom: (String(localized: "Toilettes"), "toilet"),
        .school: (String(localized: "École"), "graduationcap"),
        .stadium: (String(localized: "Stade"), "sportscourt"),
        .store: (String(localized: "Magasin"), "bag"),
        .theater: (String(localized: "Théâtre"), "theatermasks"),
        .university: (String(localized: "Université"), "graduationcap"),
        .winery: (String(localized: "Domaine viticole"), "wineglass"),
        .zoo: (String(localized: "Zoo"), "pawprint"),
    ]

    static func label(_ category: MKPointOfInterestCategory) -> String? { table[category]?.label }

    static func symbol(rawValue: String) -> String? { table[MKPointOfInterestCategory(rawValue: rawValue)]?.symbol }
}
