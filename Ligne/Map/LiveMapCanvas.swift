import CoreLocation
import LigneCore
import MapKit
import SwiftUI
import UIKit

/// La carte des véhicules (MapKit) : des centaines de pastilles qui avancent chaque seconde, ce que la carte
/// SwiftUI ne fait pas de façon fluide. Chaque véhicule glisse en ligne droite d'un point de sa trajectoire au
/// suivant (animation linéaire d'une seconde), ce qui donne un mouvement continu sans redessiner la carte.
struct LiveMapCanvas: UIViewRepresentable {
    let store: LiveMapStore
    /// Change à chaque nouvelle réponse du serveur (lu ici pour que SwiftUI mette la carte à jour).
    let generation: Int
    let active: Bool
    /// Le point bleu de MapKit, seulement carte à l'écran et localisation déjà autorisée.
    let showsUser: Bool
    let selectedID: String?
    let initialCenter: Coordinate?
    let onSelect: (LiveMapSelection) -> Void

    static let paris = CLLocationCoordinate2D(latitude: 48.8566, longitude: 2.3470)

    func makeCoordinator() -> LiveMapCoordinator {
        LiveMapCoordinator(store: store)
    }

    func makeUIView(context: Context) -> MKMapView {
        // Une taille de départ plausible : la zone posée avant la mise en page garde ainsi son échelle.
        let map = MKMapView(frame: CGRect(x: 0, y: 0, width: 390, height: 700))
        map.delegate = context.coordinator
        map.overrideUserInterfaceStyle = .dark
        let configuration = MKStandardMapConfiguration(elevationStyle: .flat, emphasisStyle: .muted)
        // Les gares et stations restent sur le fond de carte : elles aident à se repérer.
        configuration.pointOfInterestFilter = MKPointOfInterestFilter(including: [.publicTransport])
        configuration.showsTraffic = false
        map.preferredConfiguration = configuration
        // Carte toujours nord en haut, à plat : les flèches des véhicules se lisent d'un coup d'œil.
        map.isRotateEnabled = false
        map.isPitchEnabled = false
        map.showsCompass = false
        map.register(LiveVehicleView.self, forAnnotationViewWithReuseIdentifier: LiveVehicleView.reuseID)
        // Un glissement d'un doigt arrête le suivi (de votre position ou d'un véhicule) ; zoomer à deux doigts, non.
        let pan = UIPanGestureRecognizer(target: context.coordinator, action: #selector(LiveMapCoordinator.userPanned(_:)))
        pan.maximumNumberOfTouches = 1
        pan.cancelsTouchesInView = false
        pan.delegate = context.coordinator
        map.addGestureRecognizer(pan)
        // L'Île-de-France et ses abords.
        map.setCameraBoundary(MKMapView.CameraBoundary(coordinateRegion: MKCoordinateRegion(
            center: CLLocationCoordinate2D(latitude: 48.70, longitude: 2.50),
            span: MKCoordinateSpan(latitudeDelta: 1.5, longitudeDelta: 2.6))), animated: false)
        map.setCameraZoomRange(MKMapView.CameraZoomRange(minCenterCoordinateDistance: 300, maxCenterCoordinateDistance: 140_000),
                               animated: false)
        let region: MKCoordinateRegion
        if let initialCenter {
            region = MKCoordinateRegion(center: initialCenter.cl, span: MKCoordinateSpan(latitudeDelta: 0.025, longitudeDelta: 0.035))
        } else {
            region = MKCoordinateRegion(center: Self.paris, span: MKCoordinateSpan(latitudeDelta: 0.09, longitudeDelta: 0.13))
        }
        map.setRegion(region, animated: false)
        context.coordinator.attach(map, centeredOnUser: initialCenter != nil)
        return map
    }

    func updateUIView(_ map: MKMapView, context: Context) {
        let coordinator = context.coordinator
        coordinator.onSelect = onSelect
        coordinator.apply(generation: generation, response: store.response)
        coordinator.setActive(active)
        coordinator.setShowsUser(showsUser)
        coordinator.syncSelection(selectedID)
    }

    static func dismantleUIView(_ map: MKMapView, coordinator: LiveMapCoordinator) {
        coordinator.setActive(false)
        map.showsUserLocation = false
    }
}

/// Les pastilles de la carte : ajoutées, déplacées et retirées au fil des réponses du serveur ; et la caméra,
/// qui suit votre position ou le véhicule dont la fiche est ouverte sans qu'on ait à toucher « Centrer ».
@MainActor
final class LiveMapCoordinator: NSObject, MKMapViewDelegate, UIGestureRecognizerDelegate, LiveMapControlling {
    private let store: LiveMapStore
    private weak var map: MKMapView?
    var onSelect: ((LiveMapSelection) -> Void)?
    private var annotations: [String: LiveVehicleAnnotation] = [:]
    private var applied = -1
    private var timer: Timer?
    /// Numéros de ligne et flèches (de près), ou simples points (de loin).
    private var badges = false
    private var selectedID: String?
    /// Le véhicule à retrouver (Live Activity touchée) : sa fiche s'ouvre dès qu'il est sur la carte.
    private var pendingFocus: String?
    /// Centrer la carte sur la première position connue, tant qu'on n'a pas fait glisser la carte.
    private var shouldCenterOnUser = true
    private var centerOnNextFix = false
    /// Ce que la carte suit : un glissement d'un doigt l'arrête (le zoom, non).
    private var follow: LiveMapFollow? {
        didSet {
            guard follow != oldValue else { return }
            // Hors de la mise à jour de la vue en cours (les boutons suivent au tour suivant).
            let value = follow
            Task { @MainActor [weak self] in self?.store.followChanged(value) }
        }
    }

