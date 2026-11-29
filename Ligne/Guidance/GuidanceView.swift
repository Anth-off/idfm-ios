import LigneCore
import MapKit
import MessageUI
import SwiftUI

/// Écran 3 de la maquette : la carte en plein écran, la consigne en haut, le suivi en bas.
struct GuidanceView: View {
    @Environment(AppModel.self) private var model
    let session: GuidanceSession

    @State private var camera: MapCameraPosition = .automatic
    @State private var following = true
    @State private var cameraDistance: Double = 1600
    /// Centre donné à la caméra pour suivre une position estimée (sous terre).
    @State private var followedCenter: Coordinate?
    @State private var showTransfer = false
    @State private var showShare = false
    @State private var celebrate = false
    @State private var showSensorDetails = false
    @State private var showDetail = false
    @State private var suggestionDetail: Journey?
    /// Place prise par les panneaux, pour centrer la carte dans ce qui reste visible.
    @State private var topInset: CGFloat = 150
    @State private var bottomInset: CGFloat = 330
    @State private var screenHeight: CGFloat = 0
    /// Panneau du bas déplié (mémorisé) : replié par défaut pour laisser voir la carte.
    @AppStorage("guidance.sheetExpanded") private var sheetExpanded = false

    var body: some View {
        let p = session.progress
        let usesGPS = !session.liveIsEstimated && !session.isDemo
        NavigationStack {
            ZStack(alignment: .top) {
                GeometryReader { proxy in
                    Color.clear
                        .onAppear { screenHeight = proxy.size.height }
                        .onChange(of: proxy.size.height) { _, height in screenHeight = height }
                }
                .ignoresSafeArea()

                GuidanceMap(
                    journey: session.journey,
                    livePosition: session.livePosition,
                    isEstimated: session.liveIsEstimated,
                    showsUserLocation: session.gpsCoordinate != nil,
                    quay: session.boardingQuay,
                    platform: session.platformScene,
                    clock: session.clock,
                    vehicle: p.phase == .riding ? p.leg?.line.map { ($0, session.stopState) } : nil,
                    vehiclePath: p.phase == .riding ? (p.leg?.path ?? []) : [],
                    vehicleAtPlatform: false,
                    camera: $camera,
                    onCameraDistance: { cameraDistance = min(8000, max(300, $0)) }
                )
                .safeAreaPadding(.top, topInset)
                .safeAreaPadding(.bottom, bottomInset)
                .ignoresSafeArea()

                VStack(spacing: 12) {
                    VStack(spacing: 10) {
                    InstructionCard(
                        progress: p,
                        now: session.now,
                        boarding: session.boarding,
                        finder: quayFinder,
                        stopState: session.stopState,
                        onClose: close
                    )
                    .padding(.horizontal, 12)
                    .padding(.top, 8)

                    if let suggestion = session.suggestion {
                        SuggestionBanner(
                            suggestion: suggestion,
                            currentArrival: session.journey.arrival,
                            onAccept: { Task { await session.acceptSuggestion() } },
                            onDismiss: { session.dismissSuggestion() },
                            onShowDetail: { suggestionDetail = suggestion.journey }
                        )
                        .padding(.horizontal, 12)
                        .transition(.move(edge: .top).combined(with: .opacity))
                    } else if let notice = session.notice {
                        NoticeBanner(message: notice, isInfo: session.noticeIsInfo,
                                     onDismiss: { withAnimation { session.dismissNotice() } })
                            .padding(.horizontal, 12)
                            .transition(.move(edge: .top).combined(with: .opacity))
                    }
                    }
                    .background(frameReader { frame in topInset = frame.maxY + 8 })

                    Spacer(minLength: 0)

                    HStack(alignment: .bottom) {
                        positionChip(usesGPS: usesGPS)
                        Spacer()
                        voiceButton
                        if !following {
                            Button {
                                following = true
                                recenter(animated: true)
                            } label: {
                                Image(systemName: "location.north.fill")
                                    .font(.system(size: 17, weight: .semibold))
                                    .foregroundStyle(Theme.text)
                                    .frame(width: 44, height: 44)
                                    .background(Theme.surface.opacity(0.94), in: Circle())
                            }
                            .buttonStyle(PressableStyle())
                            .accessibilityLabel("Recentrer la carte")
                            .transition(.scale.combined(with: .opacity))
                        }
                    }
                    .padding(.horizontal, 16)
                    .animation(.spring(response: 0.35, dampingFraction: 0.8), value: following)
                    .animation(.easeInOut(duration: 0.3), value: session.liveIsEstimated)
                    .background(frameReader { frame in
                        if screenHeight > 0 { bottomInset = max(120, screenHeight - frame.minY + 8) }
                    })

                    GuidanceSheet(session: session, isExpanded: $sheetExpanded,
                                  onShowTransfer: { showTransfer = true }, onShare: { showShare = true },
                                  onShowDetail: { showDetail = true })
                }

                if celebrate {
                    ArrivalCelebration(colors: session.journey.lines.map { Color(hex: $0.colorHex) })
                        .ignoresSafeArea()
                        .allowsHitTesting(false)
                        .transition(.opacity)
                }
            }
            .background(Theme.background)
            .toolbar(.hidden, for: .navigationBar)
            .navigationDestination(isPresented: $showTransfer) {
                TransferView(session: session)
            }
            .animation(.spring(response: 0.45, dampingFraction: 0.85), value: session.suggestion)
            .animation(.easeInOut(duration: 0.4), value: session.notice)
            // SMS préparé à un moment clé (départ, retard, arrivée) : il ne reste qu'à toucher Envoyer.
            .sheet(item: Binding(get: { session.pendingMessage }, set: { session.pendingMessage = $0 })) { message in
                if MFMessageComposeViewController.canSendText() {
                    MessageComposeView(messageBody: message.body, recipients: message.recipients) {
                        session.pendingMessage = nil
                    }
                    .ignoresSafeArea()
                } else {
                    ShareLink(item: message.body) {
                        Label("Envoyer le message", systemImage: "square.and.arrow.up")
                    }
                    .buttonStyle(PrimaryButtonStyle())
                    .padding(24)
                    .presentationDetents([.height(140)])
                }
            }
        }
        .sheet(isPresented: $showShare) {
            ShareTripSheet(session: session)
                .presentationDetents([.medium, .large])
                .presentationDragIndicator(.visible)
        }
        .sheet(isPresented: $showDetail) {
            GuidanceJourneyDetail(session: session)
                .presentationDragIndicator(.visible)
        }
        .sheet(item: $suggestionDetail) { journey in
            JourneyDetailView(journey: journey, now: session.now)
                .presentationDragIndicator(.visible)
        }
        .onAppear { recenter(animated: false) }
        // Les panneaux changent de taille : la position reste au milieu de la carte visible.
        .onChange(of: topInset) { _, _ in if following { recenter(animated: true) } }
        .onChange(of: bottomInset) { _, _ in if following { recenter(animated: true) } }
        // Sous terre, la position change 5 fois par seconde. La caméra ne bouge que quand la rame
        // s'éloigne du centre, puis y revient d'un coup : une carte sans cesse en mouvement ne charge
        // pas ses fonds (quadrillage gris) et fait chauffer l'iPhone.
        .onChange(of: session.livePosition) { _, position in
            guard following, !usesGPS, let position else { return }
            let moved = followedCenter.map { position.distance(to: $0) } ?? .infinity
            if moved >= max(10, cameraDistance * 0.04) { recenter(animated: true) }
        }
        .onChange(of: usesGPS) { _, _ in
            if following { recenter(animated: true) }
        }
        .onChange(of: camera) { _, newValue in
            if newValue.positionedByUser { following = false }
        }
        .onChange(of: p.phase) { _, phase in
            guard phase == .arrived else { return }
            withAnimation(.easeOut(duration: 0.3)) { celebrate = true }
            Task {
                try? await Task.sleep(nanoseconds: 3_500_000_000)
                withAnimation(.easeIn(duration: 0.6)) { celebrate = false }
            }
        }
        .sensoryFeedback(.impact(weight: .medium), trigger: p.phase)
        .sensoryFeedback(.success, trigger: p.phase == .arrived)
        // Petite vibration quand la rame s'arrête à quai, plus douce quand elle repart.
        .sensoryFeedback(trigger: session.stopState.key) { _, key in
            if key.hasPrefix("docked") { return .impact(weight: .light) }
            if key.hasPrefix("departing") { return .impact(flexibility: .soft, intensity: 0.6) }
            return nil
        }
        // Vibration plus forte quand il ne reste qu'un arrêt.
        .sensoryFeedback(trigger: p.stopsRemaining) { _, new in
            new == 1 ? .warning : .selection
        }
    }

