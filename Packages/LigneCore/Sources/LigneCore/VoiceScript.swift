import Foundation

/// Phrases des annonces vocales du guidage, écrites pour être dites (« 13 h 11 », « le RER B »),
/// courtes comme celles d'un GPS : une consigne, puis l'info utile.
public enum VoiceScript {
    /// « 13 h 11 », « 9 h 05 » ; dans les autres langues « 13:11 », que leurs voix lisent comme une heure.
    public static func time(_ date: Date) -> String {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = NavitiaDate.timeZone
        let c = calendar.dateComponents([.hour, .minute], from: date)
        let h = c.hour ?? 0, m = c.minute ?? 0
        guard L10n.language == "fr" else { return String(format: "%d:%02d", h, m) }
        return m == 0 ? "\(h) heures" : String(format: "%d h %02d", h, m)
    }

    /// « 1 minute », « 5 minutes », « moins d'une minute ».
    public static func minutes(_ seconds: TimeInterval) -> String {
        let n = LigneFormat.minutes(seconds)
        if seconds < 45 || n < 1 { return tr("moins d'une minute") }
        return n == 1 ? tr("1 minute") : tr("%@ minutes", n)
    }

    /// « 1 arrêt », « 3 arrêts ».
    public static func stops(_ n: Int) -> String {
        n <= 1 ? tr("1 arrêt") : tr("%@ arrêts", n)
    }

    /// « le RER B », « le métro 9 », « le bus 20 », « le tram T3a », « le Transilien L ».
    public static func line(_ line: LineInfo) -> String {
        switch line.mode {
        case .metro: return tr("le métro %@", line.code)
        case .rer: return tr("le RER %@", line.code)
        case .tram: return tr("le tram %@", line.code.uppercased().hasPrefix("T") ? line.code : "T" + line.code)
        case .bus: return line.modeName.localizedCaseInsensitiveContains("noctilien") ? tr("le Noctilien %@", line.code) : tr("le bus %@", line.code)
        default: return tr("le %@", line.displayName)
        }
    }

    static func place(_ name: String) -> String { LigneFormat.shortName(name) }

    static func capitalized(_ text: String) -> String {
        text.prefix(1).uppercased() + text.dropFirst()
    }

    /// Où monter : « voie 2 » si elle est connue, sinon la direction.
    static func boarding(_ leg: Leg, info: BoardingInfo?) -> String {
        guard let line = leg.line else { return "" }
        var text = tr("%@ direction %@", Self.line(line), place(line.shortDirection))
        if let platform = info?.platform { text += tr(", voie %@", platform) }
        return text
    }

    /// Au lancement du guidage.
    public static func start(journey: Journey, now: Date) -> String {
        let destination = journey.destination.map { place($0.name) } ?? tr("votre destination")
        var text = trSpoken("C'est parti pour %@. Arrivée prévue à %@.", destination, time(journey.arrival))
        if let first = journey.transitLegs.first, let line = first.line, let stop = first.boardingStop {
            text += trSpoken(" Prenez %@ à %@, départ à %@.", Self.line(line), place(stop.name), time(first.departure))
        }
        return text
    }

    /// À chaque nouvelle étape du trajet.
    public static func step(progress p: TripProgress, journey: Journey, boarding info: BoardingInfo?, now: Date) -> String? {
        switch p.phase {
        case .riding:
            guard let leg = p.leg, let line = leg.line, let alight = leg.alightingStop else { return nil }
            return riding(line, alighting: alight, remaining: p.stopsRemaining ?? 0)
        case .walking:
            guard let leg = p.leg else { return nil }
            if let next = p.nextTransitLeg, let stop = next.boardingStop {
                return trSpoken("Marchez jusqu'à %@, %@. Puis %@.", place(stop.name), minutes(leg.arrival.timeIntervalSince(now)), boarding(next, info: info))
            }
            return trSpoken("Marchez jusqu'à %@, %@.", place(p.targetName), minutes(leg.arrival.timeIntervalSince(now)))
        case .transfer:
            guard let next = p.nextTransitLeg else { return nil }
            return trSpoken("Correspondance : prenez %@, départ à %@.", boarding(next, info: info), time(next.departure))
        case .waiting:
            guard let next = p.nextTransitLeg, let line = next.line else { return nil }
            let wait = next.departure.timeIntervalSince(now)
            return trSpoken("Prochain départ : %@ direction %@, dans %@%@.", Self.line(line), place(line.shortDirection), minutes(wait), info?.platform.map { tr(", voie %@", $0) } ?? "")
        case .notStarted:
            return nil
        case .arrived:
            return arrived(journey)
        }
    }