    init(store: LiveMapStore) {
        self.store = store
        super.init()
    }

    private var tickInterval: TimeInterval {
        LiveMapPolicy.tickInterval(badges: badges, reduced: Effects.shared.reduced)
    }

    func attach(_ map: MKMapView, centeredOnUser: Bool) {
        self.map = map
        store.map = self
        badges = map.region.span.longitudeDelta <= LiveMapPolicy.badgeMaxSpan
        shouldCenterOnUser = !centeredOnUser
        if centeredOnUser { follow = .user }
    }

    // MARK: Réponses du serveur

    func apply(generation: Int, response: LiveVehicles) {
        guard generation != applied, let map else { return }
        applied = generation
        let now = Date()
        var seen = Set<String>()
        var added: [LiveVehicleAnnotation] = []
        for vehicle in response.vehicles {
            guard let line = response.lines[vehicle.line] else { continue }
            let track = LiveTrack(vehicle: vehicle, step: response.step)
            guard let position = track.position(at: now) else { continue }
            seen.insert(vehicle.id)
            if let annotation = annotations[vehicle.id] {
                let wasObserved = annotation.vehicle.observed != nil
                // Position estimée : pas de retour en arrière quand son retard grandit, il attend sur place. Recalé
                // par le GPS d'un voyageur : sa vraie position, même en arrière.
                let shown = LigneCore.Coordinate(latitude: annotation.coordinate.latitude, longitude: annotation.coordinate.longitude)
                annotation.update(vehicle: vehicle, line: line, track: vehicle.observed == nil ? track.holding(shown, at: now) : track)
                // Recalé par un voyageur (ou plus) depuis la réponse précédente : la pastille change.
                if wasObserved != (vehicle.observed != nil), let view = map.view(for: annotation) as? LiveVehicleView {
                    view.configure(annotation, badge: badges, heading: badges ? track.heading(at: now) : nil)
                }
            } else {
                let annotation = LiveVehicleAnnotation(vehicle: vehicle, line: line, track: track, coordinate: position.cl)
                annotations[vehicle.id] = annotation
                added.append(annotation)
            }
        }
        // Le véhicule dont la fiche est ouverte reste, même sorti de la zone.
        let gone = annotations.values.filter { !seen.contains($0.vehicle.id) && $0.vehicle.id != selectedID }
        for annotation in gone { annotations[annotation.vehicle.id] = nil }
        if !gone.isEmpty { map.removeAnnotations(gone) }
        if !added.isEmpty { map.addAnnotations(added) }
        tick()
        if let id = pendingFocus, let annotation = annotations[id] {
            pendingFocus = nil
            // Hors de la mise à jour de la vue en cours.
            Task { @MainActor [weak map] in map?.selectAnnotation(annotation, animated: true) }
        }
    }

