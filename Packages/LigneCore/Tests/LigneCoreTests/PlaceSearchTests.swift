import XCTest
@testable import LigneCore

final class PlaceSearchTests: XCTestCase {
    private let me = Coordinate(latitude: 48.8530, longitude: 2.3499)          // Saint-Michel

    private func poi(_ name: String, _ lat: Double, _ lon: Double, label: String = "Magasin", category: String = "MKPOICategoryStore") -> Place {
        Place(id: "\(Place.mapsPrefix)\(lat),\(lon):\(name)", name: name, label: label, kind: .poi,
              coordinate: Coordinate(latitude: lat, longitude: lon), category: category)
    }

    /// Un lieu de PRIM (« Nom (Ville) »).
    private func primPOI(_ name: String, _ lat: Double, _ lon: Double) -> Place {
        Place(id: "poi:\(name)", name: name, kind: .poi, coordinate: Coordinate(latitude: lat, longitude: lon))
    }

    private func stop(_ name: String, _ lat: Double, _ lon: Double) -> Place {
        Place(id: "stop_area:\(name)", name: name, label: "\(name) (Paris)", kind: .stopArea, coordinate: Coordinate(latitude: lat, longitude: lon))
    }

    // MARK: Le lieu cherché d'abord

    /// « kart arena val fleuri » : le lieu « Kartarena » (mots collés), dans le quartier du Val Fleuri, et lui seul ;
    /// plus les parkings et lieux du Val Fleuri qui ne partagent que le quartier, ni les « Kart… » ou « Fleurien » ailleurs.
    func testThePlaceSearchedComesFirstAndAloneNotThoseSharingAWord() {
        let kartarena = poi("Kartarena", 48.8000, 2.0000, label: "1 Rue des Glycines, Clairval")
        let transit = [
            primPOI("Parking relais Val Fleuri (Bourg-Neuf)", 48.8050, 2.0100),
            primPOI("Parking vélos Val Fleuri (Bourg-Neuf)", 48.8055, 2.0105),
            primPOI("Kartarena (Clairval)", 48.8001, 2.0001),
            primPOI("Aquarium Val Fleuri (Clairval)", 48.8010, 2.0030),
            primPOI("Kartino Fleuri (Ville-Haute)", 48.8300, 2.2500),
            primPOI("Concession Auto - Val Fleuri (Bourg-Est)", 48.7900, 1.9800),
            primPOI("Musée Fleurien de la Gravure (Ville-Basse)", 48.8800, 2.1000),
            stop("Pont des Arts - Hôpital Fleurien", 48.8400, 2.2700),
        ]
        let results = PlaceSearch.merge(query: "kart arena val fleuri", transit: transit, nearby: [kartarena], around: me)
        XCTAssertEqual(results.places.map(\.name), ["Kartarena"], "le même lieu de PRIM et de Plans une seule fois, et rien d'autre")
        XCTAssertEqual(results.places.first?.label, "1 Rue des Glycines, Clairval", "celui de Plans, avec son adresse")

        // Loin des lieux qui portent le nom du quartier : toujours lui d'abord, puis ceux qui n'ont que le quartier.
        let alone = poi("Kartarena", 48.7000, 1.8000, label: "1 Rue des Glycines, Clairval")
        let far = PlaceSearch.merge(query: "kart arena val fleuri", transit: Array(transit.prefix(2)), nearby: [alone], around: me)
        XCTAssertEqual(far.places.first?.name, "Kartarena")
        XCTAssertEqual(far.section(.others)?.places.count, 2)
    }

