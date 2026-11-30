import LigneCore
import SwiftUI

/// Vélib' Métropole (données ouvertes) : les vélos et places libres près d'un lieu, pour finir le trajet.
@MainActor
final class VelibService {
    static let shared = VelibService()

    private let base = URL(string: "https://velib-metropole-opendata.smovengo.cloud/opendata/Velib_Metropole/")!
    private var information: Data?
    private var informationAt = Date.distantPast
    private var stations: [Velib.Station] = []
    private var stationsAt = Date.distantPast

    /// Les stations avec des vélos à moins de 400 m (état de moins d'une minute).
    func nearby(_ point: Coordinate) async -> [(station: Velib.Station, distance: Double)] {
        await refreshIfNeeded()
        return Velib.nearby(stations, to: point)
    }

    private func refreshIfNeeded() async {
        guard Date().timeIntervalSince(stationsAt) > 60 else { return }
        // La liste des stations change rarement : relue une fois par jour.
        if information == nil || Date().timeIntervalSince(informationAt) > 86_400 {
            if let data = try? await URLSession.shared.data(from: base.appendingPathComponent("station_information.json")).0 {
                information = data
                informationAt = Date()
            }
        }
        guard let information,
              let status = try? await URLSession.shared.data(from: base.appendingPathComponent("station_status.json")).0,
              let fresh = try? Velib.stations(information: information, status: status) else { return }
        stations = fresh
        stationsAt = Date()
    }
}

/// « Vélib' à 120 m : 5 vélos dont 2 électriques »
struct VelibRow: View {
    let point: Coordinate
    @State private var nearby: [(station: Velib.Station, distance: Double)] = []

    var body: some View {
        Group {
            if let first = nearby.first {
                HStack(alignment: .top, spacing: 12) {
                    Image(systemName: "bicycle")
                        .font(.system(size: 15, weight: .bold))
                        .foregroundStyle(Theme.background)
                        .frame(width: 30, height: 30)
                        .background(Theme.live, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Vélib' à \(Int((first.distance / 10).rounded() * 10)) m · \(first.station.name)")
                            .font(.system(size: 14, weight: .semibold))
                            .foregroundStyle(Theme.text)
                            .lineLimit(2)
                        Text(detail(first.station))
                            .font(.system(size: 12))
                            .foregroundStyle(Theme.muted)
                    }
                }
                .accessibilityElement(children: .combine)
                .transition(.opacity)
            }
        }
        .task(id: "\(point.latitude),\(point.longitude)") {
            let found = await VelibService.shared.nearby(point)
            withAnimation(.snappy) { nearby = found }
        }
    }

    private func detail(_ station: Velib.Station) -> String {
        var parts = [String(localized: "\(station.bikes) vélo\(station.bikes > 1 ? "s" : "")")]
        if station.ebikes > 0 { parts[0] += String(localized: " dont \(station.ebikes) électrique\(station.ebikes > 1 ? "s" : "")") }
        parts.append(String(localized: "\(station.docks) place\(station.docks > 1 ? "s" : "") libre\(station.docks > 1 ? "s" : "")"))
        return parts.joined(separator: " · ")
    }
}
