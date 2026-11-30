import LigneCore
import MessageUI
import SwiftUI
import UIKit

/// Partager le trajet avec quelqu'un qui n'a ni l'app ni d'iPhone :
/// un SMS avec un lien vers une page web qui suit le trajet en direct.
struct ShareTripSheet: View {
    let session: GuidanceSession
    @Environment(\.dismiss) private var dismiss
    @State private var showMessages = false
    @State private var copied = false
    @State private var pickContact = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                VStack(alignment: .leading, spacing: 6) {
                    Text("Partager mon trajet")
                        .font(Theme.display(32))
                        .foregroundStyle(Theme.text)
                    Text(intro)
                        .font(.system(size: 14))
                        .foregroundStyle(Theme.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                }

                followersSection

                if session.canShareLive {
                    liveSection
                }

                if !session.canShareLive || session.share != nil {
                    sendButtons
                }

                Text(session.shareMessage)
                    .font(.system(size: 13))
                    .foregroundStyle(Theme.muted)
                    .padding(12)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Theme.surfaceRaised, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                    .textSelection(.enabled)
                    .accessibilityLabel("Aperçu du message : \(session.shareMessage)")
            }
            .padding(24)
        }
        .scrollIndicators(.hidden)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(Theme.surface.ignoresSafeArea())
        .background(
            ContactPicker(isPresented: $pickContact) { name, phone in
                dismiss()
                Task {
                    try? await Task.sleep(nanoseconds: 700_000_000)
                    await session.addFollower(name: name, phone: phone)
                }
            }
            .frame(width: 0, height: 0)
        )
        .sheet(isPresented: $showMessages) {
            MessageComposeView(messageBody: session.shareMessage) { showMessages = false }
                .ignoresSafeArea()
        }
        .task {
            if session.canShareLive && session.share == nil {
                await session.startSharing()
            }
        }
    }

    /// Comme « Partager l'heure d'arrivée » de Plans : un contact, des SMS aux moments clés.
    private var followersSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Prévenir un proche").eyebrowStyle()
            ForEach(session.followers) { follower in
                HStack(spacing: 12) {
                    Image(systemName: "person.crop.circle.fill")
                        .font(.system(size: 26))
                        .foregroundStyle(Theme.live)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(follower.name)
                            .font(.system(size: 15, weight: .semibold))
                            .foregroundStyle(Theme.text)
                        Text(follower.phone)
                            .font(.system(size: 12))
                            .foregroundStyle(Theme.muted)
                    }
                    Spacer()
                    Button {
                        withAnimation { session.removeFollower(follower) }
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .font(.system(size: 20))
                            .foregroundStyle(Theme.faint)
                    }
                    .accessibilityLabel("Ne plus prévenir \(follower.name)")
                }
                .padding(12)
                .background(Theme.liveBackground, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                .transition(.move(edge: .leading).combined(with: .opacity))
            }
            Button {
                pickContact = true
            } label: {
                Label(session.followers.isEmpty ? String(localized: "Choisir un contact") : String(localized: "Ajouter un contact"), systemImage: "person.crop.circle.badge.plus")
            }
            .buttonStyle(PrimaryButtonStyle())
            Text("Un SMS prêt à partir au départ, si l'arrivée change de 5 minutes ou plus, et à l'arrivée. iOS ne laisse aucune app envoyer un SMS seule : une notification vous propose chaque message, il suffit de toucher Envoyer.")
                .font(.system(size: 12))
                .foregroundStyle(Theme.muted)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var intro: String {
        if session.canShareLive {
            return String(localized: "Ton contact reçoit un lien vers une page web qui montre où tu en es, en direct, sur n'importe quel téléphone. Le lien expire tout seul après le trajet.")
        }
        return String(localized: "Envoie un résumé du trajet par SMS. Pour un suivi en direct sur une page web, il faut activer le relais (voir le README).")
    }

    @ViewBuilder
    private var liveSection: some View {
        if let share = session.share {
            HStack(spacing: 10) {
                LiveDot()
                Text(share.url.absoluteString)
                    .font(.system(size: 13, weight: .medium).monospaced())
                    .foregroundStyle(Theme.text)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Spacer(minLength: 4)
                Button {
                    UIPasteboard.general.string = share.url.absoluteString
                    copied = true
                } label: {
                    Image(systemName: copied ? "checkmark" : "doc.on.doc")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(copied ? Theme.live : Theme.text)
                        .frame(width: 36, height: 36)
                }
                .accessibilityLabel(copied ? String(localized: "Lien copié") : String(localized: "Copier le lien"))
            }
            .padding(.leading, 14)
            .padding(.trailing, 4)
            .background(Theme.liveBackground, in: RoundedRectangle(cornerRadius: 14, style: .continuous))

            Button(role: .destructive) {
                Task { await session.stopSharing() }
            } label: {
                Label("Arrêter le partage", systemImage: "xmark.circle")
                    .font(.system(size: 14, weight: .semibold))
            }
            .tint(Theme.blocked)
        } else if session.isStartingShare {
            HStack(spacing: 10) {
                ProgressView().tint(Theme.muted)
                Text("Création du lien de suivi…")
                    .foregroundStyle(Theme.muted)
            }
        } else {
            if let error = session.shareError {
                Text(error)
                    .font(.system(size: 13))
                    .foregroundStyle(Theme.warning)
            }
            Button {
                Task { await session.startSharing() }
            } label: {
                Label("Créer le lien de suivi", systemImage: "link")
            }
            .buttonStyle(PrimaryButtonStyle())
        }
    }

    private var sendButtons: some View {
        HStack(spacing: 10) {
            if MFMessageComposeViewController.canSendText() {
                Button {
                    showMessages = true
                } label: {
                    Label("SMS", systemImage: "message.fill")
                }
                .buttonStyle(PrimaryButtonStyle())
            }
            ShareLink(item: session.shareMessage) {
                Label("Autre app", systemImage: "square.and.arrow.up")
                    .font(.system(size: 16, weight: .bold))
                    .foregroundStyle(Theme.text)
                    .frame(maxWidth: .infinity, minHeight: 56)
                    .background(Theme.surfaceRaised, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
            }
        }
    }
}

/// Écran d'envoi de SMS d'iOS, prérempli.
struct MessageComposeView: UIViewControllerRepresentable {
    let messageBody: String
    var recipients: [String] = []
    let onFinish: () -> Void

    func makeCoordinator() -> Coordinator { Coordinator(onFinish: onFinish) }

    func makeUIViewController(context: Context) -> MFMessageComposeViewController {
        let controller = MFMessageComposeViewController()
        controller.body = messageBody
        controller.recipients = recipients
        controller.messageComposeDelegate = context.coordinator
        return controller
    }

    func updateUIViewController(_ controller: MFMessageComposeViewController, context: Context) {}

    final class Coordinator: NSObject, MFMessageComposeViewControllerDelegate {
        let onFinish: () -> Void
        init(onFinish: @escaping () -> Void) { self.onFinish = onFinish }

        func messageComposeViewController(_ controller: MFMessageComposeViewController, didFinishWith result: MessageComposeResult) {
            onFinish()
        }
    }
}
