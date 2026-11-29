import CoreLocation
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
    @Binding var camera: MapCameraPosition
    /// Niveau de zoom choisi par l'utilisateur, gardé quand la caméra suit la position.
    var onCameraDistance: (Double) -> Void = { _ in }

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

    var body: some View {
        MapReader { proxy in
            map(proxy)
        }
    }

    private func map(_ proxy: MapProxy) -> some View {
        Map(position: $camera, interactionModes: [.pan, .zoom, .rotate]) {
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
                    PlatformAnimationView(scene: platform, proxy: proxy, tick: cameraTick, clock: clock)
                        .id(platform.id)
                }
                .annotationTitles(.hidden)
            }

            if let quay {
                Annotation(quay.label, coordinate: quay.coordinate.cl, anchor: .bottom) {
                    QuayMarker(line: quay.line)
                }
            }

            if let destination = journey.destination?.coordinate {
                Annotation("Arrivée", coordinate: destination.cl, anchor: .bottom) {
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
                Annotation("Position estimée", coordinate: livePosition.cl, anchor: .center) {
                    PositionPuck(estimated: isEstimated)
                }
                .annotationTitles(.hidden)
            }
        }
        .mapStyle(.standard(elevation: .flat, emphasis: .muted, pointsOfInterest: .excludingAll, showsTraffic: false))
        .mapControls {
            MapCompass()
            MapScaleView()
        }
        .onMapCameraChange(frequency: .onEnd) { context in
            onCameraDistance(context.camera.distance)
        }
        // Le quai suit le zoom et la rotation de la carte en direct.
        .onMapCameraChange(frequency: .continuous) { _ in
            cameraTick.version &+= 1
        }
    }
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

/// Repère du quai à rejoindre, aux couleurs de la ligne, qui rebondit doucement.
struct QuayMarker: View {
    let line: LineInfo?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 4) {
                Image(systemName: line?.mode == .bus ? "bus.fill" : "tram.fill")
                    .font(.system(size: 11, weight: .bold))
                Text(line?.mode.stopNoun ?? "Quai")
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
/// pour ne jamais le confondre avec le point bleu du GPS.
struct PositionPuck: View {
    let estimated: Bool
    @State private var pulse = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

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
        .accessibilityLabel(estimated ? "Position estimée d'après les horaires" : "Votre position")
    }
}
