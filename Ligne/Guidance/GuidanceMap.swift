import CoreLocation
import LigneCore
import MapKit
import SwiftUI

extension Coordinate {
    var cl: CLLocationCoordinate2D { CLLocationCoordinate2D(latitude: latitude, longitude: longitude) }
}

/// Carte sombre du trajet : lignes à leurs couleurs, marche en pointillés, stations et position.
struct GuidanceMap: View {
    let journey: Journey
    let progress: TripProgress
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

    var body: some View {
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

            if let destination = journey.destination?.coordinate {
                Annotation("Arrivée", coordinate: destination.cl, anchor: .bottom) {
                    Image(systemName: "flag.checkered")
                        .font(.system(size: 14, weight: .bold))
                        .foregroundStyle(Theme.background)
                        .padding(8)
                        .background(Theme.text, in: Circle())
                }
            }

            if let position = progress.position {
                Annotation("Vous", coordinate: position.cl, anchor: .center) {
                    PositionPuck(estimated: progress.positionIsEstimated)
                }
                .annotationTitles(.hidden)
            }
        }
        .mapStyle(.standard(elevation: .flat, emphasis: .muted, pointsOfInterest: .excludingAll, showsTraffic: false))
    }
}

/// Point bleu de position, avec deux ondes qui se propagent.
struct PositionPuck: View {
    let estimated: Bool
    @State private var pulse = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        ZStack {
            ForEach(0..<2) { i in
                Circle()
                    .fill(Theme.text.opacity(0.35))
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
                .shadow(color: .black.opacity(0.6), radius: 6, y: 2)
        }
        .onAppear { pulse = true }
        .accessibilityLabel(estimated ? "Position estimée" : "Votre position")
    }
}
