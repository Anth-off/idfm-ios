@_spi(Experimental) import MapboxMaps
import CoreLocation
import LigneCore
import QuartzCore
import SwiftUI
import UIKit

/// Le guidage sur la carte en relief (Mapbox), comme l'onglet Carte : la lumière du moment (jour, aube, crépuscule,
/// nuit), les immeubles, façades et arbres en 3D, le temps qu'il fait, et votre rame en 3D aux couleurs de sa ligne,
/// qui glisse sur sa ligne.
///
/// Pendant le trajet, la caméra regarde la rame de côté, inclinée, en 3D : la rame avance vers la droite de l'écran,
/// la ville en relief derrière elle. À l'approche de l'arrêt où descendre, elle se redresse lentement en vue du
/// dessus et se rapproche de la rame qui arrive, sous « Descendez ici ». À pied, sur le quai et en correspondance, la
/// carte reste à plat : il faut y lire son chemin.
struct GuidanceMapboxMap: UIViewRepresentable {
    let journey: Journey
    let livePosition: LigneCore.Coordinate?
    let isEstimated: Bool
    let showsUserLocation: Bool
    /// Le cap de l'iPhone (boussole, degrés depuis le nord) : le point de position montre où l'on regarde.
    var heading: Double? = nil
    let quay: (coordinate: LigneCore.Coordinate, label: String, line: LineInfo?)?
    /// Le quai animé (dalle, rame qui entre, portes), quand on y attend la rame.
    var platform: GuidanceSession.PlatformScene? = nil
    var clock: TripClock = .live
    /// À bord : la rame, aux couleurs de sa ligne, et son état (à quai, au départ…).
    var vehicle: (line: LineInfo, state: StopState)? = nil
    /// Le tracé de la section en cours : la rame y glisse, dans son sens de marche.
    var vehiclePath: [LigneCore.Coordinate] = []
    /// La vue à bord (relief, puis vue du dessus à l'approche de l'arrêt où descendre) ; nil : la carte à plat.
    var ride: RideMapPolicy.View? = nil
    /// L'arrêt où descendre, à bord.
    var alighting: StopTime? = nil
    /// Ce que la caméra suit à plat, et la partie de l'écran que les panneaux laissent voir.
    var follow = MapFollow()
    var options = LiveMapOptions(relief: true, light: .automatic, weather: true)
    var weather: MapWeather? = nil
    /// L'écran est affiché et l'app au premier plan : sinon, plus d'animation.
    var active = true
    /// Un geste sur la carte (glisser, pincer, tourner) : le suivi s'arrête.
    var onUserGesture: () -> Void = {}
    /// Chaque mouvement de la carte pendant que le suivi est coupé : il reprend seul quelques secondes après le dernier.
    var onUserMove: () -> Void = {}

    private var input: GuidanceMapboxCoordinator.Input {
        GuidanceMapboxCoordinator.Input(journey: journey, position: livePosition, isEstimated: isEstimated,
                                        showsUser: showsUserLocation, heading: heading, quay: quay, platform: platform, clock: clock,
                                        vehicle: vehicle, path: vehiclePath, ride: ride, alighting: alighting,
                                        follow: follow, options: options, weather: weather, active: active)
    }

    func makeCoordinator() -> GuidanceMapboxCoordinator {
        GuidanceMapboxCoordinator()
    }

    func makeUIView(context: Context) -> MapView {
        MapboxConfig.prepare()
        let coordinator = context.coordinator
        coordinator.onUserGesture = onUserGesture
        coordinator.onUserMove = onUserMove
        let input = input
        let camera = coordinator.prepare(for: input)
        let initOptions = MapInitOptions(mapStyle: coordinator.mapStyle, cameraOptions: camera)
        // Une taille de départ plausible : la caméra posée avant la mise en page garde ainsi son échelle.
        let mapView = MapView(frame: CGRect(x: 0, y: 0, width: 390, height: 844), mapInitOptions: initOptions)
        coordinator.attach(mapView)
        coordinator.update(input)
        return mapView
    }

    func updateUIView(_ mapView: MapView, context: Context) {
        let coordinator = context.coordinator
        coordinator.onUserGesture = onUserGesture
        coordinator.onUserMove = onUserMove
        coordinator.update(input)
    }

    static func dismantleUIView(_ mapView: MapView, coordinator: GuidanceMapboxCoordinator) {
        coordinator.detach()
    }
}

/// La carte du guidage : le trajet (lignes, marche, arrêts), la rame en 3D qui glisse sur sa ligne, la caméra qui la
/// suit et change de vue en douceur, les repères (quai, arrivée, « Descendez ici »), l'ambiance et les gestes.
@MainActor
final class GuidanceMapboxCoordinator: NSObject {
    struct Input {
        var journey: Journey
        var position: LigneCore.Coordinate?
        var isEstimated: Bool
        var showsUser: Bool
        var heading: Double?
        var quay: (coordinate: LigneCore.Coordinate, label: String, line: LineInfo?)?
        var platform: GuidanceSession.PlatformScene?
        var clock: TripClock
        var vehicle: (line: LineInfo, state: StopState)?
        var path: [LigneCore.Coordinate]
        var ride: RideMapPolicy.View?
        var alighting: StopTime?
        var follow: MapFollow
        var options: LiveMapOptions
        var weather: MapWeather?
        var active: Bool
    }

    /// Une prise de vue : la caméra, et les marges qui placent son centre dans la partie visible de l'écran.
    private struct Shot {
        var center: CLLocationCoordinate2D
        var zoom: Double
        var bearing: Double
        var pitch: Double
        var padding: UIEdgeInsets

        var camera: CameraOptions {
            CameraOptions(center: center, padding: padding, zoom: CGFloat(zoom), bearing: bearing, pitch: CGFloat(pitch))
        }

        /// De `a` à `b` (`t` de 0 à 1) ; le cap tourne par le plus court chemin.
        static func blend(_ a: Shot, _ b: Shot, _ t: Double) -> Shot {
            func mix(_ x: Double, _ y: Double) -> Double { x + (y - x) * t }
            func inset(_ x: CGFloat, _ y: CGFloat) -> CGFloat { CGFloat(mix(Double(x), Double(y))) }
            return Shot(center: CLLocationCoordinate2D(latitude: mix(a.center.latitude, b.center.latitude),
                                                       longitude: mix(a.center.longitude, b.center.longitude)),
                        zoom: mix(a.zoom, b.zoom),
                        bearing: RideMapPolicy.normalized(a.bearing + RideMapPolicy.shortestTurn(from: a.bearing, to: b.bearing) * t),
                        pitch: mix(a.pitch, b.pitch),
                        padding: UIEdgeInsets(top: inset(a.padding.top, b.padding.top), left: inset(a.padding.left, b.padding.left),
                                              bottom: inset(a.padding.bottom, b.padding.bottom),
                                              right: inset(a.padding.right, b.padding.right)))
        }
    }

    private static let routeSource = "guidage-trajet"
    private static let stopSource = "guidage-arrets"
    private static let vehicleSource = "guidage-rame"
    private static let bounds = CoordinateBounds(southwest: CLLocationCoordinate2D(latitude: 47.9, longitude: 1.2),
                                                 northeast: CLLocationCoordinate2D(latitude: 49.45, longitude: 3.8))
    /// Le zoom à plat (à pied, sur le quai), tant qu'on ne l'a pas changé.
    private static let flatStartZoom = 15.8
    /// En 3D de côté, la rame se tient un peu sous le milieu de la partie visible (la ville en relief au-dessus)...
    private static let reliefLift: CGFloat = 0.16
    /// ... et un peu à gauche : on voit la voie devant elle (elle avance vers la droite).
    private static let sideAhead: CGFloat = 0.2
    /// Le temps (s) pour que la caméra de côté fasse les deux tiers d'un virage de la voie : elle tourne sans à-coup.
    private static let sideTurnTime: TimeInterval = 3

