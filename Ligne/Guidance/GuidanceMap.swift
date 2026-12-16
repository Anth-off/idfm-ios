import CoreLocation
import Darwin
import LigneCore
import MapKit
import SwiftUI

extension Coordinate {
    var cl: CLLocationCoordinate2D { CLLocationCoordinate2D(latitude: latitude, longitude: longitude) }
}

/// Carte sombre du trajet : lignes à leurs couleurs, marche en pointillés, stations,
/// quai à rejoindre et position (point bleu d'Apple Plans quand le GPS est fiable,
/// point estimé d'après les horaires sinon).
struct GuidanceMap: View {
    let journey: Journey
    let livePosition: Coordinate?
    let isEstimated: Bool
    let showsUserLocation: Bool
    let quay: (coordinate: Coordinate, label: String, line: LineInfo?)?
    /// Le quai animé (dalle, rame qui entre, portes) le long de la voie.
    var platform: GuidanceSession.PlatformScene? = nil
    /// Horloge du trajet (accélérée en démo), pour animer la rame à quai au bon moment.
    var clock: TripClock = .live
    /// À bord : la rame, aux couleurs de la ligne, à la place du point.
    var vehicle: (line: LineInfo, state: StopState)? = nil
    /// Tracé de la section en cours, pour orienter la rame dans son sens de marche.
    var vehiclePath: [Coordinate] = []
    /// À quai, la rame est dessinée dans le quai : on masque alors la pastille.
    var vehicleAtPlatform = false
    /// À bord : la carte en relief derrière la rame, puis vue du dessus à l'approche de l'arrêt où descendre ; nil
    /// ailleurs (à pied, sur le quai, en correspondance : la carte à plat).
    var ride: RideMapPolicy.View? = nil
    /// L'arrêt où descendre : en vue du dessus, la rame et lui restent à l'écran.
    var alighting: Coordinate? = nil
    /// Le mode de la rame : la caméra recule plus pour un RER que pour un bus.
    var rideMode: TransitMode? = nil
    /// Ce que la caméra suit, et la partie de l'écran que les panneaux laissent voir.
    var follow = MapFollow()
    /// Pour placer la boussole hors de la carte (à côté des boutons).
    var scope: Namespace.ID? = nil
    /// Appelé à chaque mouvement de la carte pendant que le suivi est coupé (ce sont alors les gestes de
    /// l'utilisateur) : le suivi reprend seul quelques secondes après le dernier.
    var onUserMove: (() -> Void)? = nil
    @Binding var camera: MapCameraPosition

    private struct StationMark: Identifiable {
        let id: String
        let coordinate: Coordinate
        let name: String
        let color: Color
        let isKey: Bool
    }

    private var stations: [StationMark] {
        journey.legs.filter { $0.kind == .transit }.flatMap { leg -> [StationMark] in
            let color = Color(hex: leg.line?.colorHex ?? "8A93A3")
            return leg.stops.indices.compactMap { index -> StationMark? in
                let stop = leg.stops[index]
                guard let c = stop.coordinate else { return nil }
                let isKey = index == 0 || index == leg.stops.count - 1
                return StationMark(id: "\(leg.id)-\(index)", coordinate: c, name: isKey ? LigneFormat.shortName(stop.name) : "", color: color, isKey: isKey)
            }
        }
    }

