#if OUTILS || DEBUG
import LigneCore
import SwiftUI

// Écrans de l'enregistreur de trajets (version de test seulement) : avant de lancer l'enregistrement, pendant le trajet
// (de gros boutons pour noter ce qui se passe vraiment), et la liste des enregistrements dans Réglages.

// MARK: - Avant l'enregistrement

/// Où l'on est (ligne, gare, sur le quai ou à bord) et comment on voyage (voiture, place, téléphone, debout ou assis).
/// `placeOnly` : seulement la place, pour « Changer de place » en cours de route.
struct RecordingSetupSheet: View {
    @Environment(\.dismiss) private var dismiss
    let session: GuidanceSession
    let signedIn: Bool
    var placeOnly = false

    @State private var setup = RideRecorder.defaultSetup
    @State private var legID = ""
    @State private var stopID = ""
    @State private var ground: RideRecorder.Ground = .quai
    @State private var prepared = false

    private var transitLegs: [Leg] { session.journey.transitLegs }
    private var leg: Leg? { transitLegs.first { $0.id == legID } ?? transitLegs.first }
    /// Les mots du mode de la ligne choisie (gare, station ou arrêt ; voiture, ou avant et arrière du bus).
    private var words: RideRecorder.Words { RideRecorder.Words(leg?.line?.mode) }
    private var stopTitle: String { ground == .enMarche ? words.lastStop : words.stopTitle }

    private static func legTitle(_ leg: Leg) -> String {
        guard let line = leg.line else { return "Section" }
        return "\(line.displayName) dir. \(line.shortDirection)"
    }

    var body: some View {
        NavigationStack {
            Form {
                if !placeOnly { whereSection }
                Section {
                    if words.hasCars {
                        segments(words.carTitle) {
                            Picker(words.carTitle, selection: $setup.car) {
                                ForEach(RideRecorder.Car.allCases) { car in Text(verbatim: words.title(car)).tag(car) }
                            }
                        }
                        Picker("Place", selection: $setup.spot) {
                            ForEach(RideRecorder.Spot.allCases) { spot in Text(verbatim: words.title(spot)).tag(spot) }
                        }
                    }
                    Picker("Téléphone", selection: $setup.phone) {
                        ForEach(RideRecorder.Phone.allCases) { phone in Text(phone.title).tag(phone) }
                    }
                    segments("Vous êtes") {
                        Picker("Vous êtes", selection: $setup.posture) {
                            ForEach(RideRecorder.Posture.allCases) { posture in Text(posture.title).tag(posture) }
                        }
                    }
                } header: {
                    Text(verbatim: words.inside)
                } footer: {
                    if !words.carHint.isEmpty { Text(verbatim: words.carHint) }
                }
                Section {
                    TextField("Note (facultatif)", text: $setup.note, axis: .vertical)
                        .lineLimit(1...4)
                } footer: {
                    Text("Rame neuve ou ancienne, affluence, incident, travaux…")
                }
                if !placeOnly { infoSection }
            }
            .scrollContentBackground(.hidden)
            .background(Theme.background.ignoresSafeArea())
            .navigationTitle(placeOnly ? "Changer de place" : "Enregistrer le trajet")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Annuler") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(placeOnly ? "Valider" : "Démarrer") { confirm() }
                        .fontWeight(.bold)
                }
            }
            .onAppear(perform: prepare)
            .onChange(of: legID) { _, _ in
                guard let leg, !leg.stops.contains(where: { $0.id == stopID }) else { return }
                stopID = leg.stops.first?.id ?? ""
            }
        }
        .tint(Theme.text)
    }

    private func segments<Content: View>(_ title: String, @ViewBuilder picker: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(verbatim: title)
                .font(.system(size: 13))
                .foregroundStyle(Theme.muted)
            picker()
                .pickerStyle(.segmented)
                .labelsHidden()
        }
        .padding(.vertical, 2)
    }

    private var whereSection: some View {
        Section {
            if transitLegs.count > 1 {
                Picker("Ligne", selection: $legID) {
                    ForEach(transitLegs) { leg in Text(Self.legTitle(leg)).tag(leg.id) }
                }
            } else if let leg {
                LabeledContent("Ligne", value: Self.legTitle(leg))
            }
            Picker("Situation", selection: $ground) {
                ForEach([RideRecorder.Ground.quai, .aQuai, .enMarche]) { situation in
                    Text(verbatim: words.title(situation)).tag(situation)
                }
            }
            if let leg {
                Picker(stopTitle, selection: $stopID) {
                    ForEach(Array(leg.stops.enumerated()), id: \.offset) { _, stop in
                        Text(stop.name).tag(stop.id)
                    }
                }
            }
        } header: {
            Text("Où êtes-vous ?")
        } footer: {
            Text("Proposé d'après le guidage : corrigez si besoin. Pendant le trajet, de gros boutons notent chaque arrêt et chaque départ.")
        }
    }

    private var infoSection: some View {
        Section {
            Label("Capteurs 50 fois par seconde, positions GPS, baromètre, pas, et tout ce que croit l'app.", systemImage: "waveform.path.ecg")
            if signedIn {
                Label("Envoyé tout seul au serveur, par tranches de 5 minutes, sous votre compte.", systemImage: "icloud.and.arrow.up")
            } else {
                Label("Vous n'êtes pas connecté : l'enregistrement restera sur l'iPhone jusqu'à votre connexion (Réglages › Compte).", systemImage: "exclamationmark.triangle")
                    .foregroundStyle(Theme.warning)
            }
            Label("La localisation reste allumée jusqu'à la fin de l'enregistrement (10 minutes au plus après l'arrivée annoncée).", systemImage: "location")
        }
        .font(.system(size: 14))
    }

    /// Ce que propose le guidage : la gare quittée (ou à quai) si l'on roule, la gare de montée sinon.
    private func prepare() {
        guard !prepared else { return }
        prepared = true
        if placeOnly {
            setup = RideRecorder.shared.setup
            legID = RideRecorder.shared.currentLeg(in: session.journey)?.id ?? ""
            return
        }
        let p = session.progress
        if p.phase == .riding, let current = p.leg, current.kind == .transit {
            legID = current.id
            if case .docked(let stop) = session.stopState {
                stopID = stop.id
                ground = .aQuai
            } else if let next = p.nextStop, let index = current.stops.firstIndex(where: { $0.id == next.id }), index > 0 {
                stopID = current.stops[index - 1].id
                ground = .enMarche
            } else {
                stopID = current.stops.first?.id ?? ""
                ground = .enMarche
            }
        } else {
            let next = p.nextTransitLeg ?? transitLegs.first
            legID = next?.id ?? ""
            stopID = next?.stops.first?.id ?? ""
            ground = .quai
        }
    }

    private func confirm() {
        // Une cabine du câble n'a ni voiture ni place.
        var chosen = setup
        if !words.hasCars { chosen.car = .inconnue }
        if placeOnly {
            RideRecorder.shared.changePlace(chosen)
        } else {
            let stop = leg?.stops.first { $0.id == stopID }
            RideRecorder.shared.start(session: session, setup: chosen, ground: ground, leg: leg, station: stop)
        }
        Haptic.confirm.play()
        dismiss()
    }
}