    private enum LayerID {
        static let routeHalo = "guidage-trajet-halo"
        static let route = "guidage-trajet-ligne"
        static let walk = "guidage-trajet-marche"
        static let stops = "guidage-arrets"
        static let stopNames = "guidage-arrets-noms"
        static let vehicleHalo = "guidage-rame-halo"
        static let bodies = "guidage-rame-caisse"
        static let liveries = "guidage-rame-livree"
        static let vehicleBadge = "guidage-rame-pastille"
    }

    private weak var mapView: MapView?
    var onUserGesture: (() -> Void)?
    var onUserMove: (() -> Void)?
    /// Change à chaque mouvement de la carte : le quai animé suit le zoom et la rotation.
    let cameraTick = MapCameraTick()

    private var input: Input?
    private var options = LiveMapOptions(relief: true, light: .automatic, weather: true)
    private var weather: MapWeather?
    private var ambiance: MapAmbiance = .day
    private var styleReady = false
    private var fogShown = false
    private var lastAmbianceCheck = Date.distantPast
    private var routeSignature = ""
    /// Les modèles 3D déjà donnés à la carte.
    private var models = Set<String>()
    /// Les pastilles de ligne déjà données à la carte.
    private var badgeImages = Set<String>()
    private var cancelables = Set<AnyCancelable>()
    private var displayLink: CADisplayLink?
    private var lastTick: CFTimeInterval = 0
    private var ornamentMargin: CGFloat = -1

    // La rame : elle glisse sur sa ligne vers la dernière position donnée par le guidage (5 fois par seconde).
    private var track: (path: [LigneCore.Coordinate], cumulative: [Double])?
    private var targetPosition: LigneCore.Coordinate?
    private var targetAlong: Double?
    private var shownAlong: Double?
    private var shownPosition: LigneCore.Coordinate?
    private var shownHeading: Double?
    private var vehicleShown = false

    // La caméra.
    /// La vue appliquée : relief, vue du dessus, ou à plat (nil).
    private var mode: RideMapPolicy.View?
    private var riding = false
    /// Le passage d'une vue à l'autre, en cours.
    private var transition: (from: Shot, start: CFTimeInterval, duration: TimeInterval)?
    private var cameraBearing: Double?
    private var approachBearing: Double = 0
    private var approachZoom: Double?
    private var flatZoom = GuidanceMapboxCoordinator.flatStartZoom
    private var flatBearing: Double = 0
    private var following = true
    private var followToken = 0
    private var gestures = Set<GestureType>()
    /// Le dernier début ou la dernière fin de geste : un geste dont Mapbox n'annonce jamais la fin ne fige pas la carte.
    private var lastGestureEvent: CFTimeInterval = 0
    private var cameraAnimations = 0
    private var lastCameraAnimation: CFTimeInterval = 0
    /// Le premier cadrage est fait (les suivants glissent).
    private var placed = false

    // Les repères posés sur la carte.
    private var quayMarker: HostedAnnotation?
    private var quayKey: String?
    private var destinationMarker: HostedAnnotation?
    private var destinationKey: String?
    private var alightMarker: HostedAnnotation?
    private var alightKey: String?
    private var puckMarker: HostedAnnotation?
    private var puckKey: String?
    private var platformMarker: HostedAnnotation?
    private var platformKey: String?

    private var reduceMotion: Bool { UIAccessibility.isReduceMotionEnabled }

    /// Le style Mapbox Standard : lumière du moment, relief ou non, sans les commerces (les gares restent).
    var mapStyle: MapStyle {
        let relief = options.relief && !Effects.shared.reduced
        return .standard(lightPreset: StandardLightPreset(rawValue: ambiance.rawValue),
                         showPointOfInterestLabels: false,
                         showTransitLabels: true,
                         show3dObjects: relief,
                         show3dBuildings: relief,
                         show3dFacades: relief,
                         show3dTrees: relief)
    }

    // MARK: Mise en place

    /// Avant la carte : l'ambiance (pour le style de départ) et la caméra de départ, déjà à la bonne vue.
    func prepare(for input: Input) -> CameraOptions {
        options = input.options
        weather = input.weather
        let center = (input.position ?? input.follow.target)?.cl ?? input.path.first?.cl ?? LiveMapCanvas.paris
        ambiance = Self.ambiance(for: options.light, at: center)
        var bearing = 0.0
        if input.vehicle != nil, let position = input.position,
           let direction = PolylineMath.direction(at: position, on: input.path) {
            bearing = direction.from.bearing(to: direction.to)
        }
        switch input.ride {
        case .relief?:
            return CameraOptions(center: center, zoom: CGFloat(RideMapPolicy.reliefZoom(for: input.vehicle?.line.mode ?? .bus)),
                                 bearing: RideMapPolicy.sideBearing(heading: bearing), pitch: CGFloat(RideMapPolicy.reliefPitch))
        case .approach?:
            return CameraOptions(center: center, zoom: 16.5, bearing: RideMapPolicy.sideBearing(heading: bearing), pitch: 0)
        case nil:
            return CameraOptions(center: center, zoom: CGFloat(Self.flatStartZoom), bearing: 0, pitch: 0)
        }
    }

    func attach(_ mapView: MapView) {
        self.mapView = mapView
        let map: MapboxMap = mapView.mapboxMap
        // Le logo et les mentions de Mapbox en bas à gauche, au-dessus du panneau ; ni échelle ni boussole (la carte
        // tourne avec la rame : « Recentrer » la remet en place).
        mapView.ornaments.options.scaleBar.visibility = .hidden
        mapView.ornaments.options.compass.visibility = .hidden
        mapView.ornaments.options.logo.position = .bottomLeading
        mapView.ornaments.options.attributionButton.position = .bottomLeading
        mapView.gestures.delegate = self
        mapView.gestures.options.pitchEnabled = true
        try? map.setCameraBounds(with: CameraBoundsOptions(bounds: Self.bounds, maxZoom: 19.5, minZoom: 8.5,
                                                           maxPitch: 70, minPitch: 0))
        map.onStyleLoaded.observe { [weak self] _ in
            self?.styleLoaded()
        }.store(in: &cancelables)
        map.onCameraChanged.observe { [weak self] _ in
            self?.cameraChanged()
        }.store(in: &cancelables)
    }

    func detach() {
        stopTicking()
        cancelables.removeAll()
        for marker in [quayMarker, destinationMarker, alightMarker, puckMarker, platformMarker] {
            marker?.remove()
        }
        quayMarker = nil
        destinationMarker = nil
        alightMarker = nil
        puckMarker = nil
        platformMarker = nil
    }

    /// Le style est prêt : les sources et les couches du trajet et de la rame.
    private func styleLoaded() {
        guard let map = mapView?.mapboxMap else { return }
        models.removeAll()
        badgeImages.removeAll()
        for id in [Self.routeSource, Self.stopSource, Self.vehicleSource] where !map.sourceExists(withId: id) {
            var source = GeoJSONSource(id: id)
            source.data = .featureCollection(FeatureCollection(features: []))
            try? map.addSource(source)
        }
        addLayers(map)
        styleReady = true
        routeSignature = ""
        vehicleShown = false
        applyAmbiance(force: true)
        applyWeather()
        if let input { update(input) }
        renderVehicle()
    }

