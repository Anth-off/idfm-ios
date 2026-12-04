import LigneCore
import SwiftUI

/// Un signalement des voyageurs : la ligne, ce qui se passe, depuis quand, et « Moi aussi » / « C'est reparti ».
struct CommunityReportRow: View {
    let report: CommunityReport
    var onVote: ((Bool) -> Void)?

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            if let line = report.line {
                LineBadge(line: line, size: 30)
            } else {
                Image(systemName: "person.3.fill")
                    .foregroundStyle(Theme.warning)
                    .frame(width: 30, height: 30)
            }
            VStack(alignment: .leading, spacing: 4) {
                Text(report.summary)
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(Theme.text)
                    .fixedSize(horizontal: false, vertical: true)
                Text(CommunityReportRow.detail(of: report))
                    .font(.system(size: 12))
                    .foregroundStyle(Theme.muted)
                if let onVote, !report.mine {
                    HStack(spacing: 8) {
                        Button { onVote(true) } label: { Label("Moi aussi", systemImage: "hand.raised.fill") }
                            .buttonStyle(ChipButtonStyle(isOn: report.myVote == "confirm"))
                        Button { onVote(false) } label: { Label("C'est reparti", systemImage: "checkmark") }
                            .buttonStyle(ChipButtonStyle(isOn: report.myVote == "deny"))
                    }
                    .padding(.top, 2)
                }
            }
        }
        .accessibilityElement(children: .contain)
    }

    static func detail(of report: CommunityReport) -> String {
        var parts: [String] = []
        if let direction = report.direction, !direction.isEmpty { parts.append(String(localized: "vers \(LigneFormat.shortName(direction))")) }
        if !report.stops.isEmpty { parts.append(report.stops.map { LigneFormat.shortName($0) }.joined(separator: ", ")) }
        parts.append(ago(report.lastAt))
        if report.confirmed { parts.append(String(localized: "confirmé")) }
        return parts.joined(separator: " · ")
    }

    static func ago(_ date: Date) -> String {
        let minutes = max(0, Int(Date().timeIntervalSince(date) / 60))
        return minutes < 1 ? String(localized: "à l'instant") : String(localized: "il y a \(minutes) min")
    }
}

/// Pendant le guidage : un signalement des voyageurs sur une ligne du trajet.
struct CommunityBanner: View {
    let report: CommunityReport
    let onVote: (Bool) -> Void
    let onDismiss: () -> Void

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: "person.3.fill")
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(Theme.warning)
                .padding(.top, 2)
            VStack(alignment: .leading, spacing: 6) {
                Text(report.summary + (report.line.map { " · \($0.displayName)" } ?? ""))
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(Theme.warningText)
                    .fixedSize(horizontal: false, vertical: true)
                Text("Signalé par les voyageurs · \(CommunityReportRow.detail(of: report))")
                    .font(.system(size: 12))
                    .foregroundStyle(Theme.warningText.opacity(0.75))
                if !report.mine {
                    HStack(spacing: 8) {
                        Button { onVote(true) } label: { Label("Moi aussi", systemImage: "hand.raised.fill") }
                            .buttonStyle(ChipButtonStyle(isOn: report.myVote == "confirm"))
                        Button { onVote(false) } label: { Label("C'est reparti", systemImage: "checkmark") }
                            .buttonStyle(ChipButtonStyle(isOn: false))
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            Button(action: onDismiss) {
                Image(systemName: "xmark")
                    .font(.system(size: 11, weight: .bold))
                    .foregroundStyle(Theme.warningText.opacity(0.8))
                    .frame(width: 32, height: 32)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Masquer le signalement")
        }
        .padding(.leading, 14)
        .padding(.trailing, 4)
        .padding(.vertical, 10)
        .background(Theme.warningBackground.opacity(0.97), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .shadow(color: .black.opacity(0.35), radius: 10, y: 4)
    }
}

/// Après une descente : « où valait-il mieux être dans la rame ? », pour conseiller les suivants.
struct TipPromptCard: View {
    let prompt: GuidanceSession.TipPrompt
    let onAnswer: (BoardingPosition) -> Void
    let onDismiss: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top) {
                Text("Aidez les suivants : à \(LigneFormat.shortName(prompt.stop)), où valait-il mieux être dans la rame pour \(prompt.label) ?")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(Theme.text)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 4)
                Button(action: onDismiss) {
                    Image(systemName: "xmark")
                        .font(.system(size: 11, weight: .bold))
                        .foregroundStyle(Theme.muted)
                        .frame(width: 28, height: 28)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Ne pas répondre")
            }
            HStack(spacing: 6) {
                ForEach(BoardingPosition.allCases) { position in
                    Button(position.title) { onAnswer(position) }
                        .buttonStyle(ChipButtonStyle())
                }
            }
        }
        .padding(14)
        .background(Theme.surfaceRaised.opacity(0.97), in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        .shadow(color: .black.opacity(0.35), radius: 10, y: 4)
    }
}

