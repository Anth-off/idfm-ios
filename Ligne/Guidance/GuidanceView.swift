import LigneCore
import MapKit
import SwiftUI

/// Écran 3 de la maquette : la carte en plein écran, la consigne en haut, le suivi en bas.
struct GuidanceView: View {
    @Environment(AppModel.self) private var model
    let session: GuidanceSession

    @State private var camera: MapCameraPosition = .automatic
    @State private var following = true
    @State private var showTransfer = false
    @State private var showShare = false
    @State private var confirmStop = false

    var body: some View {
        let p = session.progress
        NavigationStack {
            ZStack(alignment: .top) {
                GuidanceMap(journey: session.journey, progress: p, camera: $camera)
                    .safeAreaPadding(.top, 150)
                    .safeAreaPadding(.bottom, 330)
                    .ignoresSafeArea()

                VStack(spacing: 12) {
                    InstructionCard(progress: p, now: session.now, boarding: session.boarding, onClose: { confirmStop = true })
                        .padding(.horizontal, 12)
                        .padding(.top, 8)

                    if let suggestion = session.suggestion {
                        SuggestionBanner(
                            suggestion: suggestion,
                            currentArrival: session.journey.arrival,
                            onAccept: { Task { await session.acceptSuggestion() } },
                            onDismiss: { session.dismissSuggestion() }
                        )
                        .padding(.horizontal, 12)
                        .transition(.move(edge: .top).combined(with: .opacity))
                    } else if let notice = session.notice {
                        TrafficAlert(title: "Info trafic", message: notice)
                            .padding(.horizontal, 12)
                            .transition(.opacity)
                    }

                    Spacer(minLength: 0)

                    HStack(alignment: .bottom) {
                        if p.positionIsEstimated && p.phase == .riding {
                            Label("Sous terre · position estimée en temps réel", systemImage: "tram.fill.tunnel")
                                .font(.system(size: 12, weight: .medium))
                                .foregroundStyle(Theme.textSecondary)
                                .padding(.horizontal, 12)
                                .padding(.vertical, 8)
                                .background(Theme.surface.opacity(0.94), in: Capsule())
                                .transition(.opacity.combined(with: .move(edge: .leading)))
                        }
                        Spacer()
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
                            .accessibilityLabel("Recentrer la carte")
                            .transition(.scale.combined(with: .opacity))
                        }
                    }
                    .padding(.horizontal, 16)
                    .animation(.easeInOut(duration: 0.3), value: following)

                    GuidanceSheet(session: session, onShowTransfer: { showTransfer = true }, onShare: { showShare = true })
                }
            }
            .background(Theme.background)
            .toolbar(.hidden, for: .navigationBar)
            .navigationDestination(isPresented: $showTransfer) {
                TransferView(session: session)
            }
            .animation(.spring(response: 0.45, dampingFraction: 0.85), value: session.suggestion)
        }
        .sheet(isPresented: $showShare) {
            ShareTripSheet(session: session)
                .presentationDetents([.medium, .large])
                .presentationDragIndicator(.visible)
        }
        .onAppear { recenter(animated: false) }
        .onChange(of: p.position) { _, _ in
            if following { recenter(animated: true) }
        }
        .onChange(of: camera) { _, newValue in
            if newValue.positionedByUser { following = false }
        }
        .confirmationDialog("Arrêter le guidage ?", isPresented: $confirmStop, titleVisibility: .visible) {
            Button("Arrêter le guidage", role: .destructive) { model.stopGuidance() }
            Button("Continuer", role: .cancel) {}
        } message: {
            Text("Le suivi sur l'écran verrouillé s'arrêtera aussi.")
        }
        .sensoryFeedback(.impact(weight: .medium), trigger: p.phase)
        // Vibration plus forte quand il ne reste qu'un arrêt.
        .sensoryFeedback(trigger: p.stopsRemaining) { _, new in
            new == 1 ? .warning : .selection
        }
    }

    private func recenter(animated: Bool) {
        guard let position = session.progress.position else { return }
        let target = MapCameraPosition.camera(MapCamera(centerCoordinate: position.cl, distance: 2200))
        if animated {
            withAnimation(.easeInOut(duration: 0.9)) { camera = target }
        } else {
            camera = target
        }
    }
}

/// Carte du haut : la consigne du moment, en très gros.
struct InstructionCard: View {
    let progress: TripProgress
    let now: Date
    var boarding: BoardingInfo?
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
                .accessibilityLabel("Arrêter le guidage")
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
            HStack(spacing: 10) {
                ProgressBar(fraction: stopFraction, color: Color(hex: progress.leg?.line?.colorHex ?? "F2F4F7"))
                if let next = progress.nextStop {
                    (Text("Prochain : ").foregroundStyle(Theme.muted) + Text(LigneFormat.shortName(next.name)).bold())
                        .font(.system(size: 13))
                        .lineLimit(1)
                        .fixedSize()
                }
            }
        case .walking, .transfer:
            if let instruction = progress.currentInstruction {
                Label(instruction, systemImage: "figure.walk")
                    .font(.system(size: 13))
                    .foregroundStyle(Theme.textSecondary)
                    .lineLimit(2)
            } else {
                ProgressBar(fraction: progress.legFraction, color: Theme.text)
            }
        case .waiting:
            if let boarding {
                BoardingLabel(info: boarding)
            }
        default:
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

/// Bandeau « Correspondance ratée · nouvel itinéraire ».
struct SuggestionBanner: View {
    let suggestion: GuidanceSession.Suggestion
    let currentArrival: Date
    let onAccept: () -> Void
    let onDismiss: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .top, spacing: 10) {
                Image(systemName: "arrow.triangle.branch")
                    .font(.system(size: 15, weight: .bold))
                    .foregroundStyle(Theme.warning)
                VStack(alignment: .leading, spacing: 3) {
                    Text(suggestion.reason)
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(Theme.text)
                    Text(detail)
                        .font(.system(size: 13))
                        .foregroundStyle(Theme.textSecondary)
                }
            }
            HStack(spacing: 6) {
                ForEach(Array(suggestion.journey.lines.enumerated()), id: \.offset) { _, line in
                    LineBadge(line: line, size: 22)
                }
                Spacer()
                Button("Ignorer", action: onDismiss)
                    .buttonStyle(ChipButtonStyle(isOn: false))
                Button(action: onAccept) {
                    Text("Suivre")
                        .font(.system(size: 14, weight: .bold))
                        .foregroundStyle(Theme.background)
                        .padding(.horizontal, 16)
                        .frame(minHeight: 36)
                        .background(Theme.text, in: Capsule())
                }
                .buttonStyle(.plain)
            }
        }
        .padding(14)
        .background(Theme.warningBackground.opacity(0.97), in: RoundedRectangle(cornerRadius: 20, style: .continuous))
        .shadow(color: .black.opacity(0.4), radius: 12, y: 6)
    }

    private var detail: String {
        let arrival = suggestion.journey.arrival
        let diff = LigneFormat.minutes(arrival.timeIntervalSince(currentArrival))
        let change = arrival > currentArrival.addingTimeInterval(30) ? " (+\(diff) min)" : ""
        return "Nouvel itinéraire : arrivée à \(LigneFormat.time(arrival))\(change)"
    }
}