    func focus(on id: String, near position: Coordinate?) {
        guard let map else { return }
        if let annotation = annotations[id] {
            map.selectAnnotation(annotation, animated: true)
            return
        }
        pendingFocus = id
        guard let position else { return }
        shouldCenterOnUser = false
        centerOnNextFix = false
        follow = nil
        map.setRegion(MKCoordinateRegion(center: position.cl, span: MKCoordinateSpan(latitudeDelta: 0.022, longitudeDelta: 0.03)),
                      animated: true)
    }

    /// Le point bleu de MapKit (et donc la localisation) seulement carte à l'écran : jamais en arrière-plan.
    func setShowsUser(_ shows: Bool) {
        guard let map, map.showsUserLocation != shows else { return }
        map.showsUserLocation = shows
    }

    // MARK: Mouvement

    func setActive(_ active: Bool) {
        if active, timer == nil {
            startTimer()
            tick()
        } else if !active, let timer {
            timer.invalidate()
            self.timer = nil
        }
    }

    private func startTimer() {
        let timer = Timer(timeInterval: tickInterval, target: self, selector: #selector(tick), userInfo: nil, repeats: true)
        timer.tolerance = 0.1
        // Mode « common » : les véhicules avancent aussi pendant qu'on fait glisser la carte.
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    /// Le pas de l'animation suit le zoom (voir `LiveMapPolicy.tickInterval`).
    private func restartTimerIfRunning() {
        guard let timer, timer.timeInterval != tickInterval else { return }
        timer.invalidate()
        startTimer()
        tick()
    }

    /// Chaque véhicule glisse vers sa position dans une seconde ; une trajectoire périmée (plus de réponse
    /// depuis plusieurs minutes) retire le véhicule plutôt que de le laisser immobile à tort.
    @objc private func tick() {
        guard let map else { return }
        let duration = tickInterval
        let target = Date().addingTimeInterval(duration)
        var stale: [LiveVehicleAnnotation] = []
        var moves: [(LiveVehicleAnnotation, CLLocationCoordinate2D)] = []
        moves.reserveCapacity(annotations.count)
        for annotation in annotations.values {
            guard let position = annotation.track.position(at: target) else {
                stale.append(annotation)
                continue
            }
            let coordinate = position.cl
            if abs(coordinate.latitude - annotation.coordinate.latitude) + abs(coordinate.longitude - annotation.coordinate.longitude) > 1e-7 {
                moves.append((annotation, coordinate))
            }
        }
        if !stale.isEmpty {
            for annotation in stale { annotations[annotation.vehicle.id] = nil }
            map.removeAnnotations(stale)
        }
        if !moves.isEmpty {
            UIView.animate(withDuration: duration, delay: 0, options: [.curveLinear, .allowUserInteraction, .beginFromCurrentState]) {
                for (annotation, coordinate) in moves { annotation.coordinate = coordinate }
            }
        }
        if badges { updateHeadings(map) }
        keepFollowing(force: false, lead: duration)
    }

    private func updateHeadings(_ map: MKMapView) {
        let now = Date()
        for annotation in annotations.values {
            guard let view = map.view(for: annotation) as? LiveVehicleView else { continue }
            view.setHeading(annotation.track.heading(at: now))
        }
    }

    // MARK: Sélection et caméra

    func syncSelection(_ id: String?) {
        guard let map else { return }
        if id == nil, selectedID != nil || !map.selectedAnnotations.isEmpty {
            selectedID = nil
            for annotation in map.selectedAnnotations { map.deselectAnnotation(annotation, animated: true) }
            // Fiche fermée : la carte ne suit plus le véhicule.
            if case .vehicle = follow { follow = nil }
        } else if let id {
            selectedID = id
        }
    }

    /// Suivre le véhicule (fiche ouverte) : de loin, on se rapproche ; il reste ensuite dans le haut de l'écran.
    func center(on id: String) {
        guard let map, let annotation = annotations[id] else { return }
        follow = .vehicle(id)
        if map.region.span.longitudeDelta > LiveMapPolicy.badgeMaxSpan {
            let span = MKCoordinateSpan(latitudeDelta: 0.022, longitudeDelta: 0.03)
            // Le centre de la carte un peu au sud du véhicule, pour qu'il apparaisse au-dessus de la fiche.
            let height = max(map.bounds.height, 1)
            let below = Double((map.bounds.midY - desiredPoint(in: map).y) / height) * span.latitudeDelta
            let center = CLLocationCoordinate2D(latitude: annotation.coordinate.latitude - below, longitude: annotation.coordinate.longitude)
            map.setRegion(MKCoordinateRegion(center: center, span: span), animated: true)
        } else {
            keepFollowing(force: true)
        }
    }

    /// Suivre votre position : de loin, on se rapproche ; sinon le zoom choisi est gardé.
    func centerOnUser() {
        guard let map else { return }
        follow = .user
        guard let location = map.userLocation.location else {
            centerOnNextFix = true
            return
        }
        if map.region.span.longitudeDelta > LiveMapPolicy.busMaxSpan {
            map.setRegion(MKCoordinateRegion(center: location.coordinate, span: MKCoordinateSpan(latitudeDelta: 0.022, longitudeDelta: 0.03)),
                          animated: true)
        } else {
            keepFollowing(force: true)
        }
    }

    /// Où garder ce qui est suivi : au milieu de la carte sous les filtres, ou au-dessus de la fiche ouverte.
    private func desiredPoint(in map: MKMapView) -> CGPoint {
        let top: CGFloat = 100
        let bottom = selectedID == nil ? map.bounds.height : map.bounds.height * 0.55
        return CGPoint(x: map.bounds.midX, y: (top + max(top + 40, bottom)) / 2)
    }

    /// Garde ce qui est suivi à sa place. Hors `force`, on attend qu'il s'en éloigne un peu : une carte sans cesse
    /// en mouvement charge mal ses fonds et fait chauffer l'iPhone. `lead` : où sera le véhicule à la fin du pas.
    private func keepFollowing(force: Bool, lead: TimeInterval = 0) {
        guard let map, let follow, map.bounds.width > 50, map.bounds.height > 150 else { return }
        let target: CLLocationCoordinate2D
        switch follow {
        case .user:
            guard let location = map.userLocation.location, Self.isInIleDeFrance(location.coordinate) else { return }
            target = location.coordinate
        case .vehicle(let id):
            guard let annotation = annotations[id] else { return }
            target = annotation.track.position(at: Date().addingTimeInterval(lead))?.cl ?? annotation.coordinate
        }
        let desired = desiredPoint(in: map)
        let point = map.convert(target, toPointTo: map)
        let dx = point.x - desired.x
        let dy = point.y - desired.y
        let visible = selectedID == nil ? map.bounds.height - 100 : map.bounds.height * 0.55 - 100
        let zone: CGFloat = force ? 3 : max(24, min(map.bounds.width, visible) * 0.15)
        guard (dx * dx + dy * dy).squareRoot() > zone else { return }
        let center = CGPoint(x: map.bounds.midX + dx, y: map.bounds.midY + dy)
        map.setCenter(map.convert(center, toCoordinateFrom: map), animated: true)
    }

    // MARK: Gestes

    @objc func userPanned(_ gesture: UIPanGestureRecognizer) {
        guard gesture.state == .began else { return }
        shouldCenterOnUser = false
        centerOnNextFix = false
        follow = nil
    }

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer,
                           shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer) -> Bool {
        true
    }

    private static func isInIleDeFrance(_ coordinate: CLLocationCoordinate2D) -> Bool {
        (48.1...49.25).contains(coordinate.latitude) && (1.4...3.6).contains(coordinate.longitude)
    }

    // MARK: MKMapViewDelegate

    func mapView(_ mapView: MKMapView, viewFor annotation: MKAnnotation) -> MKAnnotationView? {
        guard let annotation = annotation as? LiveVehicleAnnotation else { return nil }
        let view = mapView.dequeueReusableAnnotationView(withIdentifier: LiveVehicleView.reuseID, for: annotation) as? LiveVehicleView
            ?? LiveVehicleView(annotation: annotation, reuseIdentifier: LiveVehicleView.reuseID)
        view.configure(annotation, badge: badges, heading: badges ? annotation.track.heading(at: Date()) : nil)
        return view
    }

    func mapView(_ mapView: MKMapView, regionDidChangeAnimated animated: Bool) {
        let region = mapView.region
        let badges = region.span.longitudeDelta <= LiveMapPolicy.badgeMaxSpan
        if badges != self.badges {
            self.badges = badges
            let now = Date()
            for annotation in annotations.values {
                guard let view = mapView.view(for: annotation) as? LiveVehicleView else { continue }
                view.configure(annotation, badge: badges, heading: badges ? annotation.track.heading(at: now) : nil)
            }
            restartTimerIfRunning()
        }
        store.regionChanged(LiveMapRegion(region))
    }

    func mapView(_ mapView: MKMapView, didUpdate userLocation: MKUserLocation) {
        guard let coordinate = userLocation.location?.coordinate else { return }
        if centerOnNextFix {
            centerOnNextFix = false
            centerOnUser()
            return
        }
        // À l'ouverture, la carte se pose sur vous et vous suit (si vous êtes en Île-de-France), tant qu'on ne
        // l'a pas fait glisser.
        if shouldCenterOnUser {
            shouldCenterOnUser = false
            guard selectedID == nil, Self.isInIleDeFrance(coordinate) else { return }
            follow = .user
            mapView.setRegion(MKCoordinateRegion(center: coordinate, span: MKCoordinateSpan(latitudeDelta: 0.025, longitudeDelta: 0.035)),
                              animated: true)
            return
        }
        if follow == .user { keepFollowing(force: false) }
    }

    func mapView(_ mapView: MKMapView, didSelect view: MKAnnotationView) {
        guard let annotation = view.annotation as? LiveVehicleAnnotation else { return }
        selectedID = annotation.vehicle.id
        shouldCenterOnUser = false
        centerOnNextFix = false
        onSelect?(LiveMapSelection(vehicle: annotation.vehicle, line: annotation.line))
        // La carte suit le véhicule tant que sa fiche est ouverte, au-dessus d'elle.
        center(on: annotation.vehicle.id)
    }
}

/// Un véhicule sur la carte. `coordinate` est observée par MapKit : la changer dans une animation fait glisser
/// la pastille.
final class LiveVehicleAnnotation: NSObject, MKAnnotation {
    @objc dynamic var coordinate: CLLocationCoordinate2D
    private(set) var vehicle: LiveVehicle
    private(set) var line: LiveLine
    private(set) var track: LiveTrack