    /// À bord : la ligne, où descendre et dans combien d'arrêts.
    static func riding(_ line: LineInfo, alighting: StopTime, remaining: Int) -> String {
        trSpoken("Vous êtes dans %@. Descendez à %@, dans %@.", Self.line(line), place(alighting.name), stops(remaining))
    }

    /// La rame s'arrête à une station.
    public static func docked(at stop: StopTime, remaining: Int, isAlighting: Bool) -> String? {
        if isAlighting { return trSpoken("%@. Descendez ici.", place(stop.name)) }
        guard remaining <= 3 else { return nil }
        return remaining == 1
            ? trSpoken("%@. Vous descendez au prochain arrêt.", place(stop.name))
            : trSpoken("%@. Encore %@.", place(stop.name), stops(remaining))
    }

    /// La rame repart vers l'arrêt où l'on descend.
    public static func nextIsAlighting(_ stop: StopTime) -> String {
        trSpoken("Prochain arrêt : %@. Préparez-vous à descendre.", place(stop.name))
    }

    /// Sur le quai, le bon : la rame à prendre.
    public static func onPlatform(leg: Leg, info: BoardingInfo?, now: Date) -> String? {
        guard let line = leg.line else { return nil }
        return trSpoken("%@. %@ direction %@ part dans %@.", line.mode.arrivedLabel, capitalized(Self.line(line)), place(line.shortDirection), minutes(leg.departure.timeIntervalSince(now)))
    }

    /// La rame à prendre entre en station.
    public static func trainArriving(_ leg: Leg) -> String? {
        guard let line = leg.line else { return nil }
        return trSpoken("%@ arrive. Montez.", capitalized(Self.line(line)))
    }

    /// L'heure d'arrivée a bougé.
    public static func arrivalChanged(_ journey: Journey, by delay: TimeInterval) -> String {
        let late = delay > 0
        let amount = minutes(abs(delay))
        return late
            ? trSpoken("Retard de %@. Arrivée prévue à %@.", amount, time(journey.arrival))
            : trSpoken("Vous avez %@ d'avance. Arrivée prévue à %@.", amount, time(journey.arrival))
    }

    public static func arrived(_ journey: Journey) -> String {
        guard let destination = journey.destination else { return trSpoken("Vous êtes arrivé. Bonne journée !") }
        return trSpoken("Vous êtes arrivé à %@. Bonne journée !", place(destination.name))
    }

    /// Les phrases que le guidage de ce trajet dira presque à coup sûr, sans heure ni minute qui bouge : la rame à
    /// prendre qui arrive, à bord, les trois derniers arrêts, la descente, l'arrivée. Les voix naturelles les
    /// préparent en ligne au départ, pour les avoir même sous terre ; la première section d'abord.
    public static func predictable(for journey: Journey) -> [String] {
        var phrases: [String] = []
        for leg in journey.transitLegs {
            if let arriving = trainArriving(leg) { phrases.append(arriving) }
            let n = leg.stops.count
            guard n >= 2, let line = leg.line, let alighting = leg.alightingStop else { continue }
            phrases.append(riding(line, alighting: alighting, remaining: n - 1))
            for k in max(0, n - 4)...(n - 2) {
                if let text = docked(at: leg.stops[k], remaining: n - 1 - k, isAlighting: false) { phrases.append(text) }
            }
            phrases.append(nextIsAlighting(alighting))
            if let text = docked(at: alighting, remaining: 0, isAlighting: true) { phrases.append(text) }
        }
        phrases.append(arrived(journey))
        var seen = Set<String>()
        return phrases.filter { seen.insert($0).inserted }
    }

    /// Un message (info trafic, recalcul) dit sans ce qui ne se prononce pas bien.
    public static func spoken(_ text: String) -> String {
        text.replacingOccurrences(of: "·", with: ",")
            .replacingOccurrences(of: "→", with: "vers")
            .replacingOccurrences(of: " : ", with: ". ")
    }
}
