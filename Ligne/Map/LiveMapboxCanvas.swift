@_spi(Experimental) import MapboxMaps
import CoreLocation
import LigneCore
import QuartzCore
import SwiftUI
import UIKit

/// La carte en relief (style Mapbox Standard) : bâtiments, façades et arbres en 3D, lumière du jour ou de la nuit
/// d'après le soleil, et chaque véhicule en 3D à la couleur de sa ligne, qui avance en douceur (30 images par
/// seconde de près). De plus loin, des pastilles (numéro de ligne et flèche du sens de marche), puis des points.
/// Toucher un véhicule ouvre sa fiche : la carte le suit alors, au-dessus de la fiche.
struct LiveMapboxCanvas: UIViewRepresentable {
    let store: LiveMapStore
    /// Change à chaque nouvelle réponse du serveur (lu ici pour que SwiftUI mette la carte à jour).
    let generation: Int
    let active: Bool
    /// Votre position (point bleu), seulement carte à l'écran et localisation déjà autorisée.
    let showsUser: Bool
    let selectedID: String?
    let initialCenter: LigneCore.Coordinate?
    let options: LiveMapOptions
    let weather: MapWeather?
    /// Hauteur cachée en bas de la carte par la fiche du véhicule : ce que la carte suit reste au-dessus.
    let bottomInset: CGFloat
    /// Un véhicule touché, ou nil quand on touche la carte à côté (la fiche se ferme).
    let onSelect: (LiveMapSelection?) -> Void
    /// À bord d'un trajet guidé, avec un vrai GPS : la ligne et la position de l'iPhone, lues à chaque image (le
    /// véhicule où l'on est les suit).
    var onBoard: @MainActor () -> LiveOnBoard? = { nil }

    func makeCoordinator() -> LiveMapboxCoordinator {
        LiveMapboxCoordinator(store: store, options: options)
    }

    func makeUIView(context: Context) -> MapView {
        MapboxConfig.prepare()
        let coordinator = context.coordinator
        let center = initialCenter.map { CLLocationCoordinate2D(latitude: $0.latitude, longitude: $0.longitude) } ?? LiveMapCanvas.paris
        var camera = CameraOptions(center: center, zoom: initialCenter == nil ? 12.4 : 16.3, bearing: 0,
                                   pitch: options.relief ? LiveMapboxCoordinator.reliefPitch : 0)
        #if DEBUG
        if let shot = MapCaptureMode.shot {
            camera = CameraOptions(center: CLLocationCoordinate2D(latitude: shot.center.latitude, longitude: shot.center.longitude),
                                   zoom: shot.zoom, bearing: shot.bearing, pitch: shot.pitch)
        }
        #endif
        let initOptions = MapInitOptions(mapStyle: coordinator.mapStyle, cameraOptions: camera)
        // Une taille de départ plausible : la caméra posée avant la mise en page garde ainsi son échelle.
        let mapView = MapView(frame: CGRect(x: 0, y: 0, width: 390, height: 700), mapInitOptions: initOptions)
        coordinator.attach(mapView, centeredOnUser: initialCenter != nil)
        return mapView
    }

    func updateUIView(_ mapView: MapView, context: Context) {
        let coordinator = context.coordinator
        coordinator.onSelect = onSelect
        coordinator.onBoard = onBoard
        coordinator.setOptions(options)
        coordinator.setWeather(weather)
        coordinator.setBottomInset(bottomInset)
        coordinator.syncSelection(selectedID)
        coordinator.apply(generation: generation, response: store.response)
        coordinator.setActive(active)
        coordinator.setShowsUser(showsUser)
    }

    static func dismantleUIView(_ mapView: MapView, coordinator: LiveMapboxCoordinator) {
        coordinator.detach()
    }
}

/// Les véhicules de la carte en relief (une source GeoJSON redessinée à chaque pas d'animation), la caméra qui
/// suit votre position ou le véhicule choisi, l'ambiance (jour, nuit, météo) et les gestes.
@MainActor
final class LiveMapboxCoordinator: NSObject, LiveMapControlling {
    static let reliefPitch: CGFloat = 58
    private static let sourceID = "vehicules"
    /// Une nouvelle réponse du serveur corrige la trajectoire : on glisse de l'ancienne à la nouvelle position.
    private static let blendDuration: TimeInterval = 1.5
    private static let ileDeFrance = CoordinateBounds(southwest: CLLocationCoordinate2D(latitude: 48.1, longitude: 1.4),
                                                      northeast: CLLocationCoordinate2D(latitude: 49.25, longitude: 3.6))

    private enum LayerID {
        static let halo = "vehicules-halo"
        static let bodies = "vehicules-caisses"
        static let liveries = "vehicules-livrees"
        static let points = "vehicules-points"
        static let arrows = "vehicules-fleches"
        static let badges = "vehicules-pastilles"
        static let arrowsFlat = "vehicules-fleches-plat"
        static let badgesFlat = "vehicules-pastilles-plat"
        static let selectedBadge = "vehicules-pastille-choisie"
    }

    /// Un véhicule de la dernière réponse.
    private final class Entry {
        var vehicle: LiveVehicle
        let line: LiveLine
        var track: LiveTrack
        let model: LiveVehicleModel
        let color: String
        let badgeID: String
        let arrowID: String
        /// La trajectoire d'avant la dernière réponse, et l'heure de celle-ci.
        var previous: LiveTrack?
        var updatedAt: Date
        /// Le dernier cap connu (un véhicule à son terminus garde le sien).
        var heading: Double

        init(vehicle: LiveVehicle, line: LiveLine, track: LiveTrack, heading: Double, now: Date) {
            self.vehicle = vehicle
            self.line = line
            self.track = track
            model = LiveVehicleModel.of(line)
            color = line.cssColor
            let observed = vehicle.observed != nil
            badgeID = "pastille|\(observed ? "o" : "e")|\(line.mode)|\(line.code)|\(line.color)|\(line.text)"
            arrowID = "fleche|\(observed ? "o" : "e")|\(line.mode)|\(line.code)|\(line.color)|\(line.text)"
            updatedAt = now
            self.heading = heading
        }
    }

    /// Où chaque véhicule a été dessiné au dernier pas : pour le toucher et le suivre.
    private struct Placement {
        var coordinate: CLLocationCoordinate2D
        var heading: Double
        /// Longueur dessinée (mètres, à l'échelle du modèle).
        var length: Double
        var priority: Int
    }

    private let store: LiveMapStore
    private weak var mapView: MapView?
    var onSelect: ((LiveMapSelection?) -> Void)?

