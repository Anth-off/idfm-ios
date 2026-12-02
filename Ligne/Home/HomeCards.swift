import LigneCore
import SwiftUI

/// Les cartes de l'accueil qui anticipent : alertes du serveur, prochain rendez-vous, dernier train du soir.
struct HomeCards: View {
    @Environment(AppModel.self) private var model
    /// Ouvre les itinéraires vers ce lieu (heure d'arrivée éventuelle).
    let onOpen: (Place, Date?) -> Void

    var body: some View {
        VStack(spacing: 10) {
            AlertsCard()
            MeetingCard(onOpen: onOpen)
            LastTrainCard(onOpen: onOpen)
        }
    }
}

/// Les alertes récentes (perturbations sur vos trajets, signalements, travaux, grèves).
private struct AlertsCard: View {
    @Environment(AppModel.self) private var model
    @AppStorage("home.dismissedAlerts") private var dismissedRaw = ""

    private var dismissed: Set<String> { Set(dismissedRaw.split(separator: ",").map(String.init)) }

    var body: some View {
        let recent = model.account.alerts.filter { Date().timeIntervalSince($0.createdAt) < 6 * 3600 && !dismissed.contains($0.id) }
        if let alert = recent.first {
            HStack(alignment: .top, spacing: 12) {
                Image(systemName: alert.symbol)
                    .font(.system(size: 15, weight: .bold))
                    .foregroundStyle(Theme.warning)
                    .frame(width: 30, height: 30)
                    .background(Theme.warningBackground, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                VStack(alignment: .leading, spacing: 3) {
                    Text(alert.title)
                        .font(.system(size: 15, weight: .bold))
                        .foregroundStyle(Theme.text)
                    Text(alert.body)
                        .font(.system(size: 13))
                        .foregroundStyle(Theme.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                    Text(alert.createdAt, format: .relative(presentation: .named))
                        .font(.system(size: 11))
                        .foregroundStyle(Theme.faint)
                }
                Spacer(minLength: 4)
                Button {
                    withAnimation(.snappy) { dismissedRaw = (Array(dismissed.suffix(30)) + [alert.id]).joined(separator: ",") }
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 11, weight: .bold))
                        .foregroundStyle(Theme.muted)
                        .frame(width: 28, height: 28)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Masquer l'alerte")
            }
            .card(padding: 14, radius: 20)
            .transition(.move(edge: .top).combined(with: .opacity))
        }
    }
}

/// « Rendez-vous chez le dentiste à 14 h : partez à 13 h 12 »
private struct MeetingCard: View {
    @Environment(AppModel.self) private var model
    let onOpen: (Place, Date?) -> Void
    @State private var leaveAt: Date?
    @State private var lines: [LineInfo] = []

