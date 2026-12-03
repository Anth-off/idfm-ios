import SwiftUI
import VoiceCore

struct SessionDetailView: View {
    let id: UUID

    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var player: PlaybackController?
    @State private var title = ""
    @State private var notes = ""
    @State private var notesTask: Task<Void, Never>?
    @State private var shared: SharedFile?
    @State private var exporting = false
    @State private var confirmDelete = false
    @State private var loaded = false

    private var session: RecordingSession? { model.session(id) }

    var body: some View {
        Group {
            if let session {
                content(session)
            } else {
                ContentUnavailableView("Enregistrement supprimé", systemImage: "trash")
            }
        }
        .background(Theme.background)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                if let session {
                    shareMenu(session)
                }
            }
        }
        .sheet(item: $shared) { file in
            ShareSheet(items: [file.url])
                .ignoresSafeArea()
        }
        .confirmationDialog("Supprimer cet enregistrement ?", isPresented: $confirmDelete, titleVisibility: .visible) {
            Button("Supprimer définitivement", role: .destructive) {
                player?.tearDown()
                player = nil
                model.delete(id)
                dismiss()
            }
        } message: {
            Text("L'original, le fichier des voix et l'horodatage seront effacés de l'iPhone. Exportez-les d'abord si vous pourriez en avoir besoin.")
        }
        .onAppear {
            guard let session else { return }
            if !loaded {
                title = session.title
                notes = session.notes
                loaded = true
            }
            if player == nil {
                player = PlaybackController(session: session, store: model.store)
            }
        }
        .onDisappear {
            saveText()
            player?.tearDown()
            player = nil
        }
        .onChange(of: session) { _, updated in
            if let updated { player?.update(session: updated) }
        }
        .onChange(of: model.recorder.isActive) { _, active in
            if active { player?.pause() }
        }
    }

    private func content(_ session: RecordingSession) -> some View {
        ScrollView {
            VStack(spacing: 14) {
                header(session)
                ProcessingBanner(session: session, job: model.processor.jobs[session.id])
                if let player {
                    PlayerCard(session: session, player: player, recording: model.recorder.isActive)
                    if !session.segments.isEmpty {
                        PassageList(session: session, player: player)
                    }
                }
                ProofCard(session: session, job: model.processor.jobs[session.id])
                notesCard
                RecutCard(session: session, busy: model.processor.isBusy(session.id))
                DetailsCard(session: session)
                Button(role: .destructive) {
                    confirmDelete = true
                } label: {
                    Label("Supprimer l'enregistrement", systemImage: "trash")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered)
                .tint(Theme.record)
                .padding(.top, 8)
            }
            .padding(16)
        }
        .scrollDismissesKeyboard(.interactively)
    }

    private func header(_ session: RecordingSession) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            TextField(TemoinFormat.dayAndTime(session.startedAt, timeZone: session.timeZone), text: $title)
                .font(.title2.weight(.semibold))
                .foregroundStyle(Theme.text)
                .submitLabel(.done)
                .onSubmit { saveText() }
            Text(subtitle(session))
                .font(.subheadline)
                .foregroundStyle(Theme.muted)
            HStack(spacing: 16) {
                stat("Enregistré", TemoinFormat.duration(session.originalDuration))
                if session.status == .ready {
                    stat("Voix", TemoinFormat.duration(session.voiceDuration))
                    stat("Passages", "\(session.segments.count)")
                }
            }
            .padding(.top, 4)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .card()
    }

    /// « Jeudi 3 décembre 2026 · 08:32:05 → 09:17:40 »
    private func subtitle(_ session: RecordingSession) -> String {
        let zone = session.timeZone
        // « Jeudi 3 décembre 2026 » : majuscule au premier mot seulement.
        let day: String = TemoinFormat.longDay(session.startedAt, timeZone: zone)
        var text: String = day.prefix(1).uppercased() + String(day.dropFirst())
        text += " · "
        text += TemoinFormat.clock(session.startedAt, timeZone: zone)
        if let end = session.endedAt {
            text += " → "
            text += TemoinFormat.clock(end, timeZone: zone)
        }
        return text
    }

    private func stat(_ title: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(value)
                .font(.headline.monospacedDigit())
                .foregroundStyle(Theme.text)
            Text(title)
                .font(.caption)
                .foregroundStyle(Theme.muted)
        }
    }

    private var notesCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            Label("Notes", systemImage: "square.and.pencil")
                .font(.headline)
                .foregroundStyle(Theme.text)
            Text("Notez au plus vite ce qui s'est passé : qui était présent, ce qui a été dit, le contexte. Ces notes figurent dans le rapport.")
                .font(.caption)
                .foregroundStyle(Theme.muted)
            TextEditor(text: $notes)
                .frame(minHeight: 110)
                .scrollContentBackground(.hidden)
                .padding(8)
                .background(Theme.raised, in: RoundedRectangle(cornerRadius: 12))
                .foregroundStyle(Theme.text)
                .onChange(of: notes) { _, value in
                    notesTask?.cancel()
                    notesTask = Task {
                        try? await Task.sleep(for: .seconds(1))
                        guard !Task.isCancelled else { return }
                        model.setNotes(id, notes: value)
                    }
                }
        }
        .card()
    }

    private func saveText() {
        guard loaded, let session else { return }
        notesTask?.cancel()
        if title != session.title { model.rename(id, title: title) }
        if notes != session.notes { model.setNotes(id, notes: notes) }
    }

    // MARK: Partage

    private func shareMenu(_ session: RecordingSession) -> some View {
        Menu {
            Button {
                export { try await model.packageURL(for: id) }
            } label: {
                Label("Dossier complet (.zip)", systemImage: "archivebox")
            }
            if session.condensedFileName != nil {
                Button {
                    export { try model.shareableURL(for: id, file: .voices) }
                } label: {
                    Label("Fichier des voix", systemImage: "waveform")
                }
            }
            Button {
                export { try model.shareableURL(for: id, file: .original) }
            } label: {
                Label("Original intégral", systemImage: "doc.richtext")
            }
            Button {
                export { try await model.reportURL(for: id) }
            } label: {
                Label("Rapport PDF", systemImage: "doc.text")
            }
            if session.timestamp != nil {
                Button {
                    export { try model.shareableURL(for: id, file: .timestamp) }
                } label: {
                    Label("Jeton d'horodatage", systemImage: "checkmark.seal")
                }
            }
        } label: {
            if exporting {
                ProgressView()
            } else {
                Image(systemName: "square.and.arrow.up")
            }
        }
        .disabled(exporting)
        .accessibilityLabel("Partager")
    }

    private func export(_ make: @escaping () async throws -> URL) {
        saveText()
        exporting = true
        Task {
            defer { exporting = false }
            do {
                let url = try await make()
                shared = SharedFile(url: url)
            } catch {
                model.show("Partage", "Impossible de préparer le fichier : \(error.localizedDescription)")
            }
        }
    }
}