    private var entries: [String: Entry] = [:]
    private var placements: [String: Placement] = [:]
    /// À bord d'un trajet guidé : où est l'iPhone (voir `LiveOnBoard`).
    var onBoard: (@MainActor () -> LiveOnBoard?)?
    /// Le véhicule où l'on est, depuis quand il suit l'iPhone, et où il était dessiné en dernier.
    private var boardedID: String?
    private var boardedSince = Date.distantPast
    private var boardedShown: LigneCore.Coordinate?
    /// Le véhicule qu'on vient de quitter : il retourne en douceur à sa position estimée.
    private var released: (id: String, from: LigneCore.Coordinate, at: Date)?
    /// Le sens où avance l'iPhone, d'après ses positions (au moins 8 m d'écart).
    private var boardTrail: LigneCore.Coordinate?
    private var boardHeading: Double?
    /// Les images des pastilles et des flèches, dessinées quand la carte les demande.
    private var imageSources: [String: (line: LiveLine, observed: Bool)] = [:]
    private var applied = -1

    private var options: LiveMapOptions
    private var ambiance: MapAmbiance
    private var weather: MapWeather?
    private var styleReady = false
    /// La source des véhicules est vide : inutile de la redonner vide à chaque image (la carte peut se reposer).
    private var sourceEmpty = true
    private var fogShown = false
    private var lastAmbianceCheck = Date.distantPast

    private var cancelables = Set<AnyCancelable>()
    private var locationObserver: AnyCancelable?
    private var tapInteraction: Cancelable?
    private var displayLink: CADisplayLink?
    private var lastFrame: CFTimeInterval = 0
    private var active = false
    private var showsUser = false
    private var selectedID: String?
    /// Le véhicule à retrouver (Live Activity touchée) : sa fiche s'ouvre dès qu'il est sur la carte.
    private var pendingFocus: String?
    private var bottomInset: CGFloat = 0

    /// Gestes en cours (la caméra ne suit pas pendant un glissement ni pendant ses animations).
    private var gestures = Set<GestureType>()
    private var cameraAnimations = 0
    /// Centrer la carte sur la première position connue, tant qu'on ne l'a pas fait glisser.
    private var shouldCenterOnUser = true
    private var centerOnNextFix = false
    /// La dernière zone envoyée au magasin, et la vue d'où elle venait (centre, zoom, cap, inclinaison, taille).
    private var lastRegion: (center: CLLocationCoordinate2D, zoom: Double, date: Date, view: [Double])?

    /// Ce que la carte suit : un glissement d'un doigt l'arrête (pincer pour zoomer, non).
    private var follow: LiveMapFollow? {
        didSet {
            guard follow != oldValue else { return }
            updateFocalPoint()
            // Hors de la mise à jour de la vue en cours (les boutons suivent au tour suivant).
            let value = follow
            Task { @MainActor [weak self] in self?.store.followChanged(value) }
        }
    }

    init(store: LiveMapStore, options: LiveMapOptions) {
        self.store = store
        self.options = options
        ambiance = Self.ambiance(for: options.light, at: LiveMapCanvas.paris)
        super.init()
    }

    /// Le style Mapbox Standard : lumière du moment, relief ou non, sans les commerces (les gares restent).
    var mapStyle: MapStyle {
        .standard(lightPreset: StandardLightPreset(rawValue: ambiance.rawValue),
                  showPointOfInterestLabels: false,
                  showTransitLabels: true,
                  show3dObjects: options.relief,
                  show3dBuildings: options.relief,
                  show3dFacades: options.relief,
                  show3dTrees: options.relief)
    }

    private var cameraBusy: Bool {
        cameraAnimations > 0 || gestures.contains(.pan)
    }

    // MARK: Mise en place

    func attach(_ mapView: MapView, centeredOnUser: Bool) {
        self.mapView = mapView
        store.map = self
        let map: MapboxMap = mapView.mapboxMap

        // Ornements : la boussole sous l'en-tête (seulement carte tournée), le logo et les mentions en bas à gauche.
        mapView.ornaments.options.scaleBar.visibility = .hidden
        mapView.ornaments.options.compass.visibility = .adaptive
        mapView.ornaments.options.compass.position = .topTrailing
        mapView.ornaments.options.compass.margins = CGPoint(x: 12, y: 96)
        mapView.ornaments.options.logo.position = .bottomLeading
        mapView.ornaments.options.logo.margins = CGPoint(x: 10, y: 8)
        mapView.ornaments.options.attributionButton.position = .bottomLeading
        mapView.ornaments.options.attributionButton.margins = CGPoint(x: 96, y: 6)

        mapView.gestures.delegate = self
        mapView.gestures.options.pitchEnabled = options.relief
        try? map.setCameraBounds(with: cameraBounds)

        map.onStyleLoaded.observe { [weak self] _ in
            self?.styleLoaded()
        }.store(in: &cancelables)
        map.onStyleImageMissing.observe { [weak self] event in
            self?.addImage(event.imageId)
        }.store(in: &cancelables)
        map.onCameraChanged.observe { [weak self] _ in
            self?.reportRegion(force: false)
        }.store(in: &cancelables)
        map.onMapIdle.observe { [weak self] _ in
            self?.reportRegion(force: true)
        }.store(in: &cancelables)
        tapInteraction = map.addInteraction(TapInteraction { [weak self] context in
            self?.tapped(at: context.point) ?? false
        })

        shouldCenterOnUser = !centeredOnUser
        if centeredOnUser { follow = .user }
    }

    func detach() {
        stopTicking()
        cancelables.removeAll()
        locationObserver = nil
        tapInteraction?.cancel()
        tapInteraction = nil
        if store.map === self { store.map = nil }
    }

    private var cameraBounds: CameraBoundsOptions {
        CameraBoundsOptions(bounds: Self.ileDeFrance, maxZoom: 19.5, minZoom: 8.5,
                            maxPitch: options.relief ? 70 : 0, minPitch: 0)
    }

    /// Le style est prêt : les modèles 3D, la source des véhicules et leurs couches.
    private func styleLoaded() {
        guard let map = mapView?.mapboxMap else { return }
        for model in LiveVehicleModel.all {
            for suffix in ["", "-nuit", "-livree"] {
                let id = model.name + suffix
                guard let url = Bundle.main.url(forResource: id, withExtension: "glb", subdirectory: "Modeles")
                    ?? Bundle.main.url(forResource: id, withExtension: "glb") else { continue }
                try? map.addStyleModel(modelId: id, modelUri: url.absoluteString)
            }
        }
        if !map.sourceExists(withId: Self.sourceID) {
            var source = GeoJSONSource(id: Self.sourceID)
            source.data = .featureCollection(FeatureCollection(features: []))
            try? map.addSource(source)
            sourceEmpty = true
        }
        addLayers(map)
        styleReady = true
        applyAmbiance(force: true)
        applyWeather()
        render(at: Date())
        // La zone pour le serveur, tout de suite : sans cela, une carte qui ne bouge pas (pas de localisation, hors
        // d'Île-de-France, ou déjà centrée sur vous) attendait d'être au repos, ce qui n'arrive pas pendant que les
        // véhicules, la pluie ou la neige s'animent : « Chargement des véhicules… » restait affiché.
        reportRegion(force: true)
    }