    @State private var cameraTick = MapCameraTick()
    @State private var tracker = CameraTracker()
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        MapReader { proxy in
            map(proxy)
                .onAppear { keepCentered(proxy, force: true) }
                .onChange(of: follow.target) { old, _ in keepCentered(proxy, force: old == nil) }
                // Panneau déplié ou replié, bandeau apparu : la position revient au milieu de ce qui reste visible.
                .onChange(of: follow.visible) { _, _ in keepCentered(proxy, force: true) }
                .onChange(of: follow.token) { _, _ in keepCentered(proxy, force: true) }
                .onChange(of: follow.isOn) { _, isOn in if isOn { keepCentered(proxy, force: true) } }
                // Monté à bord, ou bientôt à l'arrêt où descendre : la carte passe d'une vue à l'autre en douceur.
                .onChange(of: ride) { _, _ in applyRide() }
        }
    }

    /// Garde la position au centre de la partie visible de la carte (entre la consigne et le panneau du bas).
    /// On mesure où elle est vraiment à l'écran et on déplace la caméra d'autant, en douceur : juste quel que
    /// soit le zoom, la rotation ou la taille des panneaux. Hors `force`, on attend qu'elle s'éloigne du centre
    /// (une carte sans cesse en mouvement ne charge pas ses fonds et fait chauffer l'iPhone).
    private func keepCentered(_ proxy: MapProxy, force: Bool) {
        guard follow.isOn, let target = follow.target, follow.visible.height > 40 else { return }
        if let end = tracker.transitionEnds, Date() < end {
            // La caméra passe d'une vue à l'autre à bord : le recentrage attend la fin de ce mouvement.
            tracker.pending = force || (tracker.pending ?? false)
            return
        }
        if let since = tracker.movingSince, Date().timeIntervalSince(since) < 1.2 {
            // Un déplacement est en cours : on recentre à sa fin.
            tracker.pending = force || (tracker.pending ?? false)
            settleLater(proxy)
            return
        }
        tracker.movingSince = nil
        guard let current = tracker.camera else {
            // La carte n'a pas encore de caméra : on la pose sur la position, l'ajustement suit à la fin.
            tracker.pending = true
            tracker.movingSince = Date()
            tracker.ride = ride
            camera = .camera(rideCamera(target: target, current: nil))
            settleLater(proxy)
            return
        }
        // Une vue à bord pas encore appliquée (le suivi était coupé) : d'abord elle.
        if tracker.ride != ride {
            applyRide()
            return
        }
        let desired = CGPoint(x: follow.visible.midX, y: follow.visible.midY)
        guard let point = proxy.convert(target.cl, to: .global),
              let center = proxy.convert(current.centerCoordinate, to: .global) else { return }
        let dx = point.x - desired.x, dy = point.y - desired.y
        let offset = (dx * dx + dy * dy).squareRoot()
        let zone = force ? 4 : max(28, min(follow.visible.width, follow.visible.height) * 0.12)
        var heading: Double = current.heading
        var distance: Double = current.distance
        var reframe = false
        // En relief, de côté, la carte tourne avec la rame dans les courbes.
        if tracker.ride == .relief, let bearing = rideHeading.map({ RideMapPolicy.sideBearing(heading: $0) }),
           abs(RideMapPolicy.shortestTurn(from: heading, to: bearing)) > 10 {
            heading = bearing
            reframe = true
        }
        // En vue du dessus, elle se rapproche à mesure que la rame arrive, l'arrêt toujours à l'écran.
        if tracker.ride == .approach, current.pitch < 5, let fit = approachDistance(proxy, current: current),
           abs(fit / max(1, distance) - 1) > 0.15 {
            distance = fit
            reframe = true
        }
        guard offset > zone || reframe,
              let newCenter = proxy.convert(CGPoint(x: center.x + dx, y: center.y + dy), from: .global) else { return }
        let next = MapCameraPosition.camera(MapCamera(centerCoordinate: newCenter, distance: distance,
                                                      heading: heading, pitch: current.pitch))
        tracker.movingSince = Date()
        if tracker.settled {
            withAnimation(.easeInOut(duration: 0.55)) { camera = next }
        } else {
            // Premier cadrage, à l'ouverture : sans glissement.
            tracker.settled = true
            camera = next
        }
    }

    /// Passe à la vue demandée à bord (relief, vue du dessus, ou à plat en descendant), en un mouvement de caméra
    /// lent ; le recentrage précis suit à la fin du mouvement.
    private func applyRide() {
        guard tracker.ride != ride, follow.isOn, let target = follow.target, tracker.camera != nil else { return }
        tracker.ride = ride
        tracker.movingSince = Date()
        tracker.pending = true
        tracker.settled = true
        tracker.transitionEnds = Date().addingTimeInterval(reduceMotion ? 0 : RideMapPolicy.transitionDuration)
        let next = MapCameraPosition.camera(rideCamera(target: target, current: tracker.camera))
        if reduceMotion {
            camera = next
        } else {
            withAnimation(.easeInOut(duration: RideMapPolicy.transitionDuration)) { camera = next }
        }
    }

    /// La caméra de la vue à bord : inclinée, de côté (la rame avance vers la droite) ; vue du dessus à l'approche ;
    /// à plat ailleurs.
    private func rideCamera(target: Coordinate, current: MapCamera?) -> MapCamera {
        let heading: Double = rideHeading ?? current?.heading ?? 0
        switch tracker.ride {
        case .relief?:
            return MapCamera(centerCoordinate: target.cl, distance: RideCamera.reliefDistance(rideMode),
                             heading: RideMapPolicy.sideBearing(heading: heading), pitch: RideMapPolicy.reliefPitch)
        case .approach?:
            return MapCamera(centerCoordinate: target.cl, distance: current?.distance ?? RideCamera.approachStart,
                             heading: current?.heading ?? heading, pitch: 0)
        case nil:
            return MapCamera(centerCoordinate: target.cl, distance: current?.distance ?? 1600,
                             heading: current?.heading ?? 0, pitch: 0)
        }
    }

    /// Le fond de carte : sombre et sobre ; en relief à bord, avec les immeubles et le terrain en trois dimensions.
    private var mapStyle: MapStyle {
        let elevation: MapStyle.Elevation = ride == .relief ? .realistic : .flat
        return .standard(elevation: elevation, emphasis: .muted, pointsOfInterest: .excludingAll, showsTraffic: false)
    }

    /// Le cap de la rame (degrés, 0 = nord) : celui de son tracé là où elle est.
    private var rideHeading: Double? {
        guard let position = livePosition, let direction = PolylineMath.direction(at: position, on: vehiclePath) else { return nil }
        return direction.from.bearing(to: direction.to)
    }

    /// Le recul qui fait tenir la rame et l'arrêt où descendre dans la partie visible, marges comprises. Mesuré à
    /// l'écran : vue du dessus, leur écart apparent varie comme l'inverse du recul.
    private func approachDistance(_ proxy: MapProxy, current: MapCamera) -> Double? {
        guard let vehicle = livePosition, let stop = alighting,
              let a = proxy.convert(vehicle.cl, to: .global),
              let b = proxy.convert(stop.cl, to: .global) else { return nil }
        let width: Double = max(80, Double(follow.visible.width) - 112)
        let height: Double = max(80, Double(follow.visible.height) - 150)
        let ratio: Double = max(Double(abs(a.x - b.x)) / width, Double(abs(a.y - b.y)) / height)
        let fit: Double = current.distance * ratio
        return min(RideCamera.approachRange.upperBound, max(RideCamera.approachRange.lowerBound, fit))
    }

    /// Si la carte ne signale pas la fin de son mouvement, le recentrage demandé entre-temps est fait quand même.
    private func settleLater(_ proxy: MapProxy) {
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 1_300_000_000)
            guard let force = tracker.pending, tracker.camera != nil else { return }
            tracker.pending = nil
            tracker.movingSince = nil
            keepCentered(proxy, force: force)
        }
    }

    private func map(_ proxy: MapProxy) -> some View {
        Map(position: $camera, interactionModes: [.pan, .zoom, .rotate], scope: scope) {
            ForEach(journey.legs.filter { $0.path.count >= 2 }) { leg in
                if let line = leg.line {
                    MapPolyline(coordinates: leg.path.map(\.cl))
                        .stroke(Color(hex: line.colorHex).opacity(0.22), lineWidth: 16)
                    MapPolyline(coordinates: leg.path.map(\.cl))
                        .stroke(Color(hex: line.colorHex), style: StrokeStyle(lineWidth: 6, lineCap: .round, lineJoin: .round))
                } else {
                    MapPolyline(coordinates: leg.path.map(\.cl))
                        .stroke(Theme.walk, style: StrokeStyle(lineWidth: 4, lineCap: .round, dash: [0.5, 8]))
                }
            }

            ForEach(stations) { station in
                Annotation(station.name, coordinate: station.coordinate.cl, anchor: .center) {
                    Circle()
                        .fill(station.isKey ? Theme.text : Theme.background)
                        .frame(width: station.isKey ? 14 : 9, height: station.isKey ? 14 : 9)
                        .overlay(Circle().stroke(station.color, lineWidth: station.isKey ? 4 : 2.5))
                }
            }

            if let platform {
                Annotation("Quai", coordinate: platform.center.cl, anchor: .center) {
                    PlatformAnimationView(scene: platform, project: { proxy.convert($0.cl, to: .local) }, tick: cameraTick, clock: clock)
                        .id(platform.id)
                }
                .annotationTitles(.hidden)
            }

            if let quay {
                Annotation(quay.label, coordinate: quay.coordinate.cl, anchor: .bottom) {
                    QuayMarker(line: quay.line, label: quay.label)
                }
                .annotationTitles(.hidden)
            }

            if let destination = journey.destination?.coordinate {
                Annotation(String(localized: "Arrivée"), coordinate: destination.cl, anchor: .bottom) {
                    Image(systemName: "flag.checkered")
                        .font(.system(size: 14, weight: .bold))
                        .foregroundStyle(Theme.background)
                        .padding(8)
                        .background(Theme.text, in: Circle())
                }
            }

            // Votre position GPS est toujours affichée quand elle est fiable, même à bord.
            if showsUserLocation {
                UserAnnotation()
            }
            if let vehicle, let livePosition {
                if !vehicleAtPlatform {
                    Annotation(vehicle.line.displayName, coordinate: livePosition.cl, anchor: .center) {
                        OrientedVehicleMarker(line: vehicle.line, state: vehicle.state, position: livePosition,
                                              path: vehiclePath, proxy: proxy, tick: cameraTick)
                    }
                    .annotationTitles(.hidden)
                }
            } else if !showsUserLocation, let livePosition {
                Annotation(String(localized: "Position estimée"), coordinate: livePosition.cl, anchor: .center) {
                    PositionPuck(estimated: isEstimated)
                }
                .annotationTitles(.hidden)
            }
        }
        .mapStyle(mapStyle)
        // La boussole est placée à côté des boutons (portée `scope`) : sous les panneaux, on ne la verrait pas.
        .mapControlVisibility(.hidden)
        .onMapCameraChange(frequency: .onEnd) { context in
            tracker.camera = context.camera
            tracker.movingSince = nil
            tracker.transitionEnds = nil
            if let force = tracker.pending {
                tracker.pending = nil
                keepCentered(proxy, force: force)
            }
        }
        // Le quai suit le zoom et la rotation de la carte en direct.
        .onMapCameraChange(frequency: .continuous) { _ in
            cameraTick.version &+= 1
            if !follow.isOn { onUserMove?() }
        }
    }
}