    private func addLayers(_ map: MapboxMap) {
        let dark = ambiance.isDark

        // Le trajet, posé sur la route : sous les immeubles en relief (slot « middle »), mais encore visible, estompé,
        // là où ils le cachent.
        var halo = LineLayer(id: LayerID.routeHalo, source: Self.routeSource)
        halo.slot = .middle
        halo.filter = Exp(.eq) { Exp(.get) { "marche" }; 0 }
        halo.lineColor = .expression(Exp(.get) { "couleur" })
        halo.lineWidth = .expression(Exp(.interpolate) { Exp(.linear); Exp(.zoom); 12; 8; 16; 16; 18; 24 })
        halo.lineOpacity = .constant(0.24)
        halo.lineCap = .constant(.round)
        halo.lineJoin = .constant(.round)
        halo.lineEmissiveStrength = .constant(1)
        halo.lineOcclusionOpacity = .constant(0.2)

        var line = LineLayer(id: LayerID.route, source: Self.routeSource)
        line.slot = .middle
        line.filter = Exp(.eq) { Exp(.get) { "marche" }; 0 }
        line.lineColor = .expression(Exp(.get) { "couleur" })
        line.lineWidth = .expression(Exp(.interpolate) { Exp(.linear); Exp(.zoom); 12; 3.5; 16; 6.5; 18; 10 })
        line.lineCap = .constant(.round)
        line.lineJoin = .constant(.round)
        line.lineEmissiveStrength = .constant(1)
        line.lineOcclusionOpacity = .constant(0.5)

        // La marche : de gros points bleus, comme le point de position. Gris et fins, on ne les voyait pas à côté du
        // tracé de la ligne, alors que c'est le chemin à suivre maintenant.
        var walk = LineLayer(id: LayerID.walk, source: Self.routeSource)
        walk.slot = .middle
        walk.filter = Exp(.eq) { Exp(.get) { "marche" }; 1 }
        walk.lineColor = .constant(StyleColor(Self.walkColor(dark: dark)))
        walk.lineWidth = .expression(Exp(.interpolate) { Exp(.linear); Exp(.zoom); 12; 4; 16; 7; 18; 10 })
        walk.lineCap = .constant(.round)
        walk.lineJoin = .constant(.round)
        walk.lineDasharray = .constant([0, 2])
        walk.lineEmissiveStrength = .constant(1)
        walk.lineOcclusionOpacity = .constant(0.5)

        // Les arrêts, à plat sur la carte, toujours visibles ; le premier et le dernier de chaque ligne, plus gros et
        // nommés.
        var stops = CircleLayer(id: LayerID.stops, source: Self.stopSource)
        stops.circleRadius = .expression(Exp(.get) { "rayon" })
        stops.circleColor = .constant(StyleColor(UIColor.white))
        stops.circleStrokeColor = .expression(Exp(.get) { "couleur" })
        stops.circleStrokeWidth = .expression(Exp(.get) { "trait" })
        stops.circleSortKey = .expression(Exp(.get) { "ordre" })
        stops.circlePitchAlignment = .constant(.map)
        stops.circleEmissiveStrength = .constant(1)

        var names = SymbolLayer(id: LayerID.stopNames, source: Self.stopSource)
        names.filter = Exp(.has) { "nom" }
        names.textField = .expression(Exp(.get) { "nom" })
        names.textFont = .constant(["DIN Pro Medium", "Arial Unicode MS Regular"])
        names.textSize = .constant(12.5)
        names.textColor = .constant(StyleColor(Self.nameColor(dark: dark)))
        names.textHaloColor = .constant(StyleColor(Self.nameHalo(dark: dark)))
        names.textHaloWidth = .constant(1.6)
        names.textAnchor = .constant(.top)
        names.textOffset = .constant([0, 0.9])
        names.textEmissiveStrength = .constant(1)
        names.textOcclusionOpacity = .constant(1)

        // La rame : un halo au sol à la couleur de sa ligne, la caisse et la livrée en 3D.
        var vehicleHalo = CircleLayer(id: LayerID.vehicleHalo, source: Self.vehicleSource)
        vehicleHalo.slot = .middle
        vehicleHalo.circleRadius = .expression(Exp(.get) { "halo" })
        vehicleHalo.circleColor = .expression(Exp(.get) { "couleur" })
        vehicleHalo.circleOpacity = .constant(0.25)
        vehicleHalo.circleStrokeColor = .constant(StyleColor(UIColor.white))
        vehicleHalo.circleStrokeWidth = .constant(2)
        vehicleHalo.circleStrokeOpacity = .constant(0.85)
        vehicleHalo.circlePitchAlignment = .constant(.map)
        vehicleHalo.circleEmissiveStrength = .constant(1)

        var bodies = ModelLayer(id: LayerID.bodies, source: Self.vehicleSource)
        bodies.modelId = .expression(Exp(.get) { "modele" })
        bodies.modelType = .constant(.common3d)
        bodies.modelRotation = .expression(Exp(.get) { "rot" })
        bodies.modelScale = .expression(Exp(.get) { "echelle" })
        bodies.modelCastShadows = .constant(true)
        bodies.modelReceiveShadows = .constant(true)
        bodies.modelEmissiveStrength = .constant(dark ? 0.12 : 0)

        var liveries = ModelLayer(id: LayerID.liveries, source: Self.vehicleSource)
        liveries.modelId = .expression(Exp(.get) { "livree" })
        liveries.modelType = .constant(.common3d)
        liveries.modelRotation = .expression(Exp(.get) { "rot" })
        liveries.modelScale = .expression(Exp(.get) { "echelle" })
        liveries.modelColor = .expression(Exp(.get) { "couleur" })
        liveries.modelColorMixIntensity = .constant(1)
        liveries.modelCastShadows = .constant(true)
        liveries.modelReceiveShadows = .constant(true)
        liveries.modelEmissiveStrength = .constant(dark ? 0.45 : 0)

        // La pastille de la ligne flotte au-dessus de la rame, visible même quand des arbres ou des immeubles la
        // cachent (comme le véhicule choisi de l'onglet Carte).
        var badge = SymbolLayer(id: LayerID.vehicleBadge, source: Self.vehicleSource)
        badge.filter = Exp(.has) { "pastille" }
        badge.iconImage = .expression(Exp(.get) { "pastille" })
        badge.iconAnchor = .constant(.bottom)
        badge.iconOffset = .constant([0, -18])
        badge.iconAllowOverlap = .constant(true)
        badge.iconIgnorePlacement = .constant(true)
        badge.iconEmissiveStrength = .constant(1)
        badge.iconOcclusionOpacity = .constant(1)

        let layers: [Layer] = [halo, line, walk, vehicleHalo, bodies, liveries, stops, names, badge]
        for layer in layers where !map.layerExists(withId: layer.id) {
            try? map.addLayer(layer)
        }
    }

    // MARK: Mises à jour

    func update(_ new: Input) {
        let old = input
        input = new
        if new.options != options {
            let restyle = new.options.relief != options.relief || new.options.light != options.light
            options = new.options
            if restyle { applyAmbiance(force: true) }
            applyWeather()
        }
        if new.weather != weather {
            weather = new.weather
            applyWeather()
        }
        updateOrnaments(new.follow.visible)
        updateTrack(new.path)
        setTarget(new.position, riding: new.vehicle != nil)
        if styleReady, let map = mapView?.mapboxMap {
            updateRoute(new.journey, map: map)
        }
        updateMarkers(new)
        updateFollow(new, old: old)
        if needsTicking {
            startTicking()
        } else if !new.active {
            stopTicking()
        }
    }

    /// Les lignes du trajet et ses arrêts : redonnés à la carte seulement quand le trajet change de forme (pas à
    /// chaque retard).
    private func updateRoute(_ journey: Journey, map: MapboxMap) {
        let legs = journey.legs.filter { $0.path.count >= 2 }
        let transit = journey.legs.filter { $0.kind == .transit }
        let signature = legs.map { "\($0.id):\($0.path.count):\($0.line?.colorHex ?? "-")" }.joined(separator: "|")
            + "#" + transit.map { "\($0.id):\($0.stops.count)" }.joined(separator: "|")
        guard signature != routeSignature else { return }
        routeSignature = signature

        var lines: [Feature] = []
        for leg in legs {
            var feature = Feature(geometry: LineString(leg.path.map(\.cl)))
            feature.properties = [
                "couleur": .string(Self.css(leg.line?.colorHex)),
                "marche": .number(leg.line == nil ? 1 : 0),
            ]
            lines.append(feature)
        }
        map.updateGeoJSONSource(withId: Self.routeSource, geoJSON: .featureCollection(FeatureCollection(features: lines)))

        var stops: [Feature] = []
        for leg in transit {
            let color = Self.css(leg.line?.colorHex)
            for (index, stop) in leg.stops.enumerated() {
                guard let coordinate = stop.coordinate else { continue }
                let isKey = index == 0 || index == leg.stops.count - 1
                var properties: JSONObject = [
                    "couleur": .string(color),
                    "rayon": .number(isKey ? 6.5 : 4),
                    "trait": .number(isKey ? 3.5 : 2.5),
                    "ordre": .number(isKey ? 1 : 0),
                ]
                if isKey { properties["nom"] = .string(LigneFormat.shortName(stop.name)) }
                var feature = Feature(geometry: Point(coordinate.cl))
                feature.properties = properties
                stops.append(feature)
            }
        }
        map.updateGeoJSONSource(withId: Self.stopSource, geoJSON: .featureCollection(FeatureCollection(features: stops)))
    }

