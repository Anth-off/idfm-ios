import LigneCore
import SwiftUI

/// Écran 4 de la maquette : la correspondance à pied et les prochains passages en direct.
struct TransferView: View {
    let session: GuidanceSession
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        let target = session.upcomingTransit
        let connection = session.connectionLeg
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                header(target: target, connection: connection)

                if let connection {
                    steps(connection, target: target)
                }

                if let target, let line = target.line {
                    departuresBoard(line: line, target: target)
                } else {
                    Text("Plus de correspondance : la prochaine étape est votre destination.")
                        .font(.system(size: 15))
                        .foregroundStyle(Theme.textSecondary)
                }
            }
            .padding(.horizontal, 20)
            .padding(.top, 8)
            .padding(.bottom, 120)
        }
        .scrollIndicators(.hidden)
        .background(Theme.background.ignoresSafeArea())
        .safeAreaInset(edge: .bottom) { bottomBar }
        .toolbar(.hidden, for: .navigationBar)
        .task(id: session.progress.legIndex) {
            await session.refreshDeparturesIfNeeded(force: true)
        }
        .refreshable {
            await session.refreshDeparturesIfNeeded(force: true)
        }
    }

    // MARK: Sections

    private func header(target: Leg?, connection: Leg?) -> some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 12) {
                Button { dismiss() } label: {
                    Image(systemName: "chevron.left")
                        .font(.system(size: 17, weight: .semibold))
                        .foregroundStyle(Theme.text)
                        .frame(width: 44, height: 44)
                        .background(Theme.surface, in: Circle())
                }
                .accessibilityLabel("Retour au guidage")
                JourneyProgressBar(journey: session.journey, now: session.now)
                Text(LigneFormat.time(session.now))
                    .font(.system(size: 13))
                    .monospacedDigit()
                    .foregroundStyle(Theme.muted)
            }

            VStack(alignment: .leading, spacing: 8) {
                Text("Correspondance").eyebrowStyle()
                if let line = target?.line, let stop = target?.boardingStop {
                    Text("Vers le \(line.displayName) à \(LigneFormat.shortName(stop.name))")
                        .font(Theme.display(40))
                        .foregroundStyle(Theme.text)
                        .fixedSize(horizontal: false, vertical: true)
                } else {
                    Text("Dernière étape")
                        .font(Theme.display(40))
                        .foregroundStyle(Theme.text)
                }
                if let connection, let from = connection.from, let line = target?.line {
                    HStack(spacing: 10) {
                        if let previous = previousLine(before: connection) {
                            LineBadge(line: previous, size: 22)
                        }
                        Text(LigneFormat.shortName(from.name))
                        WalkingDots()
                        Text(LigneFormat.shortName(connection.to?.name ?? ""))
                        LineBadge(line: line, size: 22)
                    }
                    .font(.system(size: 14))
                    .foregroundStyle(Theme.textSecondary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
                }
            }
        }
    }

    private func steps(_ connection: Leg, target: Leg?) -> some View {
        let items = stepTexts(connection, target: target)
        let current = min(items.count - 1, Int(walkFraction(connection) * Double(items.count)))
        return VStack(alignment: .leading, spacing: 2) {
            ForEach(Array(items.enumerated()), id: \.offset) { index, text in
                HStack(spacing: 14) {
                    ZStack {
                        Circle().fill(index == current ? Theme.text : Theme.chip)
                        if index < current {
                            Image(systemName: "checkmark")
                                .font(.system(size: 11, weight: .heavy))
                                .foregroundStyle(Theme.faint)
                        } else {
                            Text("\(index + 1)")
                                .font(.system(size: 13, weight: .heavy).width(.condensed))
                                .foregroundStyle(index == current ? Theme.background : Theme.textSecondary)
                        }
                    }
                    .frame(width: 26, height: 26)

                    Text(text)
                        .font(.system(size: index == current ? 15 : 14, weight: index == current ? .bold : .regular))
                        .foregroundStyle(index < current ? Theme.faint : (index == current ? Theme.text : Theme.textSecondary))
                        .strikethrough(index < current, color: Theme.faint)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .frame(minHeight: 42)
                .staggeredAppear(index, step: 0.06)
                .animation(.spring(response: 0.4, dampingFraction: 0.8), value: current)
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .background(Theme.surface, in: RoundedRectangle(cornerRadius: 22, style: .continuous))
    }

    private func departuresBoard(line: LineInfo, target: Leg) -> some View {
        let readyAt = session.readyAt
        let statuses = Catchability.classify(session.departures, readyAt: readyAt)
        return VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("Prochains \(line.displayName) · \(LigneFormat.shortName(target.boardingStop?.name ?? ""))")
                    .font(.system(size: 15, weight: .bold))
                    .foregroundStyle(Theme.text)
                    .lineLimit(1)
                Spacer()
                if session.isDemo {
                    DemoBadge()
                } else {
                    HStack(spacing: 6) { LiveDot(size: 7); Text("Live") }
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(Theme.live)
                }
            }

            if let boarding = session.boarding {
                BoardingLabel(info: boarding)
            }

            if session.departures.isEmpty {
                Text(session.departuresError ?? String(localized: "Recherche des prochains passages…"))
                    .font(.system(size: 14))
                    .foregroundStyle(Theme.muted)
                    .padding(.vertical, 12)
            }

            ForEach(Array(session.departures.enumerated()), id: \.element.id) { index, departure in
                DepartureRow(departure: departure, status: statuses[index], now: session.now)
                    .staggeredAppear(index, step: 0.07)
            }
        }
        .animation(.spring(response: 0.4, dampingFraction: 0.85), value: session.departures)
    }

    private var bottomBar: some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text("Arrivée prévue")
                    .font(.system(size: 12))
                    .foregroundStyle(Theme.muted)
                Text(LigneFormat.time(session.journey.arrival))
                    .font(Theme.display(28))
                    .monospacedDigit()
                    .foregroundStyle(Theme.text)
            }
            Spacer()
            Button { dismiss() } label: {
                Label("Voir sur la carte", systemImage: "location.north")
                    .font(.system(size: 15, weight: .bold))
                    .foregroundStyle(Theme.background)
                    .padding(.horizontal, 22)
                    .frame(height: 52)
                    .background(Theme.text, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            }
        }
        .padding(.horizontal, 20)
        .padding(.top, 14)
        .padding(.bottom, 8)
        .background(Theme.background.overlay(alignment: .top) { Divider().overlay(Theme.surfaceRaised) })
    }

    // MARK: Données

    private func previousLine(before connection: Leg) -> LineInfo? {
        guard let index = session.journey.legs.firstIndex(where: { $0.id == connection.id }) else { return nil }
        return session.journey.legs[..<index].last { $0.kind == .transit }?.line
    }

    private func walkFraction(_ connection: Leg) -> Double {
        let now = session.now
        guard now > connection.departure else { return 0 }
        return min(0.999, now.timeIntervalSince(connection.departure) / max(1, connection.duration))
    }

    /// Étapes à pied : celles de PRIM quand il y en a, sinon des consignes génériques.
    private func stepTexts(_ connection: Leg, target: Leg?) -> [String] {
        if connection.instructions.count >= 2 { return connection.instructions }
        let minutes = LigneFormat.duration(connection.duration)
        guard let line = target?.line else {
            return [String(localized: "Marchez jusqu'à \(LigneFormat.shortName(connection.to?.name ?? "destination")) · \(minutes)")]
        }
        let platform: String
        if let voie = session.boarding?.platform {
            platform = String(localized: "Rejoignez la voie \(voie), direction \(line.shortDirection)")
        } else {
            platform = String(localized: "Rejoignez le quai direction \(line.shortDirection)")
        }
        let mission = session.boarding?.mission.map { String(localized: " · mission \($0)") } ?? ""
        return [
            String(localized: "Suivez « \(line.displayName) – \(LigneFormat.shortName(connection.to?.name ?? "")) »"),
            String(localized: "Marchez \(minutes) dans les couloirs"),
            platform + mission,
        ]
    }
}

