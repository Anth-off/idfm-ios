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
                    InstructionCard(progress: p, now: session.now, onClose: { confirmStop = true })
                        .padding(.horizontal, 12)
                        .padding(.top, 8)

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

                    GuidanceSheet(session: session, onShowTransfer: { showTransfer = true })
                }
            }
            .background(Theme.background)
            .toolbar(.hidden, for: .navigationBar)
            .navigationDestination(isPresented: $showTransfer) {
                TransferView(session: session)
            }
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
        .sensoryFeedback(.selection, trigger: p.stopsRemaining)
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
    let onClose: () -> Void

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