    /// Le logo et les mentions de Mapbox restent visibles, juste au-dessus du panneau du bas.
    private func updateOrnaments(_ visible: CGRect) {
        guard let mapView, visible.height > 40 else { return }
        let rect = mapView.convert(visible, from: nil)
        let margin = max(4, mapView.bounds.maxY - mapView.safeAreaInsets.bottom - rect.maxY + 6)
        guard abs(margin - ornamentMargin) > 0.5 else { return }
        ornamentMargin = margin
        mapView.ornaments.options.logo.margins = CGPoint(x: 10, y: margin)
        mapView.ornaments.options.attributionButton.margins = CGPoint(x: 96, y: margin - 2)
    }

    // MARK: La rame

    private func updateTrack(_ path: [LigneCore.Coordinate]) {
        guard path.count >= 2 else {
            track = nil
            return
        }
        if let track, track.path.count == path.count, track.path.first == path.first, track.path.last == path.last { return }
        track = (path, PolylineMath.cumulative(path))
        shownAlong = nil
        targetPosition = nil
    }

    /// La position donnée par le guidage, ramenée sur la ligne quand elle en est proche.
    private func setTarget(_ position: LigneCore.Coordinate?, riding: Bool) {
        guard riding else {
            targetPosition = nil
            targetAlong = nil
            shownPosition = nil
            shownAlong = nil
            shownHeading = nil
            return
        }
        guard position != targetPosition else { return }
        targetPosition = position
        guard let position, let track else {
            targetAlong = nil
            return
        }
        let along = PolylineMath.project(position, onto: track.path, cumulative: track.cumulative)
        if let snapped = PolylineMath.point(on: track.path, cumulative: track.cumulative, at: along),
           snapped.distance(to: position) <= 80 {
            targetAlong = along
        } else {
            targetAlong = nil
        }
    }

    /// Un pas de l'animation : la rame avance en douceur vers sa dernière position connue, le long de sa ligne (elle
    /// prend les courbes), et se tourne dans son sens de marche.
    private func advanceVehicle(dt: Double) {
        guard let target = targetPosition else { return }
        let k = 1 - exp(-dt / 0.45)
        if let track, let targetAlong {
            let along: Double
            if let shown = shownAlong, abs(targetAlong - shown) < 600 {
                along = shown + (targetAlong - shown) * k
            } else {
                along = targetAlong
            }
            shownAlong = along
            shownPosition = PolylineMath.point(on: track.path, cumulative: track.cumulative, at: along) ?? target
            if let a = PolylineMath.point(on: track.path, cumulative: track.cumulative, at: max(0, along - 12)),
               let b = PolylineMath.point(on: track.path, cumulative: track.cumulative, at: along + 12),
               a.distance(to: b) > 3 {
                turn(toward: a.bearing(to: b), dt: dt)
            }
        } else {
            shownAlong = nil
            guard let shown = shownPosition, shown.distance(to: target) < 600 else {
                shownPosition = target
                return
            }
            let next = LigneCore.Coordinate(latitude: shown.latitude + (target.latitude - shown.latitude) * k,
                                            longitude: shown.longitude + (target.longitude - shown.longitude) * k)
            if shown.distance(to: next) > 0.05 { turn(toward: shown.bearing(to: next), dt: dt) }
            shownPosition = next
        }
    }

    private func turn(toward heading: Double, dt: Double) {
        guard let current = shownHeading else {
            shownHeading = heading
            return
        }
        shownHeading = RideMapPolicy.smoothedBearing(current: current, target: heading, elapsed: dt, timeConstant: 0.35)
    }

    /// La rame en 3D (caisse, livrée aux couleurs de la ligne) à sa position du moment ; rien hors d'une rame.
    private func renderVehicle() {
        guard styleReady, let map = mapView?.mapboxMap else { return }
        guard let vehicle = input?.vehicle, let position = shownPosition else {
            if vehicleShown {
                map.updateGeoJSONSource(withId: Self.vehicleSource, geoJSON: .featureCollection(FeatureCollection(features: [])))
                vehicleShown = false
            }
            return
        }
        let model = LiveVehicleModel.of(mode: vehicle.line.mode, code: vehicle.line.code)
        ensureModel(model, map: map)
        let zoom = Double(map.cameraState.zoom)
        let scale = LiveMapPolicy.modelScale(zoom: zoom, length: model.length, latitude: position.latitude)
        let length = model.length * scale
        // Le halo marque la rame sans couvrir le quartier.
        let halo = max(18, min(34, length / LiveMapPolicy.metersPerPoint(zoom: zoom, latitude: position.latitude) * 0.3 + 10))
        let heading = shownHeading ?? 0
        var feature = Feature(geometry: Point(position.cl))
        var properties: JSONObject = [
            "modele": .string(ambiance.isDark ? model.name + "-nuit" : model.name),
            "livree": .string(model.name + "-livree"),
            "couleur": .string(Self.css(vehicle.line.colorHex)),
            "rot": .array([.number(0), .number(0), .number(heading)]),
            "echelle": .array([.number(scale), .number(scale), .number(scale)]),
            "halo": .number(halo),
        ]
        // Sa pastille, sauf à l'arrêt où descendre vu du dessus (à quai, ou tout près) : « Descendez ici » y est déjà.
        var atStop = false
        if mode == .approach, let stop = input?.alighting {
            if case .docked(let at) = vehicle.state, at.id == stop.id { atStop = true }
            if let coordinate = stop.coordinate,
               coordinate.distance(to: position) < max(60, vehicle.line.mode.atStopTolerance) { atStop = true }
        }
        if !atStop { properties["pastille"] = .string(badgeImage(for: vehicle.line, map: map)) }
        feature.properties = properties
        map.updateGeoJSONSource(withId: Self.vehicleSource, geoJSON: .featureCollection(FeatureCollection(features: [feature])))
        vehicleShown = true
    }

    /// La pastille de la ligne, dessinée comme sur l'onglet Carte et donnée à la carte la première fois.
    private func badgeImage(for line: LineInfo, map: MapboxMap) -> String {
        let live = LiveLine(code: line.code, mode: line.mode.rawValue, color: line.colorHex.isEmpty ? "8A93A3" : line.colorHex,
                            text: line.textColorHex.isEmpty ? "FFFFFF" : line.textColorHex)
        let id = "guidage-pastille|\(live.mode)|\(live.code)|\(live.color)|\(live.text)"
        if !badgeImages.contains(id) {
            badgeImages.insert(id)
            try? map.addImage(LiveMarkerImages.image(for: live, badge: true), id: id, sdf: false, contentInsets: .zero)
        }
        return id
    }

    /// Le modèle 3D de la rame (caisse, caisse éclairée la nuit, livrée), donné à la carte la première fois.
    private func ensureModel(_ model: LiveVehicleModel, map: MapboxMap) {
        guard !models.contains(model.name) else { return }
        models.insert(model.name)
        for suffix in ["", "-nuit", "-livree"] {
            let id = model.name + suffix
            guard let url = Bundle.main.url(forResource: id, withExtension: "glb", subdirectory: "Modeles")
                ?? Bundle.main.url(forResource: id, withExtension: "glb") else { continue }
            try? map.addStyleModel(modelId: id, modelUri: url.absoluteString)
        }
    }

    // MARK: Les repères