    private func addLayers(_ map: MapboxMap) {
        let relief = options.relief
        let get = { (key: String) in Exp(.get) { key } }

        // Sous le véhicule choisi, un halo à la couleur de sa ligne, posé au sol : sous les immeubles en relief (slot
        // « middle » du style Standard), qui le cachent au lieu d'être teintés par lui.
        var halo = CircleLayer(id: LayerID.halo, source: Self.sourceID)
        halo.slot = .middle
        halo.filter = Exp(.eq) { Exp(.get) { "sel" }; 1 }
        halo.circleRadius = .expression(get("halo"))
        halo.circleColor = .expression(get("couleur"))
        halo.circleOpacity = .constant(0.22)
        halo.circleStrokeColor = .constant(StyleColor(UIColor.white))
        halo.circleStrokeWidth = .constant(1.5)
        halo.circleStrokeOpacity = .constant(0.75)
        halo.circlePitchAlignment = .constant(.map)
        halo.circleEmissiveStrength = .constant(1)

        // De près : la caisse (blanche, vitres éclairées la nuit) et la livrée, teinte à la couleur de la ligne.
        var bodies = ModelLayer(id: LayerID.bodies, source: Self.sourceID)
        bodies.minZoom = LiveMapPolicy.modelMinZoom
        bodies.modelId = .expression(get("modele"))
        bodies.modelType = .constant(.common3d)
        bodies.modelRotation = .expression(get("rot"))
        bodies.modelScale = .expression(get("echelle"))
        bodies.modelCastShadows = .constant(true)
        bodies.modelReceiveShadows = .constant(true)
        bodies.modelEmissiveStrength = .constant(0)
        bodies.visibility = .constant(relief ? .visible : .none)

        var liveries = ModelLayer(id: LayerID.liveries, source: Self.sourceID)
        liveries.minZoom = LiveMapPolicy.modelMinZoom
        liveries.modelId = .expression(get("livree"))
        liveries.modelType = .constant(.common3d)
        liveries.modelRotation = .expression(get("rot"))
        liveries.modelScale = .expression(get("echelle"))
        liveries.modelColor = .expression(get("couleur"))
        liveries.modelColorMixIntensity = .constant(1)
        liveries.modelCastShadows = .constant(true)
        liveries.modelReceiveShadows = .constant(true)
        liveries.modelEmissiveStrength = .constant(0)
        liveries.visibility = .constant(relief ? .visible : .none)

        // De loin : un point à la couleur de la ligne (contour blanc pour une position réelle).
        var points = CircleLayer(id: LayerID.points, source: Self.sourceID)
        points.maxZoom = LiveMapPolicy.badgeMinZoom
        points.circleRadius = .expression(get("rayon"))
        points.circleColor = .expression(get("couleur"))
        points.circleStrokeColor = .expression(get("contour"))
        points.circleStrokeWidth = .expression(get("trait"))
        points.circleSortKey = .expression(get("ordre"))
        points.circleEmissiveStrength = .constant(1)

        try? map.addLayer(halo)
        try? map.addLayer(bodies)
        try? map.addLayer(liveries)
        try? map.addLayer(points)
        // Entre les deux : la pastille de la ligne et la flèche du sens de marche ; à plat, aussi de près.
        try? map.addLayer(arrowLayer(LayerID.arrows, minZoom: LiveMapPolicy.badgeMinZoom, maxZoom: LiveMapPolicy.modelMinZoom, visible: true))
        try? map.addLayer(badgeLayer(LayerID.badges, minZoom: LiveMapPolicy.badgeMinZoom, maxZoom: LiveMapPolicy.modelMinZoom, visible: true))
        try? map.addLayer(arrowLayer(LayerID.arrowsFlat, minZoom: LiveMapPolicy.modelMinZoom, maxZoom: 24, visible: !relief))
        try? map.addLayer(badgeLayer(LayerID.badgesFlat, minZoom: LiveMapPolicy.modelMinZoom, maxZoom: 24, visible: !relief))
        // En relief, de près : la pastille du véhicule choisi flotte au-dessus de lui, visible à travers les arbres et
        // les immeubles qui le cachent.
        var chosen = badgeLayer(LayerID.selectedBadge, minZoom: LiveMapPolicy.modelMinZoom, maxZoom: 24, visible: relief)
        chosen.filter = Exp(.eq) { Exp(.get) { "sel" }; 1 }
        chosen.iconAnchor = .constant(.bottom)
        chosen.iconOffset = .constant([0, -16])
        try? map.addLayer(chosen)
    }

    private func badgeLayer(_ id: String, minZoom: Double, maxZoom: Double, visible: Bool) -> SymbolLayer {
        var layer = SymbolLayer(id: id, source: Self.sourceID)
        layer.minZoom = minZoom
        layer.maxZoom = maxZoom
        layer.iconImage = .expression(Exp(.get) { "pastille" })
        layer.iconSize = .expression(Exp(.get) { "taille" })
        layer.iconAllowOverlap = .constant(true)
        layer.iconIgnorePlacement = .constant(true)
        layer.symbolSortKey = .expression(Exp(.get) { "ordre" })
        layer.iconEmissiveStrength = .constant(1)
        layer.iconOcclusionOpacity = .constant(1)
        layer.visibility = .constant(visible ? .visible : .none)
        return layer
    }

    private func arrowLayer(_ id: String, minZoom: Double, maxZoom: Double, visible: Bool) -> SymbolLayer {
        var layer = SymbolLayer(id: id, source: Self.sourceID)
        layer.minZoom = minZoom
        layer.maxZoom = maxZoom
        layer.filter = Exp(.has) { "fleche" }
        layer.iconImage = .expression(Exp(.get) { "fleche" })
        layer.iconSize = .expression(Exp(.get) { "taille" })
        layer.iconRotate = .expression(Exp(.get) { "cap" })
        layer.iconRotationAlignment = .constant(.map)
        layer.iconAllowOverlap = .constant(true)
        layer.iconIgnorePlacement = .constant(true)
        layer.symbolSortKey = .expression(Exp(.get) { "ordre" })
        layer.iconEmissiveStrength = .constant(1)
        layer.iconOcclusionOpacity = .constant(1)
        layer.visibility = .constant(visible ? .visible : .none)
        return layer
    }

