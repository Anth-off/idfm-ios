import LigneCore
import SwiftUI

/// La fiche d'un véhicule touché sur la carte, posée en bas de celle-ci : sa ligne et sa destination, son retard,
/// d'où il vient et où il va (une barre qui avance avec lui, et le temps d'ici le prochain arrêt), puis les deux
/// arrêts suivants. La carte suit le véhicule tant que la fiche est ouverte ; « Arrêts » ouvre la liste complète.
struct LiveVehicleCard: View {
    let selection: LiveMapSelection
    let client: VehicleClient?
    /// La carte suit ce véhicule (elle cesse quand on la fait glisser ; le bouton reprend le suivi).
    let following: Bool
    /// Le véhicule est suivi sur l'écran verrouillé et dans la Dynamic Island.
    var liveActivityOn = false
    /// Pourquoi le suivi sur l'écran verrouillé n'a pas pu démarrer (nil : rien à dire).
    var followNotice: String?
    var onCenter: () -> Void
    var onStops: () -> Void
    var onClose: () -> Void
    /// Suivre ce véhicule sur l'écran verrouillé, avec ce qu'affiche la fiche (nil : bouton caché).
    var onLiveActivity: ((LiveVehicleDetail?) -> Void)?

    @State private var detail: LiveVehicleDetail?
    /// La barre ne recule pas d'une réponse à l'autre (une classe : la mettre à jour ne redessine rien).
    @State private var hold = LiveProgressHold()