    private func updateMarkers(_ input: Input) {
        guard let mapView else { return }

        // Le quai où monter.
        if let quay = input.quay {
            let key = "\(quay.label)|\(quay.line?.colorHex ?? "")|\(quay.line.map { "\($0.mode)" } ?? "")"
            place(&quayMarker, key: &quayKey, newKey: key, on: mapView, at: quay.coordinate, anchor: .bottom) {
                AnyView(QuayMarker(line: quay.line, label: quay.label))
            }
        } else {
            clear(&quayMarker, key: &quayKey)
        }

        // L'arrivée.
        if let destination = input.journey.destination?.coordinate {
            place(&destinationMarker, key: &destinationKey, newKey: "arrivee", on: mapView, at: destination, anchor: .bottom) {
                AnyView(DestinationFlag())
            }
        } else {
            clear(&destinationMarker, key: &destinationKey)
        }

        // « Descendez ici », quand la carte passe en vue du dessus à l'approche de l'arrêt où descendre.
        if let vehicle = input.vehicle, input.ride == .approach, let stop = input.alighting, let coordinate = stop.coordinate {
            var docked = false
            if case .docked(let at) = vehicle.state, at.id == stop.id { docked = true }
            place(&alightMarker, key: &alightKey, newKey: "\(stop.id)|\(docked)", on: mapView, at: coordinate, anchor: .bottom) {
                AnyView(AlightHereMarker(line: vehicle.line, docked: docked))
            }
        } else {
            clear(&alightMarker, key: &alightKey)
        }

        // Votre position, hors d'une rame (à bord, la rame est la position) : notre propre point, au-dessus des
        // repères, avec la direction où l'on regarde. La pastille de Mapbox ne recevait aucune position pendant le
        // guidage (le garde-fou de la localisation ne la permet que l'onglet Carte à l'écran) : en marchant vers
        // l'arrêt ou en correspondance, on ne se voyait pas sur la carte.
        if input.vehicle == nil, let position = input.position {
            let cone = input.isEstimated ? nil : relativeHeading(input.heading)
            place(&puckMarker, key: &puckKey, newKey: Self.puckKey(estimated: input.isEstimated, cone: cone), on: mapView,
                  at: position, anchor: .center, priority: Self.puckPriority) {
                AnyView(PositionPuck(estimated: input.isEstimated, heading: cone))
            }
        } else {
            clear(&puckMarker, key: &puckKey)
        }

        // Le quai animé, quand on y attend la rame (carte à plat).
        if input.vehicle == nil, let scene = input.platform {
            let key = "\(scene.id)|\(scene.arrival?.timeIntervalSince1970 ?? 0)|\(scene.departure?.timeIntervalSince1970 ?? 0)"
            let tick = cameraTick
            let clock = input.clock
            place(&platformMarker, key: &platformKey, newKey: key, on: mapView, at: scene.center, anchor: .center) { [weak self] in
                AnyView(PlatformAnimationView(scene: scene, project: { self?.flatProjection($0) }, tick: tick, clock: clock))
            }
        } else {
            clear(&platformMarker, key: &platformKey)
        }
    }

    private func place(_ marker: inout HostedAnnotation?, key: inout String?, newKey: String, on mapView: MapView,
                       at coordinate: LigneCore.Coordinate, anchor: ViewAnnotationAnchor, priority: Int = 0,
                       content: () -> AnyView) {
        if let existing = marker {
            existing.move(to: coordinate.cl)
            if key != newKey { existing.setContent(content()) }
        } else {
            marker = HostedAnnotation(on: mapView, at: coordinate.cl, anchor: anchor, priority: priority, content: content())
        }
        key = newKey
    }

    /// Le point de position passe devant le quai, l'arrivée et le quai animé.
    private static let puckPriority = 10

    private static func puckKey(estimated: Bool, cone: Double?) -> String {
        "\(estimated)|\(cone.map { "\(Int($0))" } ?? "-")"
    }

    /// Le cap de l'iPhone par rapport au haut de l'écran (la carte peut être tournée), par pas de 5° : le point n'est
    /// redessiné que quand la direction change vraiment.
    private func relativeHeading(_ heading: Double?) -> Double? {
        guard let heading, heading >= 0, let bearing = mapView?.mapboxMap.cameraState.bearing else { return nil }
        let relative = (heading - bearing).truncatingRemainder(dividingBy: 360)
        let positive = relative < 0 ? relative + 360 : relative
        return Double(Int((positive / 5).rounded()) * 5 % 360)
    }

    /// La carte a tourné : la direction du point de position suit.
    private func refreshPuckHeading() {
        guard let input, input.vehicle == nil, !input.isEstimated, let marker = puckMarker else { return }
        let cone = relativeHeading(input.heading)
        let newKey = Self.puckKey(estimated: false, cone: cone)
        guard newKey != puckKey else { return }
        puckKey = newKey
        marker.setContent(AnyView(PositionPuck(estimated: false, heading: cone)))
    }

    private func clear(_ marker: inout HostedAnnotation?, key: inout String?) {
        marker?.remove()
        marker = nil
        key = nil
    }

    /// Où un point est à l'écran, par rapport au centre de la carte, vue d'aplomb : juste même hors de l'écran (seuls
    /// les écarts comptent pour le quai animé : sa longueur et son angle).
    private func flatProjection(_ coordinate: LigneCore.Coordinate) -> CGPoint? {
        guard let state = mapView?.mapboxMap.cameraState else { return nil }
        let metersPerPoint = LiveMapPolicy.metersPerPoint(zoom: Double(state.zoom), latitude: coordinate.latitude)
        let east = (coordinate.longitude - state.center.longitude) * 111_195 * cos(coordinate.latitude * .pi / 180)
        let north = (coordinate.latitude - state.center.latitude) * 111_195
        let b = state.bearing * .pi / 180
        return CGPoint(x: (east * cos(b) - north * sin(b)) / metersPerPoint,
                       y: -(east * sin(b) + north * cos(b)) / metersPerPoint)
    }

    // MARK: La caméra

    /// Suivre ou non, la vue à appliquer, et la place laissée par les panneaux.
    private func updateFollow(_ new: Input, old: Input?) {
        let wasFollowing = following
        // Un geste dont la fin n'est jamais venue (geste interrompu, élan coupé) laissait la carte figée pour le reste
        // du trajet, sans bouton « Recentrer » : l'écran, lui, avait repris le suivi au bout de 8 s. En
        // marchant vers l'arrêt, la carte restait sur l'arrêt et la position était sous le panneau. « Recentrer », la
        // reprise automatique ou 10 s sans geste annoncé l'effacent.
        if !gestures.isEmpty, new.follow.isOn,
           new.follow.token != followToken || CACurrentMediaTime() - lastGestureEvent > 10 {
            gestures.removeAll()
        }
        following = new.follow.isOn && gestures.isEmpty
        let recenter = following && (!wasFollowing || new.follow.token != followToken)
        followToken = new.follow.token
        var visibleChanged = false
        if let old {
            visibleChanged = abs(old.follow.visible.minY - new.follow.visible.minY) > 1
                || abs(old.follow.visible.maxY - new.follow.visible.maxY) > 1
        }
        let nowRiding = new.vehicle != nil
        if new.ride != mode || nowRiding != riding || !placed {
            changeMode(to: new.ride, riding: nowRiding)
        } else if recenter {
            resume()
        } else if visibleChanged, following, mode != nil {
            // Panneau déplié ou replié : la rame glisse vers le milieu de ce qui reste visible.
            beginTransition(duration: 0.45)
        }
        if mode == nil, transition == nil {
            keepCentered(force: recenter || visibleChanged)
        }
    }

    /// Monté à bord, à l'approche de l'arrêt où descendre, descendu : la caméra passe d'une vue à l'autre en un
    /// mouvement lent (2,4 s), sans à-coup ; la première fois, elle s'y pose directement.
    private func changeMode(to next: RideMapPolicy.View?, riding nowRiding: Bool) {
        let state = mapView?.mapboxMap.cameraState
        let first = !placed
        let leavingRide = mode != nil && next == nil
        mode = next
        riding = nowRiding
        switch next {
        case .relief?:
            // Le passage d'une vue à l'autre tourne la carte jusqu'au cap de côté : pas de rotation qui traîne après.
            cameraBearing = nil
        case .approach?:
            // Vue du dessus dans le sens de marche : la carte ne tourne pas d'un coup en se redressant.
            approachBearing = state?.bearing ?? shownHeading ?? 0
            approachZoom = nil
        case nil:
            if let state {
                flatZoom = first ? Self.flatStartZoom : min(17, max(15.2, Double(state.zoom)))
                flatBearing = first ? 0 : state.bearing
            }
        }
        guard following else { return }
        if next == nil, first {
            // À plat dès l'ouverture : le recentrage s'en charge.
            return
        }
        placed = true
        beginTransition(duration: first ? 0 : (leavingRide ? 1.2 : RideMapPolicy.transitionDuration))
    }