    /// Une pastille ou une flèche demandée par la carte, dessinée à la couleur de sa ligne.
    private func addImage(_ id: String) {
        guard let map = mapView?.mapboxMap, !map.imageExists(withId: id) else { return }
        let parts = id.split(separator: "|", maxSplits: 1)
        guard parts.count == 2 else { return }
        let key = String(parts[1])
        let badgeKey = "pastille|" + key
        guard let source = imageSources[badgeKey] else { return }
        let badge = LiveMarkerImages.image(for: source.line, badge: true, observed: source.observed)
        let image = parts[0] == "fleche" ? LiveMarkerImages.arrowImage(for: source.line, around: badge.size) : badge
        try? map.addImage(image, id: id, sdf: false, contentInsets: .zero)
    }

    // MARK: Réponses du serveur

    func apply(generation: Int, response: LiveVehicles) {
        guard generation != applied else { return }
        applied = generation
        let now = Date()
        var seen = Set<String>()
        for vehicle in response.vehicles {
            guard let line = response.lines[vehicle.line] else { continue }
            let track = LiveTrack(vehicle: vehicle, step: response.step)
            guard track.position(at: now) != nil else { continue }
            seen.insert(vehicle.id)
            if let entry = entries[vehicle.id], (entry.vehicle.observed != nil) == (vehicle.observed != nil), entry.line == line {
                entry.previous = entry.track
                // Position estimée : pas de retour en arrière quand son retard grandit, il attend sur place. Recalé
                // par le GPS d'un voyageur : sa vraie position, même en arrière.
                entry.track = vehicle.observed == nil ? track.holding(entry.track.smoothPosition(at: now), at: now) : track
                entry.vehicle = vehicle
                entry.updatedAt = now
            } else if let old = entries[vehicle.id] {
                // Recalé par un voyageur (ou plus) depuis la réponse précédente : la pastille change. Plus recalé :
                // il ne recule pas pour autant.
                let held = vehicle.observed == nil ? track.holding(old.track.smoothPosition(at: now), at: now) : track
                let entry = Entry(vehicle: vehicle, line: line, track: held, heading: old.heading, now: now)
                entry.previous = old.track
                entries[vehicle.id] = entry
                imageSources[entry.badgeID] = (line, vehicle.observed != nil)
            } else {
                // Immobile (à quai, au terminus) : le cap de la voie donné par le serveur, pas le nord.
                let entry = Entry(vehicle: vehicle, line: line, track: track, heading: track.heading(at: now) ?? vehicle.heading ?? 0, now: now)
                entries[vehicle.id] = entry
                imageSources[entry.badgeID] = (line, vehicle.observed != nil)
            }
        }
        // Le véhicule dont la fiche est ouverte reste, même sorti de la zone.
        for id in entries.keys where !seen.contains(id) && id != selectedID {
            entries[id] = nil
        }
        render(at: now)
        if let id = pendingFocus, entries[id] != nil {
            pendingFocus = nil
            // Hors de la mise à jour de la vue SwiftUI en cours.
            Task { @MainActor [weak self] in self?.open(id) }
        }
    }

    /// Le véhicule d'une Live Activity touchée : la carte vole jusqu'à lui ; sa fiche s'ouvre dès qu'il est dessiné.
    func focus(on id: String, near position: LigneCore.Coordinate?) {
        if entries[id] != nil {
            open(id)
            return
        }
        pendingFocus = id
        guard let mapView, let position else { return }
        shouldCenterOnUser = false
        centerOnNextFix = false
        follow = nil
        let zoom = max(Double(mapView.mapboxMap.cameraState.zoom), options.relief ? 16.2 : 15.5)
        let camera = CameraOptions(center: CLLocationCoordinate2D(latitude: position.latitude, longitude: position.longitude),
                                   zoom: CGFloat(zoom), pitch: options.relief ? Self.reliefPitch : 0)
        animateCamera(camera, duration: 1.6, fly: true)
    }

    #if DEBUG
    private var selectedForCapture = false

    /// Photos de la carte (CI) : la fiche du véhicule le plus proche du centre, dès les premiers véhicules dessinés — un
    /// train, un RER ou un métro plutôt qu'un bus.
    private func selectForCaptureIfNeeded() {
        guard !selectedForCapture, MapCaptureMode.shot?.selectsVehicle == true, let mapView, !placements.isEmpty else { return }
        let center = mapView.mapboxMap.cameraState.center
        let scale = cos(center.latitude * .pi / 180)
        let best = placements.min { a, b in
            func score(_ placement: Placement) -> Double {
                let dx = (placement.coordinate.longitude - center.longitude) * scale
                let dy = placement.coordinate.latitude - center.latitude
                return (dx * dx + dy * dy).squareRoot() / Double(1 + placement.priority)
            }
            return score(a.value) < score(b.value)
        }
        guard let id = best?.key else { return }
        selectedForCapture = true
        // Hors de la mise à jour de la vue SwiftUI en cours.
        Task { @MainActor [weak self] in self?.open(id) }
    }
    #endif

    // MARK: Animation

    func setActive(_ active: Bool) {
        guard active != self.active else { return }
        self.active = active
        if active {
            startTicking()
            render(at: Date())
        } else {
            stopTicking()
        }
    }