/// Ce que la caméra suit : la position (GPS, rame, estimée) et la partie de l'écran que les panneaux
/// laissent voir, où la garder au centre.
struct MapFollow: Equatable {
    var target: Coordinate?
    /// Le quai à rejoindre pendant une correspondance : la carte le garde à l'écran avec la position (on voit où l'on
    /// est et où aller, pas seulement son point bleu).
    var companion: Coordinate?
    /// En coordonnées de l'écran (`.global`).
    var visible: CGRect = .zero
    var isOn = true
    /// Change à chaque demande de recentrage (bouton « Recentrer »).
    var token = 0
}

/// L'heure du dernier geste sur la carte, hors de SwiftUI : la noter à chaque mouvement ne redessine rien.
final class MapTouchClock {
    /// Délai après le dernier geste avant que la carte reprenne le suivi.
    static let resumeAfter: TimeInterval = 8
    var last = Date.distantPast
}

/// Les reculs de la caméra à bord (mètres, de la caméra au centre de la carte).
enum RideCamera {
    /// En relief : de plus loin pour un RER ou un train (rapides, longs), de plus près pour un bus ou un tram.
    static func reliefDistance(_ mode: TransitMode?) -> Double {
        switch mode {
        case .rer?, .train?: return 1500
        case .metro?: return 1100
        case .tram?, .cable?: return 850
        default: return 750
        }
    }