    /// Le suivi reprend (« Recentrer », ou quelques secondes après le dernier geste) : retour en douceur à la vue en
    /// cours ; à plat, le zoom choisi est gardé.
    private func resume() {
        guard let state = mapView?.mapboxMap.cameraState else { return }
        switch mode {
        case nil:
            flatZoom = Double(state.zoom)
            flatBearing = state.bearing
            // Laissée inclinée (geste à deux doigts, ou descendu pendant un coup d'œil) : elle se remet à plat.
            if state.pitch > 1 {
                flatZoom = min(17, max(15.2, flatZoom))
                beginTransition(duration: 1.0)
            }
        case .relief?:
            cameraBearing = nil
            beginTransition(duration: 1.0)
        case .approach?:
            approachZoom = nil
            beginTransition(duration: 1.0)
        }
    }

    private func beginTransition(duration: TimeInterval) {
        guard let state = mapView?.mapboxMap.cameraState else { return }
        mapView?.camera.cancelAnimations()
        let from = Shot(center: state.center, zoom: Double(state.zoom), bearing: state.bearing, pitch: Double(state.pitch),
                        padding: state.padding)
        transition = (from, CACurrentMediaTime(), reduceMotion ? 0 : duration)
        startTicking()
    }

    /// À plat : la position reste au milieu de la partie visible. On attend qu'elle s'éloigne un peu du centre (une
    /// carte sans cesse en mouvement ne charge pas ses fonds et fait chauffer l'iPhone).
    private func keepCentered(force: Bool) {
        // Une animation dont la fin ne revient jamais ne bloque pas le recentrage (elles durent moins d'une seconde).
        if cameraAnimations > 0, CACurrentMediaTime() - lastCameraAnimation > 3 { cameraAnimations = 0 }
        guard mode == nil, transition == nil, following, gestures.isEmpty, force || cameraAnimations == 0,
              let mapView, let target = input?.follow.target else { return }
        let padding = visiblePadding()
        let rect = mapView.bounds.inset(by: padding)
        guard rect.width > 40, rect.height > 40 else { return }
        let first = !placed
        if let companion = input?.follow.companion {
            // Correspondance : la position et le quai dans la partie visible. On ne bouge que si l'un des deux en sort
            // (ou presque), ou si le zoom voulu a nettement changé.
            let state = mapView.mapboxMap.cameraState
            let frame = flatFrame(target: target, padding: padding, bearing: Double(state.bearing))
            let margin = rect.insetBy(dx: 24, dy: 24)
            let inside = [target, companion].allSatisfy { margin.contains(mapView.mapboxMap.point(for: $0.cl)) }
            placed = true
            guard force || !inside || abs(Double(state.zoom) - frame.zoom) > 0.8 else { return }
            animateCamera(CameraOptions(center: frame.center.cl, padding: padding, zoom: CGFloat(frame.zoom)), duration: first ? 0 : 0.8)
            return
        }
        let point = mapView.mapboxMap.point(for: target.cl)
        let offscreen = point.x < 0 && point.y < 0
        let offset = offscreen ? CGFloat.infinity : hypot(point.x - rect.midX, point.y - rect.midY)
        let zone = force ? 4 : max(28, min(rect.width, rect.height) * 0.12)
        placed = true
        guard offset > zone else { return }
        animateCamera(CameraOptions(center: target.cl, padding: padding), duration: first ? 0 : 0.55)
    }

    private func animateCamera(_ camera: CameraOptions, duration: TimeInterval) {
        guard let mapView else { return }
        guard duration > 0, !reduceMotion else {
            mapView.mapboxMap.setCamera(to: camera)
            return
        }
        cameraAnimations += 1
        lastCameraAnimation = CACurrentMediaTime()
        mapView.camera.ease(to: camera, duration: duration, curve: .easeInOut) { [weak self] _ in
            guard let self else { return }
            self.cameraAnimations = max(0, self.cameraAnimations - 1)
        }
    }

    /// Les marges qui placent le centre de la caméra au milieu de la partie visible (entre la consigne et le panneau
    /// du bas) ; `lift` le descend d'autant de la hauteur visible, `ahead` le décale vers la gauche d'autant de la
    /// largeur (pour voir devant une rame qui avance vers la droite).
    private func visiblePadding(lift: CGFloat = 0, ahead: CGFloat = 0) -> UIEdgeInsets {
        guard let mapView, let visible = input?.follow.visible, visible.height > 40 else { return .zero }
        let rect = mapView.convert(visible, from: nil)
        let bounds = mapView.bounds
        guard bounds.height > 160 else { return .zero }
        let top = min(bounds.height - 120, max(0, rect.minY - bounds.minY))
        let bottom = min(bounds.height - top - 80, max(0, bounds.maxY - rect.maxY))
        let height = bounds.height - top - bottom
        return UIEdgeInsets(top: top + height * lift, left: 0, bottom: bottom, right: bounds.width * ahead)
    }

    /// Le cap de la voie autour de la rame, sur quelques centaines de mètres (plus devant que derrière) : la vue de
    /// côté ne tourne pas à chaque petite courbe ni à chaque aiguillage.
    private func trackHeading() -> Double? {
        guard let track, let along = shownAlong, let total = track.cumulative.last, total > 60 else { return nil }
        let from = max(0, along - 120)
        let to = min(total, along + 250)
        guard to - from > 40,
              let a = PolylineMath.point(on: track.path, cumulative: track.cumulative, at: from),
              let b = PolylineMath.point(on: track.path, cumulative: track.cumulative, at: to),
              a.distance(to: b) > 30 else { return nil }
        return a.bearing(to: b)
    }

    /// La caméra voulue pour la vue en cours, à cet instant.
    private func desiredShot(dt: Double) -> Shot? {
        guard let input, let mapView else { return nil }
        switch mode {
        case .relief?:
            // En 3D, de côté : la caméra regarde la rame par son flanc droit, inclinée ; la rame avance vers la droite
            // de l'écran, un peu à gauche du milieu pour voir la voie devant elle. Le cap suit la voie sur quelques
            // centaines de mètres et tourne lentement : la carte pivote en douceur dans les courbes.
            guard let position = shownPosition else { return nil }
            let target = (trackHeading() ?? shownHeading).map { RideMapPolicy.sideBearing(heading: $0) } ?? cameraBearing ?? 0
            let bearing = RideMapPolicy.smoothedBearing(current: cameraBearing ?? target, target: target, elapsed: dt,
                                                        timeConstant: Self.sideTurnTime)
            cameraBearing = bearing
            return Shot(center: position.cl, zoom: RideMapPolicy.reliefZoom(for: input.vehicle?.line.mode ?? .bus),
                        bearing: bearing, pitch: RideMapPolicy.reliefPitch,
                        padding: visiblePadding(lift: Self.reliefLift, ahead: Self.sideAhead))
        case .approach?:
            // Vue du dessus : la rame et l'arrêt où descendre à l'écran, de plus en plus près à mesure qu'elle arrive ;
            // la rame n'en sort jamais, même si l'arrêt est encore trop loin pour tenir avec elle.
            guard let position = shownPosition else { return nil }
            let padding = visiblePadding()
            guard let stop = input.alighting?.coordinate else {
                return Shot(center: position.cl, zoom: RideMapPolicy.approachZoomRange.upperBound, bearing: approachBearing,
                            pitch: 0, padding: padding)
            }
            let size = mapView.bounds.inset(by: padding).size
            let frame = RideMapPolicy.approachFrame(vehicle: position, stop: stop, bearing: approachBearing,
                                                    visibleWidth: Double(size.width), visibleHeight: Double(size.height))
            // On ne se rapproche qu'en douceur ; on recule tout de suite (la rame reste à l'écran).
            let zoom = approachZoom.map { min(frame.zoom, $0 + (frame.zoom - $0) * (1 - exp(-dt / 1.5))) } ?? frame.zoom
            approachZoom = zoom
            return Shot(center: frame.center.cl, zoom: zoom, bearing: approachBearing, pitch: 0, padding: padding)
        case nil:
            guard let target = input.follow.target ?? shownPosition else { return nil }
            let padding = visiblePadding()
            let frame = flatFrame(target: target, padding: padding, bearing: flatBearing)
            return Shot(center: frame.center.cl, zoom: frame.zoom, bearing: flatBearing, pitch: 0, padding: padding)
        }
    }