    init(vehicle: LiveVehicle, line: LiveLine, track: LiveTrack, coordinate: CLLocationCoordinate2D) {
        self.vehicle = vehicle
        self.line = line
        self.track = track
        self.coordinate = coordinate
        super.init()
    }

    func update(vehicle: LiveVehicle, line: LiveLine, track: LiveTrack) {
        self.vehicle = vehicle
        self.line = line
        self.track = track
    }

    var title: String? { line.info.displayName }

    var subtitle: String? { vehicle.dest.isEmpty ? nil : String(localized: "vers \(vehicle.dest)") }
}

/// La pastille d'un véhicule : un point coloré de loin ; de près, le numéro de la ligne et une flèche
/// dans le sens de marche.
final class LiveVehicleView: MKAnnotationView {
    static let reuseID = "live-vehicle"

    private let badgeLayer = CALayer()
    private let arrowLayer = CAShapeLayer()

    override init(annotation: MKAnnotation?, reuseIdentifier: String?) {
        super.init(annotation: annotation, reuseIdentifier: reuseIdentifier)
        canShowCallout = false
        collisionMode = .circle
        displayPriority = .required
        selectedZPriority = .max
        arrowLayer.isHidden = true
        arrowLayer.lineWidth = 1
        layer.addSublayer(arrowLayer)
        layer.addSublayer(badgeLayer)
        isAccessibilityElement = true
        accessibilityTraits = .button
    }

