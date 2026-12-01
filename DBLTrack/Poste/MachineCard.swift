import DBLCore
import SwiftUI

/// Une machine : panne ↔ remise en route en un appui, consommables, palettes, bourrages.
struct MachineCard: View {
    @Environment(AppModel.self) private var model
    let machine: Machine
    let report: DayReport

    var body: some View {
        let open = model.journal.openBreakdown(machineID: machine.id)
        let cleaning = model.journal.openCleaning(machineID: machine.id)
        let stats = report.stats(for: machine.id)
        VStack(alignment: .leading, spacing: 12) {
            MachineHeader(machine: machine, open: open, cleaning: cleaning, stats: stats)
            if let open {
                ProdStopChip(breakdown: open)
                CausePicker(entry: open, reasons: model.journal.setup.breakdownReasons)
            } else if let cleaning {
                ProdStopChip(breakdown: cleaning)
            }
            if cleaning != nil, open == nil {
                CleaningDoneButton(machine: machine)
            } else {
                BreakdownButton(machine: machine, isDown: open != nil)
            }
            if !machine.consumables.isEmpty || machine.showsJam {
                FlowLayout(spacing: 8, lineSpacing: 8) {
                    ForEach(machine.consumables) { consumable in
                        ActionChip(
                            symbol: EntryKind.refill.symbol,
                            title: consumable.name,
                            tint: Palette.refill,
                            count: report.count(.refill, machineID: machine.id, consumableID: consumable.id),
                            retroTitle: "\(consumable.name) · \(machine.name)",
                            action: { model.logRefill(machineID: machine.id, consumableID: consumable.id) },
                            retro: { date in model.logRefill(machineID: machine.id, consumableID: consumable.id, at: date) }
                        )
                        if consumable.usesPallets {
                            ActionChip(
                                symbol: consumable.supplyUnit.symbol,
                                title: palletTitle(consumable),
                                tint: Palette.pallet,
                                count: report.count(.pallet, machineID: machine.id, consumableID: consumable.id),
                                retroTitle: "\(consumable.supplyUnit.label) \(Fmt.ofNoun(consumable.name)) · \(machine.name)",
                                action: { model.logPallet(machineID: machine.id, consumableID: consumable.id) },
                                retro: { date in model.logPallet(machineID: machine.id, consumableID: consumable.id, at: date) }
                            )
                        }
                    }
                    if machine.showsCleaning, open == nil, cleaning == nil {
                        ActionChip(
                            symbol: EntryKind.cleaning.symbol,
                            title: "Nettoyage",
                            tint: Palette.cleaning,
                            count: report.count(.cleaning, machineID: machine.id),
                            retroTitle: "Nettoyage · \(machine.name)",
                            action: { model.toggleCleaning(machine.id) },
                            retro: { date in model.toggleCleaning(machine.id, at: date) }
                        )
                    }
                    if machine.showsJam {
                        ActionChip(
                            symbol: EntryKind.jam.symbol,
                            title: "Bourrage",
                            tint: Palette.jam,
                            count: report.count(.jam, machineID: machine.id),
                            retroTitle: "Bourrage · \(machine.name)",
                            action: { model.logJam(machineID: machine.id) },
                            retro: { date in model.logJam(machineID: machine.id, at: date) }
                        )
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .card(padding: 14, tint: open != nil ? Palette.down : (cleaning != nil ? Palette.cleaning : nil))
        .animation(.snappy, value: open?.id)
        .animation(.snappy, value: cleaning?.id)
    }

    /// « Palette », « Carton », ou « Carton de papier » quand la machine en a plusieurs.
    private func palletTitle(_ consumable: Consumable) -> String {
        let count = machine.consumables.filter(\.usesPallets).count
        let unit = consumable.supplyUnit
        return count > 1 ? "\(unit.label) \(Fmt.ofNoun(consumable.name))" : unit.label
    }
}

struct MachineHeader: View {
    @Environment(AppModel.self) private var model
    let machine: Machine
    let open: Entry?
    var cleaning: Entry? = nil
    let stats: MachineDayStats?

    var body: some View {
        let tint = open != nil ? Palette.down : (cleaning != nil ? Palette.cleaning : Palette.running)
        HStack(spacing: 12) {
            Image(systemName: machine.kind.symbol)
                .font(.system(size: 18, weight: .bold))
                .foregroundStyle(tint)
                .frame(width: 42, height: 42)
                .background(tint.opacity(0.16), in: RoundedRectangle(cornerRadius: 13, style: .continuous))
            VStack(alignment: .leading, spacing: 2) {
                Text(machine.name)
                    .font(.system(size: 18, weight: .bold))
                    .foregroundStyle(Theme.text)
                    .lineLimit(1)
                Text(subtitle)
                    .font(.system(size: 12))
                    .foregroundStyle(Theme.muted)
                    .lineLimit(1)
            }
            Spacer(minLength: 6)
            if let open {
                VStack(alignment: .trailing, spacing: 1) {
                    Text("EN PANNE")
                        .font(.system(size: 11, weight: .heavy))
                        .foregroundStyle(Palette.down)
                    Text(open.start, style: .timer)
                        .font(Theme.display(22))
                        .monospacedDigit()
                        .foregroundStyle(Palette.down)
                }
            } else if let cleaning {
                VStack(alignment: .trailing, spacing: 1) {
                    Text("NETTOYAGE")
                        .font(.system(size: 11, weight: .heavy))
                        .foregroundStyle(Palette.cleaning)
                    Text(cleaning.start, style: .timer)
                        .font(Theme.display(22))
                        .monospacedDigit()
                        .foregroundStyle(Palette.cleaning)
                }
            } else {
                HStack(spacing: 6) {
                    Circle().fill(Palette.running).frame(width: 8, height: 8)
                    Text("En marche")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(Palette.running)
                }
            }
        }
    }

    private var subtitle: String {
        if let open {
            return "depuis \(Fmt.clock(open.start, calendar: model.calendar))"
        }
        if let cleaning {
            return "à l'arrêt depuis \(Fmt.clock(cleaning.start, calendar: model.calendar))"
        }
        guard let stats, stats.stoppedTime > 0 || !stats.breakdowns.isEmpty else { return machine.kind.label }
        var parts: [String] = []
        if !stats.breakdowns.isEmpty { parts.append(Fmt.plural(stats.breakdowns.count, "panne", "pannes")) }
        if stats.cleaningTime > 0 { parts.append("nettoyage \(Fmt.duration(stats.cleaningTime))") }
        parts.append("\(Fmt.duration(stats.stoppedTime)) à l'arrêt")
        return parts.joined(separator: " · ")
    }
}

/// Le gros bouton : signaler la panne, ou la remise en route.
struct BreakdownButton: View {
    @Environment(AppModel.self) private var model
    let machine: Machine
    let isDown: Bool

    var body: some View {
        Button {
            model.toggleBreakdown(machine.id)
        } label: {
            HStack(spacing: 8) {
                Image(systemName: isDown ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                Text(isDown ? "Remise en route" : "Signaler une panne")
            }
            .font(.system(size: 17, weight: .bold))
            .foregroundStyle(isDown ? Palette.ink : Palette.down)
            .frame(maxWidth: .infinity, minHeight: 56)
            .background(isDown ? Palette.running : Palette.down.opacity(0.13), in: RoundedRectangle(cornerRadius: 17, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 17, style: .continuous)
                    .strokeBorder(isDown ? Color.clear : Palette.down.opacity(0.5), lineWidth: 1)
            )
        }
        .buttonStyle(PressableStyle())
        .contextMenu {
            RetroMenuItems(title: isDown ? "Remise en route · \(machine.name)" : "Panne · \(machine.name)") { date in
                model.toggleBreakdown(machine.id, at: date)
            }
        }
    }
}

/// Sur une machine en panne : la prod est-elle stoppée ? Un appui crée l'arrêt, lié à cette panne.
struct ProdStopChip: View {
    @Environment(AppModel.self) private var model
    let breakdown: Entry

    var body: some View {
        let stop = model.journal.openStop
        let isLinked = stop?.linkedIDs?.contains(breakdown.id) == true
        Button {
            model.toggleProductionStop()
        } label: {
            HStack(spacing: 6) {
                Image(systemName: "stop.circle.fill")
                Text(stop == nil ? "La prod est stoppée ?" : (isLinked ? "Prod stoppée (liée)" : "Prod stoppée"))
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
            }
            .font(.system(size: 14, weight: .bold))
            .padding(.horizontal, 12)
            .frame(minHeight: 40)
            .background(stop == nil ? Theme.raised : Palette.stop, in: Capsule())
            .overlay(Capsule().strokeBorder(stop == nil ? Palette.stop.opacity(0.6) : Color.clear))
            .foregroundStyle(stop == nil ? Palette.stop : Color.white)
        }
        .buttonStyle(PressableStyle())
    }
}

/// Fin du nettoyage : la machine repart.
struct CleaningDoneButton: View {
    @Environment(AppModel.self) private var model
    let machine: Machine

    var body: some View {
        Button {
            model.toggleCleaning(machine.id)
        } label: {
            HStack(spacing: 8) {
                Image(systemName: "checkmark.circle.fill")
                Text("Nettoyage terminé")
            }
            .font(.system(size: 17, weight: .bold))
            .foregroundStyle(Palette.ink)
            .frame(maxWidth: .infinity, minHeight: 56)
            .background(Palette.cleaning, in: RoundedRectangle(cornerRadius: 17, style: .continuous))
        }
        .buttonStyle(PressableStyle())
        .contextMenu {
            RetroMenuItems(title: "Fin du nettoyage · \(machine.name)") { date in
                model.toggleCleaning(machine.id, at: date)
            }
        }
    }
}

/// Cause de la panne en cours : un appui, facultatif.
struct CausePicker: View {
    @Environment(AppModel.self) private var model
    let entry: Entry
    let reasons: [String]

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(entry.reason == nil ? "Cause ? (facultatif)" : "Cause")
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(Theme.muted)
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                    ForEach(reasons, id: \.self) { reason in
                        CauseChip(reason: reason, isSelected: entry.reason == reason) {
                            model.setReason(entry.reason == reason ? nil : reason, for: entry.id)
                        }
                    }
                }
            }
        }
    }
}

struct CauseChip: View {
    let reason: String
    let isSelected: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Text(reason)
                .font(.system(size: 14, weight: .semibold))
                .padding(.horizontal, 12)
                .frame(minHeight: 38)
                .background(isSelected ? Palette.down : Theme.raised, in: Capsule())
                .foregroundStyle(isSelected ? Color.white : Theme.text)
        }
        .buttonStyle(PressableStyle())
    }
}
