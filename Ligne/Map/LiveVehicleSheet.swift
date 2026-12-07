import LigneCore
import SwiftUI

/// La fiche d'un véhicule touché sur la carte : sa ligne, sa destination, son retard et ses prochains arrêts.
struct LiveVehicleSheet: View {
    let selection: LiveMapSelection
    let client: VehicleClient?
    /// La carte suit ce véhicule (elle cesse quand on la fait glisser ; le bouton reprend le suivi).
    let following: Bool
    var onCenter: () -> Void

    @State private var detail: LiveVehicleDetail?
    @State private var failed = false

    private var line: LineInfo { selection.line.info }
    private var destination: String {
        let text = detail?.dest ?? selection.vehicle.dest
        return text.isEmpty ? selection.vehicle.dest : text
    }
    private var delay: Int? { detail?.delay ?? selection.vehicle.delay }
    private var observed: LiveObservation? { detail.map(\.observed) ?? selection.vehicle.observed }
    private var crowd: ObservedVehicle.Crowd? { detail.map(\.crowd) ?? selection.vehicle.crowd }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                header
                HStack(spacing: 8) {
                    punctuality
                    if let observed { observedLabel(observed) }
                }
                if let crowd, let level = CrowdLevel(rawValue: crowd.level) {
                    TimelineView(.periodic(from: .now, by: 30)) { context in
                        let minutes = max(0, Int(context.date.timeIntervalSince1970) - crowd.at) / 60
                        HStack(spacing: 6) {
                            CrowdBadge(level: level)
                            Text(minutes == 0 ? String(localized: "· signalé à l'instant") : String(localized: "· signalé il y a \(minutes) min"))
                                .font(.system(size: 12))
                                .foregroundStyle(Theme.muted)
                        }
                    }
                }
                stops
                Text(observed == nil
                     ? String(localized: "Position estimée d'après les horaires en temps réel d'Île-de-France Mobilités : les véhicules ne transmettent pas leur position GPS.")
                     : String(localized: "Position réelle : un voyageur à bord partage celle de ce véhicule (sans compte ni identifiant). Ses prochains passages sont corrigés d'autant pour tous."))
                    .font(.system(size: 12))
                    .foregroundStyle(Theme.faint)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(.horizontal, 20)
            .padding(.top, 24)
            .padding(.bottom, 20)
        }
        .background(Theme.background)
        .task(id: selection.id) {
            // La fiche se met à jour tant qu'elle est ouverte.
            while !Task.isCancelled {
                await load()
                try? await Task.sleep(nanoseconds: UInt64(LiveMapPolicy.openedRefreshInterval * 1_000_000_000))
            }
        }
    }

    private func load() async {
        guard let client else { return }
        do {
            detail = try await client.detail(id: selection.id)
            failed = false
        } catch {
            if !Task.isCancelled { failed = detail == nil }
        }
    }

    private var header: some View {
        HStack(alignment: .center, spacing: 14) {
            LineBadge(line: line, size: 38)
            VStack(alignment: .leading, spacing: 3) {
                Text(line.displayName)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(Theme.muted)
                Text(destination.isEmpty ? String(localized: "Destination inconnue") : String(localized: "vers \(destination)"))
                    .font(.system(size: 21, weight: .bold))
                    .foregroundStyle(Theme.text)
                    .lineLimit(2)
                    .minimumScaleFactor(0.8)
            }
            Spacer(minLength: 8)
            Button(action: onCenter) {
                Image(systemName: "scope")
                    .font(.system(size: 17, weight: .semibold))
                    .foregroundStyle(following ? Theme.background : Theme.text)
                    .frame(width: 42, height: 42)
                    .background(following ? Theme.text : Theme.surfaceRaised, in: Circle())
            }
            .buttonStyle(.plain)
            .animation(.easeOut(duration: 0.2), value: following)
            .accessibilityLabel(following ? String(localized: "La carte suit ce véhicule") : String(localized: "Suivre ce véhicule sur la carte"))
        }
    }

    @ViewBuilder
    private var punctuality: some View {
        if let delay {
            let style = Self.punctuality(delay)
            Label(style.text, systemImage: style.icon)
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(style.color)
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .background(style.color.opacity(0.14), in: Capsule())
        }
    }

    /// « Position réelle · il y a 20 s » ; et l'écart avec l'horaire annoncé, s'il dépasse une minute.
    private func observedLabel(_ observed: LiveObservation) -> some View {
        TimelineView(.periodic(from: .now, by: 10)) { context in
            let age = max(0, Int(context.date.timeIntervalSince1970) - observed.at)
            let minutes = Int((Double(abs(observed.shift)) / 60).rounded())
            let gap = minutes == 0 ? "" : observed.shift > 0 ? String(localized: " · \(minutes) min de plus que prévu") : String(localized: " · \(minutes) min d'avance")
            Label("Position réelle · il y a \(age < 60 ? "\(age) s" : "\(age / 60) min")\(gap)", systemImage: "dot.radiowaves.left.and.right")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(Theme.text)
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .background(Theme.surfaceRaised, in: Capsule())
                .overlay(Capsule().stroke(Color.white.opacity(0.7), lineWidth: 1))
        }
    }

    static func punctuality(_ delay: Int) -> (text: String, color: Color, icon: String) {
        let minutes = Int((Double(abs(delay)) / 60).rounded())
        if minutes == 0 { return (String(localized: "À l'heure"), Theme.live, "checkmark.circle") }
        if delay > 0 { return (String(localized: "Retard de \(minutes) min"), Theme.warning, "clock") }
        return (String(localized: "En avance de \(minutes) min"), Theme.live, "clock")
    }

    private var stops: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("Prochains arrêts")
                .eyebrowStyle()
                .padding(.bottom, 10)
            TimelineView(.periodic(from: .now, by: 15)) { context in
                VStack(alignment: .leading, spacing: 0) {
                    let calls = upcoming(at: context.date)
                    if calls.isEmpty {
                        Text(failed ? String(localized: "Arrêts indisponibles pour le moment.") : String(localized: "Chargement…"))
                            .font(.system(size: 14))
                            .foregroundStyle(Theme.muted)
                    }
                    ForEach(Array(calls.enumerated()), id: \.offset) { index, call in
                        row(call, first: index == 0, last: index == calls.count - 1, now: context.date)
                    }
                }
            }
        }
    }

    /// Les arrêts encore à venir (le serveur en donne jusqu'à 12) ; sans réponse, le prochain arrêt connu.
    private func upcoming(at now: Date) -> [LiveVehicleDetail.Call] {
        let calls = detail?.calls ?? []
        if !calls.isEmpty {
            // Comme la fiche : un arrêt reste à venir jusqu'au départ du véhicule (30 s après son heure sans arrivée à part).
            return calls.filter { Date(timeIntervalSince1970: TimeInterval($0.at)) > ($0.arr != nil ? now : now.addingTimeInterval(-30)) }
        }
        guard !selection.vehicle.next.isEmpty else { return [] }
        return [LiveVehicleDetail.Call(name: selection.vehicle.next, at: selection.vehicle.nextAt, delay: selection.vehicle.delay)]
    }

    private func row(_ call: LiveVehicleDetail.Call, first: Bool, last: Bool, now: Date) -> some View {
        // L'arrivée à quai quand le véhicule y reste (RER, trains), sinon l'heure de passage ; une fois à quai (en gare,
        // ou au terminus d'où il part), l'heure de son départ.
        let arrival = call.arr.map { Date(timeIntervalSince1970: TimeInterval($0)) }
        let docked = arrival.map { $0 <= now } ?? false
        let date = docked ? Date(timeIntervalSince1970: TimeInterval(call.at)) : (arrival ?? Date(timeIntervalSince1970: TimeInterval(call.at)))
        let when = docked ? String(localized: "à quai · départ") : relative(date, now: now)
        let color = Color(hex: line.colorHex)
        return HStack(alignment: .center, spacing: 12) {
            ZStack {
                VStack(spacing: 0) {
                    Rectangle().fill(first ? Color.clear : color).frame(width: 4)
                    Rectangle().fill(last ? Color.clear : color).frame(width: 4)
                }
                Circle()
                    .fill(first ? color : Theme.background)
                    .frame(width: 12, height: 12)
                    .overlay(Circle().stroke(color, lineWidth: 3))
            }
            .frame(width: 16)
            Text(call.name)
                .font(.system(size: 15, weight: first ? .semibold : .regular))
                .foregroundStyle(first ? Theme.text : Theme.textSecondary)
                .lineLimit(1)
            Spacer(minLength: 8)
            VStack(alignment: .trailing, spacing: 1) {
                Text(LigneFormat.time(date))
                    .font(.system(size: 15, weight: .semibold).monospacedDigit())
                    .foregroundStyle(Theme.text)
                Text(when)
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(docked ? Theme.live : Theme.muted)
            }
        }
        .frame(minHeight: 44)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(call.name), \(LigneFormat.time(date)), \(when)")
    }

    private func relative(_ date: Date, now: Date) -> String {
        let seconds = date.timeIntervalSince(now)
        if seconds < 60 { return String(localized: "à l'approche") }
        return String(localized: "dans \(Int((seconds / 60).rounded())) min")
    }
}
