import LigneCore
import SwiftUI

/// Le récapitulatif du trajet, en clair : chaque étape dite en une phrase (« Prenez le RER C
/// direction Musée d'Orsay »), avec l'heure, la gare où monter et descendre, le nombre d'arrêts,
/// la marche et l'attente aux correspondances. Les arrêts de chaque ligne se déplient.
///
/// Pendant le guidage, les étapes faites sont grisées et l'étape en cours ressort ;
/// une fois arrivé, l'en-tête devient le bilan du trajet (heure réelle, retard).
struct JourneyDetailView: View {
    let journey: Journey
    var progress: TripProgress?
    /// Heure d'arrivée annoncée au départ du guidage (pour le retard).
    var plannedArrival: Date?
    var now: Date = Date()
    @Environment(\.dismiss) private var dismiss
    @State private var expanded: Set<String> = []

    private var steps: [RouteStep] { RouteSteps.make(journey) }
    private var isFinished: Bool { progress?.phase == .arrived }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    header
                    VStack(alignment: .leading, spacing: 0) {
                        ForEach(Array(steps.enumerated()), id: \.element.id) { index, step in
                            StepRow(
                                step: step,
                                leg: step.legIndex.map { journey.legs[$0] },
                                status: status(of: step),
                                isLast: index == steps.count - 1,
                                isExpanded: expanded.contains(step.id),
                                now: now,
                                onToggle: { toggle(step.id) }
                            )
                        }
                    }
                    // Finir à vélo : la station Vélib' la plus proche de la dernière gare, si la marche est longue.
                    if !isFinished, let station = lastStation, finalWalk >= 8 * 60 {
                        VelibRow(point: station)
                            .padding(14)
                            .background(Theme.surface, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
                    }
                }
                .padding(.horizontal, 20)
                .padding(.top, 8)
                .padding(.bottom, 32)
            }
            .scrollIndicators(.hidden)
            .background(Theme.background.ignoresSafeArea())
            .navigationTitle(isFinished ? String(localized: "Bilan du trajet") : String(localized: "Détail du trajet"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbarBackground(Theme.background, for: .navigationBar)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("OK") { dismiss() }
                        .fontWeight(.semibold)
                }
            }
        }
        .environment(\.colorScheme, .dark)
    }

    /// Où l'on descend de la dernière ligne.
    private var lastStation: Coordinate? {
        journey.legs.last { $0.kind == .transit }?.alightingStop?.coordinate
    }

    /// La marche après la dernière ligne.
    private var finalWalk: TimeInterval {
        guard let last = journey.legs.lastIndex(where: { $0.kind == .transit }) else { return 0 }
        return journey.legs[(last + 1)...].filter { $0.kind == .walk }.reduce(0) { $0 + $1.duration }
    }

    // MARK: En-tête

    private var header: some View {
        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 4) {
                Text(isFinished ? String(localized: "Arrivé à") : String(localized: "Arrivée prévue à"))
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(Theme.muted)
                HStack(alignment: .firstTextBaseline, spacing: 10) {
                    Text(LigneFormat.time(journey.arrival))
                        .font(Theme.display(44))
                        .monospacedDigit()
                        .foregroundStyle(Theme.text)
                    Text(LigneFormat.shortName(journey.destination?.name ?? "destination"))
                        .font(.system(size: 17, weight: .bold))
                        .foregroundStyle(Theme.text)
                        .lineLimit(2)
                }
                Text("Départ \(LigneFormat.time(journey.departure))\(journey.origin.map { " de \(LigneFormat.shortName($0.name))" } ?? "")")
                    .font(.system(size: 14))
                    .foregroundStyle(Theme.textSecondary)
            }

            if let plannedArrival, let shift = LigneFormat.delay(journey.arrival.timeIntervalSince(plannedArrival)) {
                let late = journey.arrival > plannedArrival
                let gap = String(shift.dropFirst()), planned = LigneFormat.time(plannedArrival)
                Label(late
                      ? String(localized: "Retard de \(gap) sur l'heure annoncée au départ (\(planned))")
                      : String(localized: "Avance de \(gap) sur l'heure annoncée au départ (\(planned))"),
                      systemImage: late ? "clock.badge.exclamationmark" : "hare")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(late ? Theme.warning : Theme.live)
            }

            SegmentBar(journey: journey)

            Grid(alignment: .leading, horizontalSpacing: 16, verticalSpacing: 10) {
                GridRow {
                    fact(String(localized: "Durée"), LigneFormat.duration(journey.duration))
                    fact(String(localized: "Changements"), journey.transitLegs.count <= 1 ? String(localized: "Direct") : "\(journey.transitLegs.count - 1)")
                }
                GridRow {
                    fact(String(localized: "À pied"), "\(LigneFormat.duration(walkingTime)) · \(LigneFormat.distance(journey.walkingDistance))")
                    fact(String(localized: "Attente"), journey.waitingDuration >= 60 ? LigneFormat.duration(journey.waitingDuration) : String(localized: "Aucune"))
                }
                GridRow {
                    fact(String(localized: "En transport"), "\(LigneFormat.duration(transitTime)) · \(LigneFormat.distance(journey.transitDistance))")
                    fact(journey.fareCents == nil ? String(localized: "Horaires") : String(localized: "Tarif"),
                         journey.fareCents.map(LigneFormat.fare(cents:)) ?? (journey.legs.contains(where: \.isRealtime) ? String(localized: "Temps réel") : String(localized: "Prévus")))
                }
            }
        }
        .padding(18)
        .background(Theme.surface, in: RoundedRectangle(cornerRadius: 24, style: .continuous))
    }

    private func fact(_ title: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title)
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(Theme.muted)
            Text(value)
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(Theme.text)
                .monospacedDigit()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var walkingTime: TimeInterval {
        journey.legs.filter { $0.kind == .walk || $0.kind == .transfer }.reduce(0) { $0 + $1.duration }
    }

    private var transitTime: TimeInterval {
        journey.transitLegs.reduce(0) { $0 + $1.duration }
    }

    // MARK: Étapes

    private func status(of step: RouteStep) -> LegStatus {
        guard let progress else { return .upcoming }
        if progress.phase == .arrived { return .done }
        if step.kind == .arrive { return .upcoming }
        // Une étape est finie quand l'heure de la suivante est passée.
        let index = steps.firstIndex(of: step) ?? 0
        let next = index + 1 < steps.count ? steps[index + 1].time : journey.arrival
        if progress.phase == .notStarted { return .upcoming }
        if next <= now { return .done }
        return step.time <= now ? .current : .upcoming
    }

    private func toggle(_ id: String) {
        withAnimation(.spring(response: 0.35, dampingFraction: 0.85)) {
            if expanded.contains(id) { expanded.remove(id) } else { expanded.insert(id) }
        }
    }
}

