import LigneCore
import SwiftUI
import UIKit

/// Justificatif de retard : les transporteurs le délivrent eux-mêmes (formulaire en ligne). L'app donne le bon
/// formulaire pour chaque ligne du trajet et les renseignements à y reporter.
struct DelayCertificateSheet: View {
    let trip: TripRecord
    @Environment(\.openURL) private var openURL
    @State private var copied = false

    private var summary: String { DelayCertificate.summary(of: trip) }

    /// Un formulaire par transporteur, avec ses lignes.
    private struct Form: Identifiable {
        let company: DelayCertificate.Operator
        var lines: [LineInfo]
        var id: String { company.rawValue }
    }

    private var forms: [Form] {
        var result: [Form] = []
        for line in trip.lines {
            let company = DelayCertificate.operator(of: line)
            if let index = result.firstIndex(where: { $0.company == company }) {
                result[index].lines.append(line)
            } else {
                result.append(Form(company: company, lines: [line]))
            }
        }
        return result
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                Text("Justificatif de retard")
                    .font(.system(size: 22, weight: .bold))
                    .foregroundStyle(Theme.text)
                Text("Pour un employeur ou une école, le justificatif officiel se demande au transporteur de la ligne, en ligne, avec la ligne, la date et l'heure du trajet.")
                    .font(.system(size: 14))
                    .foregroundStyle(Theme.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)

                VStack(alignment: .leading, spacing: 10) {
                    Text(summary)
                        .font(.system(size: 14))
                        .foregroundStyle(Theme.text)
                        .textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                    Button {
                        UIPasteboard.general.string = summary
                        withAnimation { copied = true }
                    } label: {
                        Label(copied ? String(localized: "Copié") : String(localized: "Copier ces renseignements"), systemImage: copied ? "checkmark" : "doc.on.doc")
                    }
                    .buttonStyle(ChipButtonStyle())
                }
                .padding(14)
                .background(Theme.surface, in: RoundedRectangle(cornerRadius: 16, style: .continuous))

                ForEach(forms) { entry in
                    Button {
                        openURL(entry.company.url)
                    } label: {
                        HStack(spacing: 12) {
                            HStack(spacing: 4) {
                                ForEach(Array(entry.lines.prefix(3).enumerated()), id: \.offset) { _, line in LineBadge(line: line, size: 24) }
                            }
                            VStack(alignment: .leading, spacing: 2) {
                                Text("Formulaire \(entry.company.name)")
                                    .font(.system(size: 16, weight: .bold))
                                    .foregroundStyle(Theme.text)
                                Text(entry.company == .sncf ? String(localized: "Bulletin de retard, pour les 3 derniers jours de circulation") : String(localized: "Attestation de retard en ligne"))
                                    .font(.system(size: 12))
                                    .foregroundStyle(Theme.muted)
                            }
                            Spacer(minLength: 0)
                            Image(systemName: "arrow.up.right.square")
                                .foregroundStyle(Theme.muted)
                        }
                        .padding(14)
                        .background(Theme.surfaceRaised, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                    }
                    .buttonStyle(PressableStyle())
                }

                Text("Mon Réseau IDF ne délivre pas de justificatif : seuls les transporteurs le peuvent.")
                    .font(.system(size: 12))
                    .foregroundStyle(Theme.faint)
            }
            .padding(20)
        }
        .background(Theme.background)
    }
}