    /// Le nom tapé avec ou sans espace, accents, apostrophes typographiques, abréviations et une faute de frappe.
    func testWordsAreFoundHoweverTheyAreTyped() {
        let saintLazare = stop("Saint-Lazare", 48.8763, 2.3253)
        XCTAssertEqual(PlaceSearch.merge(query: "st lazare", transit: [saintLazare], nearby: [], around: me).places.first, saintLazare)
        let chatelet = stop("Châtelet", 48.8584, 2.3474)
        XCTAssertEqual(PlaceSearch.merge(query: "chatlet", transit: [chatelet], nearby: [], around: me).section(.results)?.places, [chatelet],
                       "une faute : trouvé quand même, pas parmi les résultats approchants")
        let val = primPOI("Médiathèque du Val d'Ornelle (Bourg-Neuf)", 48.80, 2.01)
        XCTAssertEqual(PlaceSearch.merge(query: "MEDIATHEQUE val d’ornelle", transit: [val], nearby: [], around: me).places, [val])
        let arena = poi("Kart Arena", 48.80, 2.00)
        XCTAssertEqual(PlaceSearch.merge(query: "kartarena", transit: [], nearby: [arena], around: me).places, [arena], "mots séparés dans le nom")
        // Une faute dans des mots collés, le quartier sans apostrophe : toujours lui, pas parmi les résultats approchants.
        let kart = poi("Kartarena", 48.8000, 2.0000, label: "1 Rue des Glycines, Clairval")
        let parking = primPOI("Parking relais Val d'Ornelle (Bourg-Neuf)", 48.8050, 2.0100)
        let typed = PlaceSearch.merge(query: "kart arene val dornelle", transit: [parking], nearby: [kart], around: me)
        XCTAssertEqual(typed.sections.map(\.group), [.results])
        XCTAssertEqual(typed.places, [kart])
    }

    /// En cours de frappe : « gare de l » donne la gare de l'Est et la gare de Lyon, pas la gare du Nord.
    func testTheLastWordMayNotBeFinished() {
        let est = stop("Gare de l'Est", 48.8768, 2.3592)
        let lyon = stop("Gare de Lyon", 48.8443, 2.3744)
        let nord = stop("Gare du Nord", 48.8809, 2.3553)
        let results = PlaceSearch.merge(query: "gare de l", transit: [nord, lyon, est], nearby: [], around: me)
        XCTAssertEqual(Set(results.places.map(\.name)), ["Gare de l'Est", "Gare de Lyon"])
        XCTAssertEqual(PlaceSearch.merge(query: "monop", transit: [], nearby: [poi("Monoprix", 48.85, 2.35)], around: me).places.count, 1)

        // Après un mot trouvé dans le quartier, le petit mot en cours (« … val d » de « Val d'Ornelle ») ne fait pas revenir
        // les lieux qui n'ont que le quartier.
        let kart = poi("Kartarena", 48.8000, 2.0000, label: "1 Rue des Glycines, Clairval")
        let parking = primPOI("Parking relais Val d'Ornelle (Bourg-Neuf)", 48.8050, 2.0100)
        for query in ["kart arena val", "kart arena val d", "kart arena val d'", "kart arena val d'orn"] {
            XCTAssertEqual(PlaceSearch.merge(query: query, transit: [parking], nearby: [kart], around: me).places, [kart], query)
        }
    }

    /// « gare val fleuri », « rer val fleuri » : la gare, même si son nom ne dit pas « gare » ; pas des résultats approchants.
    func testTransitWordsBesideAStationName() {
        let station = Place(id: "stop_area:vf", name: "Val Fleuri", label: "Val Fleuri (Bourg-Neuf)", kind: .stopArea,
                            coordinate: Coordinate(latitude: 48.8000, longitude: 2.0100))
        let parking = primPOI("Parking relais Val Fleuri (Bourg-Neuf)", 48.8005, 2.0105)
        for query in ["gare val fleuri", "rer val fleuri", "val fleuri rer", "métro val fleuri", "arrêt de bus val fleuri"] {
            let results = PlaceSearch.merge(query: query, transit: [parking, station], nearby: [], around: me)
            XCTAssertEqual(results.places, [station], query)
            XCTAssertEqual(results.sections.first?.group, .results, query)
        }
        // Un lieu dont le nom commence par un de ces mots reste trouvé tel quel.
        let campus = poi("Station Fleurie", 48.8300, 2.3700)
        XCTAssertEqual(PlaceSearch.merge(query: "station fleurie", transit: [station], nearby: [campus], around: me).places.first, campus)
        // « gare » seul : les gares dont le nom le dit, pas tous les arrêts.
        XCTAssertTrue(PlaceSearch.merge(query: "gare", transit: [station], nearby: [], around: me).isEmpty)
    }