/// Ligne du tableau des passages : grisée si trop juste, verte si c'est le bon train.
struct DepartureRow: View {
    let departure: Departure
    let status: Catchability
    let now: Date

    var body: some View {
        let isYours: Bool = { if case .yours = status { return true }; return false }()
        HStack(spacing: 14) {
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text(departure.direction)
                        .font(.system(size: isYours ? 16 : 15, weight: isYours ? .bold : .semibold))
                        .lineLimit(1)
                    if let mission = departure.mission {
                        Text(mission)
                            .font(.system(size: 11, weight: .bold).monospaced())
                            .foregroundStyle(Theme.muted)
                    }
                    if departure.observedAt != nil {
                        // Heure corrigée d'après le GPS d'un voyageur à bord de ce véhicule.
                        Image(systemName: "dot.radiowaves.left.and.right")
                            .font(.system(size: 11, weight: .bold))
                            .foregroundStyle(Theme.live)
                            .accessibilityLabel("position réelle")
                    }
                }
                Text(subtitle)
                    .font(.system(size: 12, weight: isYours ? .semibold : .regular))
                    .foregroundStyle(isYours ? Theme.live : (status == .tooTight ? Theme.faint : Theme.muted))
                if let crowding = departure.crowding {
                    CrowdBadge(level: crowding, compact: true)
                }
            }
            Spacer()
            if let platform = departure.platform {
                Text("Voie \(platform)")
                    .font(.system(size: 12, weight: .heavy))
                    .foregroundStyle(Theme.background)
                    .padding(.horizontal, 7)
                    .padding(.vertical, 3)
                    .background(status == .tooTight ? Theme.faint : Theme.text, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
            }
            countdown(isYours: isYours)
        }
        .foregroundStyle(status == .tooTight ? Theme.faint : Theme.text)
        .padding(.horizontal, 16)
        .padding(.vertical, isYours ? 14 : 12)
        .background(isYours ? Theme.yoursBackground : (status == .tooTight ? Color(hex: "13161C") : Theme.surface),
                    in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        .overlay {
            if isYours {
                RoundedRectangle(cornerRadius: 18, style: .continuous).strokeBorder(Theme.live, lineWidth: 1.5)
            }
        }
        .accessibilityElement(children: .combine)
    }