    /// Lit la position d'une vue à l'écran (pour savoir quelle part de la carte reste visible).
    private func frameReader(_ action: @escaping (CGRect) -> Void) -> some View {
        GeometryReader { proxy in
            Color.clear
                .onAppear { action(proxy.frame(in: .global)) }
                .onChange(of: proxy.frame(in: .global)) { _, frame in action(frame) }
        }
    }

    /// Couper ou remettre les annonces vocales, d'un geste, comme dans un GPS.
    private var voiceButton: some View {
        let voice = model.voice
        return Button {
            voice.isEnabled.toggle()
            if voice.isEnabled { voice.say("Annonces vocales activées.") }
        } label: {
            Image(systemName: voice.isEnabled ? "speaker.wave.2.fill" : "speaker.slash.fill")
                .font(.system(size: 16, weight: .semibold))
                .foregroundStyle(voice.isEnabled ? Theme.text : Theme.muted)
                .symbolEffect(.variableColor.iterative, isActive: voice.isSpeaking)
                .contentTransition(.symbolEffect(.replace))
                .frame(width: 44, height: 44)
                .background(Theme.surface.opacity(0.94), in: Circle())
        }
        .buttonStyle(PressableStyle())
        .accessibilityLabel(voice.isEnabled ? "Couper les annonces vocales" : "Activer les annonces vocales")
    }