    /// Vue du dessus, avant le premier ajustement.
    static let approachStart = 1200.0
    /// Vue du dessus : du plus près (la rame à quai) au plus loin.
    static let approachRange = 380.0...4000.0
}

/// L'état de la caméra, hors de SwiftUI : le mettre à jour ne redessine pas la carte.
private final class CameraTracker {
    var camera: MapCamera?
    /// La vue à bord appliquée à la caméra (elle peut attendre la fin d'un geste sur la carte).
    var ride: RideMapPolicy.View?
    /// La fin du passage d'une vue à l'autre, en cours.
    var transitionEnds: Date?
    /// Un déplacement lancé par l'app, jusqu'à la fin du mouvement de la carte.
    var movingSince: Date?
    /// Recentrage demandé pendant un mouvement (forcé ou non), fait à la fin de celui-ci.
    var pending: Bool?
    /// Le premier cadrage est fait (les suivants glissent).
    var settled = false
}

/// La rame, ses traits de vitesse tournés dans son sens de marche à l'écran (la carte peut tourner).
private struct OrientedVehicleMarker: View {
    let line: LineInfo
    let state: StopState
    let position: Coordinate
    let path: [Coordinate]
    let proxy: MapProxy
    let tick: MapCameraTick

    var body: some View {
        let _ = tick.version
        VehicleMarker(line: line, state: state, travelAngle: angle)
    }

