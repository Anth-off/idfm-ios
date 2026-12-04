import LigneCore
import SwiftUI

/// Les nouveautés, une fois après une mise à jour, comme la présentation du premier lancement : le logo, ce qui change
/// avec son icône, et « Continuer ». Revoyables depuis Réglages.
struct WhatsNewView: View {
    var onContinue: () -> Void
    @State private var shown = false
    @Environment(\.accessibilityReduceMotion) private var systemReduceMotion
    private var reduceMotion: Bool { systemReduceMotion || Effects.shared.reduced }

    /// La version que décrivent ces nouveautés : à mettre à jour à chaque version qui en a.
    static let version = "1.2"
    /// La dernière version dont les nouveautés ont été vues (ou passées avec la présentation).
    static let seenKey = "whatsNew.seenVersion"

    /// À montrer maintenant ? Après une mise à jour vers `version`, une seule fois ; jamais à la première installation.
    static func isPending(welcomeSeen: Bool, seenVersion: String) -> Bool {
        AppRelease.shouldShowWhatsNew(current: AppUpdate.installedVersion, notesVersion: version,
                                      lastSeen: seenVersion.isEmpty ? nil : seenVersion, welcomeSeen: welcomeSeen)
    }

    private struct Feature {
        let icon: String
        let color: Color
        let title: String
        let text: String
    }

    private var features: [Feature] {
        let list = [
            Feature(icon: "exclamationmark.triangle.fill", color: Theme.warning, title: String(localized: "L'info trafic de toutes les lignes"),
                    text: String(localized: "Bus compris : vos lignes en tête de l'onglet Trafic, une page par ligne avec ce qui est en cours et à venir, et une recherche (« bus 75 »). Un arrêt fermé ou des travaux ne passent plus pour une ligne interrompue.")),
            Feature(icon: "dot.radiowaves.left.and.right", color: Theme.live, title: String(localized: "Votre rame aide les autres voyageurs"),
                    text: String(localized: "Pendant un trajet guidé, sa position est partagée automatiquement, sans votre compte ni identifiant : elle apparaît à sa vraie place sur la carte et ses horaires sont corrigés pour tous. Désactivable dans Réglages.")),
            Feature(icon: "map.fill", color: Color(hex: "E3E33A"), title: String(localized: "La carte en direct, même en cas de panne"),
                    text: String(localized: "Quand le flux temps réel de tout le réseau ne répond plus, les métros et les RER restent sur la carte : ils sont relus ligne par ligne.")),
            Feature(icon: "arrow.down.app.fill", color: Theme.position, title: String(localized: "Toujours la dernière version"),
                    text: String(localized: "Une nouvelle version sur l'App Store ? L'app vous le dit, et vous l'installez en un geste.")),
            Feature(icon: "sparkles", color: Color(hex: "B48CFF"), title: String(localized: "Les nouveautés à chaque mise à jour"),
                    text: String(localized: "Cet écran présente ce qui change. Revoyez-le quand vous voulez dans Réglages.")),
        ]
        #if OUTILS || DEBUG
        // La version de test a en plus le tableau de bord des statistiques.
        return list + [Feature(icon: "chart.xyaxis.line", color: Theme.warning, title: String(localized: "Tableau de bord (version de test)"),
                               text: String(localized: "Combien de personnes utilisent l'app et ce qu'elles consultent : Réglages › Outils de test › Statistiques de l'app."))]
        #else
        return list
        #endif
    }

