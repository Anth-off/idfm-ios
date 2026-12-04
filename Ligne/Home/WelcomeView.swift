import SwiftUI

/// Présentation de l'app au premier lancement, comme les écrans « Bienvenue » des apps d'Apple :
/// le logo, le nom, les atouts avec leur icône, et « Continuer ». Revoyable depuis Réglages.
struct WelcomeView: View {
    var onContinue: () -> Void
    @State private var shown = false
    @Environment(\.accessibilityReduceMotion) private var systemReduceMotion
    private var reduceMotion: Bool { systemReduceMotion || Effects.shared.reduced }

    /// Vrai une fois la présentation vue.
    static let seenKey = "welcome.seen"

    private struct Feature {
        let icon: String
        let color: Color
        let title: String
        let text: String
    }

    private let features: [Feature] = [
        Feature(icon: "location.north.line.fill", color: Theme.position, title: String(localized: "Guidé jusqu'au quai"),
                text: String(localized: "La consigne du moment en très gros : où marcher, quel quai, combien d'arrêts avant de descendre. Sur l'écran verrouillé aussi.")),
        Feature(icon: "tram.fill.tunnel", color: Color(hex: "E3E33A"), title: String(localized: "Même sous terre"),
                text: String(localized: "Sans GPS, les horaires en temps réel, les capteurs de l'iPhone et le Wi-Fi des stations suivent votre rame.")),
        Feature(icon: "clock.arrow.2.circlepath", color: Theme.live, title: String(localized: "Le temps réel d'Île-de-France Mobilités"),
                text: String(localized: "Retard, travaux, correspondance compromise : un autre itinéraire vous est proposé, jamais imposé.")),
        Feature(icon: "eurosign.circle.fill", color: Theme.warning, title: String(localized: "Vos trajets et vos dépenses"),
                text: String(localized: "Chaque trajet est noté avec son prix selon votre titre : Navigo, Liberté+ ou tickets.")),
        Feature(icon: "person.crop.circle.fill.badge.checkmark", color: Color(hex: "B48CFF"), title: String(localized: "Votre profil"),
                text: String(localized: "Connectez-vous avec Apple pour retrouver vos lieux, vos favoris et vos trajets.")),
    ]

    var body: some View {
        ScrollView {
            VStack(spacing: 0) {
                AppMark(size: 92)
                    .shadow(color: Color(hex: "E3E33A").opacity(0.22), radius: 30, y: 10)
                    .scaleEffect(shown || reduceMotion ? 1 : 0.5)
                    .opacity(shown || reduceMotion ? 1 : 0)
                    .padding(.top, 44)

                (Text("Bienvenue dans\n").foregroundStyle(Theme.text)
                    + Text(AppInfo.name).foregroundStyle(
                        LinearGradient(colors: [Color(hex: "E3E33A"), Theme.live], startPoint: .leading, endPoint: .trailing)
                    ))
                    .font(.system(size: 36, weight: .heavy))
                    .multilineTextAlignment(.center)
                    .padding(.top, 26)
                    .staggeredAppear(1)
                    .accessibilityAddTraits(.isHeader)

                VStack(alignment: .leading, spacing: 28) {
                    ForEach(features.indices, id: \.self) { index in
                        row(features[index])
                            .staggeredAppear(index + 2, step: 0.07)
                    }
                }
                .padding(.top, 40)
            }
            .padding(.horizontal, 32)
            .padding(.bottom, 24)
            .frame(maxWidth: 560)
            .frame(maxWidth: .infinity)
        }
        .scrollIndicators(.hidden)
        .safeAreaInset(edge: .bottom) { footer }
        .background(Theme.background.ignoresSafeArea())
        .onAppear {
            withAnimation(.spring(response: 0.7, dampingFraction: 0.62).delay(0.1)) { shown = true }
        }
    }

    private func row(_ feature: Feature) -> some View {
        HStack(alignment: .top, spacing: 18) {
            Image(systemName: feature.icon)
                .font(.system(size: 30, weight: .semibold))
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

    private var footer: some View {
        VStack(spacing: 14) {
            VStack(spacing: 6) {
                Image(systemName: "hand.raised.fill")
                    .font(.system(size: 15))
                    .foregroundStyle(Theme.position)
                Text("Votre position sert à vous guider ; à bord, celle de votre véhicule, sans identifiant, améliore la carte en direct pour tous. Vos trajets restent sur votre iPhone, sauf si vous vous connectez pour les retrouver partout.")
                    .font(.system(size: 12))
                    .foregroundStyle(Theme.faint)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Button("Continuer", action: onContinue)
                .buttonStyle(PrimaryButtonStyle())
        }
        .padding(.horizontal, 32)
        .padding(.top, 14)
        .padding(.bottom, 10)
        .frame(maxWidth: 560)
        .frame(maxWidth: .infinity)
        .background(Theme.background.opacity(0.97).ignoresSafeArea())
    }
}
