import SwiftUI

/// Démarrer un enregistrement sans ouvrir l'app, iPhone verrouillé ou dans la poche.
struct QuickStartGuideView: View {
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                Text("Dans une situation tendue, on n'a pas le temps de chercher l'app. Choisissez une ou plusieurs façons de démarrer en une seconde :")
                    .font(.subheadline)
                    .foregroundStyle(Theme.muted)

                GuideStep(
                    icon: "button.horizontal.top.press",
                    title: "Bouton Action (iPhone 15 Pro et plus récents)",
                    steps: [
                        "Réglages › Bouton Action.",
                        "Faites défiler jusqu'à « Commande », puis choisissez « Témoin – Enregistrer ».",
                        "Un appui long démarre l'enregistrement, un autre l'arrête, même dans la poche.",
                    ]
                )
                GuideStep(
                    icon: "switch.2",
                    title: "Centre de contrôle",
                    steps: [
                        "Ouvrez le Centre de contrôle (glisser depuis le coin en haut à droite).",
                        "Touchez « + » en haut à gauche, puis « Ajouter une commande ».",
                        "Cherchez « Témoin » et ajoutez « Enregistrer ».",
                    ]
                )
                GuideStep(
                    icon: "lock.iphone",
                    title: "Écran verrouillé",
                    steps: [
                        "Sur l'écran verrouillé, touchez longuement puis « Personnaliser » › « Écran verrouillé ».",
                        "Touchez le bouton en bas à gauche ou à droite (lampe, appareil photo), retirez-le avec « – ».",
                        "Touchez « + » et choisissez « Témoin – Enregistrer ».",
                    ]
                )
                GuideStep(
                    icon: "hand.tap",
                    title: "Toucher le dos de l'iPhone",
                    steps: [
                        "Réglages › Accessibilité › Toucher › Toucher le dos.",
                        "Choisissez « Toucher deux fois » ou « Toucher trois fois ».",
                        "Dans la liste, choisissez le raccourci « Enregistrer » de Témoin.",
                    ]
                )
                GuideStep(
                    icon: "mic.badge.plus",
                    title: "Siri",
                    steps: [
                        "« Dis Siri, démarre Témoin. »",
                        "« Dis Siri, arrête Témoin. »",
                        "« Dis Siri, mets Témoin en pause. »",
                    ]
                )

