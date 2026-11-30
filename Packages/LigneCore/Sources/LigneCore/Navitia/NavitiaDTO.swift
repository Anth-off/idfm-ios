import Foundation

// Structures brutes renvoyées par l'API Navitia de PRIM.
// Elles sont décodées avec `.convertFromSnakeCase` : `stop_date_times` devient `stopDateTimes`.
// Tous les champs facultatifs le restent : Navitia omet souvent des clés selon le type d'objet.

struct NCoord: Decodable {
    let lat: String
    let lon: String

    var coordinate: Coordinate? {
        guard let la = Double(lat), let lo = Double(lon), la != 0 || lo != 0 else { return nil }
        return Coordinate(latitude: la, longitude: lo)
    }
}

struct NLink: Decodable {
    let id: String?
    let type: String?
    let rel: String?
}

struct NStopArea: Decodable {
    let id: String
    let name: String
    let label: String?
    let coord: NCoord?
}

struct NStopPoint: Decodable {
    let id: String
    let name: String
    let label: String?
    let coord: NCoord?
    let stopArea: NStopArea?
}

struct NNamedObject: Decodable {
    let id: String
    let name: String
    let label: String?
    let coord: NCoord?
}

struct NPlace: Decodable {
    let id: String
    let name: String
    let embeddedType: String?
    let stopArea: NStopArea?
    let stopPoint: NStopPoint?
    let address: NNamedObject?
    let poi: NNamedObject?
    let administrativeRegion: NNamedObject?
}

struct NPlacesResponse: Decodable {
    let places: [NPlace]?
}

struct NDisplayInformations: Decodable {
    let commercialMode: String?
    let physicalMode: String?
    let code: String?
    let label: String?
    let color: String?
    let textColor: String?
    let direction: String?
    let headsign: String?
    let network: String?
    let name: String?
    let tripShortName: String?
}

struct NStopDateTime: Decodable {
    let arrivalDateTime: String?
    let departureDateTime: String?
    let baseArrivalDateTime: String?
    let baseDepartureDateTime: String?
    let stopPoint: NStopPoint
}

struct NGeoJSON: Decodable {
    let type: String?
    let coordinates: [[Double]]?
}

struct NPathItem: Decodable {
    let name: String?
    let instruction: String?
    let duration: Int?
    let length: Int?
}

struct NSection: Decodable {
    let id: String?
    let type: String
    let mode: String?
    let duration: Int?
    let departureDateTime: String?
    let arrivalDateTime: String?
    let from: NPlace?
    let to: NPlace?
    let displayInformations: NDisplayInformations?
    let stopDateTimes: [NStopDateTime]?
    let geojson: NGeoJSON?
    let path: [NPathItem]?
    let dataFreshness: String?
    let transferType: String?
    let links: [NLink]?
    /// Marche : l'entrée ou la sortie de gare empruntée (nom, numéro, longueur du cheminement).
    let vias: [NVia]?
}

struct NVia: Decodable {
    let name: String?
    let length: Int?
    let traversalTime: Int?
    let isEntrance: Bool?
    let isExit: Bool?
    let accessPoint: NAccessPoint?
}

struct NAccessPoint: Decodable {
    let id: String?
    let name: String?
    let accessPointCode: String?
    let coord: NCoord?
}

struct NDurations: Decodable {
    let walking: Int?
}

struct NCost: Decodable {
    let currency: String?
    let value: String?
}

struct NFare: Decodable {
    let found: Bool?
    let total: NCost?
}

struct NJourney: Decodable {
    let duration: Int?
    let nbTransfers: Int?
    let departureDateTime: String
    let arrivalDateTime: String
    let type: String?
    let status: String?
    let durations: NDurations?
    let fare: NFare?
    let sections: [NSection]
}

struct NError: Decodable {
    let id: String?
    let message: String?
}

struct NJourneysResponse: Decodable {
    let journeys: [NJourney]?
    let error: NError?
}

struct NDepartureStopDateTime: Decodable {
    let departureDateTime: String
    let baseDepartureDateTime: String?
    let dataFreshness: String?
}

struct NLineRef: Decodable {
    let id: String
    let code: String?
}

struct NRoute: Decodable {
    let id: String?
    let line: NLineRef?
}

struct NDeparture: Decodable {
    let stopDateTime: NDepartureStopDateTime
    let displayInformations: NDisplayInformations
    let route: NRoute?
    let stopPoint: NStopPoint?
    let links: [NLink]?
}

struct NArrivalStopDateTime: Decodable {
    let arrivalDateTime: String?
    let baseArrivalDateTime: String?
    let departureDateTime: String?
    let baseDepartureDateTime: String?
    let dataFreshness: String?
}

struct NArrival: Decodable {
    let stopDateTime: NArrivalStopDateTime
    let displayInformations: NDisplayInformations
    let route: NRoute?
    let stopPoint: NStopPoint?
    let links: [NLink]?
}

struct NArrivalsResponse: Decodable {
    let arrivals: [NArrival]?
    let error: NError?
}

struct NDeparturesResponse: Decodable {
    let departures: [NDeparture]?
    let error: NError?
}

struct NSeverity: Decodable {
    let name: String?
    let effect: String?
    let priority: Int?
}

struct NChannel: Decodable {
    let name: String?
    let contentType: String?
}

struct NMessage: Decodable {
    let text: String
    let channel: NChannel?
}

struct NDisruption: Decodable {
    let id: String
    let status: String?
    let severity: NSeverity?
    let messages: [NMessage]?
}

struct NCommercialMode: Decodable {
    let id: String?
    let name: String?
}

struct NLine: Decodable {
    let id: String
    let code: String?
    let name: String?
    let color: String?
    let textColor: String?
    let commercialMode: NCommercialMode?
    let links: [NLink]?
}

struct NLinesResponse: Decodable {
    let lines: [NLine]?
    let disruptions: [NDisruption]?
    let error: NError?
}