    private func startTicking() {
        guard displayLink == nil else { return }
        let link = CADisplayLink(target: LiveMapTicker(owner: self), selector: #selector(LiveMapTicker.tick(_:)))
        link.preferredFrameRateRange = Self.frameRange(for: frameInterval)
        // Mode « common » : les véhicules avancent aussi pendant qu'on fait glisser la carte.
        link.add(to: .main, forMode: .common)
        displayLink = link
    }

    private func stopTicking() {
        displayLink?.invalidate()
        displayLink = nil
    }

    private var frameInterval: TimeInterval {
        let zoom = mapView.map { Double($0.mapboxMap.cameraState.zoom) } ?? 12
        var following = false
        if case .vehicle = follow { following = true }
        return LiveMapPolicy.frameInterval(zoom: zoom, models: options.relief, following: following,
                                           reduced: Effects.shared.reduced)
    }

    private static func frameRange(for interval: TimeInterval) -> CAFrameRateRange {
        let fps = Float(max(1, min(30, (1 / interval).rounded())))
        let preferred = max(fps, 4)
        return CAFrameRateRange(minimum: max(1, preferred / 2), maximum: preferred, preferred: preferred)
    }

    /// Un pas de l'animation : le rythme suit le zoom (voir `LiveMapPolicy.frameInterval`).
    fileprivate func frame() {
        let interval = frameInterval
        if let link = displayLink {
            let range = Self.frameRange(for: interval)
            let current = link.preferredFrameRateRange
            if current.maximum != range.maximum || current.preferred != range.preferred {
                link.preferredFrameRateRange = range
            }
        }
        let now = CACurrentMediaTime()
        guard now - lastFrame >= interval * 0.9 else { return }
        lastFrame = now
        let date = Date()
        if date.timeIntervalSince(lastAmbianceCheck) > 60 { applyAmbiance(force: false) }
        render(at: date)
    }

    /// Dessine chaque véhicule à sa position du moment (trajectoire adoucie), puis garde le véhicule suivi en place.
    /// Une trajectoire périmée (plus de réponse depuis plusieurs minutes) retire le véhicule plutôt que de le
    /// laisser immobile à tort.
    private func render(at now: Date) {
        guard styleReady, let mapView else { return }
        let map: MapboxMap = mapView.mapboxMap
        let zoom = Double(map.cameraState.zoom)
        let relief = options.relief
        let dark = ambiance.isDark
        var features: [Feature] = []
        features.reserveCapacity(entries.count)
        var stale: [String] = []
        placements.removeAll(keepingCapacity: true)
        let board = currentBoard(at: now)

        for (id, entry) in entries {
            guard var position = entry.track.smoothPosition(at: now) else {
                if id != selectedID { stale.append(id) }
                continue
            }
            // À l'arrêt pendant toute la trajectoire : le long de la voie, dans le sens de la course (cap du serveur),
            // sinon le dernier cap connu.
            var heading = entry.track.smoothHeading(at: now) ?? entry.vehicle.heading ?? entry.heading
            let blend = now.timeIntervalSince(entry.updatedAt) / Self.blendDuration
            if blend < 1, let previous = entry.previous, let old = previous.smoothPosition(at: now) {
                let t = blend * blend * (3 - 2 * blend)
                position = LigneCore.Coordinate(latitude: old.latitude + (position.latitude - old.latitude) * t,
                                                longitude: old.longitude + (position.longitude - old.longitude) * t)
                if let oldHeading = previous.smoothHeading(at: now) { heading = Self.mix(oldHeading, heading, t) }
            } else if entry.previous != nil {
                entry.previous = nil
            }
            if id == boardedID, let board {
                // À bord : le véhicule est là où est l'iPhone (il y glisse en une seconde), dans le sens de sa route.
                let t = min(1, now.timeIntervalSince(boardedSince))
                position = Self.lerp(position, board.position, t * t * (3 - 2 * t))
                heading = entry.track.path?.heading(near: board.position) ?? board.heading ?? heading
                boardedShown = position
            } else if let released, released.id == id {
                // Descendu (ou GPS perdu) : il retourne à sa position estimée en une seconde et demie.
                let t = now.timeIntervalSince(released.at) / 1.5
                if t < 1 {
                    position = Self.lerp(released.from, position, t * t * (3 - 2 * t))
                } else {
                    self.released = nil
                }
            }
            entry.heading = heading

            let selected = id == selectedID
            let observed = entry.vehicle.observed != nil
            let scale = relief ? LiveMapPolicy.modelScale(zoom: zoom, length: entry.model.length, latitude: position.latitude) : 1
            let coordinate = CLLocationCoordinate2D(latitude: position.latitude, longitude: position.longitude)
            let priority = entry.line.mapPriority
            let length = entry.model.length * scale
            placements[id] = Placement(coordinate: coordinate, heading: heading, length: length, priority: priority)

            let radius = entry.line.mapDotRadius
            let models = relief && zoom >= LiveMapPolicy.modelMinZoom
            // Le halo marque le véhicule sans couvrir le quartier : un RER de 225 m le ferait large de 130 points.
            let halo = models
                ? max(18, min(34, length / LiveMapPolicy.metersPerPoint(zoom: zoom, latitude: position.latitude) * 0.3 + 10))
                : (zoom >= LiveMapPolicy.badgeMinZoom ? 22 : radius + 7)
            var properties: JSONObject = [
                "modele": .string(dark ? entry.model.name + "-nuit" : entry.model.name),
                "livree": .string(entry.model.name + "-livree"),
                "couleur": .string(entry.color),
                "rot": .array([.number(0), .number(0), .number(heading)]),
                "echelle": .array([.number(scale), .number(scale), .number(scale)]),
                "pastille": .string(entry.badgeID),
                "taille": .number(selected ? 1.3 : 1),
                "rayon": .number(selected ? radius * 1.5 : radius),
                "contour": .string(observed ? "#FFFFFF" : "rgba(0,0,0,0.7)"),
                "trait": .number(observed ? 2.5 : 1.5),
                "ordre": .number(Double(priority) + (selected ? 10 : 0)),
                "sel": .number(selected ? 1 : 0),
                "halo": .number(halo),
            ]
            // La flèche du sens de marche, seulement quand le véhicule roule.
            if entry.track.heading(at: now) != nil {
                properties["fleche"] = .string(entry.arrowID)
                properties["cap"] = .number(heading)
            }
            var feature = Feature(geometry: Point(coordinate))
            feature.identifier = .string(id)
            feature.properties = properties
            features.append(feature)
        }
        for id in stale { entries[id] = nil }
        if !(features.isEmpty && sourceEmpty) {
            map.updateGeoJSONSource(withId: Self.sourceID, geoJSON: .featureCollection(FeatureCollection(features: features)))
            sourceEmpty = features.isEmpty
        }

        // La carte suit le véhicule choisi : il reste au même endroit de l'écran, au-dessus de sa fiche.
        if case .vehicle(let id) = follow, let placement = placements[id], !cameraBusy {
            map.setCamera(to: CameraOptions(center: placement.coordinate, padding: padding))
        }
        #if DEBUG
        selectForCaptureIfNeeded()
        #endif
    }

    /// À bord d'un trajet guidé : l'iPhone, le sens où il avance, et le véhicule où l'on est (le même tant qu'il reste
    /// plausible). nil hors d'un trajet à bord, ou sans GPS.
    private func currentBoard(at now: Date) -> LiveOnBoard? {
        guard let raw = onBoard?() else {
            boardTrail = nil
            boardHeading = nil
            release(at: now)
            return nil
        }
        if let trail = boardTrail {
            if trail.distance(to: raw.position) > 8 {
                boardHeading = trail.bearing(to: raw.position)
                boardTrail = raw.position
            }
        } else {
            boardTrail = raw.position
        }
        let board = LiveOnBoard(line: raw.line, position: raw.position, heading: boardHeading)
        var candidates: [LiveOnBoard.Candidate] = []
        for (id, entry) in entries where entry.vehicle.line == board.line {
            guard let position = entry.track.smoothPosition(at: now) else { continue }
            candidates.append(LiveOnBoard.Candidate(id: id, line: entry.vehicle.line, position: position,
                                                    heading: entry.track.smoothHeading(at: now)))
        }
        let found = board.vehicle(among: candidates, previous: boardedID)
        if found != boardedID {
            release(at: now)
            boardedID = found
            boardedSince = now
        }
        return board
    }

    private func release(at now: Date) {
        if let id = boardedID, let from = boardedShown { released = (id, from, now) }
        boardedID = nil
        boardedShown = nil
    }

    private static func lerp(_ a: LigneCore.Coordinate, _ b: LigneCore.Coordinate, _ t: Double) -> LigneCore.Coordinate {
        LigneCore.Coordinate(latitude: a.latitude + (b.latitude - a.latitude) * t, longitude: a.longitude + (b.longitude - a.longitude) * t)
    }

    /// Mélange de deux caps (degrés) par le plus court chemin.
    private static func mix(_ a: Double, _ b: Double, _ t: Double) -> Double {
        var delta = (b - a).truncatingRemainder(dividingBy: 360)
        if delta > 180 { delta -= 360 }
        if delta < -180 { delta += 360 }
        return (a + delta * t + 360).truncatingRemainder(dividingBy: 360)
    }

    // MARK: Ambiance

    func setOptions(_ new: LiveMapOptions) {
        guard new != options else { return }
        let old = options
        options = new
        if new.relief != old.relief { applyRelief() }
        if new.light != old.light || new.relief != old.relief { applyAmbiance(force: true) }
        if new.weather != old.weather { applyWeather() }
        render(at: Date())
    }

    func setWeather(_ weather: MapWeather?) {
        guard weather != self.weather else { return }
        self.weather = weather
        applyWeather()
    }

    private static func ambiance(for light: LiveMapOptions.Light, at center: CLLocationCoordinate2D) -> MapAmbiance {
        switch light {
        case .day: return .day
        case .night: return .night
        case .automatic: return MapAmbiance.at(Date(), latitude: center.latitude, longitude: center.longitude)
        }
    }

    /// Jour, aube, crépuscule ou nuit (d'après le soleil, revu chaque minute) : la lumière de la carte, les
    /// fenêtres des immeubles et celles des véhicules, allumées le soir.
    private func applyAmbiance(force: Bool) {
        lastAmbianceCheck = Date()
        guard let mapView else { return }
        let next = Self.ambiance(for: options.light, at: mapView.mapboxMap.cameraState.center)
        guard force || next != ambiance else { return }
        ambiance = next
        let map: MapboxMap = mapView.mapboxMap
        map.mapStyle = mapStyle
        guard styleReady else { return }
        // La nuit, la livrée reste lisible (un peu de lumière propre) ; la caisse prend la lumière de la scène.
        try? map.setLayerProperty(for: LayerID.liveries, property: "model-emissive-strength", value: next.isDark ? 0.45 : 0)
        try? map.setLayerProperty(for: LayerID.bodies, property: "model-emissive-strength", value: next.isDark ? 0.12 : 0)
        applyWeather()
    }

    /// Relief : bâtiments et véhicules en 3D, carte inclinée ; à plat : vue d'aplomb et pastilles à tous les zooms.
    private func applyRelief() {
        guard let mapView else { return }
        let relief = options.relief
        let map: MapboxMap = mapView.mapboxMap
        mapView.gestures.options.pitchEnabled = relief
        try? map.setCameraBounds(with: cameraBounds)
        if styleReady {
            for id in [LayerID.bodies, LayerID.liveries, LayerID.selectedBadge] {
                try? map.setLayerProperty(for: id, property: "visibility", value: relief ? "visible" : "none")
            }
            for id in [LayerID.arrowsFlat, LayerID.badgesFlat] {
                try? map.setLayerProperty(for: id, property: "visibility", value: relief ? "none" : "visible")
            }
        }
        animateCamera(CameraOptions(pitch: relief ? Self.reliefPitch : 0), duration: 0.6)
    }

    /// La pluie, la neige ou la brume qu'il fait à Paris, si le réglage est activé.
    private func applyWeather() {
        guard styleReady, let map = mapView?.mapboxMap else { return }
        let shown = options.weather ? weather.flatMap { $0.isVisible ? $0 : nil } : nil
        let intensity = shown?.intensity ?? 0
        let dark = ambiance.isDark

        if shown?.kind == .rain {
            var rain = Rain()
            rain.density = .expression(Exp(.interpolate) { Exp(.linear); Exp(.zoom); 11; 0.0; 13; 0.25 + 0.5 * intensity })
            rain.intensity = .constant(0.5 + 0.5 * intensity)
            rain.color = .constant(StyleColor(dark ? UIColor(red: 0.45, green: 0.48, blue: 0.55, alpha: 1)
                                                   : UIColor(red: 0.66, green: 0.68, blue: 0.74, alpha: 1)))
            rain.opacity = .constant(0.7)
            rain.vignette = .expression(Exp(.interpolate) { Exp(.linear); Exp(.zoom); 11; 0.0; 13; 0.5 + 0.5 * intensity })
            rain.vignetteColor = .constant(StyleColor(UIColor(white: 0.27, alpha: 1)))
            rain.direction = .constant([0, 80])
            rain.dropletSize = .constant([2.6, 18.2])
            rain.distortionStrength = .constant(0.7)
            rain.centerThinning = .constant(0)
            try? map.setRain(rain)
        } else {
            try? map.removeRain()
        }

        if shown?.kind == .snow {
            var snow = Snow()
            snow.density = .expression(Exp(.interpolate) { Exp(.linear); Exp(.zoom); 11; 0.0; 13; 0.35 + 0.5 * intensity })
            snow.intensity = .constant(1)
            snow.centerThinning = .constant(0.1)
            snow.direction = .constant([0, 50])
            snow.opacity = .constant(1)
            snow.color = .constant(StyleColor(UIColor.white))
            snow.flakeSize = .constant(0.71)
            snow.vignette = .expression(Exp(.interpolate) { Exp(.linear); Exp(.zoom); 11; 0.0; 13; 0.3 })
            snow.vignetteColor = .constant(StyleColor(UIColor.white))
            try? map.setSnow(snow)
        } else {
            try? map.removeSnow()
        }

        if shown?.kind == .fog {
            var fog = Atmosphere()
            fog.range = .constant([0.2, 1.2 + (1 - intensity) * 3])
            let color = dark ? UIColor(white: 0.16, alpha: 1) : UIColor(white: 0.83, alpha: 1)
            fog.color = .constant(StyleColor(color))
            fog.highColor = .constant(StyleColor(color))
            fog.horizonBlend = .constant(0.35)
            try? map.setAtmosphere(fog)
            fogShown = true
        } else if fogShown {
            try? map.removeAtmosphere()
            fogShown = false
        }
    }

    // MARK: Sélection et caméra

    func syncSelection(_ id: String?) {
        if id == nil, selectedID != nil {
            selectedID = nil
            // Fiche fermée : la carte ne suit plus le véhicule.
            if case .vehicle = follow { follow = nil }
            render(at: Date())
        } else if let id, id != selectedID {
            selectedID = id
            render(at: Date())
        }
    }

    func setBottomInset(_ inset: CGFloat) {
        guard abs(inset - bottomInset) > 0.5 else { return }
        bottomInset = inset
        // Le logo et les mentions de Mapbox restent visibles, juste au-dessus de la fiche.
        mapView?.ornaments.options.logo.margins = CGPoint(x: 10, y: inset > 0 ? inset - 4 : 8)
        mapView?.ornaments.options.attributionButton.margins = CGPoint(x: 96, y: inset > 0 ? inset - 6 : 6)
        updateFocalPoint()
        if follow != nil {
            animateCamera(CameraOptions(padding: padding), duration: 0.35)
        } else if inset == 0, let mapView, mapView.mapboxMap.cameraState.padding != .zero {
            animateCamera(CameraOptions(padding: .zero), duration: 0.35)
        }
    }

    /// Ce que la carte suit reste au milieu de la partie visible : sous l'en-tête, au-dessus de la fiche et de la barre
    /// d'onglets (la carte passe dessous).
    private var padding: UIEdgeInsets {
        UIEdgeInsets(top: 100, left: 0, bottom: bottomInset + (mapView?.safeAreaInsets.bottom ?? 0), right: 0)
    }

    /// Pincer pour zoomer ou tourner la carte garde en place ce qu'elle suit.
    private func updateFocalPoint() {
        guard let mapView else { return }
        if follow != nil {
            let rect = mapView.bounds.inset(by: padding)
            mapView.gestures.options.focalPoint = CGPoint(x: rect.midX, y: rect.midY)
            mapView.gestures.options.pinchPanEnabled = false
        } else {
            mapView.gestures.options.focalPoint = nil
            mapView.gestures.options.pinchPanEnabled = true
        }
    }

    private func animateCamera(_ camera: CameraOptions, duration: TimeInterval, fly: Bool = false) {
        guard let mapView else { return }
        cameraAnimations += 1
        let done: AnimationCompletion = { [weak self] _ in
            guard let self else { return }
            self.cameraAnimations = max(0, self.cameraAnimations - 1)
            // Où la caméra s'est posée (la carte animée n'est jamais « au repos » pour le dire).
            if self.cameraAnimations == 0 { self.reportRegion(force: true) }
        }
        if fly {
            mapView.camera.fly(to: camera, duration: duration, completion: done)
        } else {
            mapView.camera.ease(to: camera, duration: duration, curve: .easeInOut, completion: done)
        }
    }

    /// Suivre le véhicule (fiche ouverte) : la carte s'en approche, en relief, puis le garde au-dessus de la fiche.
    func center(on id: String) {
        guard let mapView, let entry = entries[id] else { return }
        follow = .vehicle(id)
        let state = mapView.mapboxMap.cameraState
        let near = Double(state.zoom) >= LiveMapPolicy.badgeMinZoom
        let duration: TimeInterval = near ? 0.8 : 1.6
        guard let target = entry.track.smoothPosition(at: Date().addingTimeInterval(duration)) else { return }
        let zoom = max(Double(state.zoom), options.relief ? 16.6 : 15.5)
        let pitch = options.relief ? max(state.pitch, Self.reliefPitch) : 0
        animateCamera(CameraOptions(center: CLLocationCoordinate2D(latitude: target.latitude, longitude: target.longitude),
                                    padding: padding, zoom: zoom, pitch: pitch),
                      duration: duration, fly: !near)
    }

    /// Suivre votre position : de loin, on se rapproche ; sinon le zoom choisi est gardé.
    func centerOnUser() {
        guard let mapView else { return }
        follow = .user
        guard let location = mapView.location.latestLocation else {
            centerOnNextFix = true
            return
        }
        let zoom = max(Double(mapView.mapboxMap.cameraState.zoom), 15.5)
        animateCamera(CameraOptions(center: location.coordinate, padding: padding, zoom: zoom), duration: 0.8)
    }

    func setShowsUser(_ shows: Bool) {
        guard shows != showsUser, let mapView else { return }
        showsUser = shows
        if shows {
            var puck = Puck2DConfiguration.makeDefault(showBearing: true)
            puck.pulsing = .default
            mapView.location.options = LocationOptions(puckType: .puck2D(puck), puckBearing: .heading, puckBearingEnabled: true)
            locationObserver = mapView.location.onLocationChange.observe { [weak self] locations in
                guard let location = locations.last else { return }
                self?.userMoved(to: location.coordinate)
            }
        } else {
            // Hors de l'écran, plus de localisation.
            mapView.location.options = LocationOptions(puckType: nil)
            locationObserver = nil
        }
    }

    private func userMoved(to coordinate: CLLocationCoordinate2D) {
        if centerOnNextFix {
            centerOnNextFix = false
            centerOnUser()
            return
        }
        // À l'ouverture, la carte se pose sur vous et vous suit (si vous êtes en Île-de-France), tant qu'on ne l'a
        // pas fait glisser.
        if shouldCenterOnUser {
            shouldCenterOnUser = false
            guard selectedID == nil, Self.isInIleDeFrance(coordinate) else { return }
            follow = .user
            animateCamera(CameraOptions(center: coordinate, padding: padding, zoom: 16.3), duration: 1.0)
            return
        }
        guard follow == .user, !cameraBusy, let mapView, Self.isInIleDeFrance(coordinate) else { return }
        // On attend que vous vous éloigniez un peu du centre : une carte sans cesse en mouvement chauffe l'iPhone.
        let rect = mapView.bounds.inset(by: padding)
        let desired = CGPoint(x: rect.midX, y: rect.midY)
        let point = mapView.mapboxMap.point(for: coordinate)
        let distance = hypot(point.x - desired.x, point.y - desired.y)
        guard distance > max(24, min(rect.width, rect.height) * 0.15) else { return }
        animateCamera(CameraOptions(center: coordinate, padding: padding), duration: 0.6)
    }

    private static func isInIleDeFrance(_ coordinate: CLLocationCoordinate2D) -> Bool {
        (48.1...49.25).contains(coordinate.latitude) && (1.4...3.6).contains(coordinate.longitude)
    }

    // MARK: Zone pour le serveur

    /// La zone autour du centre de la carte (une carte inclinée va jusqu'à l'horizon : on n'en garde que les
    /// abords), envoyée au magasin à chaque arrêt de la carte et, pendant qu'elle bouge, quand elle a assez changé.
    private func reportRegion(force: Bool) {
        guard let mapView, mapView.bounds.width > 50, mapView.bounds.height > 100 else { return }
        let map: MapboxMap = mapView.mapboxMap
        let state = map.cameraState
        let zoom = Double(state.zoom)
        let width = Double(mapView.bounds.width)
        let flat = LiveMapPolicy.flatSpan(zoom: zoom, widthPoints: width)
        let now = Date()
        let view = [state.center.latitude, state.center.longitude, zoom, Double(state.bearing), Double(state.pitch),
                    width, Double(mapView.bounds.height)]
        // Exactement la même vue, redite (carte de nouveau au repos, geste sans mouvement) : rien de neuf à demander ;
        // la redire relancerait la demande en cours au serveur.
        if let last = lastRegion, last.view == view { return }
        if !force, let last = lastRegion {
            let moved = abs(state.center.latitude - last.center.latitude) + abs(state.center.longitude - last.center.longitude)
            guard now.timeIntervalSince(last.date) > 0.5, moved > flat * 0.6 || abs(zoom - last.zoom) > 0.6 else { return }
        }
        lastRegion = (state.center, zoom, now, view)
        let visible = map.coordinateBounds(for: mapView.bounds)
        let span = LiveMapPolicy.cappedSpan(visibleLongitudeSpan: visible.east - visible.west,
                                            visibleLatitudeSpan: visible.north - visible.south,
                                            zoom: zoom, widthPoints: width, latitude: state.center.latitude)
        store.regionChanged(LiveMapRegion(center: LigneCore.Coordinate(latitude: state.center.latitude, longitude: state.center.longitude),
                                          latitudeSpan: span.latitude, longitudeSpan: span.longitude, scaleSpan: flat))
    }

    // MARK: Toucher

    /// Le véhicule le plus proche du doigt : de près, le long de sa caisse ; de loin, sa pastille ou son point.
    /// À côté de tout véhicule, la fiche ouverte se ferme.
    private func tapped(at point: CGPoint) -> Bool {
        guard let id = vehicle(at: point), let entry = entries[id] else {
            if selectedID != nil {
                onSelect?(nil)
                return true
            }
            return false
        }
        open(id, entry: entry)
        return true
    }

    /// Ouvre la fiche de ce véhicule ; la carte le suit tant qu'elle est ouverte, au-dessus d'elle.
    private func open(_ id: String, entry: Entry? = nil) {
        guard let entry = entry ?? entries[id] else { return }
        selectedID = id
        shouldCenterOnUser = false
        centerOnNextFix = false
        onSelect?(LiveMapSelection(vehicle: entry.vehicle, line: entry.line))
        center(on: id)
        render(at: Date())
    }

    private func vehicle(at point: CGPoint) -> String? {
        guard let mapView, !placements.isEmpty else { return nil }
        let map: MapboxMap = mapView.mapboxMap
        let zoom = Double(map.cameraState.zoom)
        let models = options.relief && zoom >= LiveMapPolicy.modelMinZoom
        let ids = Array(placements.keys)
        let finger = (x: Double(point.x), y: Double(point.y))
        let area = mapView.bounds.insetBy(dx: -60, dy: -60)
        var candidates: [(id: String, distance: Double, priority: Int)] = []
        if models {
            var ends: [CLLocationCoordinate2D] = []
            ends.reserveCapacity(ids.count * 2)
            for id in ids {
                guard let placement = placements[id] else { continue }
                let center = LigneCore.Coordinate(latitude: placement.coordinate.latitude, longitude: placement.coordinate.longitude)
                let front = center.offset(meters: placement.length / 2, bearing: placement.heading)
                let back = center.offset(meters: -placement.length / 2, bearing: placement.heading)
                ends.append(CLLocationCoordinate2D(latitude: front.latitude, longitude: front.longitude))
                ends.append(CLLocationCoordinate2D(latitude: back.latitude, longitude: back.longitude))
            }
            let screen = map.points(for: ends)
            guard screen.count == ids.count * 2 else { return nil }
            for (index, id) in ids.enumerated() {
                let a = screen[2 * index]
                let b = screen[2 * index + 1]
                guard area.contains(a) || area.contains(b), let placement = placements[id] else { continue }
                let distance = LiveMapHitTest.distance(finger, toSegment: (Double(a.x), Double(a.y)), (Double(b.x), Double(b.y)))
                candidates.append((id, distance, placement.priority))
            }
            return LiveMapHitTest.best(candidates, tolerance: 26)
        }
        let screen = map.points(for: ids.compactMap { placements[$0]?.coordinate })
        guard screen.count == ids.count else { return nil }
        for (index, id) in ids.enumerated() {
            let p = screen[index]
            guard area.contains(p), let placement = placements[id] else { continue }
            candidates.append((id, hypot(Double(p.x) - finger.x, Double(p.y) - finger.y), placement.priority))
        }
        return LiveMapHitTest.best(candidates, tolerance: zoom >= LiveMapPolicy.badgeMinZoom ? 24 : 16)
    }
}

// MARK: Gestes

extension LiveMapboxCoordinator: GestureManagerDelegate {
    nonisolated func gestureManager(_ gestureManager: GestureManager, didBegin gestureType: GestureType) {
        MainActor.assumeIsolated { self.gestureBegan(gestureType) }
    }

