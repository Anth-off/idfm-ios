import Observation
import SwiftUI

/// Ce qui vient de se passer, en bas de l'écran pendant quelques secondes, avec « Annuler » quand c'est possible
/// (comme Gmail après l'envoi d'un message) : on sait que ça a marché, et on peut revenir en arrière.
@Observable
@MainActor
final class Toasts {
    struct Toast: Identifiable {
        let id = UUID()
        let message: String
        let systemImage: String
        let actionTitle: String?
        let action: (() -> Void)?
        let duration: TimeInterval
    }

    static let shared = Toasts()

    private(set) var current: Toast?
    @ObservationIgnored private var hideTask: Task<Void, Never>?

    /// Un message ; avec `action`, un bouton (« Annuler » par défaut) possible pendant 5 secondes.
    func show(_ message: String, systemImage: String = "checkmark.circle", actionTitle: String? = nil,
              action: (() -> Void)? = nil) {
        let toast = Toast(
            message: message,
            systemImage: systemImage,
            actionTitle: action == nil ? nil : (actionTitle ?? String(localized: "Annuler")),
            action: action,
            duration: action == nil ? 2.8 : 5
        )
        withAnimation(.spring(response: 0.42, dampingFraction: 0.82)) { current = toast }
        AccessibilityNotification.Announcement(message).post()
        hideTask?.cancel()
        hideTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(toast.duration))
            guard !Task.isCancelled else { return }
            self?.dismiss(toast.id)
        }
    }

    func dismiss(_ id: UUID? = nil) {
        guard let shown = current, id == nil || shown.id == id else { return }
        hideTask?.cancel()
        withAnimation(.spring(response: 0.38, dampingFraction: 0.9)) { current = nil }
    }

    /// Le bouton du message (« Annuler », « Reprendre ») : l'action, puis le message disparaît.
    func performAction() {
        guard let toast = current, let action = toast.action else { return }
        dismiss(toast.id)
        Haptic.success.play()
        action()
    }
}

/// Le message en bas de l'écran : une icône, ce qui s'est passé, le bouton, et un trait qui raccourcit tant qu'on
/// peut encore annuler. Glissé vers le bas, il disparaît.
struct ToastView: View {
    let toast: Toasts.Toast
    @State private var remaining: CGFloat = 1
    @GestureState private var drag: CGFloat = 0
    @Environment(\.accessibilityReduceMotion) private var systemReduceMotion

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: toast.systemImage)
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(Theme.live)
                .symbolEffect(.bounce, value: systemReduceMotion || Effects.shared.reduced ? nil : toast.id)
            Text(toast.message)
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(Theme.text)
                .lineLimit(2)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.vertical, 14)
            if let title = toast.actionTitle {
                Button { Toasts.shared.performAction() } label: {
                    Text(title)
                        .font(.system(size: 14, weight: .bold))
                        .foregroundStyle(Theme.live)
                        .padding(.horizontal, 14)
                        .frame(minHeight: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(PressableStyle())
            }
        }
        .padding(.leading, 16)
        .padding(.trailing, toast.actionTitle == nil ? 16 : 4)
        .background(Theme.surfaceRaised.opacity(0.98), in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous).strokeBorder(Theme.stroke.opacity(0.8)))
        .overlay(alignment: .bottomLeading) {
            // Le temps qu'il reste pour annuler.
            if toast.actionTitle != nil {
                GeometryReader { proxy in
                    Capsule()
                        .fill(Theme.live.opacity(0.75))
                        .frame(width: max(0, proxy.size.width * remaining), height: 2)
                }
                .frame(height: 2)
                .padding(.horizontal, 18)
                .padding(.bottom, 1)
                .accessibilityHidden(true)
            }
        }
        .shadow(color: .black.opacity(0.35), radius: 12, y: 5)
        .offset(y: max(0, drag))
        .gesture(
            DragGesture(minimumDistance: 8)
                .updating($drag) { value, state, _ in state = value.translation.height }
                .onEnded { value in
                    if value.translation.height > 24 { Toasts.shared.dismiss(toast.id) }
                }
        )
        .onAppear {
            remaining = 1
            withAnimation(.linear(duration: toast.duration)) { remaining = 0 }
        }
        .accessibilityElement(children: .combine)
        .accessibilityActions {
            if let title = toast.actionTitle {
                Button(title) { Toasts.shared.performAction() }
            }
        }
    }
}