// MARK: - Pendant l'enregistrement

/// De gros boutons pour noter ce qui se passe vraiment : à quai, départ, arrêt en pleine voie, descente ; et « L'app se
/// trompe » quand le guidage se trompe.
struct RecordingPanel: View {
    let session: GuidanceSession
    @State private var showPlace = false
    @State private var confirmStop = false
    @AppStorage("enregistrement.panneauReduit") private var compact = false

    private var recorder: RideRecorder { RideRecorder.shared }

    var body: some View {
        let journey = session.journey
        VStack(spacing: 8) {
            TimelineView(.periodic(from: .now, by: 1)) { context in
                header(now: context.date)
            }
            if !compact {
                actions(journey)
                tools(journey)
            }
        }
        .padding(10)
        .background(Theme.surface.opacity(0.97), in: RoundedRectangle(cornerRadius: 20, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 20, style: .continuous).strokeBorder(Theme.blocked.opacity(0.45), lineWidth: 1))
        .animation(.snappy, value: compact)
        .animation(.snappy, value: recorder.ground)
        .sheet(isPresented: $showPlace) {
            RecordingSetupSheet(session: session, signedIn: true, placeOnly: true)
                .presentationDragIndicator(.visible)
        }
        .confirmationDialog("Terminer l'enregistrement ?", isPresented: $confirmStop, titleVisibility: .visible) {
            Button("Terminer et envoyer") {
                Haptic.confirm.play()
                recorder.stop(reason: "terminé par le voyageur")
            }
            Button("Continuer", role: .cancel) {}
        } message: {
            Text("Il part tout seul au serveur. Le guidage continue.")
        }
    }

