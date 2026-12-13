import LigneCore
import SwiftUI

/// « Besoin d'aide ? » : le 3117 (appel gratuit, 24 h/24, sur tout le réseau francilien, SNCF et RATP) pour signaler
/// une agression, un harcèlement ou tout danger ; le SMS au 31177 quand on ne peut pas parler, prérempli avec la
/// ligne, la direction, le train et les arrêts. Les numéros d'urgence restent le 17, le 15, le 18 et le 112.
struct SafetySheet: View {
    /// Le message prérempli (« RER B direction…, train…, entre … et …. Situation : »).
    let message: String
    @Environment(\.openURL) private var openURL

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                HStack(spacing: 12) {
                    Image(systemName: "shield")
                        .font(.system(size: 22, weight: .bold))
                        .foregroundStyle(Theme.warning)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Besoin d'aide ?")
                            .font(.system(size: 22, weight: .bold))
                            .foregroundStyle(Theme.text)
                        Text("Victime ou témoin d'une agression, d'un harcèlement, d'une situation dangereuse.")
                            .font(.system(size: 13))
                            .foregroundStyle(Theme.textSecondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }

                action(title: String(localized: "Appeler le 3117"), detail: String(localized: "Gratuit, 24 h/24, sur tout le réseau francilien (SNCF et RATP)."),
                       symbol: "phone", tint: Theme.warning) {
                    if let url = SafetyAlert.phoneURL(SafetyAlert.callNumber) { openURL(url) }
                }

                action(title: String(localized: "Envoyer un SMS au 31177"), detail: String(localized: "Si vous ne pouvez pas parler. Le message est prérempli, complétez-le."),
                       symbol: "message", tint: Theme.position) {
                    if let url = SafetyAlert.smsURL(message: message) { openURL(url) }
                }

                Text(message + "…")
                    .font(.system(size: 13).italic())
                    .foregroundStyle(Theme.muted)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(12)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Theme.surface, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                    .accessibilityLabel("Message prérempli : \(message)")

                Text("Danger immédiat, urgence vitale")
                    .eyebrowStyle()
                    .padding(.top, 6)
                HStack(spacing: 8) {
                    emergency("112", String(localized: "Urgences"))
                    emergency("17", String(localized: "Police"))
                    emergency("15", String(localized: "SAMU"))
                    emergency("18", String(localized: "Pompiers"))
                }

                Text("Le 3117 et le 31177 ne remplacent pas les numéros d'urgence : ils permettent aux agents des transports d'intervenir plus vite.")
                    .font(.system(size: 12))
                    .foregroundStyle(Theme.faint)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(20)
        }
        .background(Theme.background)
    }

    private func action(title: String, detail: String, symbol: String, tint: Color, perform: @escaping () -> Void) -> some View {
        Button(action: perform) {
            HStack(spacing: 14) {
                Image(systemName: symbol)
                    .font(.system(size: 18, weight: .bold))
                    .foregroundStyle(Theme.background)
                    .frame(width: 44, height: 44)
                    .background(tint, in: Circle())
                VStack(alignment: .leading, spacing: 3) {
                    Text(title)
                        .font(.system(size: 17, weight: .bold))
                        .foregroundStyle(Theme.text)
                    Text(detail)
                        .font(.system(size: 13))
                        .foregroundStyle(Theme.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 0)
            }
            .padding(14)
            .background(Theme.surfaceRaised, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        }
        .buttonStyle(PressableStyle())
    }

    private func emergency(_ number: String, _ label: String) -> some View {
        Button {
            if let url = SafetyAlert.phoneURL(number) { openURL(url) }
        } label: {
            VStack(spacing: 2) {
                Text(number)
                    .font(.system(size: 20, weight: .heavy))
                    .foregroundStyle(Theme.text)
                Text(label)
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(Theme.muted)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 10)
            .background(Theme.surface, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        }
        .buttonStyle(PressableStyle())
        .accessibilityLabel("Appeler le \(number), \(label)")
    }
}