    var body: some View {
        let calendar = model.calendar
        Group {
            if let meeting = calendar.meeting {
                Button { onOpen(meeting.place, meeting.start.addingTimeInterval(-5 * 60)) } label: {
                    HStack(alignment: .center, spacing: 12) {
                        Image(systemName: "calendar")
                            .font(.system(size: 15, weight: .bold))
                            .foregroundStyle(Theme.background)
                            .frame(width: 30, height: 30)
                            .background(Theme.position, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                        VStack(alignment: .leading, spacing: 3) {
                            Text("\(meeting.title) · \(LigneFormat.time(meeting.start))")
                                .font(.system(size: 15, weight: .bold))
                                .foregroundStyle(Theme.text)
                                .lineLimit(1)
                            Text(leaveAt.map { String(localized: "Partez à \(LigneFormat.time($0)) · \(LigneFormat.shortName(meeting.place.name))") }
                                 ?? LigneFormat.shortName(meeting.place.name))
                                .font(.system(size: 13))
                                .foregroundStyle(Theme.textSecondary)
                                .lineLimit(2)
                        }
                        Spacer(minLength: 4)
                        HStack(spacing: 3) {
                            ForEach(Array(lines.prefix(3).enumerated()), id: \.offset) { _, line in LineBadge(line: line, size: 20) }
                        }
                        Image(systemName: "chevron.right")
                            .font(.system(size: 12, weight: .bold))
                            .foregroundStyle(Theme.faint)
                    }
                    .card(padding: 14, radius: 20)
                }
                .buttonStyle(PressableStyle())
                .task(id: meeting.id) { await plan(meeting) }
            } else if !calendar.isEnabled && !UserDefaults.standard.bool(forKey: "calendar.offered") {
                // Proposé une fois : relier le Calendrier pour savoir quand partir.
                HStack(spacing: 12) {
                    Image(systemName: "calendar.badge.clock")
                        .font(.system(size: 18, weight: .semibold))
                        .foregroundStyle(Theme.position)
                    Text("Reliez votre Calendrier : l'app vous dira quand partir pour vos rendez-vous.")
                        .font(.system(size: 13))
                        .foregroundStyle(Theme.textSecondary)
                    Spacer(minLength: 4)
                    Button("Relier") {
                        UserDefaults.standard.set(true, forKey: "calendar.offered")
                        Task { await calendar.enable() }
                    }
                    .buttonStyle(ChipButtonStyle())
                }
                .card(padding: 14, radius: 20)
            }
        }
        .task { await calendar.refresh() }
    }

    private func plan(_ meeting: CalendarAssistant.Meeting) async {
        guard !model.isDemo, let from = model.resolvedOrigin else { return }
        let request = JourneyRequest(from: from, to: meeting.place, date: meeting.start.addingTimeInterval(-5 * 60), timeMode: .arrival,
                                     wheelchair: model.wheelchair)
        guard let journeys = try? await model.service.journeys(request),
              let best = journeys.filter({ $0.arrival <= meeting.start }).max(by: { $0.departure < $1.departure }) ?? journeys.first else { return }
        leaveAt = best.departure
        lines = best.lines
        await model.calendar.scheduleReminder(for: meeting, leaveAt: best.departure)
    }
}

/// Le soir : le dernier départ pour rentrer (métro, RER, puis Noctilien), et « Je rentre ce soir » : des rappels
/// 30 et 10 min avant ce dernier départ (à heure fixe, sans localisation en arrière-plan).
private struct LastTrainCard: View {
    @Environment(AppModel.self) private var model
    let onOpen: (Place, Date?) -> Void
    @State private var journey: Journey?
    /// La soirée (« 2026-11-30 ») pour laquelle les rappels sont demandés.
    @AppStorage("lastTrain.remindNight") private var remindNight = ""
    @State private var message: String?

    /// La soirée en cours : jusqu'à 3 h du matin, c'est encore celle de la veille.
    private var tonight: String {
        let calendar = Expenses.calendar
        let now = Date()
        let day = calendar.component(.hour, from: now) < 3 ? (calendar.date(byAdding: .day, value: -1, to: now) ?? now) : now
        let parts = calendar.dateComponents([.year, .month, .day], from: day)
        return String(format: "%04d-%02d-%02d", parts.year ?? 0, parts.month ?? 0, parts.day ?? 0)
    }

    private var reminding: Bool { remindNight == tonight }

