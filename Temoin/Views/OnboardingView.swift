import AVFoundation
import SwiftUI

/// Premier lancement : à quoi sert l'app, comment démarrer vite, autorisations.
struct OnboardingView: View {
    @Environment(AppModel.self) private var model
    @State private var page = 0
    @State private var requesting = false

    var body: some View {
        VStack(spacing: 0) {
            TabView(selection: $page) {
                OnboardingPage(
                    icon: "waveform.badge.mic",
                    tint: Theme.voice,
                    title: "Gardez une trace de ce qui est dit",
                    points: [
                        ("record.circle", "Témoin enregistre tout, iPhone verrouillé ou dans la poche."),
                        ("scissors", "Il ne garde dans le fichier final que les passages où l'on parle, et coupe les blancs."),
                        ("wand.and.stars", "Les voix sont séparées des bruits de machines et de pas."),
                    ]
                )
                .tag(0)
                OnboardingPage(
                    icon: "checkmark.seal",
                    tint: Theme.proof,
                    title: "Une preuve que rien n'a été modifié",
                    points: [
                        ("doc.badge.clock", "L'enregistrement intégral est toujours gardé, jamais retouché."),
                        ("number", "Son empreinte est signée par un organisme indépendant : un horodatage certifié."),
                        ("doc.text", "Un rapport PDF indique l'heure réelle de chaque passage, à remettre à un avocat."),
                    ]
                )
                .tag(1)
                OnboardingPage(
                    icon: "hand.raised",
                    tint: Theme.pause,
                    title: "À utiliser pour vous défendre",
                    points: [
                        ("building.columns", "Un enregistrement fait à l'insu des personnes peut être accepté par un juge s'il est indispensable pour prouver vos droits."),
                        ("eye.slash", "Ne le diffusez jamais : remettez-le seulement à votre avocat, à l'inspection du travail ou à la justice."),
                        ("bolt.circle", "Ensuite, réglez un démarrage en une seconde : bouton Action, Centre de contrôle, Siri."),
                    ]
                )
                .tag(2)
            }
            .tabViewStyle(.page(indexDisplayMode: .always))

            VStack(spacing: 10) {
                Button {
                    if page < 2 {
                        withAnimation { page += 1 }
                    } else {
                        Task { await finish() }
                    }
                } label: {
                    Group {
                        if requesting {
                            ProgressView().tint(.white)
                        } else {
                            Text(page < 2 ? "Continuer" : "Autoriser le micro et commencer")
                        }
                    }
                    .font(.headline)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 6)
                }
                .buttonStyle(.borderedProminent)
                .tint(Theme.record)
                .disabled(requesting)

                if page == 2 {
                    Text("Le micro sert uniquement à enregistrer quand vous le demandez. Les notifications préviennent si un appel met l'enregistrement en pause.")
                        .font(.caption)
                        .foregroundStyle(Theme.muted)
                        .multilineTextAlignment(.center)
                }
            }
            .padding(.horizontal, 24)
            .padding(.bottom, 24)
        }
        .background(Theme.background)
    }

    private func finish() async {
        requesting = true
        if AVAudioApplication.shared.recordPermission == .undetermined {
            _ = await AVAudioApplication.requestRecordPermission()
        }
        await Notifier.requestAuthorization()
        requesting = false
        withAnimation { model.finishOnboarding() }
    }
}

private struct OnboardingPage: View {
    var icon: String
    var tint: Color
    var title: String
    var points: [(String, String)]

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                Image(systemName: icon)
                    .font(.system(size: 54, weight: .medium))
                    .foregroundStyle(tint)
                    .frame(maxWidth: .infinity)
                    .padding(.top, 48)
                Text(title)
                    .font(.title.weight(.bold))
                    .foregroundStyle(Theme.text)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: .infinity)
                ForEach(Array(points.enumerated()), id: \.offset) { _, point in
                    HStack(alignment: .top, spacing: 14) {
                        Image(systemName: point.0)
                            .font(.title3)
                            .foregroundStyle(tint)
                            .frame(width: 30)
                        Text(point.1)
                            .font(.body)
                            .foregroundStyle(Theme.muted)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
            .padding(.horizontal, 28)
            .padding(.bottom, 40)
        }
    }
}