/// Une étape : l'heure à gauche, le fil du trajet (couleur de la ligne, pointillés à pied), la phrase.
private struct StepRow: View {
    let step: RouteStep
    let leg: Leg?
    let status: LegStatus
    let isLast: Bool
    let isExpanded: Bool
    let now: Date
    let onToggle: () -> Void

    private var color: Color {
        step.line.map { Color(hex: $0.colorHex) } ?? Theme.walk
    }

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            VStack(alignment: .trailing, spacing: 1) {
                Text(LigneFormat.time(step.time))
                    .font(.system(size: 15, weight: .bold))
                    .monospacedDigit()
                    .foregroundStyle(Theme.text)
                if let planned = step.plannedTime {
                    Text(LigneFormat.time(planned))
                        .font(.system(size: 11))
                        .strikethrough()
                        .monospacedDigit()
                        .foregroundStyle(Theme.muted)
                }
            }
            .frame(width: 46, alignment: .trailing)
            .padding(.top, 2)

            rail
                .frame(width: 24)

            VStack(alignment: .leading, spacing: 6) {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text(step.title)
                        .font(.system(size: 16, weight: .bold))
                        .foregroundStyle(Theme.text)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 0)
                    statusBadge
                }
                if step.kind == .ride, let line = step.line {
                    HStack(spacing: 8) {
                        LineBadge(line: line, size: 24)
                        Text(line.displayName)
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(Theme.textSecondary)
                        if let crowding = leg?.crowding {
                            CrowdBadge(level: crowding, compact: true)
                        }
                        if leg?.observedAt != nil {
                            // Heures corrigées d'après le GPS d'un voyageur à bord de ce véhicule.
                            Label("Position réelle", systemImage: "dot.radiowaves.left.and.right")
                                .font(.system(size: 11, weight: .semibold))
                                .foregroundStyle(Theme.live)
                        } else if leg?.isRealtime == true {
                            HStack(spacing: 4) {
                                LiveDot(size: 6)
                                Text("Temps réel")
                            }
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(Theme.live)
                        }
                    }
                }
                ForEach(step.details, id: \.self) { line in
                    Text(line)
                        .font(.system(size: 14))
                        .foregroundStyle(Theme.textSecondary)
                        .monospacedDigit()
                        .fixedSize(horizontal: false, vertical: true)
                }
                if let leg, step.kind == .ride, !leg.intermediateStops.isEmpty {
                    disclosure(isExpanded
                               ? String(localized: "Masquer les \(leg.intermediateStops.count) arrêts intermédiaires")
                               : String(localized: "Voir les \(leg.intermediateStops.count) arrêts intermédiaires"))
                    if isExpanded { stopList(leg) }
                } else if let leg, step.kind != .ride, !leg.instructions.isEmpty {
                    disclosure(isExpanded ? String(localized: "Masquer le chemin à pied") : String(localized: "Voir le chemin à pied"))
                    if isExpanded { instructions(leg) }
                }
            }
            .padding(.bottom, isLast ? 0 : 22)
        }
        .opacity(status == .done ? 0.5 : 1)
        .fixedSize(horizontal: false, vertical: true)
        .accessibilityElement(children: .combine)
    }

    /// Le fil vertical : un rond au début de l'étape, puis le trait jusqu'à l'étape suivante.
    private var rail: some View {
        VStack(spacing: 0) {
            ZStack {
                Circle()
                    .fill(step.kind == .ride || step.kind == .arrive ? Theme.text : Theme.surface)
                    .frame(width: 16, height: 16)
                    .overlay(Circle().strokeBorder(step.kind == .arrive ? Theme.text : color, lineWidth: 4))
                if step.kind == .walk || step.kind == .change {
                    Image(systemName: step.kind == .walk ? "figure.walk" : "arrow.triangle.swap")
                        .font(.system(size: 9, weight: .heavy))
                        .foregroundStyle(Theme.text)
                }
                if status == .current {
                    Circle()
                        .stroke(color, lineWidth: 2)
                        .frame(width: 26, height: 26)
                        .phaseAnimator(Effects.shared.reduced ? [1.0] : [1.0, 1.35]) { content, scale in
                            content.scaleEffect(scale).opacity(2 - scale)
                        } animation: { _ in .easeInOut(duration: 1.0) }
                }
            }
            .frame(height: 22)
            if !isLast {
                if step.kind == .ride {
                    Capsule().fill(color).frame(width: 5)
                } else {
                    DashedLine()
                        .rotation(.degrees(90))
                        .stroke(Theme.walk, style: StrokeStyle(lineWidth: 3, lineCap: .round, dash: [1, 6]))
                        .frame(width: 5)
                }
            }
        }
        .frame(maxHeight: .infinity, alignment: .top)
    }

    @ViewBuilder
    private var statusBadge: some View {
        switch status {
        case .current:
            Text("En cours")
                .font(.system(size: 11, weight: .bold))
                .foregroundStyle(Theme.background)
                .padding(.horizontal, 7)
                .padding(.vertical, 3)
                .background(Theme.live, in: Capsule())
        case .done:
            Image(systemName: "checkmark.circle")
                .font(.system(size: 15))
                .foregroundStyle(Theme.live)
        case .upcoming:
            EmptyView()
        }
    }

    private func disclosure(_ title: String) -> some View {
        Button(action: onToggle) {
            HStack(spacing: 4) {
                Text(title)
                Image(systemName: "chevron.down")
                    .rotationEffect(.degrees(isExpanded ? 180 : 0))
            }
            .font(.system(size: 13, weight: .semibold))
            .foregroundStyle(Theme.text)
            .padding(.vertical, 4)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    /// Tous les arrêts de la ligne, avec l'heure ; ceux déjà passés sont grisés.
    private func stopList(_ leg: Leg) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(Array(leg.stops.enumerated()), id: \.offset) { index, stop in
                let passed = stop.departure <= now && status != .upcoming
                let isEnd = index == 0 || index == leg.stops.count - 1
                HStack(spacing: 10) {
                    Circle()
                        .fill(isEnd ? Theme.text : Theme.surface)
                        .frame(width: 9, height: 9)
                        .overlay(Circle().strokeBorder(color, lineWidth: 2))
                    Text(LigneFormat.shortName(stop.name))
                        .font(.system(size: 14, weight: isEnd ? .semibold : .regular))
                        .foregroundStyle(isEnd ? Theme.text : Theme.textSecondary)
                        .lineLimit(1)
                    Spacer(minLength: 6)
                    if let delay = LigneFormat.delay(stop.arrivalDelay) {
                        Text(delay)
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(stop.arrivalDelay > 0 ? Theme.warning : Theme.live)
                    }
                    Text(LigneFormat.time(index == 0 ? stop.departure : stop.arrival))
                        .font(.system(size: 13))
                        .monospacedDigit()
                        .foregroundStyle(Theme.muted)
                }
                .frame(height: 30)
                .opacity(passed ? 0.45 : 1)
            }
        }
        .padding(.leading, 2)
        .transition(.opacity.combined(with: .move(edge: .top)))
    }

    private func instructions(_ leg: Leg) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            ForEach(Array(leg.instructions.enumerated()), id: \.offset) { _, instruction in
                Label(instruction, systemImage: "arrow.turn.up.right")
                    .font(.system(size: 13))
                    .foregroundStyle(Theme.textSecondary)
            }
        }
        .transition(.opacity.combined(with: .move(edge: .top)))
    }
}

/// Le récapitulatif ouvert pendant le guidage : il suit le trajet en direct.
struct GuidanceJourneyDetail: View {
    let session: GuidanceSession

    var body: some View {
        JourneyDetailView(journey: session.journey, progress: session.progress,
                          plannedArrival: session.plannedArrival, now: session.now)
    }
}
