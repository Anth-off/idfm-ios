import CoreLocation
import LigneCore
import MapKit
import SwiftUI

/// Choisir un lieu sur la carte, comme dans une app de cartes : tous les points d'intérêt de Plans
/// sont affichés (commerces, centres commerciaux, restaurants, monuments, gares…) ; on en touche un,
/// ou on place le repère du centre sur n'importe quel bâtiment.
struct MapPlacePicker: View {
    let onPick: (Place) -> Void
    @State private var position: MapCameraPosition
    @State private var selection: MapFeature?
    /// Centre de la carte, là où pointe le repère (quand aucun lieu n'est touché).
    @State private var center: Coordinate
    @State private var centerAddress: (name: String, city: String?)?
    @State private var geocoding = false

    init(start: Coordinate?, onPick: @escaping (Place) -> Void) {
        self.onPick = onPick
        let origin = start ?? PlaceSearch.parisCenter
        _center = State(initialValue: origin)
        _position = State(initialValue: .camera(MapCamera(centerCoordinate: origin.cl, distance: 1800)))
    }

    var body: some View {
        VStack(spacing: 0) {
            ZStack {
                Map(position: $position, selection: $selection) {
                    UserAnnotation()
                }
                .mapStyle(.standard(pointsOfInterest: .all))
                .mapControls {
                    MapUserLocationButton()
                    MapCompass()
                    MapScaleView()
                }
                .onMapCameraChange(frequency: .onEnd) { context in
                    let c = context.region.center
                    center = Coordinate(latitude: c.latitude, longitude: c.longitude)
                }
                if selection == nil {
                    // Le repère : sa pointe est au centre de la carte.
                    Image(systemName: "mappin")
                        .font(.system(size: 34, weight: .bold))
                        .foregroundStyle(Theme.position)
                        .shadow(color: .black.opacity(0.4), radius: 4, y: 2)
                        .offset(y: -17)
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                }
            }
            card
        }
        .background(Theme.background)
        .navigationTitle("Choisir sur la carte")
        .navigationBarTitleDisplayMode(.inline)
        .toolbarBackground(Theme.background, for: .navigationBar)
        .task(id: "\(Int(center.latitude * 20_000)),\(Int(center.longitude * 20_000))") { await locateCenter() }
    }

    private var card: some View {
        let place = chosenPlace
        return VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 12) {
                Image(systemName: PlaceIcon.name(for: place))
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(Theme.text)
                    .frame(width: 38, height: 38)
                    .background(Theme.chip, in: RoundedRectangle(cornerRadius: 11, style: .continuous))
                VStack(alignment: .leading, spacing: 2) {
                    Text(place.name)
                        .font(.system(size: 16, weight: .bold))
                        .foregroundStyle(Theme.text)
                        .lineLimit(2)
                    Text(selection == nil ? (geocoding ? String(localized: "Recherche de l'adresse…") : place.label) : place.label)
                        .font(.system(size: 13))
                        .foregroundStyle(Theme.muted)
                        .lineLimit(1)
                }
                Spacer(minLength: 0)
            }
            Text(selection == nil ? String(localized: "Déplacez la carte pour placer le repère, ou touchez un lieu.") : String(localized: "Touchez ailleurs sur la carte pour revenir au repère."))
                .font(.system(size: 12))
                .foregroundStyle(Theme.faint)
            Button {
                onPick(place)
            } label: {
                Label(selection == nil ? String(localized: "Choisir ce point") : String(localized: "Choisir ce lieu"), systemImage: "checkmark")
            }
            .buttonStyle(PrimaryButtonStyle())
            .disabled(!PlaceSearch.isInIleDeFrance(place.coordinate ?? center))
        }
        .padding(.horizontal, 20)
        .padding(.top, 16)
        .padding(.bottom, 12)
        .background(Theme.background)
    }

    /// Le lieu touché, sinon le point sous le repère (avec son adresse quand on la connaît).
    private var chosenPlace: Place {
        if let feature = selection {
            let c = feature.coordinate
            let category = feature.pointOfInterestCategory
            let name = feature.title ?? category.flatMap(PlaceCategory.label) ?? String(localized: "Lieu")
            return Place(id: "\(Place.mapsPrefix)\(String(format: "%.5f,%.5f", c.latitude, c.longitude))|\(name)",
                         name: name, label: category.flatMap(PlaceCategory.label) ?? String(localized: "Lieu"),
                         kind: .poi, coordinate: Coordinate(latitude: c.latitude, longitude: c.longitude),
                         category: category?.rawValue)
        }
        let name = centerAddress?.name ?? String(localized: "Point sur la carte")
        return Place(id: "\(Place.mapsPrefix)\(String(format: "%.5f,%.5f", center.latitude, center.longitude))|\(name)",
                     name: name, label: centerAddress?.city ?? String(localized: "Repère sur la carte"),
                     kind: .address, coordinate: center)
    }

    /// L'adresse sous le repère, une fois la carte immobile.
    private func locateCenter() async {
        try? await Task.sleep(nanoseconds: 400_000_000)
        guard !Task.isCancelled else { return }
        geocoding = true
        defer { geocoding = false }
        let location = CLLocation(latitude: center.latitude, longitude: center.longitude)
        guard let placemark = try? await CLGeocoder().reverseGeocodeLocation(location).first, !Task.isCancelled else {
            centerAddress = nil
            return
        }
        let street = [placemark.subThoroughfare, placemark.thoroughfare].compactMap { $0 }.joined(separator: " ")
        let name = street.isEmpty ? (placemark.name ?? placemark.locality ?? String(localized: "Point sur la carte")) : street
        centerAddress = (name, placemark.locality)
    }
}