/// Une fois, à bord : la position de la rame est partagée (activé par défaut) pour la carte et les horaires de tous ;
/// « Ne pas partager » l'arrête tout de suite.
struct CrowdPromptCard: View {
    let line: LineInfo?
    let onAnswer: (Bool) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top, spacing: 10) {
                Image(systemName: "dot.radiowaves.left.and.right")
                    .font(.system(size: 15, weight: .bold))
                    .foregroundStyle(Theme.live)
                    .frame(width: 22)
                VStack(alignment: .leading, spacing: 4) {
                    Text("Vous aidez les autres voyageurs")
                        .font(.system(size: 14, weight: .bold))
                        .foregroundStyle(Theme.text)
                    Text("Pendant vos trajets guidés, la position de \(line.map { "ce \($0.displayName)" } ?? "votre véhicule") est partagée quand le GPS capte : il apparaît à sa vraie place sur la carte et ses horaires sont corrigés pour ceux qui l'attendent. Sans votre compte ni identifiant de l'iPhone, oublié après quelques minutes. Modifiable dans Réglages.")
                        .font(.system(size: 13))
                        .foregroundStyle(Theme.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            HStack(spacing: 8) {
                Button("D'accord") { onAnswer(true) }
                    .buttonStyle(ChipButtonStyle())
                Button("Ne pas partager") { onAnswer(false) }
                    .buttonStyle(ChipButtonStyle())
                Spacer(minLength: 0)
            }
        }
        .padding(14)
        .background(Theme.surfaceRaised.opacity(0.97), in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        .shadow(color: .black.opacity(0.35), radius: 10, y: 4)
    }
}

/// « Il y a du monde ? » à bord : un toucher, pour ceux qui attendent ce véhicule.
struct CrowdingPromptCard: View {
    let onAnswer: (CrowdLevel?) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top) {
                Text("Il y a du monde à bord ? Votre réponse s'affiche pour ceux qui attendent ce véhicule.")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(Theme.text)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 4)
                Button { onAnswer(nil) } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 11, weight: .bold))
                        .foregroundStyle(Theme.muted)
                        .frame(width: 28, height: 28)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Ne pas répondre")
            }
            HStack(spacing: 6) {
                ForEach(CrowdLevel.allCases) { level in
                    Button { onAnswer(level) } label: {
                        Label(level.title, systemImage: level.symbol)
                    }
                    .buttonStyle(ChipButtonStyle())
                }
            }
        }
        .padding(14)
        .background(Theme.surfaceRaised.opacity(0.97), in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        .shadow(color: .black.opacity(0.35), radius: 10, y: 4)
    }
}

/// Une information utile à ce moment du trajet, qu'on ferme d'un toucher (descente à la demande…).
struct InfoCard: View {
    let symbol: String
    let title: String
    let text: String
    let onDismiss: () -> Void

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: symbol)
                .font(.system(size: 15, weight: .bold))
                .foregroundStyle(Color(hex: "B48CFF"))
                .frame(width: 22)
            VStack(alignment: .leading, spacing: 3) {
                Text(title)
                    .font(.system(size: 14, weight: .bold))
                    .foregroundStyle(Theme.text)
                Text(text)
                    .font(.system(size: 13))
                    .foregroundStyle(Theme.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 4)
            Button(action: onDismiss) {
                Image(systemName: "xmark")
                    .font(.system(size: 11, weight: .bold))
                    .foregroundStyle(Theme.muted)
                    .frame(width: 28, height: 28)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Fermer")
        }
        .padding(14)
        .background(Theme.surfaceRaised.opacity(0.97), in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        .shadow(color: .black.opacity(0.35), radius: 10, y: 4)
    }
}

/// L'affluence signalée à bord : « Bondé », en orange ; « Debout », « Places assises » plus discrets.
struct CrowdBadge: View {
    let level: CrowdLevel
    var compact = false

    var body: some View {
        Label(level.title, systemImage: level.symbol)
            .font(.system(size: compact ? 11 : 12, weight: .semibold))
            .foregroundStyle(level == .full ? Theme.warning : (level == .standing ? Theme.textSecondary : Theme.live))
            .labelStyle(.titleAndIcon)
            .accessibilityLabel("Affluence signalée par un voyageur : \(level.title)")
    }
}

/// « Montez plutôt en tête de rame · d'après 5 voyageurs »
struct BoardingTipLabel: View {
    let tip: BoardingTip

    var body: some View {
        Label {
            Text("\(tip.position.advice) · d'après \(tip.count) voyageur\(tip.count > 1 ? "s" : "")")
        } icon: {
            Image(systemName: tip.position.symbol)
        }
        .font(.system(size: 13, weight: .semibold))
        .foregroundStyle(Theme.live)
    }
}