    var body: some View {
        ScrollView {
            VStack(spacing: 0) {
                AppMark(size: 84)
                    .shadow(color: Color(hex: "E3E33A").opacity(0.22), radius: 30, y: 10)
                    .scaleEffect(shown || reduceMotion ? 1 : 0.5)
                    .opacity(shown || reduceMotion ? 1 : 0)
                    .padding(.top, 40)

                (Text("Nouveautés de la version\n").foregroundStyle(Theme.text)
                    + Text(verbatim: Self.version).foregroundStyle(
                        LinearGradient(colors: [Color(hex: "E3E33A"), Theme.live], startPoint: .leading, endPoint: .trailing)
                    ))
                    .font(.system(size: 34, weight: .heavy))
                    .multilineTextAlignment(.center)
                    .padding(.top, 24)
                    .staggeredAppear(1)
                    .accessibilityAddTraits(.isHeader)

                VStack(alignment: .leading, spacing: 26) {
                    ForEach(features.indices, id: \.self) { index in
                        row(features[index])
                            .staggeredAppear(index + 2, step: 0.07)
                    }
                }
                .padding(.top, 36)
            }
            .padding(.horizontal, 32)
            .padding(.bottom, 24)
            .frame(maxWidth: 560)
            .frame(maxWidth: .infinity)
        }
        .scrollIndicators(.hidden)
        .safeAreaInset(edge: .bottom) {
            Button("Continuer", action: onContinue)
                .buttonStyle(PrimaryButtonStyle())
                .padding(.horizontal, 32)
                .padding(.top, 14)
                .padding(.bottom, 10)
                .frame(maxWidth: 560)
                .frame(maxWidth: .infinity)
                .background(Theme.background.opacity(0.97).ignoresSafeArea())
        }
        .background(Theme.background.ignoresSafeArea())
        .onAppear {
            Statistiques.screen("nouveautes")
            withAnimation(.spring(response: 0.7, dampingFraction: 0.62).delay(0.1)) { shown = true }
        }
    }

    private func row(_ feature: Feature) -> some View {
        HStack(alignment: .top, spacing: 18) {
            Image(systemName: feature.icon)
                .font(.system(size: 28, weight: .semibold))
                .symbolRenderingMode(.hierarchical)
                .foregroundStyle(feature.color)
                .frame(width: 44)
            VStack(alignment: .leading, spacing: 3) {
                Text(feature.title)
                    .font(.system(size: 16, weight: .bold))
                    .foregroundStyle(Theme.text)
                Text(feature.text)
                    .font(.system(size: 15))
                    .foregroundStyle(Theme.muted)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .accessibilityElement(children: .combine)
    }
}

/// « Nouvelle version disponible » (version App Store) : la version publiée, ses notes, et l'App Store en un geste.
struct UpdateAvailableView: View {
    let listing: AppRelease.StoreListing
    var onUpdate: () -> Void
    var onLater: () -> Void

    var body: some View {
        VStack(spacing: 0) {
            AppMark(size: 68)
                .shadow(color: Theme.position.opacity(0.25), radius: 24, y: 8)
                .overlay(alignment: .bottomTrailing) {
                    Image(systemName: "arrow.down.circle.fill")
                        .font(.system(size: 26, weight: .bold))
                        .symbolRenderingMode(.palette)
                        .foregroundStyle(Theme.text, Theme.position)
                        .background(Circle().fill(Theme.background).padding(2))
                        .offset(x: 8, y: 8)
                }
                .padding(.top, 30)

            Text("Nouvelle version disponible")
                .font(.system(size: 26, weight: .heavy))
                .foregroundStyle(Theme.text)
                .multilineTextAlignment(.center)
                .padding(.top, 22)
                .accessibilityAddTraits(.isHeader)

            Text("La version \(listing.version) de \(AppInfo.name) est sur l'App Store. Vous avez la version \(AppUpdate.installedVersion).")
                .font(.system(size: 15))
                .foregroundStyle(Theme.muted)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.top, 8)

            if let notes = listing.releaseNotes?.trimmingCharacters(in: .whitespacesAndNewlines), !notes.isEmpty {
                ScrollView {
                    Text(notes)
                        .font(.system(size: 14))
                        .foregroundStyle(Theme.textSecondary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(14)
                }
                .frame(maxHeight: 150)
                .background(Theme.surface, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                .padding(.top, 18)
            }

            Spacer(minLength: 18)

            Button(action: onUpdate) {
                Label("Mettre à jour", systemImage: "arrow.down.app.fill")
            }
            .buttonStyle(PrimaryButtonStyle())

            Button("Plus tard", action: onLater)
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(Theme.muted)
                .frame(maxWidth: .infinity, minHeight: 44)
                .padding(.top, 6)
        }
        .padding(.horizontal, 28)
        .padding(.bottom, 12)
        .frame(maxWidth: 560)
        .frame(maxWidth: .infinity)
        .background(Theme.background.ignoresSafeArea())
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
        .onAppear { Statistiques.screen("mise_a_jour") }
    }
}