// MARK: - Traitement en cours, échec

private struct ProcessingBanner: View {
    @Environment(AppModel.self) private var model
    var session: RecordingSession
    var job: SessionProcessor.Job?

    var body: some View {
        if let job, job.stage == .analyzing || job.stage == .condensing || session.status == .processing {
            VStack(alignment: .leading, spacing: 8) {
                Text(job.text)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(Theme.text)
                if job.stage == .analyzing || job.stage == .condensing {
                    ProgressView(value: job.progress)
                        .tint(Theme.proof)
                } else {
                    ProgressView()
                }
                Text("L'original est déjà en sécurité. Vous pouvez quitter l'app : le traitement reprendra à la prochaine ouverture s'il n'a pas pu finir.")
                    .font(.caption)
                    .foregroundStyle(Theme.muted)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .card()
        } else if session.status == .processing {
            Label("Traitement en attente : il reprendra dans un instant.", systemImage: "hourglass")
                .font(.subheadline)
                .foregroundStyle(Theme.muted)
                .frame(maxWidth: .infinity, alignment: .leading)
                .card()
        } else if session.status == .failed {
            VStack(alignment: .leading, spacing: 10) {
                Label("Le fichier des voix n'a pas pu être fabriqué", systemImage: "exclamationmark.triangle.fill")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(Theme.pause)
                if let error = session.processingError {
                    Text(error)
                        .font(.caption)
                        .foregroundStyle(Theme.muted)
                }
                Text("L'original est intact et reste écoutable.")
                    .font(.caption)
                    .foregroundStyle(Theme.muted)
                Button("Réessayer") {
                    model.retry(session.id)
                }
                .buttonStyle(.borderedProminent)
                .tint(Theme.proof)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .card()
        } else if session.status == .ready, session.segments.isEmpty {
            VStack(alignment: .leading, spacing: 6) {
                Label("Aucune voix détectée", systemImage: "waveform.slash")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(Theme.text)
                Text("L'original entier est gardé ci-dessous. Si des voix lointaines ont été manquées, refaites le fichier avec une sensibilité « Élevée ».")
                    .font(.caption)
                    .foregroundStyle(Theme.muted)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .card()
        }
    }
}

// MARK: - Lecteur

private struct PlayerCard: View {
    var session: RecordingSession
    var player: PlaybackController
    var recording: Bool

    var body: some View {
        VStack(spacing: 14) {
            if player.availableSources.count > 1 {
                Picker("Écouter", selection: Binding(
                    get: { player.source },
                    set: { newValue in Task { await player.select(newValue) } }
                )) {
                    ForEach(player.availableSources) { source in
                        Text(source.shortLabel).tag(source)
                    }
                }
                .pickerStyle(.segmented)
            }

            VoiceTimeline(
                duration: session.originalDuration,
                segments: session.segments,
                highlighted: player.currentPassage,
                playhead: player.originalTime,
                onSelect: { index in Task { await player.play(passage: index) } }
            )

            VStack(spacing: 2) {
                if let date = player.realDate {
                    Text(TemoinFormat.clock(date, timeZone: session.timeZone))
                        .font(Theme.timer(34))
                        .foregroundStyle(Theme.text)
                } else {
                    Text("— : — : —")
                        .font(Theme.timer(34))
                        .foregroundStyle(Theme.faint)
                }
                Text("Heure réelle · \(TemoinFormat.timer(player.currentTime)) / \(TemoinFormat.timer(player.duration))")
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(Theme.muted)
            }

            HStack(spacing: 28) {
                Button {
                    Task { await player.skip(-15) }
                } label: {
                    Image(systemName: "gobackward.15").font(.title2)
                }
                .accessibilityLabel("Reculer de 15 secondes")

                Button {
                    Task { await player.togglePlay() }
                } label: {
                    ZStack {
                        Circle().fill(Theme.voice).frame(width: 64, height: 64)
                        if player.isLoading {
                            ProgressView().tint(.black)
                        } else {
                            Image(systemName: player.isPlaying ? "pause.fill" : "play.fill")
                                .font(.title2.weight(.bold))
                                .foregroundStyle(.black)
                        }
                    }
                }
                .accessibilityLabel(player.isPlaying ? "Pause" : "Lecture")

                Button {
                    Task { await player.skip(15) }
                } label: {
                    Image(systemName: "goforward.15").font(.title2)
                }
                .accessibilityLabel("Avancer de 15 secondes")
            }
            .buttonStyle(.plain)
            .foregroundStyle(Theme.text)
            .disabled(recording)

            HStack {
                Menu {
                    ForEach([Float(0.75), 1, 1.25, 1.5, 2], id: \.self) { rate in
                        Button(rateLabel(rate)) { player.setRate(rate) }
                    }
                } label: {
                    Label(rateLabel(player.rate), systemImage: "speedometer")
                        .font(.footnote.weight(.medium))
                }
                Spacer()
                Text(player.source.label)
                    .font(.footnote)
                    .foregroundStyle(Theme.muted)
            }

            if recording {
                Text("Arrêtez l'enregistrement en cours pour écouter.")
                    .font(.caption)
                    .foregroundStyle(Theme.pause)
            }
            if let problem = player.problem {
                Text(problem)
                    .font(.caption)
                    .foregroundStyle(Theme.pause)
            }
        }
        .card()
    }

    private func rateLabel(_ rate: Float) -> String {
        var text = String(format: "%.2f", rate)
        while text.hasSuffix("0") { text.removeLast() }
        if text.hasSuffix(".") { text.removeLast() }
        return text.replacingOccurrences(of: ".", with: ",") + "×"
    }
}

private struct PassageList: View {
    var session: RecordingSession
    var player: PlaybackController

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Label("Passages avec des voix", systemImage: "list.bullet")
                .font(.headline)
                .foregroundStyle(Theme.text)
                .padding(.bottom, 6)
            ForEach(Array(session.segments.enumerated()), id: \.offset) { index, segment in
                Button {
                    Task { await player.play(passage: index) }
                } label: {
                    HStack(spacing: 12) {
                        Text("\(index + 1)")
                            .font(.caption.monospacedDigit().weight(.semibold))
                            .frame(width: 26, height: 26)
                            .background((player.currentPassage == index ? Theme.voice : Theme.raised), in: Circle())
                            .foregroundStyle(player.currentPassage == index ? Color.black : Theme.text)
                        Text("\(TemoinFormat.clock(session.date(atOriginalTime: segment.start), timeZone: session.timeZone)) → \(TemoinFormat.clock(session.date(atOriginalTime: segment.end), timeZone: session.timeZone))")
                            .font(.subheadline.monospacedDigit())
                            .foregroundStyle(Theme.text)
                        Spacer()
                        Text(TemoinFormat.duration(segment.duration))
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(Theme.muted)
                    }
                    .padding(.vertical, 6)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                if index < session.segments.count - 1 {
                    Divider().overlay(Theme.stroke)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .card()
    }
}

// MARK: - Preuves

private struct ProofCard: View {
    @Environment(AppModel.self) private var model
    var session: RecordingSession
    var job: SessionProcessor.Job?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Label("Preuve d'intégrité", systemImage: "checkmark.shield")
                .font(.headline)
                .foregroundStyle(Theme.text)

            if let stamp = session.timestamp {
                HStack(alignment: .top, spacing: 10) {
                    Image(systemName: "checkmark.seal.fill")
                        .font(.title2)
                        .foregroundStyle(Theme.proof)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Horodatage certifié")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(Theme.text)
                        Text("\(stamp.authority.name) · \(TemoinFormat.full(stamp.time, timeZone: session.timeZone))")
                            .font(.caption)
                            .foregroundStyle(Theme.muted)
                    }
                }
                Text("Un organisme indépendant a signé l'empreinte de l'original : on peut prouver qu'il existait sous cette forme exacte à cette date et qu'il n'a pas été modifié. Seule l'empreinte a été envoyée, jamais le son.")
                    .font(.caption)
                    .foregroundStyle(Theme.muted)
            } else if job?.stage == .timestamping || job?.stage == .hashing {
                HStack(spacing: 8) {
                    ProgressView()
                    Text("Horodatage en cours…")
                        .font(.subheadline)
                        .foregroundStyle(Theme.muted)
                }
            } else {
                VStack(alignment: .leading, spacing: 8) {
                    Text(session.timestampError ?? (model.preferences.timestamping
                        ? "Pas encore d'horodatage certifié."
                        : "L'horodatage automatique est désactivé dans les réglages."))
                        .font(.caption)
                        .foregroundStyle(Theme.muted)
                    Button("Horodater maintenant") {
                        model.requestTimestamp(session.id)
                    }
                    .buttonStyle(.bordered)
                    .tint(Theme.proof)
                }
            }

            InfoRow(title: "Empreinte SHA-256 de l'original", value: session.originalSHA256 ?? "en cours de calcul", monospaced: true, copyable: true)
            if let condensed = session.condensedSHA256 {
                InfoRow(title: "Empreinte SHA-256 du fichier des voix", value: condensed, monospaced: true, copyable: true)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .card()
    }
}

// MARK: - Refaire le fichier des voix

private struct RecutCard: View {
    @Environment(AppModel.self) private var model
    var session: RecordingSession
    var busy: Bool

    @State private var expanded = false
    @State private var sensitivity: Sensitivity = .normal
    @State private var margins: MarginLength = .normal
    @State private var cleaning: CleaningLevel = .strong
    @State private var markers = true

    private var changed: Bool {
        sensitivity != session.sensitivity || margins != session.margins
            || cleaning != session.cleaning || markers != session.markers
    }

    var body: some View {
        DisclosureGroup(isExpanded: $expanded) {
            VStack(alignment: .leading, spacing: 14) {
                Text("L'original ne change pas : seul le fichier des voix est refait.")
                    .font(.caption)
                    .foregroundStyle(Theme.muted)
                    .padding(.top, 8)
                choice("Sensibilité") {
                    Picker("Sensibilité", selection: $sensitivity) {
                        ForEach(Sensitivity.allCases) { Text($0.label).tag($0) }
                    }
                    .pickerStyle(.segmented)
                    Text(sensitivity.explanation)
                        .font(.caption)
                        .foregroundStyle(Theme.muted)
                }
                choice("Marges autour des voix") {
                    Picker("Marges", selection: $margins) {
                        ForEach(MarginLength.allCases) { Text($0.label).tag($0) }
                    }
                    .pickerStyle(.segmented)
                }
                choice("Nettoyage") {
                    Picker("Nettoyage", selection: $cleaning) {
                        ForEach(CleaningLevel.allCases) { Text($0.label).tag($0) }
                    }
                    .pickerStyle(.segmented)
                    Text(cleaning.explanation)
                        .font(.caption)
                        .foregroundStyle(Theme.muted)
                }
                Toggle("Bip entre deux passages", isOn: $markers)
                    .foregroundStyle(Theme.text)
                Button {
                    model.recut(session.id, sensitivity: sensitivity, margins: margins, cleaning: cleaning, markers: markers)
                } label: {
                    Label("Refaire le fichier des voix", systemImage: "arrow.triangle.2.circlepath")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .tint(Theme.voice)
                .foregroundStyle(.black)
                .disabled(!changed || model.recorder.isActive)
            }
        } label: {
            Label("Régler la découpe", systemImage: "slider.horizontal.3")
                .font(.headline)
                .foregroundStyle(Theme.text)
        }
        .tint(Theme.muted)
        .card()
        .onAppear(perform: reset)
        .onChange(of: session.sensitivity) { reset() }
        .onChange(of: session.margins) { reset() }
        .onChange(of: session.cleaning) { reset() }
        .onChange(of: session.markers) { reset() }
    }

    private func reset() {
        sensitivity = session.sensitivity
        margins = session.margins
        cleaning = session.cleaning
        markers = session.markers
    }

    private func choice<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title)
                .font(.subheadline.weight(.medium))
                .foregroundStyle(Theme.text)
            content()
        }
    }
}

// MARK: - Détails

private struct DetailsCard: View {
    var session: RecordingSession

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Label("Détails", systemImage: "info.circle")
                .font(.headline)
                .foregroundStyle(Theme.text)
            InfoRow(title: "Début", value: TemoinFormat.full(session.startedAt, timeZone: session.timeZone))
            if let end = session.endedAt {
                InfoRow(title: "Fin", value: TemoinFormat.full(end, timeZone: session.timeZone))
            }
            if !session.pauses.isEmpty {
                InfoRow(title: "Pauses", value: session.pauses.map { pause in
                    let start = TemoinFormat.clock(pause.start, timeZone: session.timeZone)
                    let end = pause.end.map { TemoinFormat.clock($0, timeZone: session.timeZone) } ?? "fin"
                    return "\(start) → \(end) · \(pause.reason.label)"
                }.joined(separator: "\n"))
            }
            if let location = session.location {
                InfoRow(
                    title: "Lieu au début",
                    value: (location.address.map { $0 + "\n" } ?? "")
                        + String(format: "%.5f, %.5f (± %.0f m)", location.latitude, location.longitude, location.accuracy),
                    copyable: true
                )
            }
            InfoRow(title: "Appareil", value: "\(session.device.model) · \(session.device.system) · Témoin \(session.device.appVersion)")
            if let engine = session.cleaningEngine {
                InfoRow(title: "Nettoyage", value: engine.label.prefix(1).uppercased() + engine.label.dropFirst())
            }
            if let source = session.analysisSource {
                InfoRow(title: "Recherche des voix", value: source == .live ? "Pendant l'enregistrement" : "Après l'arrêt, sur le fichier")
            }
            if session.recovered {
                Label("Enregistrement arrêté brutalement puis récupéré : tout ce qui avait été écrit est gardé.", systemImage: "bandage")
                    .font(.caption)
                    .foregroundStyle(Theme.pause)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .card()
    }
}