    /// La croix réduit le guidage : on navigue dans l'app, le trajet continue (barre en bas pour revenir).
    /// Une fois arrivé, elle termine le trajet.
    private func close() {
        if session.progress.phase == .arrived {
            model.stopGuidance()
        } else {
            model.minimizeGuidance()
        }
    }

    private struct PositionStatus {
        let text: String
        let icon: String
        let color: Color
    }

    @ViewBuilder
    private func positionChip(usesGPS: Bool) -> some View {
        if let status = positionStatus(usesGPS: usesGPS) {
            Button {
                withAnimation(.snappy) { showSensorDetails.toggle() }
            } label: {
                VStack(alignment: .leading, spacing: 4) {
                    Label(status.text, systemImage: status.icon)
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(status.color)
                        .lineLimit(2)
                        .contentTransition(.opacity)
                    if showSensorDetails {
                        Text(sensorDetail)
                            .font(.system(size: 11))
                            .foregroundStyle(Theme.muted)
                            .monospacedDigit()
                            .transition(.opacity)
                    }
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
                .background(Theme.surface.opacity(0.94), in: RoundedRectangle(cornerRadius: 18, style: .continuous))
            }
            .buttonStyle(.plain)
            .transition(.opacity.combined(with: .move(edge: .leading)))
            .accessibilityHint("Affiche le détail du GPS et des capteurs")
        }
    }

    /// Ce qui donne la position, sans jamais dire « sous terre » quand on est à l'air libre :
    /// GPS précis ; GPS imprécis recalé sur la ligne ; sans GPS, capteurs de l'iPhone ou horaires temps réel.
    private func positionStatus(usesGPS: Bool) -> PositionStatus? {
        let p = session.progress
        if !session.hasPreciseLocation {
            return PositionStatus(text: "Position approximative : activez « Position exacte » pour Mon Réseau IDF dans Réglages", icon: "location.slash", color: Theme.warning)
        }
        if session.isDemo {
            return PositionStatus(text: "Démo · position simulée", icon: "play.circle", color: Theme.warning)
        }
        let riding = p.phase == .riding
        if usesGPS {
            guard let accuracy = session.gpsAccuracy else { return nil }
            let meters = Int(accuracy.rounded())
            if riding && accuracy > 50 {
                return PositionStatus(text: "GPS ± \(meters) m · recalé sur la ligne", icon: "location.fill", color: Theme.live)
            }
            var text = "GPS ± \(meters) m"
            if riding, let speed = session.liveSpeed, speed >= 2 { text += " · \(Int((speed * 3.6).rounded())) km/h" }
            return PositionStatus(text: text, icon: "location.fill", color: Theme.live)
        }

        let lost = session.gpsSignalLost
        let mode: TransitMode?
        switch p.phase {
        case .riding: mode = p.leg?.line?.mode
        case .transfer, .waiting: mode = p.nextTransitLeg?.line?.mode
        default: mode = nil
        }
        let underground = lost && Underground.isLikely(mode: mode, at: session.livePosition)
        guard riding else {
            if underground { return PositionStatus(text: "Dans la station · position estimée", icon: "tram.fill.tunnel", color: Theme.textSecondary) }
            return PositionStatus(text: lost ? "Sans GPS · position estimée d'après les horaires" : "GPS faible · position estimée d'après les horaires",
                                  icon: "location.slash", color: Theme.textSecondary)
        }
        let place = underground ? "Sous terre" : (lost ? "Sans GPS" : "GPS imprécis")
        // Un repère récent (Wi-Fi de la station, portes vues au baromètre, recalage à la main) : on le dit.
        if let fix = session.undergroundFix, Date().timeIntervalSince(fix.at) < 120 {
            return PositionStatus(text: "\(place) · \(fix.text)", icon: underground ? "tram.fill.tunnel" : "dot.radiowaves.left.and.right",
                                  color: Theme.live)
        }
        if session.motion.isRunning && session.motion.isUserActive {
            return PositionStatus(text: "\(place) · iPhone en main · position estimée",
                                  icon: underground ? "tram.fill.tunnel" : "location.slash", color: Theme.textSecondary)
        }
        guard session.sensorsActive else {
            return PositionStatus(text: "\(place) · position d'après les horaires temps réel",
                                  icon: underground ? "tram.fill.tunnel" : "location.slash", color: Theme.textSecondary)
        }
        let state: String
        if session.motion.isUserActive {
            state = "iPhone en main, capteurs en pause"
        } else if case .docked(let stop) = session.stopState {
            state = "\((mode ?? .other).dockedLabel.lowercased()) à \(LigneFormat.shortName(stop.name))"
        } else if session.motion.phase == .stopped {
            state = "à l'arrêt"
        } else if let speed = session.liveSpeed, speed >= 2 {
            state = "en marche ≈ \(Int((speed * 3.6 / 5).rounded()) * 5) km/h"
        } else {
            state = "en marche"
        }
        return PositionStatus(text: "\(place) · \(state) · capteurs", icon: underground ? "tram.fill.tunnel" : "gyroscope", color: Theme.textSecondary)
    }

    /// Diagnostic (toucher la pastille) : utile pour vérifier les capteurs pendant un trajet.
    private var sensorDetail: String {
        var parts: [String] = []
        if let accuracy = session.gpsAccuracy, !session.gpsSignalLost {
            parts.append("GPS ± \(Int(accuracy.rounded())) m")
        } else {
            parts.append("GPS perdu")
        }
        let motion = session.motion
        if motion.isRunning {
            let phase: String
            switch motion.phase {
            case .moving: phase = "en marche"
            case .stopped: phase = "à l'arrêt"
            case .unknown: phase = "en analyse"
            }
            parts.append("vibrations \(Self.decimal(motion.level)) / seuil \(Self.decimal(motion.threshold)) m/s² · \(phase)")
            if motion.isWalking() {
                parts.append("vous marchez")
            } else if motion.isUserActive {
                parts.append("iPhone en main : capteurs en pause")
            }
        } else {
            parts.append("capteurs inactifs")
        }
        return parts.joined(separator: " · ")
    }

    private static func decimal(_ value: Double) -> String {
        String(format: "%.2f", value).replacingOccurrences(of: ".", with: ",")
    }

    /// Distance et direction vers le quai, quand on marche vers une ligne avec un GPS fiable.
    private var quayFinder: QuayFinder? {
        let phase = session.progress.phase
        guard phase == .walking || phase == .transfer || phase == .waiting || phase == .notStarted,
              let here = session.gpsCoordinate, let quay = session.boardingQuay else { return nil }
        let distance = here.distance(to: quay.coordinate)
        let relative = session.heading.map { here.bearing(to: quay.coordinate) - $0 }
        let mode = quay.line?.mode ?? .other
        return QuayFinder(label: quay.label, distance: distance, relativeBearing: relative,
                          tolerance: mode.atStopTolerance, halfLength: mode.platformLength / 2, mode: mode,
                          direction: quay.line.map { LigneFormat.shortName($0.shortDirection) })
    }

    private func recenter(animated: Bool) {
        let target: MapCameraPosition
        if !session.liveIsEstimated && !session.isDemo {
            target = .userLocation(followsHeading: false, fallback: .automatic)
            followedCenter = nil
        } else if let position = session.livePosition {
            target = .camera(MapCamera(centerCoordinate: position.cl, distance: cameraDistance))
            followedCenter = position
        } else {
            return
        }
        if animated {
            withAnimation(.easeInOut(duration: 0.6)) { camera = target }
        } else {
            camera = target
        }
    }
}

/// Où est le quai : « Quai à 120 m » et une flèche orientée avec la boussole.
struct QuayFinder: Equatable {
    let label: String
    /// Distance au point du quai donné par PRIM (souvent le milieu du quai).
    let distance: Double
    let relativeBearing: Double?
    /// Moitié de la longueur du quai + marge GPS : en tête d'un RER de 225 m, on est bien « au quai ».
    var tolerance: Double = 25
    var halfLength: Double = 0
    var mode: TransitMode = .other
    /// Direction de la ligne à prendre : à un arrêt de bus, le GPS ne distingue pas les deux côtés de la rue.
    var direction: String?

