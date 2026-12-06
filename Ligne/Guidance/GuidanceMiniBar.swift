import LigneCore
import SwiftUI

/// Le trajet en cours, réduit en bas de l'écran pendant qu'on navigue dans l'app
/// (comme le lecteur réduit de Musique) : un geste pour revenir au guidage.
struct GuidanceMiniBar: View {
    @Environment(AppModel.self) private var model
    let session: GuidanceSession
    @State private var confirmStop = false

    var body: some View {
        let p = session.progress
        let texts = TripTexts.make(progress: p, journey: session.journey, now: session.now)
        HStack(spacing: 12) {
            Button {
                withAnimation(.spring(response: 0.4, dampingFraction: 0.85)) { model.expandGuidance() }
            } label: {
                HStack(spacing: 12) {
                    icon(p)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(texts.caption)
                            .font(.system(size: 11, weight: .medium))
                            .foregroundStyle(Theme.muted)
                            .lineLimit(1)
                        Text(texts.headline)
                            .font(.system(size: 15, weight: .bold))
                            .foregroundStyle(Theme.text)
                            .lineLimit(1)
                    }
                    Spacer(minLength: 4)
                    if p.phase != .arrived {
                        HStack(alignment: .firstTextBaseline, spacing: 3) {
                            Text(texts.bigValue)
                                .font(.system(size: 22, weight: .heavy))
                                .monospacedDigit()
                                .contentTransition(.numericText(countsDown: true))
                            Text(texts.bigUnit)
                                .font(.system(size: 11, weight: .semibold))
                                .foregroundStyle(Theme.muted)
                        }
                        .foregroundStyle(Theme.text)
                        .fixedSize()
                    }
                    Image(systemName: "chevron.up")
                        .font(.system(size: 12, weight: .bold))
                        .foregroundStyle(Theme.faint)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(PressableStyle(scale: 0.98))
            .accessibilityLabel("Trajet en cours : \(texts.caption) \(texts.headline). Revenir au guidage")

            Button { confirmStop = true } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 12, weight: .bold))
                    .foregroundStyle(Theme.muted)
                    .frame(width: 30, height: 30)
                    .background(Theme.divider, in: Circle())
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Arrêter le guidage")
        }
        .padding(.leading, 14)
        .padding(.trailing, 4)
        .padding(.vertical, 6)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 22, style: .continuous))
        .background(Theme.surfaceRaised.opacity(0.85), in: RoundedRectangle(cornerRadius: 22, style: .continuous))
        .overlay(alignment: .bottom) {
            ProgressBar(fraction: p.journeyFraction, color: Color(hex: texts.line?.colorHex ?? "F2F4F7"), height: 3)
                .padding(.horizontal, 18)
                .padding(.bottom, 1)
                .opacity(0.9)
        }
        .shadow(color: .black.opacity(0.4), radius: 14, y: 6)
        .environment(\.colorScheme, .dark)
        .animation(.spring(response: 0.45, dampingFraction: 0.85), value: p.milestone)
        .confirmationDialog("Arrêter le guidage ?", isPresented: $confirmStop, titleVisibility: .visible) {
            Button("Arrêter le guidage", role: .destructive) { model.stopGuidance(undoable: true) }
            Button("Continuer", role: .cancel) {}
        } message: {
            Text("Le suivi sur l'écran verrouillé et le partage s'arrêteront aussi.")
        }
    }

    @ViewBuilder
    private func icon(_ p: TripProgress) -> some View {
        if p.phase == .arrived {
            Image(systemName: "checkmark.circle")
                .font(.system(size: 26, weight: .bold))
                .foregroundStyle(Theme.live)
        } else if let line = (p.phase == .riding ? p.leg?.line : nil) ?? (p.phase == .waiting ? p.nextTransitLeg?.line : nil) {
            LineBadge(line: line, size: 30)
        } else {
            Image(systemName: "figure.walk")
                .font(.system(size: 15, weight: .bold))
                .foregroundStyle(Theme.text)
                .frame(width: 30, height: 30)
                .background(Theme.track, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
        }
    }
}

extension View {
    /// Ajoute au-dessus de la barre d'onglets le message de ce qui vient de se passer (avec « Annuler ») et la barre
    /// du trajet en cours, quand le guidage est réduit.
    func guidanceMiniBar() -> some View {
        modifier(GuidanceMiniBarModifier())
    }
}

private struct GuidanceMiniBarModifier: ViewModifier {
    @Environment(AppModel.self) private var model

    func body(content: Content) -> some View {
        let toast = Toasts.shared.current
        let miniBar = model.guidance != nil && !model.isGuidanceExpanded
        content.safeAreaInset(edge: .bottom, spacing: 0) {
            VStack(spacing: 8) {
                if let toast {
                    ToastView(toast: toast)
                        .id(toast.id)
                        .padding(.horizontal, 12)
                        .transition(.move(edge: .bottom).combined(with: .opacity))
                }
                if let session = model.guidance, !model.isGuidanceExpanded {
                    GuidanceMiniBar(session: session)
                        .padding(.horizontal, 12)
                        .transition(.move(edge: .bottom).combined(with: .opacity))
                }
            }
            .padding(.bottom, toast != nil || miniBar ? 8 : 0)
        }
        .animation(.spring(response: 0.45, dampingFraction: 0.85), value: model.isGuidanceExpanded)
        .animation(.spring(response: 0.45, dampingFraction: 0.85), value: model.guidance?.id)
        .animation(.spring(response: 0.42, dampingFraction: 0.82), value: toast?.id)
    }
}
