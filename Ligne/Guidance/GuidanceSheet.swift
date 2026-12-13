import LigneCore
import SwiftUI

/// Panneau du bas : heure d'arrivée, progression du trajet, prochains arrêts et étape suivante.
struct GuidanceSheet: View {
    let session: GuidanceSession
    /// Le trajet en retard dont on demande le justificatif (à l'arrivée).
    @State private var certificate: TripRecord?
    /// Replié : seulement l'heure d'arrivée et le lien vers le détail, pour laisser voir la carte.
    @Binding var isExpanded: Bool
    let onShowTransfer: () -> Void
    let onShare: () -> Void
    var onShowDetail: () -> Void = {}
    var onReport: () -> Void = {}

    var body: some View {
        let p = session.progress
        VStack(alignment: .leading, spacing: 16) {
            ZStack {
                Button {
                    withAnimation(.spring(response: 0.4, dampingFraction: 0.85)) { isExpanded.toggle() }
                } label: {
                    Capsule()
                        .fill(Color(hex: "3A4150"))
                        .frame(width: 38, height: 5)
                        .frame(width: 70, height: 32)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(isExpanded ? String(localized: "Réduire le panneau") : String(localized: "Afficher les prochains arrêts"))
                HStack {
                    if !session.isDemo && session.progress.phase != .arrived {
                        Button {
                            Task { await session.replan(reason: String(localized: "Itinéraire recalculé depuis votre position"), force: true) }
                        } label: {
                            Label(session.isReplanning ? String(localized: "Calcul…") : String(localized: "Recalculer"), systemImage: "arrow.triangle.2.circlepath")
                                .font(.system(size: 13, weight: .semibold))
                                .foregroundStyle(Theme.text)
                                .symbolEffect(.pulse, isActive: session.isReplanning)
                                .padding(.horizontal, 12)
                                .frame(minHeight: 32)
                                .background(Theme.surfaceRaised, in: Capsule())
                        }
                        .buttonStyle(PressableStyle())
                        .disabled(session.isReplanning)
                        .accessibilityHint("Cherche un nouvel itinéraire depuis votre position, par exemple si vous avez raté votre train")
                        if session.reportTarget != nil {
                            Button(action: onReport) {
                                Label("Signaler", systemImage: "exclamationmark.bubble")
                                    .font(.system(size: 13, weight: .semibold))
                                    .foregroundStyle(Theme.text)
                                    .padding(.horizontal, 12)
                                    .frame(minHeight: 32)
                                    .background(Theme.surfaceRaised, in: Capsule())
                            }
                            .buttonStyle(PressableStyle())
                            .accessibilityHint("Prévenir les autres voyageurs d'un retard, d'un train supprimé ou d'un trafic interrompu")
                        }
                    }
                    Spacer()
                    Button(action: onShare) {
                        Label(session.share == nil ? String(localized: "Partager") : String(localized: "En direct"), systemImage: session.share == nil ? "square.and.arrow.up" : "dot.radiowaves.left.and.right")
                            .symbolEffect(.variableColor.iterative, isActive: session.share != nil)
                            .contentTransition(.symbolEffect(.replace))
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(session.share == nil ? Theme.text : Theme.live)
                            .padding(.horizontal, 12)
                            .frame(minHeight: 32)
                            .background(Theme.surfaceRaised, in: Capsule())
                    }
                    .buttonStyle(.plain)
                    .accessibilityHint("Envoyer le trajet par SMS ou par un lien à suivre en direct")
                }
            }
            .frame(maxWidth: .infinity)

            header(p)

            if isExpanded {
                Group {
                    JourneyProgressBar(journey: session.journey, now: session.now)
                    content(p)
                    confirmationRow(p)
                    if let next = nextRow(p) {
                        Button(action: onShowTransfer) { next }
                            .buttonStyle(.plain)
                    }
                }
                .transition(.opacity.combined(with: .move(edge: .bottom)))
            } else if p.phase != .riding && session.canConfirmBoarding {
                // Replié, on garde le bouton utile quand on attend la prochaine ligne.
                confirmationRow(p)
            } else if p.phase == .riding && session.canDenyBoarding {
                // Cru à bord au début du trajet : « Je ne suis pas dans le bus » reste à portée de doigt, replié aussi.
                confirmationRow(p)
            } else if p.phase == .riding && session.canCorrectStation {
                // Sous terre, replié aussi : recaler la rame doit rester à portée de doigt.
                stationMenu
            }
        }
        .contentShape(Rectangle())
        // Glisser vers le haut pour déplier, vers le bas pour replier.
        .gesture(
            DragGesture(minimumDistance: 14)
                .onEnded { value in
                    let dy = value.translation.height
                    guard abs(dy) > 30 else { return }
                    withAnimation(.spring(response: 0.4, dampingFraction: 0.85)) { isExpanded = dy < 0 }
                }
        )
        .padding(.horizontal, 20)
        .padding(.top, 10)
        .padding(.bottom, 8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            UnevenRoundedRectangle(topLeadingRadius: 30, topTrailingRadius: 30, style: .continuous)
                .fill(Theme.surface)
                .shadow(color: .black.opacity(0.4), radius: 20, y: -6)
                .ignoresSafeArea(edges: .bottom)
        )
        .animation(.spring(response: 0.5, dampingFraction: 0.86), value: p.milestone)
    }

    private func header(_ p: TripProgress) -> some View {
        HStack(alignment: .bottom) {
            VStack(alignment: .leading, spacing: 2) {
                Text(LigneFormat.time(p.arrival))
                    .font(Theme.display(isExpanded ? 44 : 34))
                    .monospacedDigit()
                    .foregroundStyle(session.delay >= 90 ? Theme.warning : Theme.text)
                    .contentTransition(.numericText())
                    .animation(.snappy, value: p.arrival)
                Text("Arrivée · \(LigneFormat.shortName(session.journey.destination?.name ?? "destination"))")
                    .font(.system(size: 13))
                    .foregroundStyle(Theme.muted)
                    .lineLimit(1)
                Button(action: onShowDetail) {
                    HStack(spacing: 4) {
                        Image(systemName: "list.bullet.rectangle")
                        Text(p.phase == .arrived ? String(localized: "Bilan du trajet") : String(localized: "Détail du trajet"))
                        Image(systemName: "chevron.right")
                            .font(.system(size: 10, weight: .bold))
                    }
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(Theme.text)
                    .padding(.top, 4)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityHint("Toutes les étapes du trajet, les arrêts et les horaires")
            }
            Spacer()
            VStack(alignment: .trailing, spacing: 6) {
                Text(p.phase == .arrived ? String(localized: "Terminé") : LigneFormat.duration(p.remaining))
                    .font(.system(size: 20, weight: .bold))
                    .monospacedDigit()
                    .contentTransition(.numericText(countsDown: true))
                    .foregroundStyle(Theme.text)
                freshness
            }
        }
    }

    @ViewBuilder
    private var freshness: some View {
        if session.delay >= 90 {
            Label("+\(LigneFormat.minutes(session.delay)) min", systemImage: "clock.badge.exclamationmark")
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(Theme.warning)
        } else if session.isDemo {
            if !ScreenshotMode.hidesDemoLabels {
                HStack(spacing: 6) {
                    DemoBadge()
                    Text("×\(Int(GuidanceSession.demoSpeed))")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(Theme.warning)
                }
            }
        } else if session.departures.contains(where: { $0.observedAt != nil }) {
            // Le véhicule attendu est recalé sur le GPS d'un voyageur à bord.
            Label("Position réelle", systemImage: "dot.radiowaves.left.and.right")
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(Theme.live)
        } else if session.journey.legs.contains(where: \.isRealtime) {
            HStack(spacing: 6) {
                LiveDot(size: 7)
                Text("Temps réel")
            }
            .font(.system(size: 12, weight: .semibold))
            .foregroundStyle(Theme.live)
        } else {
            Text("Horaires prévus")
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(Theme.muted)
        }
    }

    @ViewBuilder
    private func content(_ p: TripProgress) -> some View {
        switch p.phase {
        case .riding:
            VStack(alignment: .leading, spacing: 10) {
                StopTimeline(stops: Array(p.upcomingStops.prefix(3)), alighting: p.leg?.alightingStop, now: session.now, color: Color(hex: p.leg?.line?.colorHex ?? "F2F4F7"))
                if let advice = session.exitAdvice {
                    Label("À la descente : \(advice.exit.label(String(localized: "sortie")))", systemImage: "door.right.hand.open")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(Theme.textSecondary)
                }
                stationMenu
            }
        case .walking, .transfer, .waiting, .notStarted:
            if let leg = p.nextTransitLeg, let line = leg.line {
                HStack(spacing: 12) {
                    LineBadge(line: line, size: 34)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("\(line.displayName) · dir. \(line.shortDirection)")
                            .font(.system(size: 15, weight: .semibold))
                            .foregroundStyle(Theme.text)
                            .lineLimit(1)
                        Text("Départ de \(LigneFormat.shortName(leg.boardingStop?.name ?? "")) à \(LigneFormat.time(leg.departure))")
                            .font(.system(size: 13))
                            .foregroundStyle(Theme.muted)
                        if let boarding = session.boarding {
                            BoardingLabel(info: boarding, compact: true)
                                .padding(.top, 2)
                        }
                        if let tip = session.boardingTip {
                            BoardingTipLabel(tip: tip)
                                .padding(.top, 2)
                        } else if let advice = session.exitAdvice, let position = advice.position, position != .partout {
                            // Sans avis des voyageurs : d'après la position de la sortie le long du quai.
                            Label("\(position.advice) pour la \(advice.exit.label(String(localized: "sortie")))", systemImage: position.symbol)
                                .font(.system(size: 13, weight: .semibold))
                                .foregroundStyle(Theme.live)
                                .padding(.top, 2)
                        }
                    }
                }
            }
        case .arrived:
            VStack(alignment: .leading, spacing: 10) {
                Text("Bonne journée ! Le suivi s'arrête tout seul dans quelques minutes.")
                    .font(.system(size: 14))
                    .foregroundStyle(Theme.textSecondary)
                if let trip = session.delayedTrip {
                    Button {
                        certificate = trip
                    } label: {
                        Label("\(Int(((trip.arrivalDelay ?? 0) / 60).rounded())) min de retard : justificatif", systemImage: "doc.badge.clock")
                    }
                    .buttonStyle(ChipButtonStyle())
                }
            }
            .sheet(item: $certificate) { trip in
                DelayCertificateSheet(trip: trip).statistiques("justificatif")
                    .presentationDetents([.medium, .large])
                    .presentationDragIndicator(.visible)
            }
        }
    }

    /// Sous terre, quand l'estimation se trompe : « Je suis à… » et la liste des stations ; un toucher
    /// recale la rame sur celle où l'on est.
    @ViewBuilder
    private var stationMenu: some View {
        if session.canCorrectStation {
            Menu {
                Section("La rame est à…") {
                    ForEach(session.stationChoices, id: \.index) { choice in
                        Button(LigneFormat.shortName(choice.stop.name)) {
                            session.confirmStation(stopIndex: choice.index)
                        }
                    }
                }
            } label: {
                HStack(spacing: 8) {
                    Image(systemName: "hand.tap")
                    Text("Pas à la bonne station ? Je suis à…")
                        .lineLimit(1)
                    Spacer(minLength: 0)
                    Image(systemName: "chevron.up.chevron.down")
                        .font(.system(size: 11, weight: .bold))
                }
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(Theme.textSecondary)
                .padding(.horizontal, 12)
                .frame(minHeight: 38)
                .background(Theme.surfaceRaised, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            }
            .accessibilityHint("Recale le trajet sur la station où vous êtes")
        }
    }

    /// Secours quand la détection (GPS, capteurs, temps réel) se trompe : un geste pour recaler le trajet.
    @ViewBuilder
    private func confirmationRow(_ p: TripProgress) -> some View {
        let boardingLine = session.canConfirmBoarding ? session.upcomingTransit?.line : nil
        let deniedLine = session.canDenyBoarding ? p.leg?.line : nil
        if session.canConfirmAlighting || boardingLine != nil || deniedLine != nil {
            HStack(spacing: 8) {
                if let line = deniedLine {
                    Button {
                        session.confirmNotBoarded()
                    } label: {
                        HStack(spacing: 6) {
                            Image(systemName: "figure.stand")
                            Text("Je ne suis pas dans le \(line.displayName)")
                                .lineLimit(1)
                        }
                    }
                    .buttonStyle(ChipButtonStyle())
                    .accessibilityHint("Le trajet vous attend à l'arrêt de montée")
                }
                if session.canConfirmAlighting {
                    Button {
                        session.confirmAlighted()
                    } label: {
                        Label("Je suis descendu", systemImage: "figure.walk.departure")
                    }
                    .buttonStyle(ChipButtonStyle())
                }
                if let line = boardingLine {
                    Button {
                        session.confirmBoarded()
                    } label: {
                        HStack(spacing: 6) {
                            LineBadge(line: line, size: 18)
                            Text(p.phase == .riding ? String(localized: "Déjà dans le \(line.displayName)") : String(localized: "Je suis dans le \(line.displayName)"))
                                .lineLimit(1)
                        }
                    }
                    .buttonStyle(ChipButtonStyle())
                }
                Spacer(minLength: 0)
            }
            .font(.system(size: 13, weight: .semibold))
            .accessibilityElement(children: .contain)
        }
    }

    private func nextRow(_ p: TripProgress) -> AnyView? {
        guard p.phase != .arrived, let target = session.upcomingTransit, let line = target.line else { return nil }
        let walk = session.connectionLeg.map { LigneFormat.duration($0.duration) }
        // Où aller, pas le nom de la gare : souvent celui de l'arrêt où l'on vient de descendre.
        let title = walk.map { minutes in
            line.mode.sharesTheRoad
                ? String(localized: "\(minutes) à pied jusqu'à l'arrêt du \(line.displayName)")
                : String(localized: "\(minutes) à pied jusqu'au quai du \(line.displayName)")
        } ?? String(localized: "\(line.displayName) à \(LigneFormat.shortName(target.boardingStop?.name ?? ""))")
        return AnyView(
            HStack(spacing: 12) {
                Image(systemName: "figure.walk")
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(Theme.text)
                    .frame(width: 34, height: 34)
                    .background(Theme.track, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                VStack(alignment: .leading, spacing: 2) {
                    Text(p.phase == .riding ? "Ensuite" : "Correspondance")
                        .font(.system(size: 12))
                        .foregroundStyle(Theme.muted)
                    Text(title)
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(Theme.text)
                        .lineLimit(1)
                }
                Spacer(minLength: 0)
                LineBadge(line: line, size: 26)
                Image(systemName: "chevron.right")
                    .font(.system(size: 13, weight: .bold))
                    .foregroundStyle(Theme.faint)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 12)
            .background(Theme.surfaceRaised, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
            .contentShape(Rectangle())
            .accessibilityHint("Affiche le détail de la correspondance et les prochains passages")
        )
    }
}

/// Liste verticale des prochains arrêts, avec le trait de la ligne.
struct StopTimeline: View {
    let stops: [StopTime]
    let alighting: StopTime?
    let now: Date
    let color: Color

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(Array(stops.enumerated()), id: \.element.id) { index, stop in
                let isAlighting = stop.id == alighting?.id
                HStack(spacing: 14) {
                    marker(isFirst: index == 0, isAlighting: isAlighting)
                    Text(LigneFormat.shortName(stop.name))
                        .font(.system(size: 15, weight: index == 0 || isAlighting ? .bold : .regular))
                        .foregroundStyle(index == 0 || isAlighting ? Theme.text : Theme.textSecondary)
                        .lineLimit(1)
                    Spacer(minLength: 8)
                    if isAlighting {
                        Text("Descendre · \(LigneFormat.countdown(to: stop.arrival, from: now))")
                            .font(.system(size: 12, weight: .bold))
                            .foregroundStyle(Color(hex: "0E1116"))
                            .padding(.horizontal, 8)
                            .padding(.vertical, 3)
                            .background(color, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                    } else {
                        Text(LigneFormat.countdown(to: stop.arrival, from: now))
                            .font(.system(size: 13, weight: index == 0 ? .semibold : .regular))
                            .foregroundStyle(index == 0 ? Theme.live : Theme.muted)
                    }
                }
                .monospacedDigit()
                .frame(height: 36)
                .transition(.asymmetric(insertion: .move(edge: .bottom).combined(with: .opacity), removal: .move(edge: .top).combined(with: .opacity)))
            }
        }
        .background(alignment: .leading) {
            Capsule()
                .fill(color)
                .frame(width: 4)
                .padding(.vertical, 12)
                .padding(.leading, 8)
        }
    }

    @ViewBuilder
    private func marker(isFirst: Bool, isAlighting: Bool) -> some View {
        if isFirst || isAlighting {
            Circle()
                .fill(isAlighting ? Theme.text : Theme.surface)
                .frame(width: 20, height: 20)
                .overlay(Circle().strokeBorder(color, lineWidth: 4))
        } else {
            Circle()
                .fill(Theme.surface)
                .frame(width: 10, height: 10)
                .overlay(Circle().strokeBorder(color, lineWidth: 2))
                .frame(width: 20, height: 20)
        }
    }
}

/// Barre du trajet entier : chaque section à sa couleur, remplie au fil du temps.
struct JourneyProgressBar: View {
    let journey: Journey
    let now: Date

    var body: some View {
        let legs = journey.meaningfulLegs.filter { $0.kind != .wait }
        let total = max(1, legs.reduce(0) { $0 + $1.duration })
        GeometryReader { proxy in
            let usable = proxy.size.width - 3 * CGFloat(max(0, legs.count - 1))
            HStack(spacing: 3) {
                ForEach(legs) { leg in
                    let color = leg.line.map { Color(hex: $0.colorHex) } ?? Theme.walk
                    let filled = min(1, max(0, now.timeIntervalSince(leg.departure) / max(1, leg.duration)))
                    ZStack(alignment: .leading) {
                        Capsule().fill(color.opacity(0.25))
                        Capsule().fill(color).frame(width: max(0, usable * CGFloat(leg.duration / total) * CGFloat(filled)))
                    }
                    .frame(width: max(6, usable * CGFloat(leg.duration / total)))
                }
            }
        }
        .frame(height: 6)
        .animation(.easeInOut(duration: 0.8), value: now)
        .accessibilityElement()
        .accessibilityLabel("Progression du trajet")
    }
}