    var isThere: Bool { distance <= tolerance }

    /// Distance jusqu'au bord du quai, pas jusqu'à son milieu.
    var toEdge: Double { max(0, distance - halfLength) }

    var text: String {
        if isThere {
            if (mode == .bus || mode == .tram), let direction {
                return "\(mode.arrivedLabel) · vérifiez la direction \(direction)"
            }
            return mode.arrivedLabel
        }
        let d = toEdge
        let rounded = d < 100 ? Int((d / 5).rounded() * 5) : Int((d / 10).rounded() * 10)
        return "\(label) à \(max(5, rounded)) m"
    }
}

/// Carte du haut : la consigne du moment, en très gros.
struct InstructionCard: View {
    let progress: TripProgress
    let now: Date
    var boarding: BoardingInfo?
    var finder: QuayFinder?
    var stopState: StopState = .moving
    let onClose: () -> Void

    /// Dernier arrêt avant la descente : la carte s'entoure de la couleur de la ligne.
    private var isLastStop: Bool { progress.phase == .riding && progress.stopsRemaining == 1 }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .center, spacing: 16) {
                bigNumber
                VStack(alignment: .leading, spacing: 5) {
                    Text(caption)
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(Theme.muted)
                    Text(LigneFormat.shortName(headline))
                        .font(.system(size: 19, weight: .bold))
                        .foregroundStyle(Theme.text)
                        .lineLimit(2)
                        .minimumScaleFactor(0.8)
                        .id(headline)
                        .transition(.asymmetric(insertion: .move(edge: .bottom).combined(with: .opacity), removal: .move(edge: .top).combined(with: .opacity)))
                    if let line = displayedLine {
                        HStack(spacing: 7) {
                            LineBadge(line: line, size: 20)
                            Text("dir. \(line.shortDirection)")
                                .font(.system(size: 12))
                                .foregroundStyle(Theme.muted)
                                .lineLimit(1)
                        }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)

                Button(action: onClose) {
                    Image(systemName: "xmark")
                        .font(.system(size: 13, weight: .bold))
                        .foregroundStyle(Theme.muted)
                        .frame(width: 36, height: 36)
                        .background(Theme.divider, in: Circle())
                }
                .frame(width: 44, height: 44, alignment: .topTrailing)
                .frame(maxHeight: .infinity, alignment: .top)
                .accessibilityLabel(progress.phase == .arrived ? "Terminer le guidage" : "Réduire le guidage")
                .accessibilityHint(progress.phase == .arrived ? "" : "Le trajet continue ; une barre en bas de l'écran permet d'y revenir")
            }
            .fixedSize(horizontal: false, vertical: true)

            footer
        }
        .padding(.leading, 18)
        .padding(.trailing, 12)
        .padding(.vertical, 16)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 26, style: .continuous))
        .background(Theme.surface.opacity(0.75), in: RoundedRectangle(cornerRadius: 26, style: .continuous))
        .overlay {
            if isLastStop {
                RoundedRectangle(cornerRadius: 26, style: .continuous)
                    .strokeBorder(Color(hex: progress.leg?.line?.colorHex ?? "F2F4F7"), lineWidth: 2)
                    .phaseAnimator([1.0, 0.35]) { content, opacity in content.opacity(opacity) } animation: { _ in .easeInOut(duration: 0.8) }
            }
        }
        .shadow(color: .black.opacity(0.45), radius: 20, y: 12)
        .environment(\.colorScheme, .dark)
        .animation(.spring(response: 0.45, dampingFraction: 0.85), value: progress.milestone)
        .animation(.spring(response: 0.45, dampingFraction: 0.85), value: stopState.key)
    }

    private var displayedLine: LineInfo? {
        switch progress.phase {
        case .riding: return progress.leg?.line
        case .waiting: return progress.nextTransitLeg?.line
        default: return nil
        }
    }

    private var caption: String {
        switch progress.phase {
        case .notStarted: return "Départ dans"
        case .walking: return "Marchez jusqu'à"
        case .transfer: return "Correspondance vers"
        case .waiting: return "Prochain départ depuis"
        case .riding: return "Descendez à"
        case .arrived: return "Vous êtes arrivé"
        }
    }

    private var headline: String {
        progress.phase == .notStarted && progress.targetName.isEmpty ? "votre trajet" : progress.targetName
    }

    @ViewBuilder
    private var bigNumber: some View {
        if progress.phase == .arrived {
            Image(systemName: "checkmark.circle.fill")
                .font(.system(size: 52, weight: .bold))
                .foregroundStyle(Theme.live)
                .symbolEffect(.bounce, value: progress.phase)
        } else {
            let (value, unit) = numberAndUnit
            HStack(alignment: .firstTextBaseline, spacing: 4) {
                Text("\(value)")
                    .font(Theme.display(64))
                    .monospacedDigit()
                    .contentTransition(.numericText(countsDown: true))
                Text(unit)
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(Theme.muted)
            }
            .foregroundStyle(Theme.text)
            .fixedSize()
            .accessibilityElement(children: .combine)
        }
    }

    private var numberAndUnit: (Int, String) {
        switch progress.phase {
        case .riding:
            let stops = progress.stopsRemaining ?? 0
            return (stops, stops <= 1 ? "arrêt" : "arrêts")
        case .waiting:
            let departure = progress.nextTransitLeg?.departure ?? progress.legEnd
            return (LigneFormat.minutes(departure.timeIntervalSince(now)), "min")
        default:
            return (max(progress.phase == .notStarted ? 0 : 1, LigneFormat.minutes(progress.legEnd.timeIntervalSince(now))), "min")
        }
    }

    @ViewBuilder
    private var footer: some View {
        switch progress.phase {
        case .riding:
            if stopState == .moving {
                HStack(spacing: 10) {
                    ProgressBar(fraction: stopFraction, color: Color(hex: progress.leg?.line?.colorHex ?? "F2F4F7"))
                        .frame(minWidth: 48)
                    if let next = progress.nextStop {
                        (Text("Prochain : ").foregroundStyle(Theme.muted) + Text(LigneFormat.shortName(next.name)).bold())
                            .font(.system(size: 13))
                            .lineLimit(1)
                            .truncationMode(.tail)
                            .layoutPriority(1)
                            .id(next.id)
                            .transition(.push(from: .trailing))
                    }
                }
                .animation(.snappy, value: progress.nextStop?.id)
                .transition(.push(from: .bottom))
            } else {
                StationStatusRow(state: stopState, line: progress.leg?.line, now: now)
                    .id(stopState.key)
                    .transition(.push(from: .bottom))
            }
        case .walking, .transfer:
            if let finder {
                QuayFinderRow(finder: finder)
            } else if let instruction = progress.currentInstruction {
                Label(instruction, systemImage: "figure.walk")
                    .font(.system(size: 13))
                    .foregroundStyle(Theme.textSecondary)
                    .lineLimit(2)
                    .id(instruction)
                    .transition(.push(from: .bottom))
            } else {
                ProgressBar(fraction: progress.legFraction, color: Theme.text)
            }
        case .waiting, .notStarted:
            VStack(alignment: .leading, spacing: 8) {
                if let finder {
                    QuayFinderRow(finder: finder)
                }
                if let boarding, progress.phase == .waiting {
                    BoardingLabel(info: boarding)
                }
            }
        case .arrived:
            EmptyView()
        }
    }

    private var stopFraction: Double {
        guard let leg = progress.leg, leg.stops.count > 1, let remaining = progress.stopsRemaining else { return progress.legFraction }
        let done = Double(leg.stops.count - 1 - remaining)
        return min(1, max(0, (done + 0.5) / Double(leg.stops.count - 1)))
    }
}