    private var angle: Angle? {
        guard let direction = PolylineMath.direction(at: position, on: path),
              let a = proxy.convert(direction.from.cl, to: .local),
              let b = proxy.convert(direction.to.cl, to: .local) else { return nil }
        let dx = b.x - a.x, dy = b.y - a.y
        guard dx * dx + dy * dy >= 1 else { return nil }
        return .radians(atan2(dy, dx))
    }
}

/// Repère du quai à rejoindre, aux couleurs de la ligne, qui rebondit doucement : « Voie 2 », « Arrêt C4 ».
struct QuayMarker: View {
    let line: LineInfo?
    var label: String? = nil
    @Environment(\.accessibilityReduceMotion) private var systemReduceMotion
    private var reduceMotion: Bool { systemReduceMotion || Effects.shared.reduced }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 4) {
                Image(systemName: line?.mode == .bus ? "bus" : "tram")
                    .font(.system(size: 11, weight: .bold))
                Text(label ?? line?.mode.stopNoun ?? String(localized: "Quai"))
                    .font(.system(size: 12, weight: .heavy))
            }
            .foregroundStyle(Color(hex: line?.textColorHex ?? "0E1116"))
            .padding(.horizontal, 8)
            .padding(.vertical, 5)
            .background(Color(hex: line?.colorHex ?? "F2F4F7"), in: Capsule())
            .overlay(Capsule().stroke(Theme.background, lineWidth: 2))
            Triangle()
                .fill(Color(hex: line?.colorHex ?? "F2F4F7"))
                .frame(width: 10, height: 6)
        }
        .shadow(color: .black.opacity(0.5), radius: 6, y: 3)
        // Rebond continu (phaseAnimator : fiable dans une annotation de carte, contrairement à onAppear).
        .phaseAnimator(reduceMotion ? [0.0] : [0.0, -5.0]) { content, y in
            content.offset(y: y)
        } animation: { _ in
            .easeInOut(duration: 0.9)
        }
    }
}