    required init?(coder aDecoder: NSCoder) {
        fatalError("init(coder:) n'est pas utilisé")
    }

    override func prepareForReuse() {
        super.prepareForReuse()
        transform = .identity
    }

    func configure(_ annotation: LiveVehicleAnnotation, badge: Bool, heading: Double?) {
        let line = annotation.line
        let observed = annotation.vehicle.observed != nil
        let image = LiveMarkerImages.image(for: line, badge: badge, observed: observed)
        let side = badge ? max(image.size.width, image.size.height) + 18 : max(image.size.width, image.size.height) + 6
        bounds = CGRect(x: 0, y: 0, width: side, height: side)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        badgeLayer.contents = image.cgImage
        badgeLayer.contentsScale = image.scale
        badgeLayer.frame = CGRect(x: (side - image.size.width) / 2, y: (side - image.size.height) / 2,
                                  width: image.size.width, height: image.size.height)
        arrowLayer.setAffineTransform(.identity)
        arrowLayer.frame = CGRect(x: 0, y: 0, width: side, height: side)
        arrowLayer.path = LiveMarkerImages.arrowPath(side: side, radius: max(image.size.width, image.size.height) / 2)
        arrowLayer.fillColor = LiveMarkerImages.color(line.color).cgColor
        arrowLayer.strokeColor = UIColor.black.withAlphaComponent(0.7).cgColor
        CATransaction.commit()
        isBadge = badge
        setHeading(heading)
        zPriority = MKAnnotationViewZPriority(rawValue: Self.priority(line.transitMode))
        let info = line.info
        let destination = annotation.vehicle.dest.isEmpty ? "" : String(localized: ", vers \(annotation.vehicle.dest)")
        let next = annotation.vehicle.next.isEmpty ? "" : String(localized: ", prochain arrêt \(annotation.vehicle.next)")
        accessibilityLabel = info.displayName + destination + next + (observed ? String(localized: ", position réelle") : String(localized: ", position estimée"))
    }