    /// À plat : la position au milieu, au zoom choisi. Pendant une correspondance, le quai à rejoindre aussi, quitte à
    /// reculer : on voit d'où l'on part et où l'on va.
    private func flatFrame(target: LigneCore.Coordinate, padding: UIEdgeInsets, bearing: Double) -> (center: LigneCore.Coordinate, zoom: Double) {
        guard let companion = input?.follow.companion, let mapView else { return (target, flatZoom) }
        let size = mapView.bounds.inset(by: padding).size
        guard size.width > 40, size.height > 40 else { return (target, flatZoom) }
        let frame = RideMapPolicy.approachFrame(vehicle: target, stop: companion, bearing: bearing,
                                                visibleWidth: Double(size.width), visibleHeight: Double(size.height))
        return (frame.center, min(flatZoom, frame.zoom))
    }

    /// Fait suivre la caméra : à chaque image à bord (relief, vue du dessus) et pendant un passage d'une vue à
    /// l'autre ; à plat, seulement pendant ce passage (le recentrage fait le reste).
    private func driveCamera(now: CFTimeInterval, dt: Double) {
        guard following, gestures.isEmpty, let map = mapView?.mapboxMap, var shot = desiredShot(dt: dt) else { return }
        if let transition {
            let k = transition.duration > 0 ? (now - transition.start) / transition.duration : 1
            if k >= 1 {
                self.transition = nil
            } else {
                shot = Shot.blend(transition.from, shot, RideMapPolicy.ease(k))
            }
        } else if mode == nil {
            return
        }
        map.setCamera(to: shot.camera)
    }

    // MARK: Animation

    private var needsTicking: Bool {
        guard let input, input.active else { return false }
        return input.vehicle != nil || transition != nil
    }

    private func startTicking() {
        guard displayLink == nil, needsTicking else { return }
        let link = CADisplayLink(target: GuidanceMapTicker(owner: self), selector: #selector(GuidanceMapTicker.tick(_:)))
        let fps: Float = Effects.shared.reduced ? 15 : 30
        link.preferredFrameRateRange = CAFrameRateRange(minimum: fps / 2, maximum: fps, preferred: fps)
        // Mode « common » : la rame avance aussi pendant un geste sur la carte.
        link.add(to: .main, forMode: .common)
        displayLink = link
        lastTick = 0
    }

    private func stopTicking() {
        displayLink?.invalidate()
        displayLink = nil
    }

    fileprivate func frame() {
        let now = CACurrentMediaTime()
        let dt = lastTick > 0 ? min(0.25, max(0.001, now - lastTick)) : 1.0 / 30
        lastTick = now
        if Date().timeIntervalSince(lastAmbianceCheck) > 60 { applyAmbiance(force: false) }
        advanceVehicle(dt: dt)
        renderVehicle()
        driveCamera(now: now, dt: dt)
        if !needsTicking { stopTicking() }
    }

    private func cameraChanged() {
        cameraTick.version &+= 1
        refreshPuckHeading()
        if !following { onUserMove?() }
    }

    // MARK: Ambiance

    private static func ambiance(for light: LiveMapOptions.Light, at center: CLLocationCoordinate2D) -> MapAmbiance {
        switch light {
        case .day: return .day
        case .night: return .night
        case .automatic: return MapAmbiance.at(Date(), latitude: center.latitude, longitude: center.longitude)
        }
    }

    /// Jour, aube, crépuscule ou nuit (d'après le soleil, revu chaque minute) : la lumière de la carte, les fenêtres
    /// des immeubles et celles de la rame, allumées le soir.
    private func applyAmbiance(force: Bool) {
        lastAmbianceCheck = Date()
        guard let mapView else { return }
        let next = Self.ambiance(for: options.light, at: mapView.mapboxMap.cameraState.center)
        guard force || next != ambiance else { return }
        ambiance = next
        let map: MapboxMap = mapView.mapboxMap
        map.mapStyle = mapStyle
        guard styleReady else { return }
        let dark = next.isDark
        try? map.setLayerProperty(for: LayerID.liveries, property: "model-emissive-strength", value: dark ? 0.45 : 0)
        try? map.setLayerProperty(for: LayerID.bodies, property: "model-emissive-strength", value: dark ? 0.12 : 0)
        try? map.setLayerProperty(for: LayerID.walk, property: "line-color", value: Self.hex(Self.walkColor(dark: dark)))
        try? map.setLayerProperty(for: LayerID.stopNames, property: "text-color", value: Self.hex(Self.nameColor(dark: dark)))
        try? map.setLayerProperty(for: LayerID.stopNames, property: "text-halo-color", value: Self.hex(Self.nameHalo(dark: dark)))
        applyWeather()
    }

    /// La pluie, la neige ou la brume qu'il fait, si le réglage de l'onglet Carte est activé : plus discrètes qu'à
    /// l'onglet Carte, pour que le chemin reste lisible.
    private func applyWeather() {
        guard styleReady, let map = mapView?.mapboxMap else { return }
        let shown = options.weather ? weather.flatMap { $0.isVisible ? $0 : nil } : nil
        let intensity = (shown?.intensity ?? 0) * 0.7
        let dark = ambiance.isDark

        if shown?.kind == .rain {
            var rain = Rain()
            rain.density = .expression(Exp(.interpolate) { Exp(.linear); Exp(.zoom); 11; 0.0; 13; 0.2 + 0.4 * intensity })
            rain.intensity = .constant(0.4 + 0.5 * intensity)
            rain.color = .constant(StyleColor(dark ? UIColor(red: 0.45, green: 0.48, blue: 0.55, alpha: 1)
                                                   : UIColor(red: 0.66, green: 0.68, blue: 0.74, alpha: 1)))
            rain.opacity = .constant(0.55)
            rain.vignette = .constant(0.25)
            rain.vignetteColor = .constant(StyleColor(UIColor(white: 0.27, alpha: 1)))
            rain.direction = .constant([0, 80])
            rain.dropletSize = .constant([2.6, 18.2])
            rain.distortionStrength = .constant(0.5)
            rain.centerThinning = .constant(0.4)
            try? map.setRain(rain)
        } else {
            try? map.removeRain()
        }

        if shown?.kind == .snow {
            var snow = Snow()
            snow.density = .expression(Exp(.interpolate) { Exp(.linear); Exp(.zoom); 11; 0.0; 13; 0.3 + 0.4 * intensity })
            snow.intensity = .constant(0.8)
            snow.centerThinning = .constant(0.4)
            snow.direction = .constant([0, 50])
            snow.opacity = .constant(0.9)
            snow.color = .constant(StyleColor(UIColor.white))
            snow.flakeSize = .constant(0.71)
            snow.vignette = .constant(0.2)
            snow.vignetteColor = .constant(StyleColor(UIColor.white))
            try? map.setSnow(snow)
        } else {
            try? map.removeSnow()
        }

        if shown?.kind == .fog {
            var fog = Atmosphere()
            fog.range = .constant([0.4, 1.6 + (1 - intensity) * 3])
            let color = dark ? UIColor(white: 0.16, alpha: 1) : UIColor(white: 0.83, alpha: 1)
            fog.color = .constant(StyleColor(color))
            fog.highColor = .constant(StyleColor(color))
            fog.horizonBlend = .constant(0.3)
            try? map.setAtmosphere(fog)
            fogShown = true
        } else if fogShown {
            try? map.removeAtmosphere()
            fogShown = false
        }
    }

    // MARK: Couleurs

    private static func walkColor(dark: Bool) -> UIColor {
        dark ? UIColor(red: 0.45, green: 0.68, blue: 1.0, alpha: 1) : UIColor(red: 0.13, green: 0.42, blue: 0.95, alpha: 1)
    }

    private static func nameColor(dark: Bool) -> UIColor {
        dark ? UIColor(red: 0.95, green: 0.96, blue: 0.97, alpha: 1) : UIColor(red: 0.11, green: 0.12, blue: 0.15, alpha: 1)
    }

    private static func nameHalo(dark: Bool) -> UIColor {
        dark ? UIColor(white: 0, alpha: 0.85) : UIColor(white: 1, alpha: 0.95)
    }

    /// « #RRGGBB » pour une propriété de couche.
    private static func hex(_ color: UIColor) -> String {
        var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        color.getRed(&r, green: &g, blue: &b, alpha: &a)
        func byte(_ v: CGFloat) -> Int { Int((max(0, min(1, v)) * 255).rounded()) }
        if a < 0.999 {
            return "rgba(\(byte(r)),\(byte(g)),\(byte(b)),\(String(format: "%.2f", Double(a))))"
        }
        return String(format: "#%02X%02X%02X", byte(r), byte(g), byte(b))
    }

    /// La couleur d'une ligne (« RRGGBB » ou « #RRGGBB ») pour la carte ; gris si elle manque.
    private static func css(_ hex: String?) -> String {
        let raw = (hex ?? "").trimmingCharacters(in: CharacterSet(charactersIn: "# "))
        guard raw.count == 6, raw.allSatisfy(\.isHexDigit) else { return "#8A93A3" }
        return "#" + raw.uppercased()
    }
}

// MARK: Gestes

extension GuidanceMapboxCoordinator: GestureManagerDelegate {
    nonisolated func gestureManager(_ gestureManager: GestureManager, didBegin gestureType: GestureType) {
        MainActor.assumeIsolated { self.gestureBegan(gestureType) }
    }

