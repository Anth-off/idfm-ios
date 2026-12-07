import Foundation

/// Phrases de synthèse, calculées sans hasard à partir des chiffres.
public enum Insights {
    public static func day(_ r: DayReport) -> [String] {
        var lines: [String] = []
        guard r.hasActivity else { return lines }

        if let total = r.parcelTotal {
            var line = "\(Fmt.number(total)) colis"
            if r.parcels.count > 1 {
                line += " (" + r.parcels.map { "\($0.machine.name) : \(Fmt.number($0.quantity))" }.joined(separator: " · ") + ")"
            }
            if let rate = r.parcelsPerHour { line += ", soit \(Fmt.rate(rate)) colis par heure de poste" }
            lines.append(line + ".")
            if let lost = r.parcelsLostEstimate, lost > 0 {
                lines.append("Les arrêts de prod ont coûté environ \(Fmt.number(lost)) colis.")
            }
        }

        if r.stopCount > 0, r.stopDuration > 0 {
            var line = "Prod stoppée \(Fmt.duration(r.stopDuration))"
            if r.activeDuration > 0 { line += " (\(Fmt.percent(r.stopDuration / r.activeDuration)) du poste)" }
            if let cause = r.stopCauses.first {
                line += " ; 1re cause : \(cause.cause.replacingOccurrences(of: "Panne · ", with: "panne ")) (\(Fmt.duration(cause.duration)))"
            }
            lines.append(line + ".")
        }

        if r.breakdownCount == 0 {
            if r.activeDuration >= 1800 { lines.append("Aucune panne sur ce poste.") }
        } else {
            let ranked = r.machines.filter { $0.downtime > 0 }.sorted { $0.downtime > $1.downtime }
            if let worst = ranked.first {
                let count = worst.breakdowns.count
                var line = "\(worst.machine.name) : \(Fmt.duration(worst.downtime)) d'arrêt"
                if count > 0 { line += " (\(Fmt.plural(count, "panne", "pannes")))" }
                if ranked.count > 1, r.totalDowntime > 0 {
                    line += ", \(Fmt.percent(worst.downtime / r.totalDowntime)) du total"
                }
                lines.append(line + ".")
            }
        }

        if let reason = r.reasons.first(where: { $0.reason != noReasonLabel }) {
            lines.append("Cause principale : \(reason.reason) (\(reason.count)×).")
        }

        if let peak = r.hours.max(by: { $0.incidents < $1.incidents }), peak.incidents >= 3 {
            lines.append("Pic d'incidents entre \(peak.hour) h et \(peak.hour + 1) h (\(peak.incidents)).")
        }

        if r.conveyorCount > 0 {
            var line = "\(Fmt.plural(r.conveyorCount, "déblocage", "déblocages")) de convoyeur"
            if r.conveyorCount >= 2, r.activeDuration > 0 {
                line += ", soit un toutes les \(Fmt.duration(r.activeDuration / Double(r.conveyorCount)))"
            }
            lines.append(line + ".")
        }

        if let top = r.consumables.filter({ $0.refills >= 2 }).max(by: { $0.refills < $1.refills }),
           let average = top.averageRefillInterval {
            lines.append("\(top.consumable.name) (\(top.machineName)) : \(top.refills) remplissages, un toutes les \(Fmt.duration(average)).")
        }

        if r.cleaningCount > 0, r.totalCleaningTime > 0 {
            let machines = r.machines.filter { $0.cleaningTime > 0 }.map(\.machine.name)
            lines.append("Nettoyage : \(Fmt.duration(r.totalCleaningTime)) de machine à l'arrêt (\(machines.joined(separator: ", "))).")
        }

        if r.toilet.count > 0 {
            lines.append("Toilettes : \(r.toilet.count) fois, \(Fmt.duration(r.toilet.total)) au total.")
        }
        return lines
    }