    private var isBadge = false

    /// Flèche tournée vers le cap (la carte reste nord en haut) ; cachée à l'arrêt et de loin.
    func setHeading(_ heading: Double?) {
        guard isBadge, let heading else {
            arrowLayer.isHidden = true
            return
        }
        arrowLayer.isHidden = false
        arrowLayer.setAffineTransform(CGAffineTransform(rotationAngle: heading * .pi / 180))
    }

    override func setSelected(_ selected: Bool, animated: Bool) {
        super.setSelected(selected, animated: animated)
        let change = { self.transform = selected ? CGAffineTransform(scaleX: 1.35, y: 1.35) : .identity }
        if animated {
            UIView.animate(withDuration: 0.2, animations: change)
        } else {
            change()
        }
    }

    /// RER et trains au-dessus, puis métros, trams et bus.
    private static func priority(_ mode: TransitMode) -> Float {
        switch mode {
        case .rer, .train: return 700
        case .metro: return 600
        case .tram, .cable: return 500
        case .bus, .other: return 400
        }
    }
}

/// Images des pastilles, dessinées une fois par ligne et gardées.
@MainActor
enum LiveMarkerImages {
    private static var cache: [String: UIImage] = [:]

    static func color(_ hex: String) -> UIColor {
        let (r, g, b) = ColorMath.rgb(hex)
        return UIColor(red: r, green: g, blue: b, alpha: 1)
    }

    static func image(for line: LiveLine, badge: Bool, observed: Bool = false) -> UIImage {
        let key = "\(badge ? "b" : "d")|\(observed ? "o" : "e")|\(line.mode)|\(line.code)|\(line.color)|\(line.text)"
        if let image = cache[key] { return image }
        let image = badge ? drawBadge(line, observed: observed) : drawDot(line, observed: observed)
        cache[key] = image
        return image
    }

