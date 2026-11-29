import LigneCore
import MapKit
import UIKit

/// Sous terre, le réseau mobile est lent ou absent : là où va la rame, la carte resterait grise
/// (fonds de carte pas encore chargés). Au départ du guidage, tant que le réseau est bon, on fait
/// dessiner à MapKit des images invisibles de la carte le long des lignes souterraines du trajet,
/// au zoom du guidage : il en garde les fonds en cache, et la carte les retrouve sans réseau.
@MainActor
final class MapTilePrefetcher {
    static let shared = MapTilePrefetcher()

    private var task: Task<Void, Never>?
    private var done: Set<String> = []

    /// Une fois par itinéraire (les mêmes lignes ne sont pas rechargées après une reprise).
    func prefetch(_ journey: Journey) {
        let key = journey.transitLegs.map { "\($0.line?.id ?? "")@\($0.boardingStop?.id ?? "")" }.joined(separator: "|")
        guard !key.isEmpty, !done.contains(key) else { return }
        let points = MapPrefetch.points(for: journey)
        guard !points.isEmpty else { return }
        done.insert(key)
        task?.cancel()
        task = Task {
            // Le zoom du guidage, puis une vue plus large (carte dézoomée d'un geste).
            for distance in [1600.0, 5000.0] {
                let step = distance > 2000 ? 4 : 1
                for point in stride(from: 0, to: points.count, by: step).map({ points[$0] }) {
                    guard !Task.isCancelled else { return }
                    await Self.render(at: point, distance: distance)
                }
            }
        }
    }

    private static func render(at point: Coordinate, distance: Double) async {
        let options = MKMapSnapshotter.Options()
        options.camera = MKMapCamera(lookingAtCenter: point.cl, fromDistance: distance, pitch: 0, heading: 0)
        options.size = CGSize(width: 390, height: 640)
        options.traitCollection = UITraitCollection(userInterfaceStyle: .dark)
        // Le même style que la carte du guidage : ce sont ces fonds-là qu'elle demandera.
        let configuration = MKStandardMapConfiguration(elevationStyle: .flat, emphasisStyle: .muted)
        configuration.pointOfInterestFilter = .excludingAll
        options.preferredConfiguration = configuration
        let snapshotter = MKMapSnapshotter(options: options)
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            snapshotter.start { _, _ in continuation.resume() }
        }
    }
}
