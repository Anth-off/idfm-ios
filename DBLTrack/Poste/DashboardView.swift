import DBLCore
import SwiftUI

/// L'écran principal : tout se note en un appui.
struct DashboardView: View {
    @Environment(AppModel.self) private var model
    @State private var showNote = false
    @State private var noteText = ""

    var body: some View {
        @Bindable var model = model
        NavigationStack {
            let report = model.report(for: model.focusDay())
            ScrollView {
                VStack(spacing: 14) {
                    ShiftCard()
                    ProductionCard(report: report)
                    PersonalRow(report: report)
                    ConveyorButton(report: report)
                    if !model.journal.setup.customActions.isEmpty {
                        CustomActionsRow(report: report)
                    }
                    MachinesHeader()
                    ForEach(model.journal.setup.activeMachines) { machine in
                        MachineCard(machine: machine, report: report)
                    }
                    if model.journal.setup.activeMachines.isEmpty {
                        ContentUnavailableView(
                            "Aucune machine",
                            systemImage: "gearshape.2",
                            description: Text("Ajoute tes machines dans Réglages.")
                        )
                    }
                    Text("Appui long sur un bouton : noter l'action avec quelques minutes de retard.")
                        .font(.footnote)
                        .foregroundStyle(Theme.faint)
                        .multilineTextAlignment(.center)
                        .padding(.top, 4)
                }
                .padding(.horizontal, 16)
                .padding(.top, 6)
                .padding(.bottom, 110)
            }
            .scrollIndicators(.hidden)
            .background(Theme.background.ignoresSafeArea())
            .navigationTitle("Poste DBL")
            .toolbarBackground(Theme.background, for: .navigationBar)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        showNote = true
                    } label: {
                        Label("Note", systemImage: "square.and.pencil")
                    }
                }
            }
            .alert("Nouvelle note", isPresented: $showNote) {
                TextField("Ex. changement de format", text: $noteText)
                Button("Ajouter") {
                    model.addNote(noteText)
                    noteText = ""
                }
                Button("Annuler", role: .cancel) { noteText = "" }
            }
        }
        .sheet(item: $model.parcelRequest) { request in
            ParcelCountSheet(day: request.day)
        }
    }
}

// MARK: - Poste

struct ShiftCard: View {
    @Environment(AppModel.self) private var model
    @State private var confirmEnd = false

    var body: some View {
        if let shift = model.journal.openShift {
            active(shift)
        } else {
            idle
        }
    }

    private func active(_ shift: Entry) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .center, spacing: 12) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Poste en cours").eyebrow(Palette.running)
                    Text(shift.start, style: .timer)
                        .font(Theme.display(42))
                        .monospacedDigit()
                        .foregroundStyle(Theme.text)
                    Text("depuis \(Fmt.clock(shift.start, calendar: model.calendar))")
                        .font(.subheadline)
                        .foregroundStyle(Theme.muted)
                }
                Spacer()
                Button {
                    confirmEnd = true
                } label: {
                    Label("Fin", systemImage: "stop.fill")
                        .font(.system(size: 15, weight: .bold))
                        .padding(.horizontal, 16)
                        .frame(minHeight: 44)
                        .background(Theme.raised, in: Capsule())
                        .foregroundStyle(Theme.text)
                }
                .buttonStyle(PressableStyle())
                .contextMenu {
                    RetroMenuItems(title: "Fin du poste") { date in
                        model.endShift(at: date, closeBreakdowns: false)
                    }
                }
            }
            TimelineView(.periodic(from: .now, by: 30)) { context in
                KPIStrip(report: model.report(for: model.focusDay(now: context.date), now: context.date))
            }
        }
        .card()
        .confirmationDialog("Terminer le poste ?", isPresented: $confirmEnd, titleVisibility: .visible) {
            if model.journal.openBreakdowns.isEmpty {
                Button("Terminer le poste") { model.endShift(closeBreakdowns: false) }
            } else {
                Button("Remettre les machines en route et terminer") { model.endShift(closeBreakdowns: true) }
                Button("Terminer, machines toujours en panne") { model.endShift(closeBreakdowns: false) }
            }
            Button("Continuer le poste", role: .cancel) {}
        } message: {
            if model.journal.openBreakdowns.isEmpty {
                Text("Le bilan du poste sera dans le Journal.")
            } else {
                Text("Des machines sont encore en panne.")
            }
        }
    }

    private var idle: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Pas de poste en cours").eyebrow()
            Text(model.prefs.autoShift
                 ? "Il démarre tout seul à ta première action. Ou maintenant :"
                 : "Démarre ton poste pour suivre ta journée.")
                .font(.subheadline)
                .foregroundStyle(Theme.muted)
            Button {
                model.startShift()
            } label: {
                Label("Démarrer mon poste", systemImage: "play.fill")
            }
            .buttonStyle(BigButtonStyle(tint: Palette.running))
            .contextMenu {
                RetroMenuItems(title: "Début du poste") { date in model.startShift(at: date) }
            }
            if let pending = model.pendingParcelDay() {
                Button {
                    model.parcelRequest = ParcelRequest(day: pending)
                } label: {
                    Label("Noter les colis du dernier poste", systemImage: EntryKind.count.symbol)
                }
                .buttonStyle(BigButtonStyle(tint: Theme.raised, foreground: Theme.text))
            }
        }
        .card()
    }
}