    private static func elapsed(_ start: Date?, _ now: Date) -> String {
        let seconds = max(0, Int(now.timeIntervalSince(start ?? now)))
        let h = seconds / 3600, m = (seconds % 3600) / 60, s = seconds % 60
        func two(_ value: Int) -> String { value < 10 ? "0\(value)" : "\(value)" }
        return h > 0 ? "\(h):\(two(m)):\(two(s))" : "\(two(m)):\(two(s))"
    }

    private func header(now: Date) -> some View {
        HStack(spacing: 8) {
            Image(systemName: "record.circle.fill")
                .font(.system(size: 16, weight: .semibold))
                .foregroundStyle(Theme.blocked)
                .symbolEffect(.pulse)
            Text(verbatim: Self.elapsed(recorder.startedAt, now))
                .font(.system(size: 15, weight: .bold).monospacedDigit())
                .foregroundStyle(Theme.text)
            VStack(alignment: .leading, spacing: 1) {
                Text(verbatim: recorder.lastLabel ?? "Enregistrement en cours")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(Theme.text)
                    .lineLimit(1)
                Text(verbatim: "\(ByteCountFormatter.string(fromByteCount: Int64(recorder.rawBytes), countStyle: .file)) · \(recorder.labelCount) repère\(recorder.labelCount > 1 ? "s" : "")")
                    .font(.system(size: 12))
                    .foregroundStyle(Theme.muted)
                    .lineLimit(1)
            }
            Spacer(minLength: 4)
            if recorder.canUndo(at: now) {
                Button {
                    Haptic.tap.play()
                    recorder.undo()
                } label: {
                    Image(systemName: "arrow.uturn.backward")
                        .font(.system(size: 14, weight: .bold))
                        .foregroundStyle(Theme.text)
                        .frame(width: 36, height: 36)
                        .background(Theme.surfaceRaised, in: Circle())
                }
                .buttonStyle(PressableStyle())
                .accessibilityLabel("Annuler le dernier repère")
                .transition(.scale.combined(with: .opacity))
            }
            Button {
                Haptic.tap.play()
                compact.toggle()
            } label: {
                Image(systemName: compact ? "chevron.up" : "chevron.down")
                    .font(.system(size: 14, weight: .bold))
                    .foregroundStyle(Theme.muted)
                    .frame(width: 36, height: 36)
                    .background(Theme.surfaceRaised, in: Circle())
            }
            .buttonStyle(PressableStyle())
            .accessibilityLabel(compact ? "Afficher les boutons" : "Réduire")
            Button {
                confirmStop = true
            } label: {
                Text("Terminer")
                    .font(.system(size: 13, weight: .bold))
                    .foregroundStyle(Theme.text)
                    .padding(.horizontal, 12)
                    .frame(height: 36)
                    .background(Theme.blocked.opacity(0.28), in: Capsule())
            }
            .buttonStyle(PressableStyle())
        }
    }

    private func modeWords(_ journey: Journey) -> RideRecorder.Words {
        RideRecorder.Words(recorder.currentLeg(in: journey)?.line?.mode)
    }

    private func actions(_ journey: Journey) -> some View {
        let words = modeWords(journey)
        let next = recorder.nextStation(in: journey)
        let nextName = next.map { LigneFormat.shortName($0.name) }
        let dock = nextName.map { "\(words.docked) · \($0)" } ?? words.docked
        let following = recorder.nextLeg(in: journey)
        // Bus en marche : « À l'arrêt » en grand, puis « Passé sans s'arrêter » et « Feu ou bouchon » en dessous.
        let busRow = recorder.ground == .enMarche && words.skipsStops
        return VStack(spacing: 8) {
            HStack(spacing: 8) {
                switch recorder.ground {
                case .quai:
                    bigButton("Je monte", icon: "arrow.right.circle.fill", tint: Theme.live) {
                        recorder.boarded(leg: recorder.currentLeg(in: journey), at: recorder.station)
                    }
                case .aQuai:
                    bigButton("Départ", icon: "play.fill", tint: Theme.position) { recorder.departed() }
                    sideButton("Je descends", icon: "figure.walk") { recorder.alighted() }
                case .enMarche:
                    bigButton(dock, icon: "pause.fill", tint: Theme.live) { recorder.docked(at: next) }
                    if !busRow {
                        sideButton(words.stoppedBetween, icon: "exclamationmark.octagon") { recorder.stoppedOnTrack() }
                    }
                case .arretVoie:
                    bigButton("Repart", icon: "play.fill", tint: Theme.position) { recorder.restarted() }
                    sideButton(dock, icon: "pause.fill") { recorder.docked(at: next) }
                case .descendu:
                    if let following {
                        bigButton(following.line.map { "Je monte · \($0.displayName)" } ?? "Je monte", icon: "arrow.right.circle.fill", tint: Theme.live) {
                            recorder.boarded(leg: following, at: following.stops.first)
                        }
                    } else {
                        bigButton("Je remonte", icon: "arrow.right.circle.fill", tint: Theme.live) {
                            recorder.boarded(leg: recorder.currentLeg(in: journey), at: recorder.station)
                        }
                    }
                }
            }
            if busRow {
                HStack(spacing: 8) {
                    sideButton(nextName.map { "Passé sans s'arrêter · \($0)" } ?? "Passé sans s'arrêter", icon: "forward.fill", wide: true) {
                        recorder.passed(next)
                    }
                    sideButton(words.stoppedBetween, icon: "exclamationmark.octagon", wide: true) { recorder.stoppedOnTrack() }
                }
            }
        }
    }

