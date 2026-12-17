import LigneCore
import MapKit
import MessageUI
import SwiftUI

/// Écran 3 de la maquette : la carte en plein écran, la consigne en haut, le suivi en bas.
struct GuidanceView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.scenePhase) private var scenePhase
    let session: GuidanceSession

    @State private var camera: MapCameraPosition = .automatic
    @State private var following = true
    /// Change à chaque toucher de « Recentrer ».
    @State private var recenterToken = 0
    /// Dernier geste sur la carte (hors de SwiftUI : le noter ne redessine rien).
    @State private var mapTouch = MapTouchClock()
    @Namespace private var mapScope
    @State private var showTransfer = false
    @State private var showShare = false
    /// « Besoin d'aide ? » : 3117, SMS au 31177 prérempli.
    @State private var showSafety = false
    @State private var celebrate = false
    #if OUTILS || DEBUG
    @State private var showSensorDetails = false
    /// Enregistreur de trajets (version de test) : la fenêtre de départ.
    @State private var showRecordingSetup = false
    #endif
    @State private var showDetail = false
    @State private var suggestionDetail: Journey?
    @State private var reporting: ReportTarget?
    /// Place prise par les panneaux, pour centrer la carte dans ce qui reste visible.
    @State private var topInset: CGFloat = 150
    @State private var bottomInset: CGFloat = 330
    @State private var screenSize: CGSize = .zero
    /// Panneau du bas déplié (mémorisé) : replié par défaut pour laisser voir la carte. Un simple état
    /// (pas @AppStorage, qui ne s'anime pas) : le panneau se déplie et se replie en douceur.
    @State private var sheetExpanded = UserDefaults.standard.bool(forKey: GuidanceView.sheetExpandedKey)
    private static let sheetExpandedKey = "guidance.sheetExpanded"
    /// Les réglages de la carte en relief (onglet Carte) valent aussi pour le guidage.
    @AppStorage("liveMap.relief") private var mapRelief = true
    @AppStorage("liveMap.light") private var mapLight: LiveMapOptions.Light = .automatic
    @AppStorage("liveMap.weather") private var mapShowsWeather = true
    @State private var mapWeather: MapWeather?

    /// La carte en relief de Mapbox, comme l'onglet Carte ; sans jeton (version de développement), Apple Plans.
    private var usesMapbox: Bool { MapboxConfig.isAvailable }

    /// À bord : la carte en 3D, de côté, puis vue du dessus à l'approche de l'arrêt où descendre. À plat avec
    /// « Réduire les effets et animations » (le relief demande plus à l'iPhone), ou le relief coupé dans l'onglet
    /// Carte.
    private func rideView(_ p: TripProgress) -> RideMapPolicy.View? {
        guard !Effects.shared.reduced, !usesMapbox || mapRelief, p.phase == .riding else { return nil }
        return session.rideView
    }

    /// En correspondance (ou en marchant vers la ligne à prendre), pas encore au quai : le quai, que la carte garde à
    /// l'écran avec la position (jusqu'à 800 m). Elle ne suivait que le point bleu : on ne voyait pas où aller.
    private var quayCompanion: Coordinate? {
        guard let finder = quayFinder, !finder.isThere, finder.distance <= 800 else { return nil }
        return session.boardingQuay?.coordinate
    }

    /// Ce que la carte garde au milieu : la position ; à l'approche de l'arrêt où descendre, le milieu entre la rame
    /// et lui, pour voir les deux ; en correspondance, le milieu entre soi et le quai.
    private func followTarget(_ p: TripProgress, ride: RideMapPolicy.View?) -> Coordinate? {
        if ride == nil, let quay = quayCompanion, let position = session.livePosition {
            return RideMapPolicy.midpoint(position, quay)
        }
        guard ride == .approach, let position = session.livePosition,
              let stop = p.leg?.alightingStop?.coordinate else { return session.livePosition }
        return RideMapPolicy.midpoint(position, stop)
    }

    /// La partie de l'écran que la consigne (en haut) et le panneau (en bas) laissent voir.
    private var visibleRect: CGRect {
        guard screenSize.height > 0 else { return .zero }
        let bottom = max(topInset + 80, screenSize.height - bottomInset)
        return CGRect(x: 0, y: topInset, width: screenSize.width, height: bottom - topInset)
    }

    var body: some View {
        let p = session.progress
        let usesGPS = !session.liveIsEstimated && !session.isDemo
        let ride = rideView(p)
        NavigationStack {
            ZStack(alignment: .top) {
                GeometryReader { proxy in
                    Color.clear
                        .onAppear { screenSize = proxy.size }
                        .onChange(of: proxy.size) { _, size in screenSize = size }
                }
                .ignoresSafeArea()

                if usesMapbox {
                    GuidanceMapboxMap(
                        journey: session.journey,
                        livePosition: session.livePosition,
                        isEstimated: session.liveIsEstimated,
                        showsUserLocation: session.gpsCoordinate != nil,
                        // À pied : où l'on regarde (à bord, la rame suffit, et la carte ne se redessine pas à chaque
                        // mouvement de la boussole).
                        heading: p.phase == .riding ? nil : session.heading,
                        quay: session.boardingQuay,
                        platform: session.platformScene,
                        clock: session.clock,
                        vehicle: p.phase == .riding ? p.leg?.line.map { ($0, session.stopState) } : nil,
                        vehiclePath: p.phase == .riding ? (p.leg?.path ?? []) : [],
                        ride: ride,
                        alighting: p.phase == .riding ? p.leg?.alightingStop : nil,
                        follow: MapFollow(target: session.livePosition, companion: quayCompanion, visible: visibleRect, isOn: following, token: recenterToken),
                        options: LiveMapOptions(relief: mapRelief, light: mapLight, weather: mapShowsWeather),
                        weather: mapShowsWeather ? mapWeather : nil,
                        active: scenePhase == .active,
                        onUserGesture: { following = false },
                        onUserMove: { mapTouch.last = Date() }
                    )
                    .overlay(alignment: .top) { MapStatusBarShade() }
                    .ignoresSafeArea()
                } else {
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
                        ride: ride,
                        alighting: p.leg?.alightingStop?.coordinate,
                        rideMode: p.leg?.line?.mode,
                        follow: MapFollow(target: followTarget(p, ride: ride), companion: quayCompanion, visible: visibleRect, isOn: following, token: recenterToken),
                        scope: mapScope,
                        onUserMove: { mapTouch.last = Date() },
                        camera: $camera
                    )
                    .ignoresSafeArea()
                }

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
                    if session.suggestion == nil, let report = session.communityReports.first {
                        CommunityBanner(
                            report: report,
                            onVote: { confirm in Task { await session.voteCommunity(report, confirm: confirm) } },
                            onDismiss: { withAnimation { session.dismissCommunityReport(report) } }
                        )
                        .padding(.horizontal, 12)
                        .transition(.move(edge: .top).combined(with: .opacity))
                    }
                    if session.asksCrowdSharing {
                        CrowdPromptCard(line: p.leg?.line) { share in
                            withAnimation { session.answerCrowdSharing(share) }
                        }
                        .padding(.horizontal, 12)
                        .transition(.move(edge: .top).combined(with: .opacity))
                    }
                    if session.asksCrowding {
                        CrowdingPromptCard { level in
                            withAnimation { session.reportCrowding(level) }
                        }
                        .padding(.horizontal, 12)
                        .transition(.move(edge: .top).combined(with: .opacity))
                    }
                    if session.showsNightBusTip {
                        InfoCard(symbol: "moon.stars", title: String(localized: "Descente à la demande"), text: NightBus.advice) {
                            withAnimation { session.dismissNightBusTip() }
                        }
                        .padding(.horizontal, 12)
                        .transition(.move(edge: .top).combined(with: .opacity))
                    }
                    if let prompt = session.tipPrompt {
                        TipPromptCard(
                            prompt: prompt,
                            onAnswer: { position in withAnimation { session.answerTip(position) } },
                            onDismiss: { withAnimation { session.dismissTipPrompt() } }
                        )
                        .padding(.horizontal, 12)
                        .transition(.move(edge: .top).combined(with: .opacity))
                    }
                    }
                    .background(frameReader { frame in topInset = frame.maxY + 8 })

                    Spacer(minLength: 0)

                    HStack(alignment: .bottom) {
                        positionChip(usesGPS: usesGPS)
                        Spacer()
                        // Visible seulement quand la carte est tournée ; un toucher la remet au nord.
                        if !usesMapbox {
                            MapCompass(scope: mapScope)
                        }
                        #if OUTILS || DEBUG
                        recordButton
                        #endif
                        safetyButton
                        voiceButton
                        if !following {
                            Button {
                                following = true
                                recenterToken &+= 1
                            } label: {
                                Image(systemName: "location.north")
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
                        if screenSize.height > 0 { bottomInset = max(120, screenSize.height - frame.minY + 8) }
                    })

                    #if OUTILS || DEBUG
                    // Enregistreur de trajets (version de test) : les gros boutons des repères, sous la carte.
                    if RideRecorder.shared.isRecording {
                        RecordingPanel(session: session)
                            .padding(.horizontal, 12)
                            .padding(.top, 6)
                            .transition(.move(edge: .bottom).combined(with: .opacity))
                    }
                    #endif

                    GuidanceSheet(session: session, isExpanded: $sheetExpanded,
                                  onShowTransfer: { showTransfer = true }, onShare: { showShare = true },
                                  onShowDetail: { showDetail = true },
                                  onReport: { reporting = session.reportTarget })
                }

                if celebrate {
                    ArrivalCelebration(colors: session.journey.lines.map { Color(hex: $0.colorHex) })
                        .ignoresSafeArea()
                        .allowsHitTesting(false)
                        .transition(.opacity)
                }
            }
            .background(Theme.background)
            // La boussole, hors de la carte, pilote la même carte.
            .mapScope(mapScope)
            .toolbar(.hidden, for: .navigationBar)
            .navigationDestination(isPresented: $showTransfer) {
                TransferView(session: session)
                    .statistiques("correspondance")
            }
            .animation(.spring(response: 0.45, dampingFraction: 0.85), value: session.suggestion)
            .animation(.easeInOut(duration: 0.4), value: session.notice)
            .animation(.easeInOut(duration: 0.4), value: session.communityReports.first?.key)
            .animation(.easeInOut(duration: 0.4), value: session.tipPrompt)
            .sheet(item: $reporting) { target in
                ReportSheet(target: target) { report in session.reportSent(report) }
                    .presentationDetents([.medium, .large])
                    .presentationDragIndicator(.visible)
            }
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
        .sheet(isPresented: $showSafety) {
            let p = session.progress
            SafetySheet(message: SafetyAlert.message(leg: p.phase == .riding ? p.leg : nil, nextStop: p.phase == .riding ? p.nextStop : nil))
                .statistiques("alerte_securite")
                .presentationDetents([.medium, .large])
                .presentationDragIndicator(.visible)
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
        #if OUTILS || DEBUG
        .sheet(isPresented: $showRecordingSetup) {
            RecordingSetupSheet(session: session, signedIn: model.account.isSignedIn)
                .presentationDragIndicator(.visible)
        }
        #endif
        .sheet(item: $suggestionDetail) { journey in
            JourneyDetailView(journey: journey, now: session.now)
                .statistiques("detail_trajet")
                .presentationDragIndicator(.visible)
        }
        // Le suivi de la position (et le recentrage quand les panneaux changent de taille) est fait par
        // la carte elle-même : voir `GuidanceMap.keepCentered`.
        .onChange(of: sheetExpanded) { _, expanded in
            UserDefaults.standard.set(expanded, forKey: Self.sheetExpandedKey)
        }
        .onChange(of: camera) { _, newValue in
            if newValue.positionedByUser { following = false }
        }
        // Le temps qu'il fait (pluie, neige, brume sur la carte), toutes les 10 minutes pendant le guidage.
        .task(id: usesMapbox && mapShowsWeather && scenePhase == .active) {
            guard usesMapbox, mapShowsWeather, scenePhase == .active, !session.isDemo, let client = model.vehicleClient else { return }
            while !Task.isCancelled {
                if let fresh = try? await client.weather() { mapWeather = fresh }
                try? await Task.sleep(nanoseconds: 600_000_000_000)
            }
        }
        // Comme Plans en navigation : après un coup d'œil (glisser, zoomer), la carte reprend seule le suivi
        // 8 s après le dernier geste, sans avoir à toucher « Recentrer ». Le zoom choisi est gardé.
        .task(id: following) {
            guard !following else { return }
            mapTouch.last = Date()
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 1_000_000_000)
                guard !Task.isCancelled, !following else { return }
                if Date().timeIntervalSince(mapTouch.last) >= MapTouchClock.resumeAfter {
                    following = true
                    recenterToken &+= 1
                    return
                }
            }
        }
        .onChange(of: p.phase) { _, phase in
            guard phase == .arrived else { return }
            Statistiques.action("guidage_arrivee")
            withAnimation(.easeOut(duration: 0.3)) { celebrate = true }
            Task {
                try? await Task.sleep(nanoseconds: 3_500_000_000)
                withAnimation(.easeIn(duration: 0.6)) { celebrate = false }
            }
        }
        .haptic(trigger: p.phase, Self.phaseHaptic)
        .haptic(trigger: session.stopState.key, Self.stopHaptic)
        .haptic(trigger: p.stopsRemaining, Self.stopsRemainingHaptic)
    }

    /// Nouvelle étape (marcher, attendre, monter) : vibration moyenne ; arrivée : succès.
    private static func phaseHaptic(_ old: TripProgress.Phase, _ new: TripProgress.Phase) -> Haptic? {
        new == .arrived ? Haptic.success : Haptic.confirm
    }

    /// Petite vibration quand la rame s'arrête à quai, plus douce quand elle repart.
    private static func stopHaptic(_ old: String, _ new: String) -> Haptic? {
        if new.hasPrefix("docked") { return Haptic.page }
        if new.hasPrefix("departing") { return Haptic.soft }
        return nil
    }

    /// Forte quand il ne reste qu'un arrêt (descendre au prochain), légère sinon.
    private static func stopsRemainingHaptic(_ old: Int?, _ new: Int?) -> Haptic? {
        new == 1 ? Haptic.alert : Haptic.tap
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
    /// Alerte sécurité à bord : toujours à portée de pouce pendant le trajet.
    private var safetyButton: some View {
        Button {
            showSafety = true
        } label: {
            Image(systemName: "shield")
                .font(.system(size: 16, weight: .semibold))
                .foregroundStyle(Theme.warning)
                .frame(width: 44, height: 44)
                .background(Theme.surface.opacity(0.94), in: Circle())
        }
        .buttonStyle(PressableStyle())
        .accessibilityLabel("Besoin d'aide : alerte 3117")
    }

    private var voiceButton: some View {
        let voice = model.voice
        return Button {
            voice.isEnabled.toggle()
            if voice.isEnabled { voice.say(String(localized: "Annonces vocales activées.")) }
        } label: {
            Image(systemName: voice.isEnabled ? "speaker.wave.2" : "speaker.slash")
                .font(.system(size: 16, weight: .semibold))
                .foregroundStyle(voice.isEnabled ? Theme.text : Theme.muted)
                .symbolEffect(.variableColor.iterative, isActive: voice.isSpeaking)
                .contentTransition(.symbolEffect(.replace))
                .frame(width: 44, height: 44)
                .background(Theme.surface.opacity(0.94), in: Circle())
        }
        .buttonStyle(PressableStyle())
        .accessibilityLabel(voice.isEnabled ? String(localized: "Couper les annonces vocales") : String(localized: "Activer les annonces vocales"))
    }

    #if OUTILS || DEBUG
    /// Version de test : enregistrer ce trajet (capteurs, GPS, décisions de l'app et repères du voyageur), une fois les
    /// capteurs du guidage démarrés.
    @ViewBuilder
    private var recordButton: some View {
        if !session.isDemo && session.motion.isRunning && !RideRecorder.shared.isRecording {
            Button {
                showRecordingSetup = true
            } label: {
                Image(systemName: "record.circle")
                    .font(.system(size: 18, weight: .semibold))
                    .foregroundStyle(Theme.blocked)
                    .frame(width: 44, height: 44)
                    .background(Theme.surface.opacity(0.94), in: Circle())
            }
            .buttonStyle(PressableStyle())
            .accessibilityIdentifier("diagnostics.recording.start")
            .accessibilityLabel("Enregistrer ce trajet")
            .transition(.scale.combined(with: .opacity))
        }
    }
    #endif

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
            positionChipBody(status)
                .transition(.opacity.combined(with: .move(edge: .leading)))
        }
    }

    #if OUTILS || DEBUG
    /// Outil de debug (version de test) : toucher la pastille affiche le détail du GPS et des capteurs.
    private func positionChipBody(_ status: PositionStatus) -> some View {
        Button {
            withAnimation(.snappy) { showSensorDetails.toggle() }
        } label: {
            positionLabel(status, detail: showSensorDetails ? sensorDetail : nil)
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("diagnostics.sensors.detail")
        .accessibilityHint("Affiche le détail du GPS et des capteurs")
    }
    #else
    private func positionChipBody(_ status: PositionStatus) -> some View {
        positionLabel(status, detail: nil)
    }
    #endif

    private func positionLabel(_ status: PositionStatus, detail: String?) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Label(status.text, systemImage: status.icon)
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(status.color)
                .lineLimit(2)
                .contentTransition(.opacity)
            if let detail {
                Text(detail)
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

    /// Ce qui donne la position, sans jamais dire « sous terre » quand on est à l'air libre :
    /// GPS précis ; GPS imprécis recalé sur la ligne ; sans GPS, capteurs de l'iPhone ou horaires temps réel.
    private func positionStatus(usesGPS: Bool) -> PositionStatus? {
        let p = session.progress
        if !session.hasPreciseLocation {
            return PositionStatus(text: String(localized: "Position approximative : activez « Position exacte » pour Mon Réseau IDF dans Réglages"), icon: "location.slash", color: Theme.warning)
        }
        if session.isDemo {
            if ScreenshotMode.hidesDemoLabels { return nil }
            return PositionStatus(text: String(localized: "Démo · position simulée"), icon: "play.circle", color: Theme.warning)
        }
        let riding = p.phase == .riding
        if usesGPS {
            guard let accuracy = session.gpsAccuracy else { return nil }
            let meters = Int(accuracy.rounded())
            if riding && accuracy > 50 {
                return PositionStatus(text: String(localized: "GPS ± \(meters) m · recalé sur la ligne"), icon: "location", color: Theme.live)
            }
            var text = String(localized: "GPS ± \(meters) m")
            if riding, let speed = session.liveSpeed, speed >= 2 { text += String(localized: " · \(Int((speed * 3.6).rounded())) km/h") }
            return PositionStatus(text: text, icon: "location", color: Theme.live)
        }

        let lost = session.gpsSignalLost
        let mode: TransitMode?
        switch p.phase {
        case .riding: mode = p.leg?.line?.mode
        case .transfer, .waiting: mode = p.nextTransitLeg?.line?.mode
        default: mode = nil
        }
        let underground = lost && Underground.isLikely(mode: mode, at: session.livePosition)
        // Un bon GPS que le suivi n'utilise pas (loin de la ligne : autre rame, tracé faux) : jamais « Sans GPS ».
        if riding, session.hasLiveGPS, let accuracy = session.gpsAccuracy {
            return PositionStatus(text: String(localized: "GPS ± \(Int(accuracy.rounded())) m · loin de la ligne, position d'après les horaires"),
                                  icon: "location", color: Theme.textSecondary)
        }
        guard riding else {
            if underground { return PositionStatus(text: String(localized: "Dans la station · position estimée"), icon: "tram.fill.tunnel", color: Theme.textSecondary) }
            return PositionStatus(text: lost ? String(localized: "Sans GPS · position estimée d'après les horaires") : String(localized: "GPS faible · position estimée d'après les horaires"),
                                  icon: "location.slash", color: Theme.textSecondary)
        }
        let place = underground ? String(localized: "Sous terre") : (lost ? String(localized: "Sans GPS") : String(localized: "GPS imprécis"))
        // Un repère récent (Wi-Fi de la station, portes vues au baromètre, recalage à la main) : on le dit.
        if let fix = session.undergroundFix, Date().timeIntervalSince(fix.at) < 120 {
            return PositionStatus(text: "\(place) · \(fix.text)", icon: underground ? "tram.fill.tunnel" : "dot.radiowaves.left.and.right",
                                  color: Theme.live)
        }
        if session.motion.isRunning && session.motion.isUserActive {
            return PositionStatus(text: String(localized: "\(place) · iPhone manipulé · position estimée"),
                                  icon: underground ? "tram.fill.tunnel" : "location.slash", color: Theme.textSecondary)
        }
        guard session.sensorsActive else {
            return PositionStatus(text: String(localized: "\(place) · position d'après les horaires temps réel"),
                                  icon: underground ? "tram.fill.tunnel" : "location.slash", color: Theme.textSecondary)
        }
        let state: String
        if session.motion.isUserActive {
            state = String(localized: "iPhone manipulé, capteurs en pause")
        } else if case .docked(let stop) = session.stopState {
            state = String(localized: "\((mode ?? .other).dockedLabelInSentence) à \(LigneFormat.shortName(stop.name))")
        } else if session.motion.phase == .stopped {
            state = String(localized: "à l'arrêt")
        } else if let speed = session.liveSpeed, speed >= 2 {
            state = String(localized: "en marche ≈ \(Int((speed * 3.6 / 5).rounded()) * 5) km/h")
        } else {
            state = String(localized: "en marche")
        }
        return PositionStatus(text: String(localized: "\(place) · \(state) · capteurs"), icon: underground ? "tram.fill.tunnel" : "gyroscope", color: Theme.textSecondary)
    }

    #if OUTILS || DEBUG
    /// Diagnostic (toucher la pastille, version de test) : utile pour vérifier les capteurs pendant un trajet.
    private var sensorDetail: String {
        var parts: [String] = []
        if let accuracy = session.gpsAccuracy, !session.gpsSignalLost {
            parts.append(String(localized: "GPS ± \(Int(accuracy.rounded())) m"))
        } else {
            parts.append(String(localized: "GPS perdu"))
        }
        let motion = session.motion
        if motion.isRunning {
            let phase: String
            switch motion.phase {
            case .moving: phase = String(localized: "en marche")
            case .stopped: phase = String(localized: "à l'arrêt")
            case .unknown: phase = String(localized: "en analyse")
            }
            parts.append(String(localized: "poussée \(Self.decimal(motion.push)) / seuil \(Self.decimal(motion.threshold)) m/s² · vibrations \(Self.decimal(motion.level)) · \(phase)"))
            if motion.isWalking() {
                parts.append(String(localized: "vous marchez"))
            } else if motion.isUserActive {
                parts.append(String(localized: "iPhone manipulé : capteurs en pause"))
            }
        } else {
            parts.append(String(localized: "capteurs inactifs"))
        }
        return parts.joined(separator: " · ")
    }

    private static func decimal(_ value: Double) -> String {
        String(format: "%.2f", value).replacingOccurrences(of: ".", with: ",")
    }
    #endif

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
                return String(localized: "\(mode.arrivedLabel) · vérifiez la direction \(direction)")
            }
            return mode.arrivedLabel
        }
        let d = toEdge
        let rounded = d < 100 ? Int((d / 5).rounded() * 5) : Int((d / 10).rounded() * 10)
        return String(localized: "\(label) à \(max(5, rounded)) m")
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
                                .lineLimit(2)
                                .fixedSize(horizontal: false, vertical: true)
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
                        .frame(width: 44, height: 44, alignment: .topTrailing)
                        .contentShape(Rectangle())
                }
                .frame(maxHeight: .infinity, alignment: .top)
                .accessibilityLabel(progress.phase == .arrived ? String(localized: "Terminer le guidage") : String(localized: "Réduire le guidage"))
                .accessibilityHint(progress.phase == .arrived ? "" : String(localized: "Le trajet continue ; une barre en bas de l'écran permet d'y revenir"))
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
                    .phaseAnimator(Effects.shared.reduced ? [1.0] : [1.0, 0.35]) { content, opacity in content.opacity(opacity) } animation: { _ in .easeInOut(duration: 0.8) }
            }
        }
        .shadow(color: .black.opacity(0.45), radius: 20, y: 12)
        .environment(\.colorScheme, .dark)
        .animation(.spring(response: 0.45, dampingFraction: 0.85), value: progress.milestone)
        .animation(.spring(response: 0.45, dampingFraction: 0.85), value: stopState.key)
    }

    /// En marchant vers une ligne (ou avant l'heure de partir), pas encore au quai : où aller, en combien de minutes à
    /// pied, quelle ligne à quelle heure, avec quelle marge.
    private var guide: TransferGuide? {
        TransferGuide.make(progress: progress, distanceToQuay: finder?.toEdge, atQuay: finder?.isThere ?? false,
                           platform: boarding?.platform, now: now)
    }

    /// La phase affichée : arrivé au quai avant la fin prévue de la marche (ou avant l'heure de partir), on attend déjà
    /// la ligne. La carte dit alors dans combien de temps elle passe, pas l'heure où il fallait partir.
    private var displayPhase: TripProgress.Phase {
        guard finder?.isThere == true else { return progress.phase }
        switch progress.phase {
        case .transfer, .walking, .notStarted: return .waiting
        default: return progress.phase
        }
    }

    private var displayedLine: LineInfo? {
        if let guide { return guide.line }
        switch displayPhase {
        case .riding: return progress.leg?.line
        case .waiting, .notStarted: return progress.nextTransitLeg?.line
        default: return nil
        }
    }

    private var caption: String {
        if let guide { return guide.caption }
        switch displayPhase {
        case .notStarted: return String(localized: "Départ dans")
        case .walking: return String(localized: "Marchez jusqu'à")
        case .transfer: return String(localized: "Correspondance vers")
        case .waiting: return String(localized: "Prochain départ depuis")
        case .riding: return String(localized: "Descendez à")
        case .arrived: return String(localized: "Vous êtes arrivé")
        }
    }

    private var headline: String {
        if let guide { return guide.headline }
        return progress.phase == .notStarted && progress.targetName.isEmpty ? String(localized: "votre trajet") : progress.targetName
    }

    @ViewBuilder
    private var bigNumber: some View {
        if progress.phase == .arrived {
            // Arrivé : la mascotte saute de joie avec les confettis (on peut la toucher).
            Mascot(mood: .happy, size: 76)
                .transition(.scale(scale: 0.4).combined(with: .opacity))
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
        if let guide { return (guide.minutes, "min") }
        switch displayPhase {
        case .riding:
            let stops = progress.stopsRemaining ?? 0
            return (stops, stops <= 1 ? String(localized: "arrêt") : String(localized: "arrêts"))
        case .waiting:
            let departure = progress.nextTransitLeg?.departure ?? progress.legEnd
            return (LigneFormat.minutes(departure.timeIntervalSince(now)), "min")
        default:
            return (max(progress.phase == .notStarted ? 0 : 1, LigneFormat.minutes(progress.legEnd.timeIntervalSince(now))), "min")
        }
    }

    @ViewBuilder
    private var footer: some View {
        if let guide {
            // Où aller (flèche et distance) et l'heure du train, avec la marge en y allant à pied.
            VStack(alignment: .leading, spacing: 8) {
                if let finder {
                    QuayFinderRow(finder: finder)
                }
                Label(guide.departure, systemImage: guide.isCountdown ? "figure.walk" : (guide.urgency == .relaxed ? "clock" : "exclamationmark.triangle.fill"))
                    .font(.system(size: 13, weight: guide.urgency == .relaxed ? .regular : .semibold))
                    .foregroundStyle(guide.urgency == .relaxed ? Theme.textSecondary : (guide.urgency == .hurry ? Theme.warning : Theme.blocked))
                    .lineLimit(1)
                    .minimumScaleFactor(0.85)
            }
            .transition(.push(from: .bottom))
        } else {
            phaseFooter
        }
    }

    @ViewBuilder
    private var phaseFooter: some View {
        switch displayPhase {
        case .riding:
            if stopState == .moving {
                HStack(spacing: 10) {
                    ProgressBar(fraction: stopFraction, color: Color(hex: progress.leg?.line?.colorHex ?? "F2F4F7"))
                        .frame(minWidth: 48)
                    if let next = progress.nextStop {
                        (Text("Prochain : ").foregroundStyle(Theme.muted) + Text(LigneFormat.shortName(next.name)).bold())
                            .font(.system(size: 13))
                            .lineLimit(2)
                            .multilineTextAlignment(.trailing)
                            .fixedSize(horizontal: false, vertical: true)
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
                if let boarding, displayPhase == .waiting {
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
    @Environment(\.accessibilityReduceMotion) private var systemReduceMotion
    private var reduceMotion: Bool { systemReduceMotion || Effects.shared.reduced }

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

/// « Voie 2 · direction Saint-Germain-en-Laye · mission ZEMA », « Arrêt C4 · direction Mairie ».
struct BoardingLabel: View {
    let info: BoardingInfo
    var compact = false

    var body: some View {
        HStack(spacing: 8) {
            // Pour un bus, « Arrêt » (et son repère dans une gare routière), plus « Quai ».
            Text(info.platform.map { String(localized: "Voie \($0)") } ?? info.stopLabel)
                .font(.system(size: 12, weight: .heavy))
                .foregroundStyle(Theme.background)
                .padding(.horizontal, 7)
                .padding(.vertical, 3)
                .background(info.platform != nil || info.stopCode != nil ? Theme.live : Theme.text,
                            in: RoundedRectangle(cornerRadius: 6, style: .continuous))
            Text(info.platform != nil ? (info.detail ?? "") : [String(localized: "direction \(info.direction)"), info.mission.map { String(localized: "mission \($0)") }].compactMap { $0 }.joined(separator: " · "))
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
                Image(systemName: suggestion.isInfo ? "checkmark.circle" : suggestion.isBetter ? "hare" : "exclamationmark.triangle")
                    .font(.system(size: 15, weight: .bold))
                    .foregroundStyle(suggestion.isInfo || suggestion.isBetter ? Theme.live : Theme.warning)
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
        .background((suggestion.isInfo || suggestion.isBetter ? Theme.surfaceRaised : Theme.warningBackground).opacity(0.97),
                    in: RoundedRectangle(cornerRadius: 20, style: .continuous))
        .shadow(color: .black.opacity(0.4), radius: 12, y: 6)
    }

    private var arrivalText: String {
        let arrival = suggestion.journey.arrival
        let shift = arrival.timeIntervalSince(currentArrival)
        let change = abs(shift) >= 60 ? " (\(LigneFormat.delay(shift) ?? ""))" : ""
        return String(localized: "Autre itinéraire : arrivée à \(LigneFormat.time(arrival))\(change)")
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
        .haptic(.success, trigger: finder.isThere) { _, there in there }
        .accessibilityElement(children: .combine)
    }
}