struct KPIStrip: View {
    let report: DayReport

    var body: some View {
        KPIGrid {
            KPITile(
                title: "Dispo",
                value: report.availability.map(Fmt.percent) ?? "—",
                tint: Theme.availabilityColor(report.availability)
            )
            KPITile(title: "Prod perdue", value: Fmt.duration(report.stopDuration), tint: report.stopDuration > 0 ? Palette.stop : Theme.text)
            KPITile(title: "Pannes", value: "\(report.breakdownCount)", tint: report.breakdownCount > 0 ? Palette.down : Theme.text)
            KPITile(title: "Arrêt machines", value: Fmt.duration(report.totalStoppedTime), tint: report.totalStoppedTime > 0 ? Palette.down : Theme.text)
            KPITile(title: "Convoyeur", value: "\(report.conveyorCount)", tint: Palette.conveyor)
            KPITile(title: "Palettes/cartons", value: "\(report.palletCount)", tint: Palette.pallet)
        }
    }
}

// MARK: - Production

/// La ligne tourne-t-elle ? Un appui : prod stoppée ↔ prod relancée.
struct ProductionCard: View {
    @Environment(AppModel.self) private var model
    let report: DayReport

    var body: some View {
        let stop = model.journal.openStop
        let isStopped = stop != nil
        VStack(alignment: .leading, spacing: 12) {
            Button {
                model.toggleProductionStop()
            } label: {
                HStack(spacing: 14) {
                    Image(systemName: isStopped ? "stop.circle.fill" : "play.circle.fill")
                        .font(.system(size: 26, weight: .bold))
                        .foregroundStyle(isStopped ? Color.white : Palette.running)
                        .frame(width: 50, height: 50)
                        .background((isStopped ? Color.white : Palette.running).opacity(0.16), in: RoundedRectangle(cornerRadius: 15, style: .continuous))
                    VStack(alignment: .leading, spacing: 3) {
                        Text(isStopped ? "PROD STOPPÉE" : "Prod en marche")
                            .font(.system(size: 18, weight: .heavy))
                        Text(subtitle(stop))
                            .font(.system(size: 13))
                            .opacity(0.8)
                            .lineLimit(2)
                            .multilineTextAlignment(.leading)
                    }
                    Spacer(minLength: 6)
                    if let stop {
                        Text(stop.start, style: .timer)
                            .font(Theme.display(30))
                            .monospacedDigit()
                    } else {
                        VStack(alignment: .trailing, spacing: 0) {
                            Text(Fmt.duration(report.stopDuration))
                                .font(Theme.display(24))
                                .foregroundStyle(report.stopDuration > 0 ? Palette.stop : Theme.text)
                            Text("perdue")
                                .font(.system(size: 11, weight: .semibold))
                                .foregroundStyle(Theme.muted)
                        }
                    }
                }
                .foregroundStyle(isStopped ? Color.white : Theme.text)
                .contentShape(Rectangle())
            }
            .buttonStyle(PressableStyle())
            .contextMenu {
                RetroMenuItems(title: isStopped ? "Prod relancée" : "Prod stoppée") { date in
                    model.toggleProductionStop(at: date)
                }
            }
            if let stop, (stop.linkedIDs ?? []).isEmpty {
                StopReasonPicker(stop: stop)
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(isStopped ? Palette.stop : Theme.surface, in: RoundedRectangle(cornerRadius: 22, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 22, style: .continuous)
                .strokeBorder(isStopped ? Color.clear : Palette.stop.opacity(0.45), lineWidth: 1)
        )
        .animation(.snappy, value: isStopped)
    }

    private func subtitle(_ stop: Entry?) -> String {
        if let stop {
            let linked = model.linkedSummary(stop)
            return linked.isEmpty ? "Touche quand la prod repart" : "Liée à : \(linked) · touche quand elle repart"
        }
        if report.stopCount > 0 {
            return "\(Fmt.plural(report.stopCount, "arrêt", "arrêts")) aujourd'hui · touche si la ligne s'arrête"
        }
        return "Touche si la ligne s'arrête"
    }
}

/// Cause d'un arrêt de prod sans panne liée : un appui, facultatif.
struct StopReasonPicker: View {
    @Environment(AppModel.self) private var model
    let stop: Entry

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(stop.reason == nil ? "Cause ? (facultatif)" : "Cause")
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(Color.white.opacity(0.8))
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                    ForEach(Defaults.stopReasons, id: \.self) { reason in
                        let isSelected = stop.reason == reason
                        Button {
                            model.setReason(isSelected ? nil : reason, for: stop.id)
                        } label: {
                            Text(reason)
                                .font(.system(size: 14, weight: .semibold))
                                .padding(.horizontal, 12)
                                .frame(minHeight: 36)
                                .background(isSelected ? Color.white : Color.white.opacity(0.18), in: Capsule())
                                .foregroundStyle(isSelected ? Palette.stop : Color.white)
                        }
                        .buttonStyle(PressableStyle())
                    }
                }
            }
        }
    }
}