/// Barre fine avec un reflet qui glisse.
struct ProgressBar: View {
    let fraction: Double
    var color: Color = Theme.text
    var height: CGFloat = 4
    @State private var shimmer = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        GeometryReader { proxy in
            let width = proxy.size.width * CGFloat(min(1, max(0, fraction)))
            ZStack(alignment: .leading) {
                Capsule().fill(Theme.track)
                Capsule().fill(color).frame(width: width)
                if !reduceMotion {
                    LinearGradient(colors: [.clear, .white.opacity(0.55), .clear], startPoint: .leading, endPoint: .trailing)
                        .frame(width: 80)
                        .offset(x: shimmer ? width : -80)
                        .frame(width: width, alignment: .leading)
                        .clipped()
                        .animation(.easeInOut(duration: 1.8).repeatForever(autoreverses: false), value: shimmer)
                }
            }
            .animation(.easeInOut(duration: 0.6), value: fraction)
        }
        .frame(height: height)
        .clipShape(Capsule())
        .onAppear { shimmer = true }
        .accessibilityLabel("Progression")
        .accessibilityValue("\(Int(fraction * 100)) %")
    }
}

/// « Voie 2 · direction Saint-Germain-en-Laye · mission ZEMA »
struct BoardingLabel: View {
    let info: BoardingInfo
    var compact = false