    /// Une gare connue de PRIM et de Plans n'apparaît qu'une fois : celle de PRIM, en meilleur résultat. Le restaurant
    /// voisin, dont le nom n'a rien à voir, n'apparaît pas.
    func testTheStationIsTheBestResult() {
        let station = Place(id: "stop_area:IDFM:71673", name: "Gare de Lyon", label: "Gare de Lyon (Paris)", kind: .stopArea,
                            coordinate: Coordinate(latitude: 48.8443, longitude: 2.3744))
        let busStop = stop("Gare de Lyon - Diderot", 48.8458, 2.3730)
        let fromMaps = poi("Gare de Lyon", 48.8448, 2.3735, category: "MKPOICategoryPublicTransport")
        let cafe = poi("Le Train Bleu", 48.8446, 2.3740, category: "MKPOICategoryRestaurant")
        let results = PlaceSearch.merge(query: "gare de lyon", transit: [busStop, station], nearby: [fromMaps, cafe], around: me)
        XCTAssertEqual(results.section(.best)?.places, [station])
        XCTAssertEqual(results.section(.others)?.places, [busStop])
    }

    func testAnAddressWithItsNumber() {
        let navitia = Place(id: "2.35;48.86", name: "12 Rue de Rivoli (Paris)", kind: .address, coordinate: Coordinate(latitude: 48.8556, longitude: 2.3600))
        let maps = Place(id: "\(Place.mapsPrefix)x", name: "12 Rue de Rivoli", kind: .address, coordinate: Coordinate(latitude: 48.8557, longitude: 2.3601))
        let other = Place(id: "2.36;48.86", name: "120 Rue de Rivoli (Paris)", kind: .address, coordinate: Coordinate(latitude: 48.8600, longitude: 2.3400))
        let results = PlaceSearch.merge(query: "12 rue de rivoli", transit: [other, navitia], nearby: [maps], around: me)
        XCTAssertEqual(results.places.first?.id, navitia.id)
        XCTAssertEqual(results.places.filter { $0.name.hasPrefix("12 Rue") }.count, 1, "la même adresse une seule fois")
    }

    // MARK: Enseignes et catégories : les plus proches d'abord

    /// « Centre commercial » : Plans trouve des lieux dont le nom ne le dit pas ; le plus proche d'abord, même s'il
    /// existe des arrêts qui s'appellent « Centre Commercial ».
    func testACategoryGivesTheNearestFirst() {
        let far = poi("Westfield Les 4 Temps", 48.8918, 2.2380)
        let near = poi("Westfield Forum des Halles", 48.8622, 2.3466)
        let middle = poi("Beaugrenelle", 48.8487, 2.2828)
        let busStop = stop("Centre Commercial", 48.7000, 2.1000)
        let results = PlaceSearch.merge(query: "centre commercial", transit: [busStop], nearby: [far, middle, near], around: me)
        XCTAssertEqual(results.section(.nearest)?.places.map(\.name), ["Westfield Forum des Halles", "Beaugrenelle", "Westfield Les 4 Temps"])
        XCTAssertEqual(results.sections.first?.group, .nearest)
        XCTAssertEqual(results.section(.others)?.places, [busStop], "l'arrêt après les lieux")

        // Autour d'un autre lieu (là où l'on veut aller) : La Défense.
        let defense = Coordinate(latitude: 48.8919, longitude: 2.2384)
        let there = PlaceSearch.merge(query: "centre commercial", transit: [], nearby: [far, middle, near], around: defense)
        XCTAssertEqual(there.places.first?.name, "Westfield Les 4 Temps")

        // Ce que Plans comprend sans que les noms le disent (« fringues ») : pareil.
        let shops = PlaceSearch.merge(query: "fringues", transit: [], nearby: [far, middle, near], around: me)
        XCTAssertEqual(shops.section(.nearest)?.places.first?.name, "Westfield Forum des Halles")
    }

