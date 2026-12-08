import Foundation
import LigneCore

/// Journal du trajet en cours : positions iOS (GPS, Wi-Fi, antennes), capteurs, pression, et décisions du
/// guidage. Gardé sur l'iPhone pour comprendre un trajet raté sous terre et régler la détection sur de
/// vrais trajets. Rien n'est envoyé : on le partage soi-même depuis Réglages.
///
/// Outil de debug : seulement dans la version de test (TestFlight, drapeau OUTILS) et en développement. La
/// version App Store n'écrit rien, et efface le journal laissé par une ancienne version de test.
final class TripJournal {
    static let shared = TripJournal()

    private let queue = DispatchQueue(label: "ligne.journal", qos: .utility)
    private var handle: FileHandle?
    private var startedAt = Date()

    static var url: URL {
        FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("journal-dernier-trajet.txt")
    }

    static var exists: Bool { FileManager.default.fileExists(atPath: url.path) }

    /// Version App Store : le journal d'une ancienne version de test (il contient des positions) est effacé.
    static func discardIfUnused() {
        #if !(OUTILS || DEBUG)
        try? FileManager.default.removeItem(at: url)
        #endif
    }

    /// Nouveau trajet : le journal repart de zéro (le trajet repris après une relance continue l'ancien).
    func start(_ journey: Journey, resumed: Bool) {
        #if OUTILS || DEBUG
        queue.async {
            let url = Self.url
            if !resumed || !FileManager.default.fileExists(atPath: url.path) {
                try? Data().write(to: url)
            }
            self.handle = try? FileHandle(forWritingTo: url)
            _ = try? self.handle?.seekToEnd()
            self.startedAt = Date()
            var lines = ["# Mon Réseau IDF · journal du trajet · \(Self.stamp(Date()))\(resumed ? " (repris)" : "")"]
            for (i, leg) in journey.legs.enumerated() {
                let line = leg.line.map { "\($0.displayName) dir. \($0.shortDirection)" } ?? leg.kind.rawValue
                lines.append("# section \(i) \(line) \(Self.time(leg.departure))→\(Self.time(leg.arrival))")
                for (k, stop) in leg.stops.enumerated() {
                    let c = stop.coordinate.map { String(format: "%.5f,%.5f", $0.latitude, $0.longitude) } ?? "-"
                    lines.append("#   \(k) \(stop.name) \(c) arr \(Self.time(stop.arrival)) dép \(Self.time(stop.departure))")
                }
            }
            self.write(lines.joined(separator: "\n") + "\n")
        }
        #endif
    }

    /// Une ligne datée (« fix », « capteurs », « portes », « recalage »…).
    func log(_ text: @autoclosure () -> String) {
        #if OUTILS || DEBUG
        let message = text()
        let line = "\(Self.time(Date())) \(message)\n"
        queue.async { self.write(line) }
        // L'enregistreur de trajets en garde une copie, à sa place dans le temps.
        RecordingSink.shared.journal(message)
        #endif
    }

    func stop() {
        #if OUTILS || DEBUG
        queue.async {
            try? self.handle?.close()
            self.handle = nil
        }
        #endif
    }

    private func write(_ text: String) {
        guard let handle, let data = text.data(using: .utf8) else { return }
        // Au-delà de 5 Mo (trajet sans fin), on arrête d'écrire.
        if let size = try? handle.offset(), size > 5_000_000 { return }
        try? handle.write(contentsOf: data)
    }

    private static let clock: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "fr_FR")
        formatter.timeZone = NavitiaDate.timeZone
        formatter.dateFormat = "HH:mm:ss"
        return formatter
    }()

    private static let day: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "fr_FR")
        formatter.timeZone = NavitiaDate.timeZone
        formatter.dateFormat = "dd/MM/yyyy HH:mm"
        return formatter
    }()

    static func time(_ date: Date) -> String { clock.string(from: date) }

    private static func stamp(_ date: Date) -> String { day.string(from: date) }
}
