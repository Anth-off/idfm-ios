import SwiftUI
import VoiceCore

/// Face ID ou code de l'iPhone pour voir les enregistrements.
struct LockView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.scenePhase) private var scenePhase
    /// Face ID n'est proposé tout seul qu'une fois : s'il est annulé, il reste le bouton.
    @State private var prompted = false

    var body: some View {
        ZStack {
            Theme.background.ignoresSafeArea()
            VStack(spacing: 22) {
                Spacer()
                Image(systemName: "lock.fill")
                    .font(.system(size: 44))
                    .foregroundStyle(Theme.muted)
                Text("Témoin est verrouillé")
                    .font(.title3.weight(.semibold))
                    .foregroundStyle(Theme.text)
                Button {
                    Task { await model.unlock() }
                } label: {
                    Label("Déverrouiller", systemImage: "faceid")
                        .font(.headline)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 4)
                }
                .buttonStyle(.borderedProminent)
                .tint(Theme.proof)
                Spacer()
                if model.recorder.isActive {
                    VStack(spacing: 10) {
                        TimelineView(.periodic(from: .now, by: 1)) { _ in
                            Label(
                                "\(model.recorder.isPaused ? "En pause" : "Enregistrement") · \(TemoinFormat.timer(model.recorder.elapsed))",
                                systemImage: "record.circle"
                            )
                            .font(.subheadline.monospacedDigit())
                            .foregroundStyle(model.recorder.isPaused ? Theme.pause : Theme.record)
                        }
                        Button("Arrêter l'enregistrement") {
                            Task { await model.stopRecording() }
                        }
                        .buttonStyle(.bordered)
                        .tint(Theme.record)
                    }
                    .padding(.bottom, 32)
                }
            }
            .padding(24)
        }
        .task(id: scenePhase) {
            if scenePhase == .active, !prompted {
                prompted = true
                await model.unlock()
            }
        }
    }
}

/// Écran entièrement noir pendant l'enregistrement, pour garder l'iPhone en main sans attirer l'attention.
struct DiscreetView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        Color.black
            .ignoresSafeArea()
            .overlay(alignment: .bottom) {
                Text("Touchez deux fois pour revenir")
                    .font(.caption2)
                    .foregroundStyle(.white.opacity(0.12))
                    .padding(.bottom, 24)
            }
            .contentShape(Rectangle())
            .onTapGesture(count: 2) {
                withAnimation { model.discreet = false }
            }
            .statusBarHidden()
            .persistentSystemOverlays(.hidden)
            .onChange(of: model.recorder.isActive) { _, active in
                if !active { model.discreet = false }
            }
            .accessibilityLabel("Écran noir. Touchez deux fois pour revenir.")
    }
}
