#if DEBUG
import LigneCore
import SwiftUI

/// Galerie de la mascotte, des écrans vides et des messages, photographiée au simulateur par la CI (test
/// `CarteCapturesTests`) : lancée avec `-galerie <page>`, l'app ne montre que cette page. Version de développement
/// seulement : la version publiée ne contient pas ce code.
enum Galerie {
    static let page: Int? = {
        let arguments = ProcessInfo.processInfo.arguments
        guard let index = arguments.firstIndex(of: "-galerie"), index + 1 < arguments.count else { return nil }
        return Int(arguments[index + 1])
    }()
}

struct GalerieView: View {
    let page: Int

    var body: some View {
        if page == 4 {
            // La carte des nouveautés de la version, telle qu'elle s'ouvre après la mise à jour.
            WhatsNewView {}
        } else if page == 5 {
            // « Où êtes-vous descendu ? » pour un trajet guidé : les arrêts de la ligne, et la gare du trajet suivant.
            AlightingSheet(trip: Self.busTrip, suggestion: nil)
        } else if page == 6 {
            // Pour une validation au portique : sa sortie, proposée d'après la validation suivante.
            AlightingSheet(trip: Self.validation, suggestion: (name: "Massy - Palaiseau", at: Self.today(15, 25)))
        } else {
            pages
        }
    }

    private static func today(_ hour: Int, _ minute: Int) -> Date {
        Calendar.current.date(bySettingHour: hour, minute: minute, second: 0, of: Date()) ?? Date()
    }

    private static var busTrip: TripRecord {
        let start = today(14, 30)
        let bus = LineInfo(id: "galerie:4451", code: "4451", mode: .bus, modeName: "Bus", colorHex: "8CC9E8", textColorHex: "000000",
                           direction: "Gare de Dourdan")
        var trip = TripRecord(id: "galerie-4451", start: start, end: start.addingTimeInterval(9 * 60), origin: "Rue de Châteaudun",
                              destination: "Gare de Dourdan", lines: [bus], source: .guidance, isBusOnly: true, distance: 2100,
                              distanceByMode: ["bus": 2100])
        trip.stops = [
            TripRecord.Stop(name: "Hôpital", arrival: start.addingTimeInterval(4 * 60), distance: 700),
            TripRecord.Stop(name: "Place du Marché", arrival: start.addingTimeInterval(6 * 60), distance: 1300),
            TripRecord.Stop(name: "Gare de Dourdan", arrival: start.addingTimeInterval(9 * 60), distance: 2100),
        ]
        return trip
    }

    private static var validation: TripRecord {
        let date = today(14, 51)
        return TripRecord(id: "navigo-galerie", start: date, end: date, origin: "Gare de Dourdan", destination: "", lines: [], source: .navigo)
    }

    private var pages: some View {
        ScrollView {
            VStack(spacing: 18) {
                switch page {
                case 1: moods
                case 2: failures
                default: empties
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
        }
        .scrollIndicators(.hidden)
        .background(Theme.background.ignoresSafeArea())
    }

    private var moods: some View {
        VStack(spacing: 18) {
            LazyVGrid(columns: Array(repeating: GridItem(.flexible()), count: 3), spacing: 10) {
                ForEach(Array(Self.allMoods.enumerated()), id: \.offset) { _, entry in
                    VStack(spacing: 4) {
                        Mascot(mood: entry.mood, size: 104)
                        Text(verbatim: entry.name)
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(Theme.muted)
                    }
                }
            }
            ToastView(toast: Toasts.Toast(message: "Trajet supprimé", systemImage: "trash", actionTitle: "Annuler",
                                          action: {}, duration: 600))
            ToastView(toast: Toasts.Toast(message: "« Bureau » ajouté aux favoris", systemImage: "star", actionTitle: nil,
                                          action: nil, duration: 600))
            OfflineBanner(since: Date().addingTimeInterval(-420))
        }
    }

    private var failures: some View {
        VStack(spacing: 8) {
            EmptyState(mood: .lost, title: Text("Aucun itinéraire à cette heure-ci"),
                       message: Text("Sans escaliers, il n'y a pas de chemin possible. Essayez avec, ou à une autre heure.")) {
                Button("Autoriser les escaliers") {}.buttonStyle(ChipButtonStyle())
                Button("Partir dans 30 min") {}.buttonStyle(ChipButtonStyle())
            }
            .card(padding: 8, radius: 22)
            EmptyState(mood: .sleeping, title: Text("Pas de réseau"),
                       message: Text("La recherche repart toute seule dès que le réseau revient.")) {
                Button("Réessayer") {}.buttonStyle(ChipButtonStyle())
            }
            .card(padding: 8, radius: 22)
        }
    }

    private var empties: some View {
        VStack(spacing: 8) {
            EmptyState(mood: .searching, title: Text("Aucun résultat pour « Chatelet Lez Halles »"),
                       message: Text("Vérifiez l'orthographe, ou essayez une gare, une adresse ou un commerce proche."),
                       mascotSize: 88)
                .card(padding: 8, radius: 22)
            EmptyState(mood: .waving, title: Text("Aucun trajet ce mois-ci"),
                       message: Text("Vos trajets guidés s'ajoutent ici tout seuls, avec leur coût."), mascotSize: 96) {
                Label("Ouvrir Raccourcis", systemImage: "arrow.up.forward.app")
                    .font(.system(size: 14, weight: .semibold))
            }
            .card(padding: 8, radius: 22)
            EmptyState(mood: .sad, title: Text("Le service ne répond pas"),
                       message: Text("Le service est très demandé en ce moment. Réessayez dans quelques minutes."), mascotSize: 88)
                .card(padding: 8, radius: 22)
        }
    }

    private static let allMoods: [(name: String, mood: Mascot.Mood)] = [
        ("calm", .calm), ("waving", .waving), ("searching", .searching), ("lost", .lost),
        ("sad", .sad), ("sleeping", .sleeping), ("happy", .happy),
    ]
}
#endif
