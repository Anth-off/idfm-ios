#if DEBUG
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
        } else {
            pages
        }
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