    private var subtitle: String {
        switch status {
        case .tooTight: return String(localized: "Trop juste avec la marche")
        case .yours(let margin): return margin <= 0 ? String(localized: "Le vôtre · pressez le pas") : String(localized: "Le vôtre · \(margin) min de marge")
        case .later: return String(localized: "Départ \(LigneFormat.time(departure.time))")
        }
    }

    private func countdown(isYours: Bool) -> some View {
        let text = LigneFormat.countdown(to: departure.time, from: now)
        let parts = text.split(separator: " ", maxSplits: 1).map(String.init)
        return HStack(alignment: .firstTextBaseline, spacing: 2) {
            Text(parts.first ?? text)
                .font(Theme.display(isYours ? 34 : 28))
                .contentTransition(.numericText(countsDown: true))
            if parts.count > 1 {
                Text(" \(parts[1])").font(.system(size: isYours ? 15 : 14, weight: .semibold))
            }
        }
        .monospacedDigit()
        .phaseAnimator(isYours && !Effects.shared.reduced ? [1.0, 0.55] : [1.0]) { content, opacity in
            content.opacity(opacity)
        } animation: { _ in .easeInOut(duration: 0.7) }
    }
}

/// Petit point blanc qui marche le long d'un pointillé.
struct WalkingDots: View {
    @State private var forward = false
    @Environment(\.accessibilityReduceMotion) private var systemReduceMotion
    private var reduceMotion: Bool { systemReduceMotion || Effects.shared.reduced }

    var body: some View {
        ZStack(alignment: .leading) {
            DashedLine()
                .stroke(Theme.walk, style: StrokeStyle(lineWidth: 2, dash: [3, 3]))
                .frame(width: 44, height: 2)
            Circle()
                .fill(Theme.text)
                .frame(width: 8, height: 8)
                .offset(x: forward ? 40 : -4)
        }
        .frame(width: 44, height: 8)
        .onAppear {
            guard !reduceMotion else { return }
            withAnimation(.easeInOut(duration: 2.4).repeatForever(autoreverses: true)) { forward = true }
        }
        .accessibilityHidden(true)
    }
}