// MARK: - Toilettes et pause

struct PersonalRow: View {
    let report: DayReport

    var body: some View {
        HStack(spacing: 12) {
            PersonalButton(kind: .toilet, title: "Toilettes", tint: Palette.toilet, stats: report.toilet)
            PersonalButton(kind: .pause, title: "Pause", tint: Palette.pause, stats: report.pause)
        }
    }
}

struct PersonalButton: View {
    @Environment(AppModel.self) private var model
    let kind: EntryKind
    let title: String
    let tint: Color
    let stats: PersonalStats

    var body: some View {
        let open = model.journal.openPersonal
        let isActive = open?.kind == kind
        Button {
            model.togglePersonal(kind)
        } label: {
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Image(systemName: kind.symbol)
                        .font(.system(size: 22, weight: .bold))
                    Spacer()
                    if stats.count > 0 {
                        Text("×\(stats.count)")
                            .font(.system(size: 13, weight: .heavy))
                            .monospacedDigit()
                            .opacity(0.8)
                    }
                }
                Text(isActive ? "Terminer" : title)
                    .font(.system(size: 18, weight: .bold))
                if isActive, let open {
                    Text(open.start, style: .timer)
                        .font(.system(size: 15, weight: .semibold))
                        .monospacedDigit()
                } else {
                    Text(stats.total > 0 ? Fmt.duration(stats.total) + " aujourd'hui" : "Un appui pour commencer")
                        .font(.system(size: 13))
                        .opacity(0.75)
                        .lineLimit(1)
                }
            }
            .foregroundStyle(isActive ? Palette.ink : Theme.text)
            .padding(14)
            .frame(maxWidth: .infinity, minHeight: 112, alignment: .topLeading)
            .background(isActive ? tint : Theme.surface, in: RoundedRectangle(cornerRadius: 22, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 22, style: .continuous)
                    .strokeBorder(isActive ? Color.clear : tint.opacity(0.45), lineWidth: 1)
            )
        }
        .buttonStyle(PressableStyle())
        .contextMenu {
            RetroMenuItems(title: title) { date in model.togglePersonal(kind, at: date) }
        }
        .animation(.snappy, value: isActive)
    }
}

// MARK: - Convoyeur et actions perso

struct ConveyorButton: View {
    @Environment(AppModel.self) private var model
    let report: DayReport

    var body: some View {
        Button {
            model.logConveyor()
        } label: {
            HStack(spacing: 14) {
                Image(systemName: EntryKind.conveyor.symbol)
                    .font(.system(size: 22, weight: .bold))
                    .foregroundStyle(Palette.conveyor)
                    .frame(width: 50, height: 50)
                    .background(Palette.conveyor.opacity(0.16), in: RoundedRectangle(cornerRadius: 15, style: .continuous))
                VStack(alignment: .leading, spacing: 3) {
                    Text("Déblocage convoyeur")
                        .font(.system(size: 18, weight: .bold))
                        .foregroundStyle(Theme.text)
                    TimelineView(.everyMinute) { context in
                        Text(lastText(now: context.date))
                            .font(.system(size: 13))
                            .foregroundStyle(Theme.muted)
                    }
                }
                Spacer()
                Text("\(report.conveyorCount)")
                    .font(Theme.display(36))
                    .foregroundStyle(Palette.conveyor)
                    .contentTransition(.numericText())
            }
            .padding(14)
            .frame(maxWidth: .infinity)
            .background(Theme.surface, in: RoundedRectangle(cornerRadius: 22, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 22, style: .continuous).strokeBorder(Palette.conveyor.opacity(0.45)))
        }
        .buttonStyle(PressableStyle())
        .contextMenu {
            Section("Préciser l'endroit") {
                ForEach(model.journal.setup.activeMachines) { machine in
                    Button("Convoyeur \(machine.name)") { model.logConveyor(zone: machine.name) }
                }
            }
            RetroMenuItems(title: "Déblocage convoyeur") { date in model.logConveyor(at: date) }
        }
    }

    private func lastText(now: Date) -> String {
        guard let last = report.last(.conveyor) else { return "Un appui à chaque déblocage" }
        return "Dernier \(Fmt.ago(last.start, now: now))"
    }
}

struct CustomActionsRow: View {
    @Environment(AppModel.self) private var model
    let report: DayReport

    var body: some View {
        FlowLayout(spacing: 8, lineSpacing: 8) {
            ForEach(model.journal.setup.customActions) { action in
                ActionChip(
                    symbol: action.symbol,
                    title: action.name,
                    tint: Palette.custom,
                    count: report.count(.custom, actionID: action.id),
                    retroTitle: action.name,
                    action: { model.logCustom(action.id) },
                    retro: { date in model.logCustom(action.id, at: date) }
                )
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

struct MachinesHeader: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let down = model.journal.openBreakdowns.count
        SectionTitle("Machines", trailing: down == 0 ? "Tout tourne" : Fmt.plural(down, "machine en panne", "machines en panne"))
            .padding(.top, 6)
    }
}
