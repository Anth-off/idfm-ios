#if DEBUG
import Foundation
import LigneCore

/// Photos de la carte en relief, prises au simulateur par la CI (test d'interface `CarteCapturesTests`) : lancée avec
/// `-carte <vue>`, l'app s'ouvre sur l'onglet Carte, sur les vraies données, la caméra posée sur cette vue, avec sa
/// lumière et sa météo. Version de développement seulement : la version publiée ne contient pas ce code.
enum MapCaptureMode {
    struct Shot {
        var center: Coordinate
        var zoom: Double
        var pitch: Double
        var bearing: Double
        var light: LiveMapOptions.Light = .day
        var relief = true
        var weather: MapWeather?
        /// Ouvre la fiche du véhicule le plus proche du centre (de préférence un train, un RER ou un métro).
        var selectsVehicle = false
    }

    private static let chatelet = Coordinate(latitude: 48.8588, longitude: 2.3475)

    static let shots: [String: Shot] = [
        "chatelet-jour": Shot(center: chatelet, zoom: 16.2, pitch: 60, bearing: 28),
        "chatelet-nuit": Shot(center: chatelet, zoom: 16.2, pitch: 60, bearing: 28, light: .night),
        // Captures de l'App Store : la gare de Lyon en relief, de jour, sans météo.
        "gare-de-lyon-jour": Shot(center: Coordinate(latitude: 48.8443, longitude: 2.3738), zoom: 16, pitch: 58, bearing: -35),
        "gare-de-lyon-pluie": Shot(center: Coordinate(latitude: 48.8443, longitude: 2.3738), zoom: 16, pitch: 58, bearing: -35,
                                   weather: MapWeather(kind: .rain, intensity: 0.8, temperature: 9)),
        "defense-neige": Shot(center: Coordinate(latitude: 48.8920, longitude: 2.2385), zoom: 15.6, pitch: 62, bearing: 110,
                              weather: MapWeather(kind: .snow, intensity: 0.7, temperature: -1)),
        "seine-brume": Shot(center: Coordinate(latitude: 48.8530, longitude: 2.3499), zoom: 15.4, pitch: 55, bearing: 300,
                            weather: MapWeather(kind: .fog, intensity: 0.75, temperature: 4)),
        "gare-du-nord-fiche": Shot(center: Coordinate(latitude: 48.8800, longitude: 2.3560), zoom: 16.4, pitch: 58, bearing: 160,
                                   selectsVehicle: true),
        "paris-nuit": Shot(center: Coordinate(latitude: 48.8600, longitude: 2.3450), zoom: 12.6, pitch: 30, bearing: 0, light: .night),
        "a-plat": Shot(center: chatelet, zoom: 15.6, pitch: 0, bearing: 0, relief: false),
    ]

    static let shot: Shot? = {
        let arguments = ProcessInfo.processInfo.arguments
        guard let index = arguments.firstIndex(of: "-carte"), index + 1 < arguments.count else { return nil }
        return shots[arguments[index + 1]]
    }()

    static var isActive: Bool { shot != nil }

    /// Avant la carte : ses réglages (relief, lumière, météo), lus dès sa création.
    static func prepare() {
        guard let shot else { return }
        let defaults = UserDefaults.standard
        defaults.set(shot.relief, forKey: "liveMap.relief")
        defaults.set(shot.light.rawValue, forKey: "liveMap.light")
        defaults.set(shot.weather != nil, forKey: "liveMap.weather")
        defaults.set(LiveMapFilter.allCases.map(\.rawValue).joined(separator: ","), forKey: "liveMap.modes")
    }
}
#endif