                VStack(alignment: .leading, spacing: 8) {
                    Label("Pendant l'enregistrement", systemImage: "lightbulb")
                        .font(.headline)
                        .foregroundStyle(Theme.text)
                    tip("Une vibration confirme le démarrage, deux vibrations l'arrêt.")
                    tip("L'enregistrement continue écran verrouillé ; il s'affiche sur l'écran verrouillé et dans la Dynamic Island, avec Pause et Arrêter.")
                    tip("Dans une poche, micro (en bas de l'iPhone) vers le haut et vers l'extérieur ; évitez les poches serrées et les sacs fermés.")
                    tip("Pendant un appel, l'enregistrement se met en pause puis reprend tout seul.")
                    tip("Gardez assez de batterie : une heure d'enregistrement consomme peu, mais l'iPhone doit rester allumé.")
                    tip("Juste après, notez dans la fiche de l'enregistrement qui était présent et ce qui s'est passé.")
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .card()
            }
            .padding(16)
        }
        .background(Theme.background)
        .navigationTitle("Démarrer vite")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .confirmationAction) {
                Button("OK") { dismiss() }
            }
        }
    }

    private func tip(_ text: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text("•").foregroundStyle(Theme.voice)
            Text(text)
                .font(.subheadline)
                .foregroundStyle(Theme.muted)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

private struct GuideStep: View {
    var icon: String
    var title: String
    var steps: [String]

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Label(title, systemImage: icon)
                .font(.headline)
                .foregroundStyle(Theme.text)
            ForEach(Array(steps.enumerated()), id: \.offset) { index, step in
                HStack(alignment: .firstTextBaseline, spacing: 10) {
                    Text("\(index + 1)")
                        .font(.caption.weight(.bold).monospacedDigit())
                        .frame(width: 20, height: 20)
                        .background(Theme.raised, in: Circle())
                        .foregroundStyle(Theme.text)
                    Text(step)
                        .font(.subheadline)
                        .foregroundStyle(Theme.muted)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .card()
    }
}

/// Résumé du droit français sur les enregistrements faits à l'insu des personnes.
struct LegalInfoView: View {
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                Text("Ce résumé aide à comprendre les règles ; il ne remplace pas l'avis d'un avocat, d'un syndicat ou du Défenseur des droits. Le droit peut évoluer.")
                    .font(.footnote)
                    .foregroundStyle(Theme.pause)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .card()

                LegalSection(
                    title: "Devant le conseil de prud'hommes (et les juges civils)",
                    paragraphs: [
                        "Depuis le 22 décembre 2023, une preuve obtenue de façon déloyale, comme un enregistrement fait à l'insu de la personne, n'est plus écartée d'office (Cour de cassation, assemblée plénière, n° 20-20.648).",
                        "Le juge vérifie deux choses : que l'enregistrement est indispensable pour prouver ce que vous affirmez, et que l'atteinte aux droits des personnes enregistrées est strictement proportionnée au but poursuivi.",
                        "Si d'autres preuves suffisent déjà, l'enregistrement peut être écarté : en janvier 2024, l'enregistrement clandestin d'un entretien a été refusé parce que les autres pièces de la salariée laissaient déjà supposer le harcèlement (Cass. soc., 17 janvier 2024, n° 22-17.474).",
                        "En cas de harcèlement ou de discrimination, il suffit de présenter des faits qui en laissent supposer l'existence ; c'est ensuite à l'employeur de prouver le contraire (Code du travail, art. L1154-1 et L1134-1).",
                    ]
                )
                LegalSection(
                    title: "Devant le juge pénal (plainte)",
                    paragraphs: [
                        "La preuve est libre (Code de procédure pénale, art. 427) : un enregistrement fait par un particulier, même à l'insu de la personne, peut être produit, et le juge en apprécie la valeur (par exemple Cass. crim., 31 janvier 2012, n° 11-85.464).",
                    ]
                )
                LegalSection(
                    title: "Ce qui reste interdit",
                    paragraphs: [
                        "Enregistrer des paroles prononcées à titre privé ou confidentiel sans le consentement des personnes, puis les conserver, les diffuser ou les publier, est puni par le Code pénal (art. 226-1 et 226-2).",
                        "Utilisez un enregistrement seulement pour vous défendre : remettez-le à votre avocat, à l'inspection du travail, à la police ou à la justice. Ne le diffusez jamais, ni sur les réseaux sociaux ni auprès de collègues.",
                    ]
                )
                LegalSection(
                    title: "Pour que l'enregistrement compte",
                    paragraphs: [
                        "Gardez l'original intact : Témoin ne le modifie jamais, calcule son empreinte et le fait horodater par un organisme indépendant.",
                        "Rassemblez d'autres preuves : courriels, messages, certificats médicaux, témoignages écrits, arrêts de travail, et vos notes prises le jour même.",
                        "Faites-vous accompagner : un avocat, un syndicat ou le CSE, l'inspection du travail, la médecine du travail, le Défenseur des droits (3928 ou defenseurdesdroits.fr).",
                    ]
                )
                LegalSection(
                    title: "En cas de danger",
                    paragraphs: [
                        "Appelez le 17 (police) ou le 112. Si vous ne pouvez pas parler, envoyez un SMS au 114.",
                    ]
                )
            }
            .padding(16)
        }
        .background(Theme.background)
        .navigationTitle("Ce que dit la loi")
        .navigationBarTitleDisplayMode(.inline)
    }
}

private struct LegalSection: View {
    var title: String
    var paragraphs: [String]

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(title)
                .font(.headline)
                .foregroundStyle(Theme.text)
            ForEach(paragraphs, id: \.self) { paragraph in
                Text(paragraph)
                    .font(.subheadline)
                    .foregroundStyle(Theme.muted)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .card()
    }
}