    var body: some View {
        Group {
            if let journey, let home = model.home {
                Button { onOpen(home, nil) } label: {
                    HStack(alignment: .center, spacing: 12) {
                        Image(systemName: "moon.stars.fill")
                            .font(.system(size: 15, weight: .bold))
                            .foregroundStyle(Theme.background)
                            .frame(width: 30, height: 30)
                            .background(Color(hex: "B48CFF"), in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                        VStack(alignment: .leading, spacing: 3) {
                            Text("Dernier départ pour la maison : \(LigneFormat.time(journey.departure))")
                                .font(.system(size: 15, weight: .bold))
                                .foregroundStyle(Theme.text)
                            Text("Arrivée \(LigneFormat.time(journey.arrival))\(isNight(journey) ? " · Noctilien" : "")")
                                .font(.system(size: 13))
                                .foregroundStyle(Theme.textSecondary)
                        }
                        Spacer(minLength: 4)
                        HStack(spacing: 3) {
                            ForEach(Array(journey.lines.prefix(3).enumerated()), id: \.offset) { _, line in LineBadge(line: line, size: 20) }
                        }
                    }
                    .card(padding: 14, radius: 20)
                }
                .buttonStyle(PressableStyle())
                .overlay(alignment: .bottomTrailing) {
                    Button {
                        Task { await toggleReminders(for: journey) }
                    } label: {
                        Label(reminding ? String(localized: "Je rentre ce soir · rappels activés") : String(localized: "Je rentre ce soir : me prévenir"),
                              systemImage: reminding ? "bell.fill" : "bell")
                            .font(.system(size: 12, weight: .semibold))
                    }
                    .buttonStyle(ChipButtonStyle(isOn: reminding))
                    .padding(.trailing, 10)
                    .offset(y: 18)
                    .accessibilityHint("Rappels 30 et 10 minutes avant le dernier départ")
                }
                .padding(.bottom, 22)
                if let message {
                    Text(message)
                        .font(.system(size: 12))
                        .foregroundStyle(Theme.muted)
                }
            }
        }
        .task(id: model.home?.id) {
            // Relu tous les quarts d'heure tant que l'accueil est affiché.
            while !Task.isCancelled {
                await load()
                try? await Task.sleep(nanoseconds: 15 * 60 * 1_000_000_000)
            }
        }
    }

    private func isNight(_ journey: Journey) -> Bool {
        journey.lines.contains { $0.modeName.localizedCaseInsensitiveContains("noctilien") || $0.code.uppercased().hasPrefix("N") && $0.mode == .bus }
    }

    private func load() async {
        let hour = Expenses.calendar.component(.hour, from: Date())
        guard !model.isDemo, hour >= 20 || hour < 3, let home = model.home, let from = model.resolvedOrigin,
              from.coordinate.map({ origin in home.coordinate.map { origin.distance(to: $0) > 800 } ?? true }) ?? true else {
            journey = nil
            return
        }
        let request = JourneyRequest(from: from, to: home, date: LastDeparture.nightLimit(after: Date()), timeMode: .arrival,
                                     wheelchair: model.wheelchair)
        let found = (try? await model.service.journeys(request)) ?? []
        let latest = LastDeparture.latest(found, after: Date())
        withAnimation(.snappy) { journey = latest }
        // Rappels demandés pour ce soir : recalés sur le dernier départ tel qu'il est maintenant (retards, travaux).
        if reminding, let latest {
            await NotificationService.shared.schedule(LastDeparture.reminders(for: latest, now: Date()), prefix: LastDeparture.reminderPrefix)
        }
    }

    private func toggleReminders(for journey: Journey) async {
        if reminding {
            remindNight = ""
            message = nil
            await NotificationService.shared.cancel(prefix: LastDeparture.reminderPrefix)
            return
        }
        guard await NotificationService.shared.requestAuthorization() else {
            message = String(localized: "Autorisez les notifications de Mon Réseau IDF dans Réglages iOS.")
            return
        }
        let reminders = LastDeparture.reminders(for: journey, now: Date())
        remindNight = tonight
        Statistiques.action("rentre_ce_soir")
        await NotificationService.shared.schedule(reminders, prefix: LastDeparture.reminderPrefix)
        message = reminders.isEmpty
            ? String(localized: "Le dernier départ est imminent : partez maintenant.")
            : String(localized: "Rappels à \(reminders.map { LigneFormat.time($0.date) }.joined(separator: " et ")) (mis à jour si l'horaire change).")
    }
}