    /// Le contour : sombre pour une position estimée, blanc (et plus épais) pour une position réelle.
    private static func outline(_ path: UIBezierPath, observed: Bool) {
        if observed {
            UIColor.white.setStroke()
            path.lineWidth = 2.5
        } else {
            UIColor.black.withAlphaComponent(0.7).setStroke()
            path.lineWidth = 1.5
        }
        path.stroke()
    }

    /// De loin : un point à la couleur de la ligne, un peu plus gros pour les RER et les trains.
    private static func drawDot(_ line: LiveLine, observed: Bool) -> UIImage {
        let diameter: CGFloat
        switch line.transitMode {
        case .rer, .train: diameter = 13
        case .metro: diameter = 11
        case .tram, .cable: diameter = 10
        case .bus, .other: diameter = 8
        }
        let size = CGSize(width: diameter + 4, height: diameter + 4)
        return UIGraphicsImageRenderer(size: size).image { _ in
            let rect = CGRect(origin: .zero, size: size).insetBy(dx: 2, dy: 2)
            let rounded = line.transitMode == .rer || line.transitMode == .train
            let path = rounded ? UIBezierPath(roundedRect: rect, cornerRadius: 3.5) : UIBezierPath(ovalIn: rect)
            color(line.color).setFill()
            path.fill()
            outline(path, observed: observed)
        }
    }

    /// De près : la pastille de la ligne (rond pour le métro, carré arrondi sinon), comme dans le reste de l'app.
    private static func drawBadge(_ line: LiveLine, observed: Bool) -> UIImage {
        let height: CGFloat = 22
        let mode = line.transitMode
        let font = UIFont.systemFont(ofSize: line.code.count > 2 ? 10 : 12, weight: .heavy, width: .condensed)
        let attributes: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: color(line.text)]
        let text = line.code as NSString
        let textSize = text.size(withAttributes: attributes)
        let isRound = mode == .metro && line.code.count <= 2
        let width = isRound ? height : max(height, ceil(textSize.width) + 10)
        let size = CGSize(width: width + 4, height: height + 4)
        return UIGraphicsImageRenderer(size: size).image { _ in
            let rect = CGRect(x: 2, y: 2, width: width, height: height)
            let path = isRound
                ? UIBezierPath(ovalIn: rect)
                : UIBezierPath(roundedRect: rect, cornerRadius: mode == .metro ? height / 2 : 6)
            color(line.color).setFill()
            path.fill()
            outline(path, observed: observed)
            text.draw(at: CGPoint(x: rect.midX - textSize.width / 2, y: rect.midY - textSize.height / 2), withAttributes: attributes)
        }
    }

    /// La flèche du cap pour la carte en relief : une image carrée centrée sur la pastille (de cette taille), la
    /// flèche en haut, que le calque fait tourner vers le cap — la même que sur Apple Plans.
    static func arrowImage(for line: LiveLine, around size: CGSize) -> UIImage {
        let extent = max(size.width, size.height)
        let key = "f|\(line.color)|\(Int(extent.rounded()))"
        if let image = cache[key] { return image }
        let side = extent + 18
        let image = UIGraphicsImageRenderer(size: CGSize(width: side, height: side)).image { _ in
            let path = UIBezierPath(cgPath: arrowPath(side: side, radius: extent / 2))
            color(line.color).setFill()
            path.fill()
            UIColor.black.withAlphaComponent(0.7).setStroke()
            path.lineWidth = 1
            path.stroke()
        }
        cache[key] = image
        return image
    }

    /// Une flèche pointée vers le nord, juste au-dessus de la pastille (le calque tourne ensuite vers le cap).
    static func arrowPath(side: CGFloat, radius: CGFloat) -> CGPath {
        let center = CGPoint(x: side / 2, y: side / 2)
        let base = center.y - radius - 1
        let path = UIBezierPath()
        path.move(to: CGPoint(x: center.x, y: base - 6))
        path.addLine(to: CGPoint(x: center.x - 5, y: base + 1))
        path.addLine(to: CGPoint(x: center.x + 5, y: base + 1))
        path.close()
        return path.cgPath
    }
}