struct Triangle: Shape {
    func path(in rect: CGRect) -> Path {
        var path = Path()
        path.move(to: CGPoint(x: rect.minX, y: rect.minY))
        path.addLine(to: CGPoint(x: rect.maxX, y: rect.minY))
        path.addLine(to: CGPoint(x: rect.midX, y: rect.maxY))
        path.closeSubpath()
        return path
    }
}

/// Point de position. Estimé (d'après les horaires, sous terre) : blanc avec un halo diffus,
/// pour ne jamais le confondre avec le point bleu du GPS. Avec le GPS, un cône montre où l'on regarde.
struct PositionPuck: View {
    let estimated: Bool
    /// Où regarde l'iPhone, en degrés par rapport au haut de l'écran (boussole moins rotation de la carte).
    var heading: Double? = nil
    @State private var pulse = false
    @Environment(\.accessibilityReduceMotion) private var systemReduceMotion
    private var reduceMotion: Bool { systemReduceMotion || Effects.shared.reduced }

    var body: some View {
        ZStack {
            if estimated {
                Circle()
                    .fill(Theme.text.opacity(0.12))
                    .frame(width: 64, height: 64)
                    .overlay(Circle().strokeBorder(Theme.text.opacity(0.35), style: StrokeStyle(lineWidth: 1.5, dash: [3, 4])))
                    .scaleEffect(pulse ? 1.15 : 0.9)
                    .animation(reduceMotion ? nil : .easeInOut(duration: 1.6).repeatForever(autoreverses: true), value: pulse)
                Circle()
                    .fill(Theme.background)
                    .frame(width: 20, height: 20)
                    .overlay(Circle().stroke(Theme.text, lineWidth: 4))
                    .overlay(Circle().fill(Theme.text).frame(width: 6, height: 6))
            } else {
                if let heading {
                    HeadingCone()
                        .fill(RadialGradient(colors: [Theme.position.opacity(0.7), Theme.position.opacity(0)],
                                             center: .center, startRadius: 8, endRadius: 44))
                        .frame(width: 88, height: 88)
                        .rotationEffect(.degrees(heading))
                }
                ForEach(0..<2) { i in
                    Circle()
                        .fill(Theme.position.opacity(0.35))
                        .frame(width: 36, height: 36)
                        .scaleEffect(pulse ? 2.4 : 0.5)
                        .opacity(pulse ? 0 : 0.8)
                        .animation(
                            reduceMotion ? nil : .easeOut(duration: 2.2).repeatForever(autoreverses: false).delay(Double(i) * 1.1),
                            value: pulse
                        )
                }
                Circle()
                    .fill(Theme.position)
                    .frame(width: 20, height: 20)
                    .overlay(Circle().stroke(Theme.text, lineWidth: 4))
            }
        }
        .shadow(color: .black.opacity(0.6), radius: 6, y: 2)
        .onAppear { pulse = true }
        .accessibilityLabel(estimated ? String(localized: "Position estimée d'après les horaires") : String(localized: "Votre position"))
    }
}

/// Le faisceau du point de position, vers le haut (tourné ensuite vers où l'on regarde) : un secteur de 60°.
struct HeadingCone: Shape {
    var spread = 30.0

    func path(in rect: CGRect) -> Path {
        let center = CGPoint(x: rect.midX, y: rect.midY)
        let radius = min(rect.width, rect.height) / 2
        var path = Path()
        path.move(to: center)
        // Des points le long de l'arc (sans `addArc`, dont le sens dépend du repère).
        for step in 0...8 {
            let angle = (-90 - spread + Double(step) * spread / 4) * .pi / 180
            let dx = radius * CGFloat(Darwin.cos(angle))
            let dy = radius * CGFloat(Darwin.sin(angle))
            path.addLine(to: CGPoint(x: center.x + dx, y: center.y + dy))
        }
        path.closeSubpath()
        return path
    }
}
