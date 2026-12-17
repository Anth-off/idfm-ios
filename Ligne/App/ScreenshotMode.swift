import Foundation
import LigneCore

/// Captures d'écran de l'App Store : lancée par le test d'interface avec `-captures <écran>`, l'app s'ouvre
/// en démo sur cet écran, avec des trajets d'exemple et sans demander d'autorisation.
/// Sans cet argument (toujours, pour les utilisateurs), rien ne change.
enum ScreenshotMode {
    enum Scene: String {
        /// `ride` : le guidage à bord, la carte en relief derrière la rame. `approach` : à bord, une minute avant
        /// l'arrêt où descendre ; la carte passe à la vue du dessus avec « Descendez ici » (photos de la CI).
        case home, journeys, guidance, ride, approach, traffic, history, stats
    }

    static let scene: Scene? = {
        let arguments = ProcessInfo.processInfo.arguments
        guard let index = arguments.firstIndex(of: "-captures"), index + 1 < arguments.count else { return nil }
        return Scene(rawValue: arguments[index + 1])
    }()

    /// Captures de l'App Store : la démo sans ses mentions (badges « Démo », messages d'exemple), comme l'app en usage.
    static var hidesDemoLabels: Bool { scene != nil }

    /// Le message de la ligne perturbée de la démo (RER A) dans les captures de l'App Store.
    static let disruption = "Trafic ralenti entre Nation et Auber : incident technique."

    static var isActive: Bool {
        #if DEBUG
        if MapCaptureMode.isActive || Galerie.page != nil { return true }
        #endif
        return scene != nil
    }

    /// Onglet ouvert au lancement.
    static var initialTab: Int {
        #if DEBUG
        if MapCaptureMode.isActive { return 4 }
        if ProcessInfo.processInfo.arguments.contains("-pass-test") { return 3 }
        #endif
        switch scene {
        case .history, .stats: return 1
        case .traffic: return 2
        default: return 0
        }
    }

    @MainActor
    static func prepare(_ model: AppModel) {
        guard isActive else { return }
        let defaults = UserDefaults.standard
        defaults.set(true, forKey: WelcomeView.seenKey)
        defaults.set(WhatsNewView.version, forKey: WhatsNewView.seenKey)
        defaults.set(true, forKey: "calendar.offered")
        #if DEBUG
        // Photos de la carte en relief : les vraies données, pas la démo.
        if MapCaptureMode.isActive {
            MapCaptureMode.prepare()
            return
        }
        // La galerie ne montre qu'elle-même.
        if Galerie.page != nil { return }
        #endif
        // La carte en relief, comme à l'installation : la photo « à plat » de la CI, prise juste avant, la coupe.
        defaults.set(true, forKey: "liveMap.relief")
        if !model.forceDemo { model.forceDemo = true }
        model.origin = DemoService.oberkampf
        model.destination = DemoService.laDefense
        if model.home == nil {
            model.home = Place(id: "2.368718;48.863135", name: "12 Rue Oberkampf", label: "12 Rue Oberkampf (Paris)", kind: .address,
                               coordinate: Coordinate(latitude: 48.863135, longitude: 2.368718))
        }
        if model.work == nil { model.work = DemoService.laDefense }
        if TripHistory.shared.trips.isEmpty { sampleTrips().forEach { TripHistory.shared.add($0) } }
    }

    /// Le guidage à bord : le trajet d'exemple décalé pour que sa première rame ait fait un tiers de son parcours
    /// (plusieurs arrêts avant de descendre). La carte du guidage est alors en relief, derrière la rame.
    static func onBoard(_ journey: Journey, now: Date = Date()) -> Journey {
        guard let leg = journey.transitLegs.first else { return journey }
        let elapsed: TimeInterval = leg.duration * 0.35
        return journey.shifted(by: now.timeIntervalSince(leg.departure) - elapsed)
    }

    /// À bord, la première rame à une minute de l'arrêt où descendre : en relief, puis vue du dessus à l'approche.
    static func nearAlighting(_ journey: Journey, now: Date = Date()) -> Journey {
        guard let leg = journey.transitLegs.first else { return journey }
        return journey.shifted(by: now.addingTimeInterval(60).timeIntervalSince(leg.arrival))
    }

    private static func line(_ code: String, _ mode: TransitMode, _ color: String, text: String = "FFFFFF", toward: String) -> LineInfo {
        LineInfo(id: "line:exemple:\(mode.rawValue)\(code)", code: code, mode: mode, modeName: mode == .metro ? "Métro" : (mode == .rer ? "RER" : "Tramway"),
                 colorHex: color, textColorHex: text, direction: toward)
    }

    /// Un mois de trajets d'exemple : allers-retours au travail en semaine, sorties le week-end.
    private static func sampleTrips() -> [TripRecord] {
        let calendar = Expenses.calendar
        let m9 = line("9", .metro, "B6BD00", text: "000000", toward: "Pont de Sèvres")
        let rerA = line("A", .rer, "E3051C", toward: "Saint-Germain-en-Laye")
        let m1 = line("1", .metro, "FFCD00", text: "000000", toward: "La Défense")
        let m14 = line("14", .metro, "62259D", toward: "Saint-Denis Pleyel")
        let m3 = line("3", .metro, "837902", toward: "Gallieni")
        let m11 = line("11", .metro, "704B1C", toward: "Rosny-Bois-Perrier")
        let rerB = line("B", .rer, "5291CE", toward: "Aéroport CDG 2")
        let t3a = line("3a", .tram, "FF7E2E", text: "000000", toward: "Porte de Vincennes")
        let now = Date()
        var trips: [TripRecord] = []
        let start = calendar.date(from: calendar.dateComponents([.year, .month], from: now)) ?? now
        var day = start
        var index = 0
        while day < now {
            let weekday = calendar.component(.weekday, from: day)
            func trip(_ hour: Int, _ minute: Int, _ minutes: Double, _ from: String, _ to: String, _ lines: [LineInfo], _ km: Double) {
                guard let begin = calendar.date(bySettingHour: hour, minute: minute, second: 0, of: day), begin < now else { return }
                index += 1
                var byMode: [String: Double] = [:]
                for line in lines { byMode[line.mode.rawValue, default: 0] += km * 1000 / Double(lines.count) }
                trips.append(TripRecord(id: "exemple-\(index)", start: begin, end: begin.addingTimeInterval(minutes * 60), origin: from,
                                        destination: to, lines: lines, source: .guidance, distance: km * 1000, distanceByMode: byMode))
            }
            switch weekday {
            case 2...6:
                trip(8, 10 + index % 6, 34, "Oberkampf", "La Défense Grande Arche", [m9, rerA], 12.4)
                trip(18, 25 + index % 9, 38, "La Défense Grande Arche", "Oberkampf", [rerA, m9], 12.4)
                if weekday == 4 { trip(20, 40, 22, "Oberkampf", "Bastille", [m1], 3.1) }
            case 7:
                trip(11, 5, 26, "Oberkampf", "Saint-Lazare", [m3, m14], 5.2)
                trip(23, 48, 31, "Châtelet", "Oberkampf", [m11], 3.4)
            default:
                trip(14, 20, 52, "Gare du Nord", "Aéroport Charles de Gaulle 2", [rerB], 26.7)
                trip(17, 30, 24, "Porte de Vincennes", "Porte d'Italie", [t3a], 6.2)
            }
            guard let next = calendar.date(byAdding: .day, value: 1, to: day) else { break }
            day = next
        }
        return trips
    }
}