    var body: some View {
        HStack(spacing: 8) {
            Text(info.platform.map { "Voie \($0)" } ?? "Quai")
                .font(.system(size: 12, weight: .heavy))
                .foregroundStyle(Theme.background)
                .padding(.horizontal, 7)
                .padding(.vertical, 3)
                .background(info.platform != nil ? Theme.live : Theme.text, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
            Text(info.platform != nil ? (info.detail ?? "") : ["direction \(info.direction)", info.mission.map { "mission \($0)" }].compactMap { $0 }.joined(separator: " · "))
                .font(.system(size: compact ? 12 : 13))
                .foregroundStyle(Theme.textSecondary)
                .lineLimit(1)
                .minimumScaleFactor(0.85)
        }
        .accessibilityElement(children: .combine)
    }
}

/// Proposition de nouvel itinéraire : rien ne change tant qu'on n'a pas touché « Suivre ».
/// On voit pourquoi, ce que ça change (heure d'arrivée, lignes, où descendre), et le détail d'un geste.
struct SuggestionBanner: View {
    let suggestion: GuidanceSession.Suggestion
    let currentArrival: Date
    let onAccept: () -> Void
    let onDismiss: () -> Void
    var onShowDetail: () -> Void = {}

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top, spacing: 10) {
                Image(systemName: suggestion.isInfo ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                    .font(.system(size: 15, weight: .bold))
                    .foregroundStyle(suggestion.isInfo ? Theme.live : Theme.warning)
                VStack(alignment: .leading, spacing: 3) {
                    Text(suggestion.reason)
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(Theme.text)
                        .fixedSize(horizontal: false, vertical: true)
                    Text("Votre trajet continue tel quel tant que vous ne choisissez pas.")
                        .font(.system(size: 12))
                        .foregroundStyle(Theme.muted)
                }
            }

            Button(action: onShowDetail) {
                HStack(alignment: .top, spacing: 10) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(arrivalText)
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(Theme.text)
                            .monospacedDigit()
                        HStack(spacing: 5) {
                            ForEach(Array(suggestion.journey.lines.enumerated()), id: \.offset) { _, line in
                                LineBadge(line: line, size: 20)
                            }
                        }
                        Text(RouteSteps.oneLine(suggestion.journey))
                            .font(.system(size: 12))
                            .foregroundStyle(Theme.textSecondary)
                            .lineLimit(2)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    Spacer(minLength: 4)
                    Text("Détail")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(Theme.text)
                    Image(systemName: "chevron.right")
                        .font(.system(size: 11, weight: .bold))
                        .foregroundStyle(Theme.faint)
                }
                .padding(10)
                .background(Theme.background.opacity(0.35), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityHint("Affiche toutes les étapes du nouvel itinéraire")

            HStack(spacing: 8) {
                Button("Garder mon trajet", action: onDismiss)
                    .buttonStyle(ChipButtonStyle(isOn: false))
                Spacer(minLength: 0)
                Button(action: onAccept) {
                    Text("Suivre")
                        .font(.system(size: 14, weight: .bold))
                        .foregroundStyle(Theme.background)
                        .padding(.horizontal, 18)
                        .frame(minHeight: 36)
                        .background(Theme.text, in: Capsule())
                }
                .buttonStyle(.plain)
            }
        }
        .padding(14)
        .background((suggestion.isInfo ? Theme.surfaceRaised : Theme.warningBackground).opacity(0.97),
                    in: RoundedRectangle(cornerRadius: 20, style: .continuous))
        .shadow(color: .black.opacity(0.4), radius: 12, y: 6)
    }