    /// Une enseigne : toutes ses boutiques, de la plus proche à la plus loin.
    func testABrandGivesTheNearestFirst() {
        let a = poi("Monoprix", 48.8700, 2.3500)
        let b = poi("Monoprix", 48.8540, 2.3500)
        let c = poi("Monoprix Gare Routière", 48.8600, 2.3500)
        let results = PlaceSearch.merge(query: "monoprix", transit: [], nearby: [a, b, c], around: me)
        XCTAssertEqual(results.section(.nearest)?.places, [b, c, a])
        XCTAssertNil(results.section(.nearest)?.near)
        // Sans position : pas de « plus proches », l'ordre de pertinence.
        let nowhere = PlaceSearch.merge(query: "monoprix", transit: [], nearby: [a, b, c], around: nil)
        XCTAssertEqual(nowhere.sections.map(\.group), [.results])
    }

    /// « monoprix bastille » : les Monoprix près de Bastille d'abord, pas près de vous.
    func testABrandNearAPlaceNamedInTheSearch() {
        let bastille = stop("Bastille", 48.8532, 2.3692)
        let nearBastille = poi("Monoprix", 48.8540, 2.3720)
        let nearMe = poi("Monoprix", 48.8531, 2.3500)
        let farther = poi("Monoprix", 48.8450, 2.3900)
        let results = PlaceSearch.merge(query: "monoprix bastille", transit: [bastille], nearby: [nearMe, farther, nearBastille], around: me)
        let nearest = results.section(.nearest)
        XCTAssertEqual(nearest?.near, bastille)
        XCTAssertEqual(nearest?.places, [nearBastille, nearMe, farther])

        let pharmacies = PlaceSearch.merge(query: "pharmacie bastille", transit: [bastille],
                                           nearby: [poi("Pharmacie du Pont", 48.8531, 2.3500, label: "Pharmacie"), poi("Grande Pharmacie", 48.8535, 2.3700, label: "Pharmacie")], around: me)
        XCTAssertEqual(pharmacies.section(.nearest)?.near, bastille)
        XCTAssertEqual(pharmacies.section(.nearest)?.places.first?.name, "Grande Pharmacie")
    }

    /// « parc des princes » commence par une catégorie, mais un lieu porte ce nom : lui d'abord.
    func testACategoryWordInAPreciseName() {
        let stadium = poi("Parc des Princes", 48.8414, 2.2530)
        let park = poi("Parc Monceau", 48.8797, 2.3091)
        let other = poi("Parc de Bercy", 48.8358, 2.3826)
        let results = PlaceSearch.merge(query: "parc des princes", transit: [], nearby: [park, other, stadium], around: me)
        XCTAssertEqual(results.places.first, stadium)
        XCTAssertFalse(results.places.contains(park))

        // Un nom qui contient tous les mots, sans être tout le nom (« Musée Fleurien de la Gravure ») : lui, pas les musées
        // du coin, ni « près de » un arrêt qui a seulement l'un des mots.
        let museum = primPOI("Musée Fleurien de la Gravure (Ville-Basse)", 48.8800, 2.1000)
        let hospitalStop = stop("Pont des Arts - Hôpital Fleurien", 48.8400, 2.2700)
        let others = [poi("Musée du Quai", 48.8600, 2.2970, category: "MKPOICategoryMuseum"),
                      poi("Petit Musée", 48.8660, 2.3130, category: "MKPOICategoryMuseum"),
                      poi("Grand Musée", 48.8610, 2.3360, category: "MKPOICategoryMuseum")]
        let precise = PlaceSearch.merge(query: "musee fleurien", transit: [hospitalStop, museum], nearby: others, around: me)
        XCTAssertEqual(precise.places, [museum])
        XCTAssertNil(precise.section(.nearest))
    }

    // MARK: Rien d'exact, lieux déjà choisis

    func testOnlyApproximateResultsAreSaidSo() {
        let results = PlaceSearch.merge(query: "kart arena", transit: [primPOI("Kartino Fleuri (Ville-Haute)", 48.83, 2.25)], nearby: [], around: me)
        XCTAssertEqual(results.sections.map(\.group), [.approximate])
        XCTAssertTrue(PlaceSearch.merge(query: "kart arena", transit: [stop("Mairie", 48.85, 2.35)], nearby: [], around: me).isEmpty)
    }