    private var line: LineInfo { selection.line.info }
    private var color: Color { Color(hex: line.colorHex) }
    private var destination: String {
        let text = detail?.dest ?? selection.vehicle.dest
        return text.isEmpty ? selection.vehicle.dest : text
    }
    private var delay: Int? { detail?.delay ?? selection.vehicle.delay }
    private var observed: LiveObservation? { detail.map(\.observed) ?? selection.vehicle.observed }
    private var crowd: ObservedVehicle.Crowd? { detail.map(\.crowd) ?? selection.vehicle.crowd }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            header
            chips
            TimelineView(.periodic(from: .now, by: Effects.shared.reduced ? 5 : 1)) { context in
                // Sans retour en arrière quand son retard grandit d'une réponse à l'autre (voir LiveProgressHold).
                let progress = hold.apply(LiveVehicleProgress(vehicle: selection.vehicle, detail: detail, now: context.date),
                                          vehicleID: selection.id)
                VStack(alignment: .leading, spacing: 12) {
                    track(progress, now: context.date)
                    laterStops(progress)
                }
            }
            actions
            if let followNotice {
                Label(followNotice, systemImage: "exclamationmark.circle")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(Theme.muted)
                    .fixedSize(horizontal: false, vertical: true)
                    .transition(.opacity)
            }
        }
        .animation(.easeOut(duration: 0.2), value: followNotice)
        .padding(16)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 26, style: .continuous))
        .background(Theme.background.opacity(0.55), in: RoundedRectangle(cornerRadius: 26, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 26, style: .continuous).stroke(Theme.stroke, lineWidth: 1))
        .shadow(color: .black.opacity(0.45), radius: 18, y: 6)
        .task(id: selection.id) {
            detail = nil
            // La fiche se met à jour tant qu'elle est ouverte, au rythme de sa position sur la carte.
            while !Task.isCancelled {
                if let client, let fresh = try? await client.detail(id: selection.id) { detail = fresh }
                try? await Task.sleep(nanoseconds: UInt64(LiveMapPolicy.openedRefreshInterval * 1_000_000_000))
            }
        }
    }

    // MARK: En-tête

    private var header: some View {
        HStack(alignment: .center, spacing: 12) {
            LineBadge(line: line, size: 34)
            VStack(alignment: .leading, spacing: 2) {
                Text(line.displayName)
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(Theme.muted)
                    .lineLimit(1)
                Text(destination.isEmpty ? String(localized: "Destination inconnue") : String(localized: "vers \(destination)"))
                    .font(.system(size: 18, weight: .bold))
                    .foregroundStyle(Theme.text)
                    .lineLimit(1)
                    .minimumScaleFactor(0.75)
            }
            Spacer(minLength: 6)
            roundButton("scope", filled: following, action: onCenter)
                .accessibilityLabel(following ? String(localized: "La carte suit ce véhicule") : String(localized: "Suivre ce véhicule sur la carte"))
            roundButton("xmark", filled: false, action: onClose)
                .accessibilityLabel(String(localized: "Fermer la fiche"))
        }
    }

    private func roundButton(_ symbol: String, filled: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 14, weight: .bold))
                .foregroundStyle(filled ? Theme.background : Theme.text)
                .frame(width: 34, height: 34)
                .background(filled ? Theme.text : Theme.surfaceRaised.opacity(0.9), in: Circle())
        }
        .buttonStyle(.plain)
        .animation(.easeOut(duration: 0.2), value: filled)
    }

    private var chips: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) {
                if let delay {
                    let style = LiveVehicleSheet.punctuality(delay)
                    chip(style.text, icon: style.icon, color: style.color)
                }
                if observed != nil {
                    chip(String(localized: "Position réelle"), icon: "dot.radiowaves.left.and.right", color: Theme.text, outlined: true)
                } else {
                    chip(String(localized: "Position estimée"), icon: "clock.arrow.circlepath", color: Theme.muted)
                }
                if let crowd, let level = CrowdLevel(rawValue: crowd.level) {
                    CrowdBadge(level: level)
                }
            }
        }
    }

    private func chip(_ text: String, icon: String, color: Color, outlined: Bool = false) -> some View {
        Label(text, systemImage: icon)
            .font(.system(size: 12, weight: .semibold))
            .foregroundStyle(color)
            .padding(.horizontal, 9)
            .padding(.vertical, 5)
            .background(color.opacity(outlined ? 0.08 : 0.14), in: Capsule())
            .overlay(Capsule().stroke(outlined ? Color.white.opacity(0.6) : .clear, lineWidth: 1))
    }

    // MARK: Progression

    /// D'où il vient → le véhicule → où il va : la barre se remplit à mesure qu'il avance.
    private func track(_ progress: LiveVehicleProgress, now: Date) -> some View {
        let next = progress.upcoming.first
        return VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(progress.previous?.name ?? "")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(Theme.faint)
                    .lineLimit(1)
                Spacer(minLength: 8)
                Text(next?.name ?? String(localized: "Prochain arrêt inconnu"))
                    .font(.system(size: 15, weight: .bold))
                    .foregroundStyle(Theme.text)
                    .lineLimit(1)
                    .layoutPriority(1)
            }
            GeometryReader { proxy in
                let width = proxy.size.width
                let fraction = progress.fraction ?? 0
                let x = 11 + (width - 22) * fraction
                ZStack(alignment: .leading) {
                    Capsule().fill(color.opacity(0.25)).frame(height: 6)
                    Capsule().fill(color).frame(width: max(6, x), height: 6)
                    Circle().fill(color).frame(width: 10, height: 10).offset(x: 0)
                        .opacity(progress.previous == nil ? 0 : 1)
                    Circle()
                        .fill(Theme.background)
                        .overlay(Circle().stroke(color, lineWidth: 3))
                        .frame(width: 14, height: 14)
                        .offset(x: width - 14)
                    Image(systemName: line.mode.symbolName)
                        .font(.system(size: 11, weight: .bold))
                        .foregroundStyle(Color(hex: line.textColorHex))
                        .frame(width: 24, height: 24)
                        .background(color, in: Circle())
                        .overlay(Circle().stroke(Color.white, lineWidth: 2))
                        .shadow(color: .black.opacity(0.4), radius: 4, y: 1)
                        .offset(x: x - 12)
                        .animation(.linear(duration: 1), value: fraction)
                }
                .frame(height: 24)
            }
            .frame(height: 24)
            .accessibilityHidden(true)
            HStack(spacing: 8) {
                if let previous = progress.previous {
                    Text(String(localized: "parti à \(LigneFormat.time(previous.at))"))
                        .font(.system(size: 12).monospacedDigit())
                        .foregroundStyle(Theme.faint)
                }
                Spacer(minLength: 8)
                if let next {
                    HStack(spacing: 6) {
                        if let eta = progress.nextETA(now: now) {
                            Text(eta)
                                .font(.system(size: 14, weight: .bold).monospacedDigit())
                                .foregroundStyle(Theme.live)
                        }
                        // À quai (en gare, ou au terminus d'où il part) : l'heure de son départ.
                        Text(progress.docked ? String(localized: "départ \(LigneFormat.time(next.at))") : LigneFormat.time(next.arrivesAt))
                            .font(.system(size: 13, weight: .semibold).monospacedDigit())
                            .foregroundStyle(Theme.textSecondary)
                    }
                }
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(trackLabel(progress, now: now))
    }

    private func trackLabel(_ progress: LiveVehicleProgress, now: Date) -> String {
        var parts: [String] = []
        if let previous = progress.previous { parts.append(String(localized: "Parti de \(previous.name)")) }
        if let next = progress.upcoming.first {
            let eta = progress.nextETA(now: now) ?? LigneFormat.time(next.arrivesAt)
            parts.append(String(localized: "prochain arrêt \(next.name), \(eta)"))
            if progress.docked { parts.append(String(localized: "départ \(LigneFormat.time(next.at))")) }
        }
        return parts.joined(separator: ", ")
    }

    /// Les deux arrêts d'après, à leur heure.
    @ViewBuilder
    private func laterStops(_ progress: LiveVehicleProgress) -> some View {
        let later = Array(progress.upcoming.dropFirst())
        if !later.isEmpty {
            HStack(spacing: 6) {
                Text("Puis")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(Theme.faint)
                ForEach(Array(later.enumerated()), id: \.offset) { _, stop in
                    HStack(spacing: 4) {
                        Circle().stroke(color, lineWidth: 2).frame(width: 7, height: 7)
                        Text(stop.name)
                            .font(.system(size: 12, weight: .medium))
                            .foregroundStyle(Theme.textSecondary)
                            .lineLimit(1)
                        Text(LigneFormat.time(stop.arrivesAt))
                            .font(.system(size: 12, weight: .semibold).monospacedDigit())
                            .foregroundStyle(Theme.muted)
                    }
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .background(Theme.surfaceRaised.opacity(0.7), in: Capsule())
                }
            }
        }
    }

    // MARK: Actions

    private var actions: some View {
        HStack(spacing: 10) {
            if let onLiveActivity {
                Button { onLiveActivity(detail) } label: {
                    Label(liveActivityOn ? String(localized: "Suivi en cours") : String(localized: "Suivre sur l'écran verrouillé"),
                          systemImage: liveActivityOn ? "checkmark.circle" : "bell.badge")
                        .font(.system(size: 14, weight: .semibold))
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                        .foregroundStyle(liveActivityOn ? Theme.background : Theme.text)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 11)
                        .background(liveActivityOn ? Theme.live : color.opacity(0.32), in: Capsule())
                        .overlay(Capsule().stroke(color.opacity(liveActivityOn ? 0 : 0.8), lineWidth: 1))
                }
                .buttonStyle(.plain)
                .accessibilityHint(liveActivityOn ? String(localized: "Arrêter le suivi sur l'écran verrouillé") : String(localized: "Prochain arrêt, retard et arrivée sur l'écran verrouillé et dans la Dynamic Island"))
            }
            Button(action: onStops) {
                Label(String(localized: "Arrêts"), systemImage: "list.bullet")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(Theme.text)
                    .frame(maxWidth: onLiveActivity == nil ? .infinity : nil)
                    .padding(.horizontal, 16)
                    .padding(.vertical, 11)
                    .background(Theme.surfaceRaised.opacity(0.9), in: Capsule())
            }
            .buttonStyle(.plain)
        }
    }
}
