import SwiftUI
import VoiceCore

struct HomeView: View {
    @Environment(AppModel.self) private var model
    @State private var showSettings = false
    @State private var showGuide = false
    @State private var pendingDeletion: RecordingSession?
    #if DEBUG
    @State private var demoLegal = false
    #endif

    var body: some View {
        List {
            Section {
                RecorderCard()
                    .listRowInsets(EdgeInsets(top: 4, leading: 16, bottom: 12, trailing: 16))
                    .listRowBackground(Color.clear)
                    .listRowSeparator(.hidden)
            }

            if model.sessions.isEmpty {
                Section {
                    EmptyHistory(showGuide: $showGuide)
                        .listRowBackground(Color.clear)
                        .listRowSeparator(.hidden)
                }
            } else {
                Section {
                    ForEach(model.sessions) { session in
                        NavigationLink(value: session.id) {
                            SessionRow(session: session, job: model.processor.jobs[session.id])
                        }
                        .listRowBackground(Theme.surface)
                        .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                            Button {
                                pendingDeletion = session
                            } label: {
                                Label("Supprimer", systemImage: "trash")
                            }
                            .tint(Theme.record)
                        }
                    }
                } header: {
                    Text("Enregistrements")
                } footer: {
                    Text("\(TemoinFormat.size(model.storageUsed)) utilisés · \(TemoinFormat.size(model.storageFree)) libres sur l'iPhone. Aussi dans l'app Fichiers › Sur mon iPhone › Témoin.")
                }
            }

            if !model.unreadableFolders.isEmpty {
                Section {
                    Label(
                        "\(model.unreadableFolders.count) dossier(s) illisible(s) dans Fichiers › Témoin : leurs fichiers audio sont intacts.",
                        systemImage: "exclamationmark.triangle"
                    )
                    .font(.footnote)
                    .foregroundStyle(Theme.pause)
                    .listRowBackground(Theme.surface)
                }
            }
        }
        .scrollContentBackground(.hidden)
        .background(Theme.background)
        .navigationTitle("Témoin")
        .navigationDestination(for: UUID.self) { id in
            SessionDetailView(id: id)
        }
        .toolbar {
            ToolbarItem(placement: .topBarLeading) {
                Button {
                    showGuide = true
                } label: {
                    Image(systemName: "questionmark.circle")
                }
                .accessibilityLabel("Mode d'emploi")
            }
            ToolbarItem(placement: .topBarTrailing) {
                Button {
                    showSettings = true
                } label: {
                    Image(systemName: "gearshape")
                }
                .accessibilityLabel("Réglages")
            }
        }
        .sheet(isPresented: $showSettings) {
            NavigationStack { SettingsView() }
        }
        .sheet(isPresented: $showGuide) {
            NavigationStack { QuickStartGuideView() }
        }
        .confirmationDialog(
            "Supprimer cet enregistrement ?",
            isPresented: Binding(get: { pendingDeletion != nil }, set: { if !$0 { pendingDeletion = nil } }),
            titleVisibility: .visible,
            presenting: pendingDeletion
        ) { session in
            Button("Supprimer définitivement", role: .destructive) {
                model.delete(session.id)
            }
        } message: { session in
            Text("« \(session.displayTitle) » : l'original, le fichier des voix et l'horodatage seront effacés de l'iPhone. Exportez-les d'abord si vous pourriez en avoir besoin.")
        }
        #if DEBUG
        .sheet(isPresented: $demoLegal) {
            NavigationStack { LegalInfoView() }
        }
        .onAppear {
            switch DemoContent.screen {
            case "settings": showSettings = true
            case "guide": showGuide = true
            case "legal": demoLegal = true
            default: break
            }
        }
        #endif
    }
}

/// Le gros bouton d'enregistrement et l'état de l'enregistrement en cours.
struct RecorderCard: View {
    @Environment(AppModel.self) private var model

    private var recorder: RecordingController { model.recorder }

    var body: some View {
        VStack(spacing: 18) {
            if recorder.isActive {
                activeContent
            } else {
                idleContent
            }
        }
        .frame(maxWidth: .infinity)
        .card(padding: 20)
    }

    private var idleContent: some View {
        VStack(spacing: 16) {
            Button {
                Haptics.tap()
                Task { await model.startRecording(fromApp: true) }
            } label: {
                ZStack {
                    Circle()
                        .fill(Theme.record.opacity(0.18))
                        .frame(width: 132, height: 132)
                    Circle()
                        .fill(Theme.record)
                        .frame(width: 96, height: 96)
                    if recorder.phase == .starting {
                        ProgressView().tint(.white)
                    } else {
                        Image(systemName: "mic.fill")
                            .font(.system(size: 36, weight: .semibold))
                            .foregroundStyle(.white)
                    }
                }
            }
            .buttonStyle(.plain)
            .disabled(recorder.phase == .starting)
            .accessibilityLabel("Démarrer l'enregistrement")

            VStack(spacing: 6) {
                Text("Enregistrer")
                    .font(.title3.weight(.semibold))
                    .foregroundStyle(Theme.text)
                Text("Tout est enregistré ; seuls les passages avec des voix sont gardés dans le fichier final, nettoyés des bruits de machines et de pas.")
                    .font(.footnote)
                    .foregroundStyle(Theme.muted)
                    .multilineTextAlignment(.center)
            }
        }
    }