    private var arrivalText: String {
        let arrival = suggestion.journey.arrival
        let shift = arrival.timeIntervalSince(currentArrival)
        let change = abs(shift) >= 60 ? " (\(LigneFormat.delay(shift) ?? ""))" : ""
        return "Autre itinéraire : arrivée à \(LigneFormat.time(arrival))\(change)"
    }
}

/// « Quai à 120 m » avec une flèche qui pointe vers le quai (boussole).
struct QuayFinderRow: View {
    let finder: QuayFinder
    /// Angle affiché, sans saut : de 359° à 1°, la flèche tourne de 2°, pas d'un tour complet.
    @State private var shownBearing: Double?

    var body: some View {
        HStack(spacing: 10) {
            ZStack {
                Circle().fill(finder.isThere ? Theme.live : Theme.text)
                if finder.isThere {
                    Image(systemName: "checkmark")
                        .font(.system(size: 13, weight: .heavy))
                        .foregroundStyle(Theme.background)
                        .transition(.scale.combined(with: .opacity))
                } else if let bearing = finder.relativeBearing {
                    Image(systemName: "location.north.fill")
                        .font(.system(size: 13, weight: .bold))
                        .foregroundStyle(Theme.background)
                        .rotationEffect(.degrees(shownBearing ?? bearing))
                        .onAppear { shownBearing = bearing }
                        .onChange(of: bearing) { _, new in
                            let current = shownBearing ?? new
                            var delta = (new - current).truncatingRemainder(dividingBy: 360)
                            if delta > 180 { delta -= 360 } else if delta < -180 { delta += 360 }
                            withAnimation(.spring(response: 0.5, dampingFraction: 0.75)) { shownBearing = current + delta }
                        }
                } else {
                    Image(systemName: "figure.walk")
                        .font(.system(size: 13, weight: .bold))
                        .foregroundStyle(Theme.background)
                }
            }
            .frame(width: 28, height: 28)
            Text(finder.text)
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(finder.isThere ? Theme.live : Theme.text)
                .monospacedDigit()
                .contentTransition(.numericText())
                .animation(.snappy, value: finder.text)
        }
        .sensoryFeedback(.success, trigger: finder.isThere)
        .accessibilityElement(children: .combine)
    }
}