    public static func period(_ r: PeriodReport) -> [String] {
        var lines: [String] = []
        guard !r.days.isEmpty else { return lines }

        if let availability = r.availability {
            var line = "Disponibilité moyenne : \(Fmt.percent(availability))"
            if let previous = r.previousAvailability {
                let delta = Int(((availability - previous) * 100).rounded())
                if delta >= 1 {
                    line += ", en hausse de \(delta) pt\(delta > 1 ? "s" : "") sur la période précédente"
                } else if delta <= -1 {
                    line += ", en baisse de \(-delta) pt\(delta < -1 ? "s" : "") sur la période précédente"
                } else {
                    line += ", stable sur la période précédente"
                }
            }
            lines.append(line + ".")
        }

        if let total = r.parcelTotal, let perShift = r.parcelsPerShift {
            var line = "Colis : \(Fmt.number(total)) sur \(Fmt.plural(r.parcelDays.count, "poste", "postes")), \(Fmt.rate(perShift)) par poste en moyenne"
            if let rate = r.parcelsPerRunningHour { line += ", \(Fmt.rate(rate)) par heure de marche" }
            lines.append(line + ".")
            if let lost = r.parcelsLostEstimate, lost > 0 {
                lines.append("Les arrêts de prod ont coûté environ \(Fmt.number(lost)) colis sur la période.")
            }
        }

        if r.stopCount > 0, r.stopDuration > 0 {
            var line = "Prod perdue : \(Fmt.duration(r.stopDuration))"
            if let running = r.productionAvailability { line += " (prod en marche \(Fmt.percent(running)) du temps)" }
            if let cause = r.stopCauses.first {
                line += " ; 1re cause : \(cause.cause.replacingOccurrences(of: "Panne · ", with: "panne ")), \(Fmt.duration(cause.duration))"
            }
            lines.append(line + ".")
            if r.breakdownCount > 0 {
                let share = Double(r.breakdownsStoppingProd) / Double(r.breakdownCount)
                lines.append("\(Fmt.percent(share)) des pannes ont stoppé la prod.")
            }
        }

        let ranked = r.machines.filter { $0.downtime > 0 }.sorted { $0.downtime > $1.downtime }
        if let worst = ranked.first, r.totalDowntime > 0 {
            if ranked.count > 1 {
                lines.append("\(worst.machine.name) concentre \(Fmt.percent(worst.downtime / r.totalDowntime)) du temps d'arrêt (\(Fmt.duration(worst.downtime))).")
            } else {
                lines.append("\(worst.machine.name) : \(Fmt.duration(worst.downtime)) d'arrêt sur la période.")
            }
        } else if r.activeDuration > 0 {
            lines.append("Aucune panne sur la période.")
        }

        if let reason = r.reasons.first(where: { $0.reason != noReasonLabel }) {
            lines.append("Cause n°1 : \(reason.reason) — \(Fmt.plural(reason.count, "panne", "pannes")), \(Fmt.duration(reason.downtime)).")
        }

        if let mttr = r.mttr, let median = r.medianRepair, r.repairDurations.count >= 2 {
            lines.append("Une panne dure en moyenne \(Fmt.duration(mttr)) (médiane \(Fmt.duration(median))).")
        }

        if let peak = r.hours.max(by: { $0.incidents < $1.incidents }), peak.incidents >= 3 {
            lines.append("Les incidents culminent entre \(peak.hour) h et \(peak.hour + 1) h.")
        }

        if r.days.count >= 7 {
            let busy = r.weekdays.filter { $0.days >= 2 }.max { $0.incidentsPerDay < $1.incidentsPerDay }
            if let busy, busy.incidentsPerDay > 0 {
                let average = String(format: "%.1f", busy.incidentsPerDay).replacingOccurrences(of: ".", with: ",")
                lines.append("Le \(busy.label) est le jour le plus chargé : \(average) incidents par poste en moyenne.")
            }
        }

        if let pallet = r.consumables.filter({ $0.palletIntervals.count >= 1 }).max(by: { $0.pallets < $1.pallets }),
           let average = pallet.averagePalletInterval {
            let unit = pallet.consumable.supplyUnit
            lines.append("\(Fmt.capitalized(unit.indefinite)) \(Fmt.ofNoun(pallet.consumable.name)) (\(pallet.machineName)) tient en moyenne \(Fmt.duration(average)).")
        }

        if r.cleaningCount > 0, r.totalCleaningTime > 0 {
            let average = r.totalCleaningTime / Double(r.cleaningCount)
            lines.append("Nettoyages : \(r.cleaningCount), \(Fmt.duration(average)) de machine à l'arrêt en moyenne.")
        }

        if r.conveyorCount > 0 {
            let perDay = Double(r.conveyorCount) / Double(r.days.count)
            let text = String(format: "%.1f", perDay).replacingOccurrences(of: ".", with: ",")
            lines.append("Convoyeur : \(text) déblocages par poste en moyenne.")
        }

        if r.toilet.count > 0, let average = r.toilet.average {
            let perDay = Double(r.toilet.count) / Double(r.days.count)
            let text = String(format: "%.1f", perDay).replacingOccurrences(of: ".", with: ",")
            lines.append("Toilettes : \(text) fois par poste, \(Fmt.duration(average)) en moyenne.")
        }
        return lines
    }
}