    nonisolated func gestureManager(_ gestureManager: GestureManager, didEnd gestureType: GestureType, willAnimate: Bool) {
        MainActor.assumeIsolated { self.gestureEnded(gestureType, animating: willAnimate) }
    }

    nonisolated func gestureManager(_ gestureManager: GestureManager, didEndAnimatingFor gestureType: GestureType) {
        MainActor.assumeIsolated { self.gestureEnded(gestureType, animating: false) }
    }

    private func gestureBegan(_ type: GestureType) {
        guard type != .singleTap else { return }
        gestures.insert(type)
        // Un glissement d'un doigt arrête le suivi (de votre position ou d'un véhicule) ; zoomer, non.
        if type == .pan {
            shouldCenterOnUser = false
            centerOnNextFix = false
            follow = nil
        }
    }

    private func gestureEnded(_ type: GestureType, animating: Bool) {
        guard !animating else { return }
        gestures.remove(type)
        // Où le geste a laissé la carte (la carte animée n'est jamais « au repos » pour le dire).
        if type != .singleTap { reportRegion(force: true) }
    }
}

/// Le relais de l'horloge d'affichage (CADisplayLink garde sa cible : celle-ci ne garde pas la carte).
@MainActor
private final class LiveMapTicker: NSObject {
    weak var owner: LiveMapboxCoordinator?

    init(owner: LiveMapboxCoordinator) {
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