    /// Plans comprend ce que les noms ne disent pas (un sigle, un surnom) : son lieu plutôt que « aucun résultat ».
    func testWhatOnlyMapsUnderstoodIsStillShown() {
        let airport = poi("Aéroport du Plateau", 48.7000, 2.1000, label: "Aéroport", category: "MKPOICategoryAirport")
        let results = PlaceSearch.merge(query: "apl", transit: [stop("Mairie", 48.85, 2.35)], nearby: [airport], around: me)
        XCTAssertEqual(results.sections.map(\.group), [.approximate])
        XCTAssertEqual(results.places, [airport])
    }

    /// Un lieu déjà choisi (récent, favori) qui répond à la recherche : dans les résultats, même si ni PRIM ni Plans ne
    /// l'ont renvoyé ; devant un autre aussi pertinent.
    func testSavedPlacesAreFoundToo() {
        let atelier = Place(id: "2.30;48.80", name: "Atelier Grenadine", label: "3 Rue du Marché, Bourg-Neuf", kind: .address,
                            coordinate: Coordinate(latitude: 48.80, longitude: 2.30))
        XCTAssertEqual(PlaceSearch.merge(query: "atelier gren", transit: [], nearby: [], around: me, saved: [atelier]).places, [atelier])
        XCTAssertTrue(PlaceSearch.merge(query: "kartarena", transit: [], nearby: [], around: me, saved: [atelier]).isEmpty)
    }

    // MARK: Mots mis en valeur

    func testMatchedWordsAreHighlighted() {
        XCTAssertEqual(PlaceSearch.highlights(in: "Kartarena", query: "kart arena val fleuri"), [.init("Kartarena", matched: true)])
        XCTAssertEqual(PlaceSearch.highlights(in: "Parking relais Val Fleuri", query: "kart arena val fleuri"),
                       [.init("Parking relais ", matched: false), .init("Val", matched: true), .init(" ", matched: false), .init("Fleuri", matched: true)])
        XCTAssertEqual(PlaceSearch.highlights(in: "Gare de Lyon", query: "gare de ly"),
                       [.init("Gare", matched: true), .init(" de ", matched: false), .init("Lyon", matched: true)])
        XCTAssertEqual(PlaceSearch.highlights(in: "Gare de l'Est", query: "gare de l"),
                       [.init("Gare", matched: true), .init(" de ", matched: false), .init("l", matched: true), .init("'Est", matched: false)])
    }

    func testTheFirstWordDecidesWhetherToSearchFarther() {
        XCTAssertTrue(PlaceSearch.nameMatches("Kartarena", query: "kart arena val fleuri"))
        XCTAssertFalse(PlaceSearch.nameMatches("Parking relais Val Fleuri", query: "kart arena val fleuri"))
    }

    // MARK: Mots

    func testWords() {
        XCTAssertEqual(PlaceRanking.words("Val d’Ornelle – Œuvre & Cie"), ["val", "d", "ornelle", "oeuvre", "et", "cie"])
        XCTAssertEqual(PlaceRanking.words("St-Germain-des-Prés, Bd Raspail"), ["saint", "germain", "des", "pres", "boulevard", "raspail"])
        XCTAssertEqual(PlaceRanking.wordScore("kart", "karting", typing: false), 0.4, "un mot fini n'est pas le début d'un autre")
        XCTAssertEqual(PlaceRanking.wordScore("kart", "karting", typing: true), 0.9)
        XCTAssertEqual(PlaceRanking.wordScore("parcs", "parc", typing: false), 0.85)
        XCTAssertEqual(PlaceRanking.wordScore("12", "120", typing: false), 0)
        XCTAssertEqual(PlaceRanking.wordScore("12", "12bis", typing: false), 0.85)
        XCTAssertEqual(PlaceRanking.editDistance("monporix", "monoprix", limit: 2), 1)
        XCTAssertEqual(PlaceRanking.editDistance("lyon", "paris", limit: 1), 2)
        XCTAssertEqual(PlaceRanking.match(["kart", "arena"], ["kartarena"], lastIsTyping: true).query, [1, 1])
        XCTAssertEqual(PlaceRanking.match(["kartarena"], ["kart", "arena"], lastIsTyping: true).name, [1, 1])
    }

    // MARK: Le reste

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