    nonisolated func gestureManager(_ gestureManager: GestureManager, didEnd gestureType: GestureType, willAnimate: Bool) {
        MainActor.assumeIsolated { self.gestureEnded(gestureType, animating: willAnimate) }
    }

    nonisolated func gestureManager(_ gestureManager: GestureManager, didEndAnimatingFor gestureType: GestureType) {
        MainActor.assumeIsolated { self.gestureEnded(gestureType, animating: false) }
    }

    /// Glisser, pincer, tourner ou incliner la carte : on regarde ailleurs, le suivi s'arrête (il reprend seul
    /// quelques secondes après le dernier geste, ou avec « Recentrer »).
    private func gestureBegan(_ type: GestureType) {
        guard type != .singleTap else { return }
        gestures.insert(type)
        lastGestureEvent = CACurrentMediaTime()
        transition = nil
        if following {
            following = false
            onUserGesture?()
        }
        onUserMove?()
    }

    private func gestureEnded(_ type: GestureType, animating: Bool) {
        lastGestureEvent = CACurrentMediaTime()
        guard !animating else { return }
        gestures.remove(type)
        onUserMove?()
    }
}

/// Le relais de l'horloge d'affichage (CADisplayLink garde sa cible : celle-ci ne garde pas la carte).
@MainActor
private final class GuidanceMapTicker: NSObject {
    weak var owner: GuidanceMapboxCoordinator?

    init(owner: GuidanceMapboxCoordinator) {
        self.owner = owner
    }

    @objc func tick(_ link: CADisplayLink) {
        guard let owner else {
            link.invalidate()
            return
        }
        owner.frame()
    }
}

/// Une vue SwiftUI posée sur la carte Mapbox à une coordonnée (repère du quai, drapeau d'arrivée, « Descendez ici »,
/// quai animé). Elle suit la carte image par image, au-dessus des immeubles.
@MainActor
private final class HostedAnnotation {
    private let annotation: ViewAnnotation
    private let host: UIHostingController<AnyView>
    private var coordinate: CLLocationCoordinate2D

    init(on mapView: MapView, at coordinate: CLLocationCoordinate2D, anchor: ViewAnnotationAnchor, priority: Int = 0,
         content: AnyView) {
        self.coordinate = coordinate
        host = UIHostingController(rootView: AnyView(EmptyView()))
        host.view.backgroundColor = .clear
        host.safeAreaRegions = []
        annotation = ViewAnnotation(coordinate: coordinate, view: host.view)
        annotation.allowOverlap = true
        annotation.allowOverlapWithPuck = true
        if priority != 0 { annotation.priority = priority }
        annotation.variableAnchors = [ViewAnnotationAnchorConfig(anchor: anchor)]
        setContent(content)
        mapView.viewAnnotations.add(annotation)
    }

    /// Le contenu à sa taille idéale ; l'annotation se replace quand cette taille change (le quai suit le zoom).
    func setContent(_ content: AnyView) {
        let annotation = annotation
        host.rootView = AnyView(
            content
                .fixedSize()
                .background(SizeChangeReader { annotation.setNeedsUpdateSize() })
        )
        annotation.setNeedsUpdateSize()
    }

    func move(to coordinate: CLLocationCoordinate2D) {
        guard coordinate.latitude != self.coordinate.latitude || coordinate.longitude != self.coordinate.longitude else { return }
        self.coordinate = coordinate
        annotation.annotatedFeature = .geometry(Point(coordinate))
    }

    func remove() {
        annotation.remove()
    }
}

/// Signale chaque changement de taille de la vue qu'il habille.
private struct SizeChangeReader: View {
    let onChange: () -> Void

    var body: some View {
        GeometryReader { proxy in
            Color.clear
                .onAppear { onChange() }
                .onChange(of: proxy.size) { _, _ in onChange() }
        }
    }
}

/// Le drapeau de l'arrivée.
private struct DestinationFlag: View {
    var body: some View {
        Image(systemName: "flag.checkered")
            .font(.system(size: 14, weight: .bold))
            .foregroundStyle(Theme.background)
            .padding(8)
            .background(Theme.text, in: Circle())
            .shadow(color: .black.opacity(0.45), radius: 5, y: 2)
            .accessibilityLabel(String(localized: "Arrivée"))
    }
}

/// « Descendez ici », au-dessus de l'arrêt où descendre, aux couleurs de la ligne : il apparaît quand la carte passe
/// en vue du dessus, et sautille quand la rame y est à quai.
struct AlightHereMarker: View {
    let line: LineInfo?
    let docked: Bool
    @State private var shown = false
    @Environment(\.accessibilityReduceMotion) private var systemReduceMotion
    private var reduceMotion: Bool { systemReduceMotion || Effects.shared.reduced }

    var body: some View {
        let color = Color(hex: line?.colorHex ?? "F2F4F7")
        VStack(spacing: 0) {
            HStack(spacing: 5) {
                Image(systemName: "figure.walk")
                    .font(.system(size: 12, weight: .bold))
                Text("Descendez ici")
                    .font(.system(size: 13, weight: .heavy))
            }
            .foregroundStyle(Color(hex: line?.textColorHex ?? "0E1116"))
            .padding(.horizontal, 11)
            .padding(.vertical, 6)
            .background(color, in: Capsule())
            .overlay(Capsule().stroke(.white, lineWidth: 2))
            Triangle()
                .fill(color)
                .frame(width: 12, height: 7)
        }
        .shadow(color: .black.opacity(0.45), radius: 6, y: 3)
        .phaseAnimator(docked && !reduceMotion ? [0.0, -6.0] : [0.0]) { content, y in
            content.offset(y: y)
        } animation: { _ in
            .easeInOut(duration: 0.55)
        }
        .scaleEffect(shown ? 1 : 0.3, anchor: .bottom)
        .opacity(shown ? 1 : 0)
        .onAppear {
            // Il éclot en fin de redressement de la carte.
            withAnimation(reduceMotion ? nil : .spring(response: 0.5, dampingFraction: 0.62).delay(1.2)) { shown = true }
        }
        .accessibilityElement(children: .combine)
    }
}