    private func tools(_ journey: Journey) -> some View {
        let words = modeWords(journey)
        return HStack(spacing: 8) {
            Menu {
                ForEach(RideRecorder.Mistake.allCases) { mistake in
                    Button(words.title(mistake)) {
                        Haptic.warning.play()
                        recorder.mistake(mistake)
                    }
                }
            } label: {
                toolLabel("L'app se trompe", icon: "exclamationmark.bubble")
            }
            Menu {
                if let leg = recorder.currentLeg(in: journey) {
                    ForEach(Array(leg.stops.enumerated()), id: \.offset) { _, stop in
                        Button(stop.name) {
                            Haptic.tap.play()
                            recorder.pick(stop, leg: leg)
                        }
                    }
                }
            } label: {
                toolLabel(words.otherStop, icon: "mappin.and.ellipse")
            }
            Button {
                showPlace = true
            } label: {
                toolLabel("Ma place", icon: "person.crop.square")
            }
            .buttonStyle(PressableStyle())
        }
    }

    private func bigButton(_ title: String, icon: String, tint: Color, action: @escaping () -> Void) -> some View {
        Button {
            Haptic.confirm.play()
            action()
        } label: {
            HStack(spacing: 8) {
                Image(systemName: icon)
                Text(verbatim: title)
                    .lineLimit(1)
                    .minimumScaleFactor(0.6)
            }
            .font(.system(size: 19, weight: .bold))
            .foregroundStyle(Theme.background)
            .padding(.horizontal, 10)
            .frame(maxWidth: .infinity, minHeight: 62)
            .background(tint, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        }
        .buttonStyle(PressableStyle())
    }

    /// `wide` : sur toute la largeur restante (rangée du bus), un peu moins haut.
    private func sideButton(_ title: String, icon: String, wide: Bool = false, action: @escaping () -> Void) -> some View {
        Button {
            Haptic.tap.play()
            action()
        } label: {
            VStack(spacing: 3) {
                Image(systemName: icon)
                    .font(.system(size: 16, weight: .semibold))
                Text(verbatim: title)
                    .font(.system(size: 12, weight: .semibold))
                    .multilineTextAlignment(.center)
                    .lineLimit(2)
                    .minimumScaleFactor(0.8)
            }
            .foregroundStyle(Theme.text)
            .padding(.horizontal, 6)
            .frame(minWidth: wide ? 0 : 116, maxWidth: wide ? CGFloat.infinity : 116, minHeight: wide ? 52 : 62, maxHeight: wide ? 52 : 62)
            .background(Theme.surfaceRaised, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        }
        .buttonStyle(PressableStyle())
    }

    private func toolLabel(_ title: String, icon: String) -> some View {
        HStack(spacing: 5) {
            Image(systemName: icon)
            Text(verbatim: title)
                .lineLimit(1)
                .minimumScaleFactor(0.75)
        }
        .font(.system(size: 13, weight: .semibold))
        .foregroundStyle(Theme.textSecondary)
        .frame(maxWidth: .infinity, minHeight: 38)
        .background(Theme.chip, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
    }
}

// MARK: - Réglages

/// Les enregistrements de l'iPhone : en cours, à envoyer, envoyés. Balayer pour effacer (iPhone et serveur).
struct RecordingsListView: View {
    @Environment(AppModel.self) private var model
    @State private var deleting: String?

    private var store: RecordingStore { RecordingStore.shared }
    private var recorder: RideRecorder { RideRecorder.shared }

    var body: some View {
        List {
            Section {
                if store.recordings.isEmpty {
                    Text("Aucun enregistrement pour l'instant.")
                        .foregroundStyle(Theme.muted)
                }
                ForEach(store.recordings) { info in
                    row(info)
                        .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                            if info.id != recorder.recordingID {
                                Button(role: .destructive) {
                                    delete(info)
                                } label: {
                                    Label("Effacer", systemImage: "trash")
                                }
                            }
                        }
                }
            } footer: {
                Text("Pendant un trajet guidé, touchez le bouton rouge au-dessus du panneau du bas pour enregistrer. Balayez un enregistrement vers la gauche pour l'effacer de l'iPhone et du serveur.")
            }
            Section {
                Button {
                    store.upload()
                } label: {
                    Label(store.isUploading ? "Envoi en cours…" : "Envoyer maintenant", systemImage: "arrow.up.circle")
                }
                .disabled(store.isUploading)
                if let problem = store.problem {
                    Label(problem, systemImage: "exclamationmark.triangle")
                        .foregroundStyle(Theme.warning)
                } else if !model.account.isSignedIn {
                    Label("Connectez-vous (Réglages › Compte) pour que les enregistrements partent.", systemImage: "person.crop.circle.badge.exclamationmark")
                        .foregroundStyle(Theme.warning)
                }
            } footer: {
                Text("Chaque tranche de 5 minutes part au serveur de l'app dès qu'elle est prête, sous votre compte, puis est effacée de l'iPhone. Absent de la version App Store.")
            }
        }
        .scrollContentBackground(.hidden)
        .background(Theme.background.ignoresSafeArea())
        .navigationTitle("Enregistrements")
        .onAppear {
            store.reload()
            store.upload()
        }
        .refreshable {
            store.reload()
            store.upload()
        }
    }

    private static func plural(_ count: Int, _ word: String) -> String {
        "\(count) \(word)\(count > 1 ? "s" : "")"
    }

    private static func size(_ bytes: Int) -> String {
        ByteCountFormatter.string(fromByteCount: Int64(bytes), countStyle: .file)
    }

    private static func subtitle(_ info: RecordingInfo) -> String {
        var parts = [info.startedAt.formatted(date: .abbreviated, time: .shortened)]
        if let end = info.endedAt {
            let minutes = max(1, Int(end.timeIntervalSince(info.startedAt) / 60))
            parts.append(minutes >= 60 ? "\(minutes / 60) h \(minutes % 60) min" : "\(minutes) min")
        }
        if info.labels > 0 { parts.append(plural(info.labels, "repère")) }
        return parts.joined(separator: " · ")
    }

    private func row(_ info: RecordingInfo) -> some View {
        let active = info.id == recorder.recordingID
        let pending = store.pendingParts[info.id] ?? 0
        let status: (text: String, icon: String, color: Color)
        if active {
            status = ("Enregistrement en cours · \(Self.plural(info.sent.count, "tranche")) déjà envoyée\(info.sent.count > 1 ? "s" : "")", "record.circle", Theme.blocked)
        } else if deleting == info.id {
            status = ("Effacement…", "trash", Theme.muted)
        } else if pending > 0 {
            status = ("\(Self.plural(pending, "tranche")) à envoyer (\(Self.size(store.pendingBytes[info.id] ?? 0)))", "arrow.up.circle", Theme.warning)
        } else if !info.sent.isEmpty {
            status = ("Envoyé · \(Self.plural(info.sent.count, "tranche")), \(Self.size(info.sentBytes))", "checkmark.circle.fill", Theme.live)
        } else {
            status = ("Rien à envoyer", "circle.dashed", Theme.muted)
        }
        return VStack(alignment: .leading, spacing: 4) {
            Text(verbatim: info.title)
                .font(.system(size: 16, weight: .semibold))
                .foregroundStyle(Theme.text)
            Text(verbatim: Self.subtitle(info))
                .font(.system(size: 13))
                .foregroundStyle(Theme.muted)
            if let reason = info.endReason {
                Text(verbatim: "Fin : \(reason)")
                    .font(.system(size: 12))
                    .foregroundStyle(Theme.faint)
            }
            HStack(spacing: 5) {
                Image(systemName: status.icon)
                Text(verbatim: status.text)
            }
            .font(.system(size: 13, weight: .medium))
            .foregroundStyle(status.color)
        }
        .padding(.vertical, 2)
    }

    private func delete(_ info: RecordingInfo) {
        deleting = info.id
        Task {
            if await store.delete(info) { Haptic.confirm.play() } else { Haptic.error.play() }
            deleting = nil
        }
    }
}
#endif