    private var activeContent: some View {
        VStack(spacing: 16) {
            HStack {
                if recorder.isPaused {
                    StatusChip(text: recorder.pauseLabel ?? "En pause", systemImage: "pause.fill", tint: Theme.pause)
                } else {
                    StatusChip(text: "Enregistrement", systemImage: "record.circle", tint: Theme.record)
                }
                Spacer()
                if !recorder.isPaused {
                    StatusChip(
                        text: recorder.voiceActive ? "Voix" : "Pas de voix",
                        systemImage: recorder.voiceActive ? "waveform" : "waveform.slash",
                        tint: recorder.voiceActive ? Theme.voice : Theme.faint
                    )
                }
            }

            TimelineView(.periodic(from: .now, by: 0.5)) { _ in
                Text(TemoinFormat.timer(recorder.elapsed))
                    .font(Theme.timer(56))
                    .foregroundStyle(recorder.isPaused ? Theme.pause : Theme.text)
                    .contentTransition(.numericText())
            }

            LevelMeter(level: recorder.isPaused ? 0 : recorder.level, tint: recorder.voiceActive ? Theme.voice : Theme.muted)
                .frame(height: 36)

            Text(summary)
                .font(.footnote)
                .foregroundStyle(Theme.muted)
                .multilineTextAlignment(.center)

            HStack(spacing: 14) {
                Button {
                    Haptics.tap()
                    Task { await recorder.togglePause() }
                } label: {
                    Label(recorder.isPaused ? "Reprendre" : "Pause", systemImage: recorder.isPaused ? "play.fill" : "pause.fill")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered)
                .tint(Theme.pause)

                Button {
                    Haptics.success()
                    Task { await model.stopRecording() }
                } label: {
                    Label("Arrêter", systemImage: "stop.fill")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .tint(Theme.record)
            }
            .controlSize(.large)

            Button {
                withAnimation { model.discreet = true }
            } label: {
                Label("Écran noir", systemImage: "eye.slash")
                    .font(.footnote.weight(.medium))
            }
            .tint(Theme.muted)
        }
    }

    private var summary: String {
        if !recorder.liveAnalysis {
            return "Les voix seront recherchées après l'arrêt."
        }
        if recorder.passages == 0 {
            return "Aucune voix pour l'instant. Vous pouvez verrouiller l'iPhone et le mettre dans la poche."
        }
        let count = recorder.passages
        return "\(count) passage\(count > 1 ? "s" : "") avec des voix · \(TemoinFormat.duration(recorder.voiceSeconds))"
    }
}

struct SessionRow: View {
    var session: RecordingSession
    var job: SessionProcessor.Job?

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline) {
                Text(session.displayTitle)
                    .font(.body.weight(.semibold))
                    .foregroundStyle(Theme.text)
                    .lineLimit(1)
                Spacer(minLength: 8)
                if session.timestamp != nil {
                    Image(systemName: "checkmark.seal.fill")
                        .foregroundStyle(Theme.proof)
                        .accessibilityLabel("Horodaté")
                }
            }
            if !session.title.trimmingCharacters(in: .whitespaces).isEmpty {
                Text(TemoinFormat.dayAndTime(session.startedAt, timeZone: session.timeZone))
                    .font(.caption)
                    .foregroundStyle(Theme.muted)
            }
            HStack(spacing: 8) {
                status
                Text(details)
                    .font(.caption)
                    .foregroundStyle(Theme.muted)
                    .lineLimit(1)
            }
        }
        .padding(.vertical, 4)
    }

    @ViewBuilder
    private var status: some View {
        if let job {
            StatusChip(text: job.text, systemImage: "gearshape.2", tint: Theme.proof)
        } else {
            switch session.status {
            case .ready:
                if session.segments.isEmpty {
                    StatusChip(text: "Pas de voix", systemImage: "waveform.slash", tint: Theme.faint)
                } else {
                    StatusChip(text: "\(session.segments.count) passage\(session.segments.count > 1 ? "s" : "")", systemImage: "waveform", tint: Theme.voice)
                }
            case .processing:
                StatusChip(text: "À traiter", systemImage: "hourglass", tint: Theme.proof)
            case .failed:
                StatusChip(text: "À refaire", systemImage: "exclamationmark.triangle", tint: Theme.pause)
            case .recording:
                StatusChip(text: "En cours", systemImage: "record.circle", tint: Theme.record)
            }
        }
    }

    private var details: String {
        var parts = [TemoinFormat.duration(session.originalDuration)]
        if session.status == .ready, !session.segments.isEmpty {
            parts.append("\(TemoinFormat.duration(session.voiceDuration)) de voix")
        }
        if session.recovered { parts.append("récupéré") }
        return parts.joined(separator: " · ")
    }
}

private struct EmptyHistory: View {
    @Binding var showGuide: Bool

    var body: some View {
        VStack(spacing: 10) {
            Image(systemName: "lock.shield")
                .font(.system(size: 34))
                .foregroundStyle(Theme.proof)
            Text("Vos enregistrements restent sur cet iPhone")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(Theme.text)
            Text("Chaque enregistrement reçoit une empreinte et un horodatage certifié : on peut prouver qu'il n'a pas été modifié.")
                .font(.footnote)
                .foregroundStyle(Theme.muted)
                .multilineTextAlignment(.center)
            Button("Démarrer sans ouvrir l'app") {
                showGuide = true
            }
            .font(.footnote.weight(.semibold))
            .padding(.top, 4)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 12)
    }
}
