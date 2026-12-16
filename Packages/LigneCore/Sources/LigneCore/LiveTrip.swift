import Foundation

// MARK: - Retards en temps réel

public enum Realtime {
    /// Écart entre l'heure en temps réel du véhicule prévu et l'heure actuellement retenue.
    ///
    /// Le véhicule est retrouvé parmi les passages par son horaire théorique (± `tolerance`),
    /// pour ne jamais confondre la rame prévue avec la suivante.
    public static func delta(plannedBase: Date?, current: Date, in passages: [Departure], tolerance: TimeInterval = 90) -> TimeInterval? {
        guard let reference = plannedBase else { return nil }
        let match = passages
            .filter { $0.baseTime != nil && abs($0.baseTime!.timeIntervalSince(reference)) <= tolerance }
            .min { abs($0.baseTime!.timeIntervalSince(reference)) < abs($1.baseTime!.timeIntervalSince(reference)) }
        guard let match else { return nil }
        return match.time.timeIntervalSince(current)
    }

    /// Notre rame parmi les prochains passages à l'arrêt `stopIndex` de `leg`.
    ///
    /// Dans l'ordre : même rame (identifiant Navitia), même numéro de train, puis même horaire
    /// théorique (± 90 s) **et** même direction. À un arrêt RER partagé par les deux sens,
    /// le train d'en face a souvent un horaire voisin : sans la direction, on le prenait pour le nôtre.
    public static func passage(of leg: Leg, at stopIndex: Int, arrival: Bool = true, in passages: [Departure], tolerance: TimeInterval = 90) -> Departure? {
        guard leg.stops.indices.contains(stopIndex) else { return nil }
        let stop = leg.stops[stopIndex]
        let reference = arrival
            ? stop.baseArrival ?? stop.baseDeparture ?? stop.arrival
            : stop.baseDeparture ?? stop.baseArrival ?? stop.departure
        func gap(_ p: Departure) -> TimeInterval { abs((p.baseTime ?? p.time).timeIntervalSince(reference)) }
        // Deux rames identifiées différemment ne sont pas la même rame.
        func otherVehicle(_ p: Departure) -> Bool {
            guard let ours = leg.vehicleJourneyID, let theirs = p.vehicleJourneyID else { return false }
            return baseVehicleJourney(ours) != baseVehicleJourney(theirs)
        }

        if let ours = leg.vehicleJourneyID.map(baseVehicleJourney) {
            if let exact = passages.filter({ $0.vehicleJourneyID.map(baseVehicleJourney) == ours }).min(by: { gap($0) < gap($1) }) {
                return exact
            }
        }
        if let trip = leg.tripName, identifiesTrip(trip, line: leg.line, in: passages) {
            // Bus, tram : jamais plus de 10 min d'écart sur l'horaire théorique (au-delà, c'est la course suivante).
            let window: TimeInterval = leg.line?.mode.sharesTheRoad == true ? 600 : 1800
            if let same = passages.filter({ $0.tripName == trip && gap($0) <= window && !otherVehicle($0) }).min(by: { gap($0) < gap($1) }) {
                return same
            }
        }
        let candidates = passages.filter { p in
            guard let base = p.baseTime, abs(base.timeIntervalSince(reference)) <= tolerance, !otherVehicle(p) else { return false }
            if let ours = leg.tripName, let theirs = p.tripName, ours != theirs { return false }
            return sameDirection(leg.line, p)
        }
        return candidates.min { gap($0) < gap($1) }
    }

    /// Le « numéro de course » désigne-t-il une seule course ? Pour un bus ou un tram, Navitia y met souvent le nom de
    /// la ligne, commun à toutes ses courses : porté par des passages à plus de 10 min l'un de l'autre, il ne désigne
    /// pas la nôtre. En bus, la course suivante, 30 min plus tard, était prise pour la nôtre (« +30 min » de retard).
    static func identifiesTrip(_ trip: String, line: LineInfo?, in passages: [Departure]) -> Bool {
        guard line?.mode.sharesTheRoad == true else { return true }
        let times = passages.filter { $0.tripName == trip }.map { $0.baseTime ?? $0.time }
        guard let first = times.min(), let last = times.max() else { return true }
        return last.timeIntervalSince(first) <= 600
    }

    /// Écart (en secondes) entre l'heure en temps réel de notre rame à l'arrêt `stopIndex` et l'heure retenue.
    /// `nil` si la rame n'est pas retrouvée ou si l'écart est invraisemblable. `realtimeOnly` : seulement d'après une
    /// heure suivie en temps réel. Un horaire théorique ne dit rien du retard : il défaisait un retard déjà constaté,
    /// ou recalait le trajet sur une autre course.
    public static func delta(of leg: Leg, at stopIndex: Int, arrival: Bool = true, in passages: [Departure], realtimeOnly: Bool = false) -> TimeInterval? {
        guard let match = passage(of: leg, at: stopIndex, arrival: arrival, in: passages), !realtimeOnly || match.isRealtime else { return nil }
        let stop = leg.stops[stopIndex]
        let delta = match.time.timeIntervalSince(arrival ? stop.arrival : stop.departure)
        // Rame reconnue avec certitude (même rame, ou même numéro de train hors bus et tram, où ce numéro est souvent
        // celui de la ligne) : on accepte un gros retard. Sinon, prudence.
        let sameVehicle = leg.vehicleJourneyID.map(baseVehicleJourney).map { $0 == match.vehicleJourneyID.map(baseVehicleJourney) } ?? false
        let sameTrip = leg.tripName != nil && match.tripName == leg.tripName && leg.line?.mode.sharesTheRoad != true
        return abs(delta) <= (sameVehicle || sameTrip ? 3600 : 900) ? delta : nil
    }

    /// Notre rame n'apparaît plus aux prochaines arrivées alors que les suivantes y sont,
    /// et elle devait arriver d'un instant à l'autre : elle est déjà arrivée (ou repartie).
    public static func hasPassed(_ leg: Leg, stopIndex: Int, in passages: [Departure], now: Date, horizon: TimeInterval = 240) -> Bool {
        guard leg.stops.indices.contains(stopIndex), passage(of: leg, at: stopIndex, in: passages) == nil else { return false }
        let stop = leg.stops[stopIndex]
        guard stop.arrival <= now.addingTimeInterval(horizon) else { return false }
        let reference = stop.baseArrival ?? stop.arrival
        // Une rame plus tardive, dans notre sens, prouve que la liste couvre bien notre horaire.
        return passages.contains { p in
            sameDirection(leg.line, p) && (p.baseTime ?? p.time) > reference.addingTimeInterval(30)
        }
    }

    /// Le temps réel prouve-t-il que notre véhicule a quitté l'arrêt de montée ? Annoncé parti (en temps réel), ou
    /// absent alors que les suivants, en temps réel, le sont. Des horaires seuls ne prouvent rien : un bus en retard
    /// sans suivi n'y figure plus une fois son heure passée. En bus : « bus raté » 21 s avant qu'il arrive.
    public static func hasLeft(_ leg: Leg, in passages: [Departure], now: Date) -> Bool {
        guard passages.contains(where: \.isRealtime) else { return false }
        if let ours = passage(of: leg, at: 0, arrival: false, in: passages) {
            return ours.isRealtime && ours.time < now.addingTimeInterval(-20)
        }
        return hasPassed(leg, stopIndex: 0, in: passages, now: now)
    }

    /// Bus, tram : l'arrivée annoncée par le temps réel tient-elle debout, vu où le GPS place le véhicule ?
    /// De là, les temps de parcours prévus donnent une arrivée ; une annonce qui s'en écarte de plus de 5 min (ou de
    /// 60 % du temps restant, sur un long trajet) vient d'une autre course ou d'une erreur du transporteur.
    /// Un bus resté à l'heure : +29 min, puis −9, −5, +6 et +3 min annoncés ; le RER d'après était déclaré
    /// compromis et la correspondance bougeait sans cesse. `true` quand on ne peut pas juger (pas de GPS précis,
    /// loin de la ligne, rail : son temps réel est fiable et la rame peut être retenue plus loin).
    public static func isPlausibleOnTheRoad(arrival: Date, leg: Leg, position: Coordinate, accuracy: Double, now: Date) -> Bool {
        guard leg.kind == .transit, leg.line?.mode.sharesTheRoad == true, accuracy <= 50,
              let remaining = leg.plannedTimeRemaining(from: position, accuracy: accuracy) else { return true }
        return abs(arrival.timeIntervalSince(now.addingTimeInterval(remaining))) <= max(300, 0.6 * remaining)
    }

    /// Métro, tram, navettes : on ne sait pas dans quelle rame on est monté (celle qui venait), seulement
    /// où on en est. Notre rame est le passage annoncé (même ligne, même sens) le plus proche de l'heure
    /// estimée, à condition d'en être assez près pour ne pas la confondre avec la précédente ou la
    /// suivante : moins de 40 % de l'écart avec ses voisines, et jamais plus de `window`.
    /// Une rame déjà arrivée a disparu de la liste : la suivante, une rame plus loin, n'est pas retenue.
    public static func nearestPassage(to estimate: Date, line: LineInfo?, in passages: [Departure], window: TimeInterval = 150) -> Departure? {
        let ours = passages.filter { sameDirection(line, $0) }.sorted { $0.time < $1.time }
        guard let index = ours.indices.min(by: {
            abs(ours[$0].time.timeIntervalSince(estimate)) < abs(ours[$1].time.timeIntervalSince(estimate))
        }) else { return nil }
        let match = ours[index]
        var limit = window
        // Deux annonces à moins de 20 s d'écart sont la même rame (deux sources) : pas une voisine.
        if let before = ours[..<index].last(where: { match.time.timeIntervalSince($0.time) >= 20 }) {
            limit = min(limit, 0.4 * match.time.timeIntervalSince(before.time))
        }
        if let after = ours[(index + 1)...].first(where: { $0.time.timeIntervalSince(match.time) >= 20 }) {
            limit = min(limit, 0.4 * after.time.timeIntervalSince(match.time))
        }
        return abs(match.time.timeIntervalSince(estimate)) <= limit ? match : nil
    }

    /// Métro, tram, navettes : la première rame annoncée (même ligne, même sens) qui part après `readyAt`,
    /// l'heure où l'on sera sur le quai. C'est elle qu'on prendra, quelle que soit celle de l'itinéraire.
    public static func firstCatchable(after readyAt: Date, line: LineInfo?, in passages: [Departure]) -> Departure? {
        passages.filter { $0.time >= readyAt && sameDirection(line, $0) }.min { $0.time < $1.time }
    }

    /// La rame qu'on prendra : la première qui part une fois sur le quai (`readyAt`, à 20 s près), mais
    /// jamais plus de 2 min 30 avant celle de l'itinéraire (`planned`). Guidage lancé 20 min en avance
    /// pour un métro calé sur un RER : on ne suppose pas qu'on saute dans la première rame venue ;
    /// si on la prend quand même, capteurs, Wi-Fi ou bouton le diront.
    public static func catchableTrain(planned: Date, readyAt: Date, line: LineInfo?, in passages: [Departure],
                                      margin: TimeInterval = 20, maxAdvance: TimeInterval = 150) -> Departure? {
        let earliest = max(readyAt.addingTimeInterval(-margin), planned.addingTimeInterval(-maxAdvance))
        return firstCatchable(after: earliest, line: line, in: passages)
    }

    /// « vehicle_journey:IDFM:…:RealTime:123 » → « vehicle_journey:IDFM:… » : la rame modifiée en temps réel
    /// garde l'identifiant de la rame prévue avant ce suffixe.
    static func baseVehicleJourney(_ id: String) -> String {
        for marker in [":RealTime:", ":modified:", ":Adapted:", ":adapted:"] {
            if let range = id.range(of: marker) { return String(id[..<range.lowerBound]) }
        }
        return id
    }

    public static func sameDirection(_ line: LineInfo?, _ passage: Departure) -> Bool {
        guard let line else { return true }
        if let id = line.id, let other = passage.line.id, id != other { return false }
        let ours = [line.shortDirection, line.headsign ?? ""].map(fold).filter { !$0.isEmpty }
        let theirs = [passage.direction, passage.line.shortDirection, passage.line.headsign ?? ""].map(fold).filter { !$0.isEmpty }
        guard !ours.isEmpty, !theirs.isEmpty else { return true }
        return ours.contains { a in theirs.contains { b in a == b || (min(a.count, b.count) >= 4 && (a.contains(b) || b.contains(a))) } }
    }

    static func fold(_ text: String) -> String {
        let short = text.range(of: " (").map { String(text[..<$0.lowerBound]) } ?? text
        return short.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: Locale(identifier: "fr_FR"))
            .trimmingCharacters(in: .whitespaces)
    }
}

extension Journey {
    /// Applique un retard à partir de l'arrêt `stop` de la section `legIndex`.
    ///
    /// La marche et l'attente qui suivent sont remises bout à bout derrière (`relayConnection`), mais
    /// pas la prochaine ligne : elle ne nous attend pas. Si la correspondance devient impossible,
    /// `firstBrokenConnection(after:)` le signale.
    public func delayed(by delta: TimeInterval, fromLeg legIndex: Int, stop: Int = 0) -> Journey {
        guard abs(delta) >= 1, legs.indices.contains(legIndex) else { return self }
        var copy = self
        copy.legs[legIndex] = legs[legIndex].retimed(by: delta, fromStop: stop)
        // En avance : les arrêts d'avant ne peuvent pas être plus tardifs que celui-ci (horaires dans l'ordre).
        if delta < 0, stop > 0, copy.legs[legIndex].stops.indices.contains(stop) {
            copy.legs[legIndex].clampStops(before: stop, notAfter: copy.legs[legIndex].stops[stop].arrival)
        }
        let next = copy.relayConnection(after: legIndex)
        if next >= legs.count, let before = legs.last?.arrival, let after = copy.legs.last?.arrival {
            copy.arrival += after.timeIntervalSince(before)
        }
        if legIndex == 0 && stop == 0 { copy.departure += delta }
        return copy
    }

    /// Remet bout à bout ce qui suit la section `legIndex` jusqu'à la prochaine ligne : la marche (ou la
    /// correspondance) part à l'arrivée de la section d'avant et garde sa durée prévue (on ne marche pas plus
    /// vite parce que le bus est en retard) ; l'attente au quai va de là au départ de la ligne suivante, rien
    /// si la marche finit après (correspondance cassée). Une marche décalée seule, sans la section d'avant,
    /// finissait avant l'arrivée du bus (bus puis RER) : l'écran passait de « dans le bus » à « en attente du
    /// RER » sans jamais montrer la correspondance. Renvoie l'index de la prochaine ligne (`legs.count` sans).
    @discardableResult
    mutating func relayConnection(after legIndex: Int) -> Int {
        guard legs.indices.contains(legIndex) else { return legs.count }
        var end = legs[legIndex].arrival
        var index = legIndex + 1
        while index < legs.count, legs[index].kind != .transit {
            let leg = legs[index]
            legs[index] = leg.retimed(by: end.timeIntervalSince(leg.departure))
            if leg.kind == .wait, index + 1 < legs.count, legs[index + 1].kind == .transit {
                legs[index].arrival = max(end, legs[index + 1].departure)
            }
            end = legs[index].arrival
            index += 1
        }
        return index
    }

    /// Avant de monter : la rame à prendre part à `time`, plus tôt ou plus tard que prévu (temps réel, ou
    /// rame d'avant au métro). Une rame plus tôt écourte l'attente au quai : sinon elle durerait encore alors
    /// que la rame est partie avec nous.
    ///
    /// Ce n'est qu'une annonce, pas une montée : la marche et la ligne d'avant gardent leurs heures. Les
    /// ramener avant ce départ (comme quand on est vraiment à bord) faisait finir la correspondance à pied
    /// avant même l'arrivée du bus. Si elles finissent trop tard, `firstBrokenConnection` le signale.
    public func boardingRetimed(legIndex: Int, departingAt time: Date) -> Journey {
        guard legs.indices.contains(legIndex) else { return self }
        var copy = delayed(by: time.timeIntervalSince(legs[legIndex].departure), fromLeg: legIndex)
        copy.shortenWait(before: legIndex)
        copy.departure = min(copy.departure, copy.legs[legIndex].departure)
        return copy
    }

    /// L'attente au quai juste avant la section `index` finit au plus tard à son départ (jamais avant son début).
    mutating func shortenWait(before index: Int) {
        guard legs.indices.contains(index), index > 0, legs[index - 1].kind == .wait else { return }
        let wait = legs[index - 1]
        legs[index - 1].arrival = max(wait.departure, min(wait.arrival, legs[index].departure))
    }

    /// Même itinéraire (mêmes lignes, mêmes arrêts de montée, départs à 2 min près) : un recalcul qui
    /// retombe dessus ne doit ni notifier ni prévenir les proches.
    public func isSameRoute(as other: Journey, tolerance: TimeInterval = 120) -> Bool {
        let a = transitLegs, b = other.transitLegs
        guard a.count == b.count else { return false }
        return zip(a, b).allSatisfy { x, y in
            x.line?.id == y.line?.id && x.line?.code == y.line?.code
                && LigneFormat.shortName(x.boardingStop?.name ?? "") == LigneFormat.shortName(y.boardingStop?.name ?? "")
                && abs(x.departure.timeIntervalSince(y.departure)) <= tolerance
        }
    }

    /// Heure à partir de laquelle on peut monter dans la section `index` d'après l'horaire : fin de la marche,
    /// de la correspondance ou de la ligne d'avant (jamais avant `now`).
    public func readyTime(forLeg index: Int, now: Date) -> Date {
        guard legs.indices.contains(index),
              let previous = legs[..<index].last(where: { $0.kind != .wait && $0.duration > 0 }) else { return now }
        return max(now, previous.arrival)
    }

    /// Index de la première ligne à prendre qu'on ne peut plus attraper.
    public func firstBrokenConnection(after now: Date, margin: TimeInterval = 20) -> Int? {
        for index in legs.indices where legs[index].kind == .transit && legs[index].departure > now {
            guard let previous = legs[..<index].last(where: { $0.kind != .wait && $0.duration > 0 }) else { continue }
            if previous.arrival > legs[index].departure.addingTimeInterval(margin) { return index }
        }
        return nil
    }
}

// MARK: - Textes du guidage (écran verrouillé, partage)

/// Textes courts décrivant l'étape en cours, communs à la Live Activity et à la page partagée.
public struct TripTexts: Equatable, Sendable {
    public var phase: String
    public var line: LineInfo?
    public var caption: String
    public var headline: String
    public var bigValue: String
    public var bigUnit: String
    public var next: String?

    public static func make(progress p: TripProgress, journey: Journey, now: Date) -> TripTexts {
        let line = p.phase == .riding ? p.leg?.line : p.nextTransitLeg?.line
        let target = LigneFormat.shortName(p.targetName)
        var texts = TripTexts(phase: p.phase.rawValue, line: line, caption: "", headline: target, bigValue: "", bigUnit: "min", next: nil)
        // En marche vers la première ligne, ou avant l'heure de partir : « Partez dans », puis « À pied jusqu'à
        // l'arrêt », avec l'heure de passage de la ligne (comme la carte du haut, sans le GPS).
        var approach: TransferGuide?

        switch p.phase {
        case .riding:
            let stops = p.stopsRemaining ?? 0
            texts.caption = tr("Descendez à")
            texts.bigValue = "\(stops)"
            texts.bigUnit = stops <= 1 ? tr("arrêt") : tr("arrêts")
        case .walking:
            texts.caption = tr("Marchez jusqu'à")
            texts.bigValue = "\(max(1, LigneFormat.minutes(p.legEnd.timeIntervalSince(now))))"
            approach = TransferGuide.make(progress: p, distanceToQuay: nil, atQuay: false, platform: nil, now: now)
        case .transfer:
            texts.caption = tr("Correspondance · %@", line?.displayName ?? tr("à pied"))
            texts.bigValue = "\(max(1, LigneFormat.minutes(p.legEnd.timeIntervalSince(now))))"
        case .waiting:
            texts.caption = tr("Prochain départ · %@", line?.displayName ?? "")
            let departure = p.nextTransitLeg?.departure ?? p.legEnd
            texts.bigValue = "\(LigneFormat.minutes(departure.timeIntervalSince(now)))"
        case .notStarted:
            texts.caption = tr("Départ dans")
            texts.headline = target.isEmpty ? tr("Votre trajet") : target
            texts.bigValue = "\(LigneFormat.minutes(journey.departure.timeIntervalSince(now)))"
            approach = TransferGuide.make(progress: p, distanceToQuay: nil, atQuay: false, platform: nil, now: now)
        case .arrived:
            texts.caption = tr("Arrivé")
            texts.headline = journey.destination.map { LigneFormat.shortName($0.name) } ?? tr("Destination")
            texts.bigUnit = ""
        }

        if let approach {
            texts.caption = approach.caption
            texts.headline = approach.headline
            texts.bigValue = "\(approach.minutes)"
            texts.next = approach.departure
        } else if let nextLeg = p.nextLeg, p.phase != .arrived {
            if let nextLine = nextLeg.line {
                let stop = nextLeg.boardingStop.map { " · \(LigneFormat.shortName($0.name))" } ?? ""
                texts.next = tr("Ensuite %@%@", nextLine.displayName, stop)
            } else {
                texts.next = tr("Ensuite %@ à pied", LigneFormat.duration(nextLeg.duration))
            }
        }
        return texts
    }
}

// MARK: - Alertes programmées

public struct PlannedAlert: Equatable, Sendable {
    public var id: String
    public var date: Date
    public var title: String
    public var body: String
}

public enum TripAlerts {
    public static let alightPrefix = "ligne.alight."
    public static let leavePrefix = "ligne.leave."

    /// Une alerte par ligne empruntée, quand la rame quitte l'avant-dernier arrêt.
    public static func alighting(for journey: Journey) -> [PlannedAlert] {
        journey.legs.enumerated().compactMap { index, leg -> PlannedAlert? in
            guard leg.kind == .transit, let line = leg.line, let alight = leg.alightingStop, leg.stops.count >= 2 else { return nil }
            let trigger = leg.stops.count >= 3 ? leg.stops[leg.stops.count - 2].departure : leg.departure
            let rest = journey.legs[(index + 1)...]
            var body = tr("Préparez-vous à descendre du %@.", line.displayName)
            if let nextTransit = rest.first(where: { $0.kind == .transit }), let nextLine = nextTransit.line {
                let stop = nextTransit.boardingStop.map { tr(" à %@", LigneFormat.shortName($0.name)) } ?? ""
                body += tr(" Ensuite : %@%@, départ %@.", nextLine.displayName, stop, LigneFormat.time(nextTransit.departure))
            } else if let walk = rest.first(where: { $0.duration >= 60 }) {
                body += tr(" Ensuite : %@ à pied.", LigneFormat.duration(walk.duration))
            }
            return PlannedAlert(
                id: "\(alightPrefix)\(index)",
                date: trigger,
                title: tr("Prochain arrêt : %@", LigneFormat.shortName(alight.name)),
                body: body
            )
        }
    }

    /// « Pars maintenant » : `lead` secondes avant l'heure de départ du trajet.
    public static func leaveNow(for journey: Journey, lead: TimeInterval = 120) -> PlannedAlert? {
        guard let first = journey.transitLegs.first, let line = first.line else { return nil }
        let from = LigneFormat.shortName(first.boardingStop?.name ?? journey.origin?.name ?? "")
        return PlannedAlert(
            id: "\(leavePrefix)\(journey.id)",
            date: journey.departure.addingTimeInterval(-lead),
            title: tr("Pars maintenant"),
            body: tr("%@ à %@ depuis %@. Arrivée prévue %@.", line.displayName, LigneFormat.time(first.departure), from, LigneFormat.time(journey.arrival))
        )
    }
}

// MARK: - Partage

/// État du trajet envoyé au relais pour la page web suivie par un proche.
public struct TripShareSnapshot: Codable, Equatable, Sendable {
    public struct Line: Codable, Equatable, Sendable {
        public var code: String
        public var name: String
        public var color: String
        public var textColor: String
        public var round: Bool
    }

    public struct Position: Codable, Equatable, Sendable {
        public var lat: Double
        public var lon: Double
        public var estimated: Bool
    }

    public struct LegInfo: Codable, Equatable, Sendable {
        public var kind: String
        public var line: Line?
        public var from: String?
        public var to: String?
        public var departure: Date
        public var arrival: Date
        public var path: [[Double]]
    }

    public enum Status: String, Codable, Sendable { case active, arrived, stopped }

    public var status: Status
    public var sender: String?
    public var origin: String?
    public var destination: String
    public var departure: Date
    public var arrival: Date
    public var arrivalText: String
    public var delayMinutes: Double
    public var phase: String
    public var caption: String
    public var headline: String
    public var bigValue: String
    public var bigUnit: String
    public var next: String?
    public var line: Line?
    public var progress: Double
    public var position: Position?
    public var notice: String?
    public var demo: Bool
    /// Le tracé n'est envoyé qu'à la création et quand l'itinéraire change.
    public var legs: [LegInfo]?
    /// La langue de l'app (« fr », « en »…) : la page suivie par les proches s'affiche dans la même langue que les
    /// textes ci-dessus.
    public var language: String?

    public static func make(
        journey: Journey,
        progress: TripProgress,
        now: Date,
        status: Status,
        delay: TimeInterval,
        sender: String?,
        notice: String?,
        demo: Bool,
        includeLegs: Bool
    ) -> TripShareSnapshot {
        let texts = TripTexts.make(progress: progress, journey: journey, now: now)
        return TripShareSnapshot(
            status: status,
            sender: sender?.trimmingCharacters(in: .whitespaces).isEmpty == false ? sender : nil,
            origin: journey.origin.map { LigneFormat.shortName($0.name) },
            destination: journey.destination.map { LigneFormat.shortName($0.name) } ?? tr("Destination"),
            departure: journey.departure,
            arrival: journey.arrival,
            arrivalText: LigneFormat.time(journey.arrival),
            delayMinutes: (delay / 60).rounded(),
            phase: texts.phase,
            caption: texts.caption,
            headline: texts.headline,
            bigValue: texts.bigValue,
            bigUnit: texts.bigUnit,
            next: texts.next,
            line: texts.line.map(Self.line),
            progress: progress.journeyFraction,
            position: progress.position.map { Position(lat: rounded($0.latitude), lon: rounded($0.longitude), estimated: progress.positionIsEstimated) },
            notice: notice,
            demo: demo,
            legs: includeLegs ? journey.meaningfulLegs.map(legInfo) : nil,
            language: L10n.language
        )
    }

    static func line(_ info: LineInfo) -> Line {
        Line(code: info.code, name: info.displayName, color: info.colorHex, textColor: info.textColorHex, round: info.mode == .metro)
    }

    static func legInfo(_ leg: Leg) -> LegInfo {
        LegInfo(
            kind: leg.kind.rawValue,
            line: leg.line.map(line),
            from: (leg.boardingStop?.name ?? leg.from?.name).map(LigneFormat.shortName),
            to: (leg.alightingStop?.name ?? leg.to?.name).map(LigneFormat.shortName),
            departure: leg.departure,
            arrival: leg.arrival,
            path: decimate(leg.path, max: 80).map { [rounded($0.latitude), rounded($0.longitude)] }
        )
    }

    static func decimate(_ points: [Coordinate], max: Int) -> [Coordinate] {
        guard points.count > max, max >= 2 else { return points }
        let step = Double(points.count - 1) / Double(max - 1)
        return (0..<max).map { points[Int((Double($0) * step).rounded())] }
    }

    static func rounded(_ value: Double) -> Double {
        (value * 100_000).rounded() / 100_000
    }
}

// MARK: - Recalcul en route

extension Journey {
    /// Nouvel itinéraire calculé depuis le prochain arrêt, précédé du bout de trajet en cours
    /// dans la rame (pour que le guidage continue sans trou jusqu'à cet arrêt).
    public func splicing(ride leg: Leg, upToStop stopIndex: Int, then next: Journey) -> Journey {
        guard leg.stops.indices.contains(stopIndex), stopIndex > 0 else { return next }
        var ride = leg
        ride.stops = Array(leg.stops[...stopIndex])
        let end = leg.stops[stopIndex]
        ride.arrival = end.arrival
        ride.to = Place(id: end.id, name: end.name, kind: .stopPoint, coordinate: end.coordinate)
        if let target = end.coordinate, !leg.path.isEmpty {
            let cum = PolylineMath.cumulative(leg.path)
            let cut = PolylineMath.project(target, onto: leg.path, cumulative: cum)
            ride.path = zip(leg.path, cum).filter { $0.1 <= cut }.map { $0.0 } + [target]
        }
        // Le nouvel itinéraire continue dans la même rame : une seule section, pas « RER B puis RER B ».
        var rest = next.legs
        while let first = rest.first, first.kind != .transit, first.duration < 1 { rest.removeFirst() }
        if let first = rest.first, first.kind == .transit, let line = first.line, let ours = leg.line,
           (line.id != nil && line.id == ours.id) || (line.mode == ours.mode && line.code == ours.code),
           let boarding = first.boardingStop,
           boarding.id == end.id || LigneFormat.shortName(boarding.name) == LigneFormat.shortName(end.name),
           first.departure.timeIntervalSince(end.arrival) <= 180 {
            var merged = ride
            merged.stops[merged.stops.count - 1].departure = boarding.departure
            merged.stops += first.stops.dropFirst()
            merged.arrival = first.arrival
            merged.to = first.to
            merged.path = ride.path + first.path
            merged.isRealtime = ride.isRealtime || first.isRealtime
            rest[0] = merged
            return Journey(
                id: next.id,
                departure: min(leg.departure, next.departure),
                arrival: next.arrival,
                transfers: next.transfers,
                walkingDuration: next.walkingDuration,
                fareCents: next.fareCents,
                status: next.status,
                legs: rest
            )
        }
        return Journey(
            id: next.id,
            departure: min(leg.departure, next.departure),
            arrival: next.arrival,
            transfers: next.transfers + (next.transitLegs.first?.line?.id == leg.line?.id ? 0 : 1),
            walkingDuration: next.walkingDuration,
            fareCents: next.fareCents,
            status: next.status,
            legs: [ride] + next.legs
        )
    }

    /// Recalcul depuis la rame : parmi les itinéraires trouvés depuis la prochaine gare, celui qui continue
    /// dans notre rame (même ligne, départ de cette gare à l'heure de notre rame à 5 min près), sauf si un
    /// autre arrive au moins 3 min plus tôt ; sinon le plus rapide de ceux qui partent après notre arrivée
    /// à cette gare. Sans quoi, d'un horaire recalé un peu tard, notre propre RER passe pour raté et on
    /// propose le suivant, une heure plus tard le dimanche.
    public static func bestContinuation(_ options: [Journey], ride: Leg, nextStop index: Int) -> Journey? {
        guard ride.stops.indices.contains(index), let ours = ride.line else { return options.min { $0.arrival < $1.arrival } }
        let stop = ride.stops[index]
        func continuesOurTrain(_ journey: Journey) -> TimeInterval? {
            guard let first = journey.transitLegs.first, let line = first.line,
                  (line.id != nil && line.id == ours.id) || (line.mode == ours.mode && line.code == ours.code),
                  let boarding = first.boardingStop,
                  boarding.id == stop.id || LigneFormat.shortName(boarding.name) == LigneFormat.shortName(stop.name) else { return nil }
            let gap = abs(first.departure.timeIntervalSince(stop.departure))
            return gap <= 300 ? gap : nil
        }
        let catchable = options.filter { ($0.transitLegs.first?.departure ?? $0.departure) >= stop.arrival.addingTimeInterval(-60) }
        let fastest = (catchable.isEmpty ? options : catchable).min { $0.arrival < $1.arrival }
        guard let continuing = options.compactMap({ j in continuesOurTrain(j).map { (j, $0) } }).min(by: { $0.1 < $1.1 })?.0 else {
            return fastest
        }
        if let fastest, fastest.arrival < continuing.arrival.addingTimeInterval(-180) { return fastest }
        return continuing
    }

    /// Le point de départ d'un recalcul : l'arrêt où la rame arrive ensuite.
    public static func replanStart(for stop: StopTime) -> Place {
        Place(id: stop.id, name: stop.name, kind: .stopPoint, coordinate: stop.coordinate)
    }
}

extension TripShareSnapshot {
    /// Convertit toutes les heures (utile en démo, où le temps du trajet est accéléré).
    public func mappingDates(_ transform: (Date) -> Date) -> TripShareSnapshot {
        var copy = self
        copy.departure = transform(departure)
        copy.arrival = transform(arrival)
        copy.legs = legs?.map { leg in
            var l = leg
            l.departure = transform(leg.departure)
            l.arrival = transform(leg.arrival)
            return l
        }
        return copy
    }
}

/// Texte court à envoyer par SMS.
public enum ShareText {
    public static func message(journey: Journey, url: URL?, sender: String?) -> String {
        let destination = journey.destination.map { LigneFormat.shortName($0.name) } ?? trShared("ma destination")
        let lines = journey.lines.map(\.displayName)
        var text = trShared("Je suis en route vers %@", destination)
        if !lines.isEmpty { text += " (\(lines.joined(separator: " puis ")))" }
        text += trShared(". Arrivée prévue à %@.", LigneFormat.time(journey.arrival))
        if let url { text += trShared(" Suis mon trajet en direct : %@", url.absoluteString) }
        if let sender, !sender.trimmingCharacters(in: .whitespaces).isEmpty { text += " — \(sender)" }
        return text
    }
}

// MARK: - Détection « à bord »

public enum OnBoard {
    /// Le voyageur est-il dans la rame d'une des lignes du trajet ?
    ///
    /// Conditions : vitesse de véhicule, GPS à moins de `maxDistance` du tracé,
    /// déjà passé le point de montée, et cap dans le sens de la ligne (pas le train d'en face).
    /// Renvoie la section et l'écart entre l'heure actuelle et l'heure à laquelle le train prévu
    /// passerait à cet endroit (négatif : on est dans un train plus tôt que prévu).
    public static func detect(
        in journey: Journey,
        at position: Coordinate,
        course: Double?,
        speed: Double?,
        now: Date,
        fromLeg: Int = 0,
        maxDistance: Double = 80,
        minSpeed: Double = 5
    ) -> (legIndex: Int, delta: TimeInterval)? {
        guard let speed, speed >= minSpeed else { return nil }
        // Seulement la section en cours et les suivantes : à une correspondance,
        // le tracé de la ligne qu'on vient de quitter passe souvent juste à côté.
        for (index, leg) in journey.legs.enumerated() where leg.kind == .transit && index >= fromLeg {
            let track = leg.path.count >= 2 ? leg.path : leg.stops.compactMap(\.coordinate)
            guard track.count >= 2 else { continue }
            let cum = PolylineMath.cumulative(track)
            guard let total = cum.last, total > 100, let fit = PolylineMath.fit(position, onto: track, cumulative: cum) else { continue }
            let along = fit.along
            // Tant qu'on est le long du quai de départ (train long), on n'est pas encore « parti ».
            let platformEdge = max(30, (leg.line?.mode.platformLength ?? 60) / 2 + 20)
            // Loin d'une ligne droite tirée entre deux gares faute de géométrie : la vraie voie peut y passer, mais
            // seulement à la vitesse d'un train (pas d'une voiture dans les bouchons d'à côté).
            let offTheLine = fit.offset > maxDistance
            guard along > platformEdge, along < total - 30, fit.fits(maxDistance), !offTheLine || speed >= 8 else { continue }

            if let course, course >= 0,
               let behind = PolylineMath.point(on: track, cumulative: cum, at: along - 40),
               let ahead = PolylineMath.point(on: track, cumulative: cum, at: along + 40) {
                let trackBearing = behind.bearing(to: ahead)
                let gap = abs((course - trackBearing + 540).truncatingRemainder(dividingBy: 360) - 180)
                // Le long d'une ligne droite, la vraie voie tourne : le cap ne dit que « pas en sens inverse ».
                guard gap <= (offTheLine ? 90 : 60) else { continue }
            }

            // Heure prévue du passage du train à cet endroit, entre deux arrêts.
            let marks = leg.stops.compactMap { stop -> (along: Double, departure: Date, arrival: Date)? in
                guard let c = stop.coordinate else { return nil }
                return (PolylineMath.project(c, onto: track, cumulative: cum), stop.departure, stop.arrival)
            }.sorted { $0.along < $1.along }
            guard marks.count >= 2 else { continue }
            var planned: Date?
            for k in 0..<(marks.count - 1) where marks[k].along <= along && along <= marks[k + 1].along {
                let span = marks[k + 1].along - marks[k].along
                let f = span > 0 ? (along - marks[k].along) / span : 0
                let travel = marks[k + 1].arrival.timeIntervalSince(marks[k].departure)
                planned = marks[k].departure.addingTimeInterval(travel * f)
                break
            }
            guard let planned else { continue }
            return (index, now.timeIntervalSince(planned))
        }
        return nil
    }
}

extension OnBoard {
    /// Où est-on par rapport à une section, d'après ses arrêts (le tracé d'un bus ne colle pas toujours à la route) :
    public enum RoadState: Equatable, Sendable {
        /// À l'arrêt de montée (ou juste à côté).
        case atStop
        /// On avance vers les arrêts suivants : on est dans la rame ou le bus, dans le bon sens.
        /// `nearStop` : arrêt de la ligne tout proche, s'il y en a un.
        case aboard(nearStop: Int?)
        /// En véhicule, on s'éloigne à la fois de l'arrêt de montée et des suivants : mauvais sens ou mauvaise ligne.
        case wrongWay
        /// Loin de la ligne, sans avancer dessus.
        case elsewhere
    }

    /// `rodeRecently` : le GPS nous a vus rouler à la vitesse d'un véhicule il y a peu (arrêté au feu depuis). Sans ça,
    /// immobile ou au pas près de la ligne, on attend peut-être le bus ailleurs qu'au point de l'arrêt donné par PRIM
    /// (l'autre côté du carrefour, un autre arrêt de la ligne) : rien ne dit qu'on est à bord.
    public static func roadState(leg: Leg, position: Coordinate, speed: Double?, course: Double?, walking: Bool,
                                 rodeRecently: Bool = false) -> RoadState? {
        guard leg.kind == .transit, leg.stops.count >= 2, let start = leg.stops[0].coordinate,
              let next = leg.stops.dropFirst().compactMap(\.coordinate).first else { return nil }
        let mode = leg.line?.mode ?? .bus
        let fromStart = position.distance(to: start)
        if fromStart <= mode.atStopTolerance + 60 { return .atStop }
        // À pied, on ne conclut rien (on peut longer la ligne pour rejoindre l'arrêt).
        guard !walking else { return nil }
        let moving = (speed ?? 0) >= 4
        let span = start.distance(to: next)
        let toNext = position.distance(to: next)
        let later = leg.stops.indices.dropFirst().compactMap { k -> (index: Int, distance: Double)? in
            leg.stops[k].coordinate.map { (k, position.distance(to: $0)) }
        }
        let nearest = later.min { $0.distance < $1.distance }
        let onTheWay = toNext + fromStart <= span * 1.35 + 150
        if let nearest, nearest.distance <= 400 || onTheWay {
            // Debout à un arrêt à 150 m de celui de PRIM, près de la ligne : l'app disait « Vous êtes dans le bus » et le
            // faisait partir sans nous. À bord seulement en roulant, ou arrêté au feu après avoir roulé.
            guard moving || rodeRecently else { return nil }
            return .aboard(nearStop: nearest.distance <= mode.atStopTolerance + 40 ? nearest.index : nil)
        }
        // Plus loin sur la ligne, entre deux arrêts éloignés, à la vitesse d'un véhicule : on y avance.
        if moving, betweenLaterStops(of: leg, position: position) { return .aboard(nearStop: nil) }
        // Marges larges : la route peut tourner avant de rejoindre l'arrêt suivant.
        if moving, fromStart >= 400, toNext > span + 300, let course, course >= 0 {
            let gap = angle(course, position.bearing(to: next))
            // Le terminus de la section aussi derrière soi : une route qui s'écarte de la ligne droite entre deux
            // arrêts éloignés (car express sur l'autoroute) va bien vers lui.
            let end = leg.stops.last?.coordinate
            let endGap = end.map { position.distance(to: $0) > 400 ? angle(course, position.bearing(to: $0)) : 180 } ?? 180
            return gap >= 120 && endGap >= 90 ? .wrongWay : nil
        }
        return fromStart >= 400 ? .elsewhere : nil
    }

    /// Entre deux arrêts consécutifs de la section, plus loin que le premier : la ligne y passe, on y avance. Car
    /// sur l'autoroute, à des kilomètres de tout arrêt : il allait dans le bon sens, et
    /// l'app le comparait au premier arrêt après la montée, déjà loin derrière.
    static func betweenLaterStops(of leg: Leg, position: Coordinate) -> Bool {
        let points = leg.stops.dropFirst().compactMap(\.coordinate)
        guard points.count >= 2 else { return false }
        return zip(points, points.dropFirst()).contains { a, b in
            position.distance(to: a) + position.distance(to: b) <= a.distance(to: b) * 1.35 + 150
        }
    }

    /// Encore dans le bus (ou la rame) d'une section qu'on croyait finie : à la vitesse d'un véhicule, sur sa ligne, dans
    /// son sens, nettement avant l'arrêt de descente. Renvoie l'heure d'arrivée au plus tôt à cet arrêt, nil sinon (sans
    /// cap ni vrai tracé, on ne conclut rien).
    ///
    /// Validation dans le bus prise pour la montée dans le bus suivant : l'app envoyait à pied vers un arrêt à 2,5 km,
    /// en plein trajet dans le bus d'avant.
    public static func stillAboard(leg: Leg, position: Coordinate, accuracy: Double, course: Double?, speed: Double?,
                                   now: Date, minSpeed: Double = 5) -> Date? {
        guard leg.kind == .transit, let speed, speed >= minSpeed, accuracy <= 65, let course, course >= 0,
              let stop = leg.alightingStop?.coordinate else { return nil }
        let track = leg.path.count >= 2 ? leg.path : leg.stops.compactMap(\.coordinate)
        guard track.count >= 2 else { return nil }
        let cum = PolylineMath.cumulative(track)
        guard let fit = PolylineMath.fit(position, onto: track, cumulative: cum), !fit.coarse,
              fit.offset <= max(60, accuracy + 25) else { return nil }
        // Près de l'arrêt de descente, c'est l'arrivée (ou un autre véhicule qui passe) : rien à rouvrir.
        let margin = max(150, (leg.line?.mode ?? .bus).atStopTolerance + 100)
        let remaining = PolylineMath.project(stop, onto: track, cumulative: cum) - fit.along
        guard remaining > margin, position.distance(to: stop) > margin,
              let behind = PolylineMath.point(on: track, cumulative: cum, at: fit.along - 40),
              let ahead = PolylineMath.point(on: track, cumulative: cum, at: fit.along + 40),
              angle(course, behind.bearing(to: ahead)) <= 50 else { return nil }
        let a = max(0.5, (leg.line?.mode ?? .other).typicalAcceleration)
        return now.addingTimeInterval(remaining / speed + speed / (2 * a))
    }

    /// L'écart entre deux caps, de 0 à 180 degrés.
    static func angle(_ a: Double, _ b: Double) -> Double {
        abs((a - b + 540).truncatingRemainder(dividingBy: 360) - 180)
    }

    /// Sur une voie ferrée, le sens se juge le long de la vraie voie (elle fait de grandes courbes entre
    /// deux gares) : vrai si l'on roule sur la voie de la section à contresens, faux si dans le bon sens,
    /// nil si on ne peut pas savoir (loin de la voie, trop lent, pas de cap).
    public static func headingAgainst(leg: Leg, position: Coordinate, course: Double?, speed: Double?, maxDistance: Double = 80) -> Bool? {
        guard let course, course >= 0, (speed ?? 0) >= 5 else { return nil }
        let track = leg.path.count >= 2 ? leg.path : leg.stops.compactMap(\.coordinate)
        guard track.count >= 2 else { return nil }
        let cum = PolylineMath.cumulative(track)
        guard let total = cum.last, total > 100, let fit = PolylineMath.fit(position, onto: track, cumulative: cum) else { return nil }
        let along = fit.along
        // Sur une ligne droite tirée entre deux gares faute de géométrie, la vraie voie fait ses courbes ailleurs : son
        // sens ne se lit pas sur cette droite (pas d'alerte « mauvais sens » à tort).
        guard !fit.coarse, fit.offset <= maxDistance,
              let behind = PolylineMath.point(on: track, cumulative: cum, at: along - 40),
              let ahead = PolylineMath.point(on: track, cumulative: cum, at: along + 40) else { return nil }
        let gap = abs((course - behind.bearing(to: ahead) + 540).truncatingRemainder(dividingBy: 360) - 180)
        if gap >= 130 { return true }
        if gap <= 50 { return false }
        return nil
    }
}

extension Journey {
    /// Le voyageur est à bord de la section `legIndex` avec `delta` secondes d'écart sur l'horaire prévu :
    /// cette section et tout ce qui la précède sont décalés (donc passés), ainsi que la marche qui suit,
    /// jusqu'à la prochaine ligne, qui garde son horaire.
    public func boarding(legIndex: Int, shiftedBy delta: TimeInterval) -> Journey {
        guard legs.indices.contains(legIndex), abs(delta) >= 1 else { return self }
        var copy = self
        for j in 0...legIndex {
            copy.legs[j] = legs[j].retimed(by: delta)
        }
        let index = copy.relayConnection(after: legIndex)
        copy.departure += delta
        if index >= legs.count, let before = legs.last?.arrival, let after = copy.legs.last?.arrival {
            copy.arrival += after.timeIntervalSince(before)
        }
        // Dans un train plus tardif : les sections d'avant sont finies, même si on les croyait plus longues.
        copy.pullEarlierLegs(before: legIndex, notAfter: copy.legs[legIndex].departure)
        return copy
    }
}

// MARK: - Messages aux proches (comme « Partager l'heure d'arrivée » de Plans)

public enum FollowUpdate: Equatable, Sendable {
    case started
    case later(previous: Date)
    case earlier(previous: Date)
    case rerouted
    case arrived
}

public enum FollowPolicy {
    /// Faut-il prévenir les proches ? Comme Plans : au départ, si l'arrivée bouge d'au moins
    /// `threshold` (5 min) depuis le dernier message, et à l'arrivée.
    public static func due(lastSentArrival: Date?, currentArrival: Date, arrived: Bool, sentArrived: Bool,
                           threshold: TimeInterval = 300) -> FollowUpdate? {
        if arrived { return sentArrived ? nil : .arrived }
        guard let last = lastSentArrival else { return .started }
        let shift = currentArrival.timeIntervalSince(last)
        if shift >= threshold { return .later(previous: last) }
        if shift <= -threshold { return .earlier(previous: last) }
        return nil
    }

    public static func message(for update: FollowUpdate, journey: Journey, url: URL?, sender: String?) -> String {
        let destination = journey.destination.map { LigneFormat.shortName($0.name) } ?? "destination"
        let arrival = LigneFormat.time(journey.arrival)
        var text: String
        switch update {
        case .started:
            return ShareText.message(journey: journey, url: url, sender: sender)
        case .later(let previous):
            text = trShared("Petit retard : j'arriverai à %@ vers %@ (au lieu de %@).", destination, arrival, LigneFormat.time(previous))
        case .earlier(let previous):
            text = trShared("Bonne nouvelle : j'arriverai à %@ vers %@ (au lieu de %@).", destination, arrival, LigneFormat.time(previous))
        case .rerouted:
            text = trShared("J'ai changé d'itinéraire : arrivée à %@ vers %@.", destination, arrival)
        case .arrived:
            text = trShared("Je suis arrivé à %@.", destination)
            if let sender, !sender.trimmingCharacters(in: .whitespaces).isEmpty { text += " — \(sender)" }
            return text
        }
        if let url { text += trShared(" Suivi en direct : %@", url.absoluteString) }
        return text
    }

    /// Texte court de la notification qui propose d'envoyer le message.
    public static func summary(for update: FollowUpdate, journey: Journey) -> String {
        let arrival = LigneFormat.time(journey.arrival)
        switch update {
        case .started: return tr("Envoyer votre heure d'arrivée (%@)", arrival)
        case .later: return tr("Arrivée repoussée à %@", arrival)
        case .earlier: return tr("Arrivée avancée à %@", arrival)
        case .rerouted: return tr("Nouvel itinéraire, arrivée à %@", arrival)
        case .arrived: return tr("Vous êtes arrivé")
        }
    }
}

// MARK: - Train raté

public enum Missed {
    /// Le train de la section `leg` est parti sans nous : on est resté sur le quai,
    /// ou on n'est ni dans le train ni sur la ligne. Vérifié de 45 s à 10 min après le départ prévu.
    public static func departure(of leg: Leg, now: Date, position: Coordinate?, speed: Double?, grace: TimeInterval = 45) -> Bool {
        let elapsed = now.timeIntervalSince(leg.departure)
        guard leg.kind == .transit, elapsed >= grace, elapsed <= 600, let position,
              let mode = leg.line?.mode, let boarding = leg.boardingStop?.coordinate else { return false }
        // Dans un train qui roule, on va plus vite qu'à pied.
        guard (speed ?? 0) < 3 else { return false }
        if position.distance(to: boarding) <= mode.atStopTolerance + 20 { return true }
        // Sur route, le tracé ne colle pas toujours aux rues : seul « resté à l'arrêt » compte.
        guard mode != .bus && mode != .tram else { return false }
        let track = leg.path.count >= 2 ? leg.path : leg.stops.compactMap(\.coordinate)
        guard track.count >= 2 else { return PolylineMath.distance(from: position, to: track) > 250 }
        // Une rame arrêtée en ligne, loin d'une ligne droite tirée faute de géométrie, n'est pas un train raté.
        let fit = PolylineMath.fit(position, onto: track, cumulative: PolylineMath.cumulative(track))
        return !(fit?.fits(250) ?? false)
    }

    /// À pied vers le quai : arrivera-t-on après le départ ? (distance × 1,3 pour les détours, 1,25 m/s)
    public static func walkingRisk(from position: Coordinate, to quay: Coordinate, tolerance: Double,
                                   departure: Date, now: Date, margin: TimeInterval = 60) -> Bool {
        now.addingTimeInterval(walkingTime(from: position, to: quay, tolerance: tolerance)) > departure.addingTimeInterval(margin)
    }

    /// Temps de marche jusqu'au quai, à vol d'oiseau × 1,3 pour les détours, à 1,25 m/s.
    /// Sous-estimé pour une gare souterraine (escaliers, couloirs) : à combiner avec l'horaire.
    public static func walkingTime(from position: Coordinate, to quay: Coordinate, tolerance: Double) -> TimeInterval {
        max(0, position.distance(to: quay) - tolerance) * 1.3 / 1.25
    }
}

// MARK: - À quai, départ, arrivée

/// Vitesse GPS avec sa précision. Dans une station couverte, iOS donne à une rame immobile 0,7 à 1,8 m/s, à ± 1,5 à
/// 2 m/s : prise telle quelle, la rame « repartait » sans cesse.
public enum GPSSpeed {
    /// La vitesse la plus basse compatible avec la mesure (m/s) : la vitesse moins sa précision, si elle est connue.
    public static func lowest(_ speed: Double, accuracy: Double?) -> Double {
        guard let accuracy, accuracy >= 0 else { return speed }
        return max(0, speed - accuracy)
    }

    /// La rame roule sans doute possible : vite (3 m/s), ou nettement plus vite que l'erreur de mesure.
    public static func isClearlyMoving(_ speed: Double, accuracy: Double?) -> Bool {
        speed >= 3 || lowest(speed, accuracy: accuracy) >= 1
    }

    /// La marge d'erreur d'une mesure très imprécise ne suffit pas à immobiliser une rame qui roule.
    public static func isStill(_ speed: Double, accuracy: Double?) -> Bool {
        speed >= 0 && !isClearlyMoving(speed, accuracy: accuracy) && lowest(speed, accuracy: accuracy) < 0.8
    }
}

/// Ce que fait la rame en ce moment, pour animer l'arrêt à quai et le départ.
public enum StopState: Equatable, Sendable {
    case moving
    /// Moins de 30 s avant l'arrêt suivant.
    case arriving(StopTime)
    /// À quai (ou à l'arrêt pour un bus).
    case docked(StopTime)
    /// Moins de 15 s après avoir quitté l'arrêt.
    case departing(StopTime)

    public var stop: StopTime? {
        switch self {
        case .moving: return nil
        case .arriving(let s), .docked(let s), .departing(let s): return s
        }
    }

    /// Identifiant stable pour animer les changements d'état.
    public var key: String {
        switch self {
        case .moving: return "moving"
        case .arriving(let s): return "arriving-\(s.id)"
        case .docked(let s): return "docked-\(s.id)"
        case .departing(let s): return "departing-\(s.id)"
        }
    }
}

extension TripTracker {
    /// En bout de quai, le point de référence peut être décalé. On ne dépasse la tolérance habituelle
    /// qu'à un arrêt intermédiaire attendu, si plusieurs positions et les capteurs confirment l'arrêt.
    public static func longPlatformStop(in progress: TripProgress, now: Date, fixes: [Stillness.Fix],
                                        speed: Double, stoppedSince: Date) -> Int? {
        guard progress.phase == .riding, let leg = progress.leg, let mode = leg.line?.mode,
              mode == .rer || mode == .train, speed >= 0, speed < 0.8,
              now.timeIntervalSince(stoppedSince) >= 5, let fix = fixes.last, fix.accuracy <= 20,
              (0...3).contains(now.timeIntervalSince(fix.at)), let next = progress.nextStop else { return nil }
        let stops = leg.stops
        let reach = mode.atStopTolerance + 30
        guard let k = stops.indices.min(by: { distance(fix.coordinate, stops[$0]) < distance(fix.coordinate, stops[$1]) }),
              k > 0, k + 1 < stops.count, stops[k].id == next.id || stops[k + 1].id == next.id,
              distance(fix.coordinate, stops[k]) > mode.atStopTolerance, distance(fix.coordinate, stops[k]) <= reach,
              !stops.indices.contains(where: { $0 != k && distance(fix.coordinate, stops[$0]) <= reach + fix.accuracy }),
              now >= stops[k].arrival - 90, now <= dwellEnd(stops[k]) + 90 else { return nil }
        let recent = fixes.filter { $0.at >= now - 10 }
        guard Stillness.isStill(recent, now: now, window: 5, radius: 12) else { return nil }
        if let along = leg.alongAhead(from: fix.coordinate, toStop: k), abs(along) > reach { return nil }
        return k
    }

    /// État de la rame d'après les horaires, corrigé par le GPS quand il est disponible :
    /// immobile près d'un arrêt → à quai (même en avance) ; en mouvement → pas à quai.
    /// L'horaire seul ne dit jamais « à quai », seulement « arrive à » : sous terre, le métro y était parfois 40 s plus
    /// tard (d'après des enregistrements). « À quai » vient de ce qu'on a vu : GPS, capteurs, bouton « Je suis à ».
    /// `speedAccuracy` : précision de la vitesse (m/s), si iOS la donne ; une vitesse dans le bruit compte pour un arrêt.
    public static func stopState(for progress: TripProgress, now: Date, position: Coordinate? = nil, speed: Double? = nil,
                                 speedAccuracy: Double? = nil) -> StopState {
        guard progress.phase == .riding, let leg = progress.leg, let mode = leg.line?.mode else { return .moving }
        let stops = leg.stops

        if let speed, let position {
            if GPSSpeed.isStill(speed, accuracy: speedAccuracy),
               let nearest = stops.min(by: { distance(position, $0) < distance(position, $1) }),
               distance(position, nearest) <= mode.atStopTolerance, nearest.id != stops.first?.id || now >= leg.departure {
                return .docked(nearest)
            }
            // La position des arrêts connue, « arrive à » et « repart de » se jugent sur la distance, pas sur
            // l'horaire : un horaire avancé par le temps réel annonçait l'arrêt suivant d'un bus
            // 72 s trop tôt, le bus encore à plusieurs centaines de mètres.
            // La distance se prend le long du tracé : la route d'un bus peut faire le tour d'un arrêt, et à
            // 50 m de l'arrêt à vol d'oiseau il restait 300 m à faire.
            if let next = progress.nextStop, next.coordinate != nil, let k = stops.firstIndex(where: { $0.id == next.id }) {
                let reach = max(mode.approachRadius, speed * 25)
                // Un arrêt compte pour passé 30 m avant d'y être : la rame y arrive encore.
                if k > 1, let left = leg.alongAhead(from: position, toStop: k - 1), left > 0, left <= reach {
                    return .arriving(stops[k - 1])
                }
                if leg.distanceAhead(from: position, toStop: k) <= reach { return .arriving(next) }
                if speed > 3, k > 0, distance(position, stops[k - 1]) <= max(mode.approachRadius, speed * 15) {
                    return .departing(stops[k - 1])
                }
                return .moving
            }
            if speed > 3 {
                if let left = stops.last(where: { dwellEnd($0) <= now }), now.timeIntervalSince(dwellEnd(left)) < 15 {
                    return .departing(left)
                }
                if let next = progress.nextStop, next.arrival.timeIntervalSince(now) < 30 { return .arriving(next) }
                return .moving
            }
        }

        // D'après les horaires : la rame devrait être à l'arrêt, mais rien ne l'a vue s'y arrêter.
        for stop in stops.dropFirst() where stop.arrival.addingTimeInterval(-5) <= now && now < dwellEnd(stop) {
            return .arriving(stop)
        }
        if let left = stops.last(where: { dwellEnd($0) <= now }), now.timeIntervalSince(dwellEnd(left)) < 15 {
            return .departing(left)
        }
        if let next = progress.nextStop, next.arrival.timeIntervalSince(now) < 30 { return .arriving(next) }
        return .moving
    }

    /// Vue à quai à `stop` depuis `since` (GPS, capteurs, bouton), la rame y reste jusqu'à preuve du départ : une vitesse
    /// GPS nette, une position sortie de l'arrêt, les capteurs qui la sentent repartir, ou 3 min. Sans GPS, seuls les
    /// capteurs qui la sentent encore arrêtée la retiennent. L'écran alternait « à quai » et « repart » à chaque vitesse
    /// bruitée d'une rame immobile dans une station couverte (jusqu'à 1,8 m/s à ± 2 m/s).
    public static func staysDocked(at stop: StopTime, mode: TransitMode, since: Date, now: Date,
                                   position: Coordinate?, accuracy: Double?, speed: Double?, speedAccuracy: Double?,
                                   sensors: TrainMotionPhase, sensorsSince: Date?) -> Bool {
        guard now.timeIntervalSince(since) < 180 else { return false }
        if DockHold.departureFelt(since: since, sensors: sensors, sensorsSince: sensorsSince) { return false }
        guard let speed else { return sensors == .stopped }
        if GPSSpeed.isClearlyMoving(speed, accuracy: speedAccuracy) { return false }
        if let position, let quay = stop.coordinate,
           position.distance(to: quay) > max(mode.atStopTolerance, accuracy ?? 0) + 30 { return false }
        return true
    }

    /// Fin de l'arrêt à quai, avec au moins 15 s d'arrêt affiché (les horaires indiquent souvent 0 s).
    public static func dwellEnd(_ stop: StopTime) -> Date {
        max(stop.departure, stop.arrival.addingTimeInterval(15))
    }

    private static func distance(_ position: Coordinate, _ stop: StopTime) -> Double {
        stop.coordinate.map { position.distance(to: $0) } ?? .infinity
    }
}

/// « À quai » affiché, sans clignoter : vue à quai, la rame y reste jusqu'à preuve du départ (TripTracker.staysDocked) ;
/// partie d'après les capteurs, une vitesse GPS dans le bruit ne l'y remet pas (une minute au plus). Dans une station
/// couverte, l'écran alternait « à quai » et « repart » à chaque mesure, rame immobile, puis encore au départ.
public struct DockHold: Equatable, Sendable {
    struct Dock: Equatable, Sendable {
        var legID: String
        var stopID: String
        var since: Date
    }

    /// L'arrêt où la rame est vue à quai, et depuis quand.
    private var held: Dock?
    /// Le dernier arrêt qu'elle a quitté d'après les capteurs, et quand on l'a su.
    private var left: Dock?
    private var leftAt: Date?

    public init() {}

    /// Les capteurs sentent la rame rouler depuis l'arrêt commencé à `since` (pas depuis avant : ils ont pu le manquer).
    public static func departureFelt(since: Date, sensors: TrainMotionPhase, sensorsSince: Date?) -> Bool {
        guard sensors == .moving, let moving = sensorsSince else { return false }
        return moving >= since.addingTimeInterval(-2)
    }

    /// L'état à afficher, d'après celui que donnent l'horaire, le GPS et les capteurs (`state`).
    public mutating func apply(_ state: StopState, leg: Leg, now: Date, position: Coordinate?, accuracy: Double?,
                               speed: Double?, speedAccuracy: Double?, sensors: TrainMotionPhase, sensorsSince: Date?) -> StopState {
        guard let mode = leg.line?.mode else {
            self = DockHold()
            return state
        }
        if case .docked(let stop) = state {
            if let dock = left, let at = leftAt, dock.legID == leg.id, dock.stopID == stop.id, now.timeIntervalSince(at) < 60,
               Self.departureFelt(since: dock.since, sensors: sensors, sensorsSince: sensorsSince) {
                return .departing(stop)
            }
            if held?.legID != leg.id || held?.stopID != stop.id {
                held = Dock(legID: leg.id, stopID: stop.id, since: now)
                left = nil
                leftAt = nil
            }
            if let dock = held, Self.departureFelt(since: dock.since, sensors: sensors, sensorsSince: sensorsSince) {
                left = dock
                leftAt = now
                held = nil
                return .departing(stop)
            }
            return state
        }
        guard let dock = held, dock.legID == leg.id, let stop = leg.stops.first(where: { $0.id == dock.stopID }) else {
            held = nil
            return state
        }
        if TripTracker.staysDocked(at: stop, mode: mode, since: dock.since, now: now, position: position, accuracy: accuracy,
                                   speed: speed, speedAccuracy: speedAccuracy, sensors: sensors, sensorsSince: sensorsSince) {
            return .docked(stop)
        }
        if Self.departureFelt(since: dock.since, sensors: sensors, sensorsSince: sensorsSince) {
            left = dock
            leftAt = now
        }
        held = nil
        return state
    }
}

extension Leg {
    /// Ce qu'il reste à faire de la position jusqu'à l'arrêt n° `index`, le long du tracé (sur la ligne, pas à vol
    /// d'oiseau) ; à vol d'oiseau faute de tracé fiable (position loin de la ligne, ligne droite tirée entre deux
    /// gares, arrêts sans position). Jamais moins que la distance directe ; l'infini sans position de l'arrêt.
    func distanceAhead(from position: Coordinate, toStop index: Int) -> Double {
        guard stops.indices.contains(index), let target = stops[index].coordinate else { return .infinity }
        let straight = position.distance(to: target)
        return max(straight, alongAhead(from: position, toStop: index) ?? straight)
    }

    /// Ce qu'il reste à faire jusqu'à l'arrêt n° `index` le long du tracé, négatif une fois passé ; nil sans tracé
    /// fiable (position à plus de 60 m de la ligne, ligne droite tirée entre deux gares, arrêts sans position).
    func alongAhead(from position: Coordinate, toStop index: Int) -> Double? {
        guard stops.indices.contains(index) else { return nil }
        let track = path.count >= 2 ? path : stops.compactMap(\.coordinate)
        guard track.count >= 2 else { return nil }
        let cum = PolylineMath.cumulative(track)
        guard let fit = PolylineMath.fit(position, onto: track, cumulative: cum), !fit.coarse, fit.offset <= 60 else {
            return nil
        }
        // La position de l'arrêt sur le tracé, jamais avant celle des arrêts d'avant (tracé qui repasse par là).
        var mark = 0.0
        for stop in stops[...index] {
            guard let coordinate = stop.coordinate else { return nil }
            mark = max(mark, PolylineMath.project(coordinate, onto: track, cumulative: cum))
        }
        return mark - fit.along
    }

    /// Temps de parcours prévu de la position GPS jusqu'à l'arrêt de descente, d'après l'avancée le long de la ligne
    /// et les horaires théoriques (sinon ceux de la section : un retard déjà appliqué ne déforme qu'un tronçon).
    /// nil loin de la ligne, sur une ligne droite tirée faute de géométrie, ou sans les positions des arrêts.
    func plannedTimeRemaining(from position: Coordinate, accuracy: Double) -> TimeInterval? {
        let track = path.count >= 2 ? path : stops.compactMap(\.coordinate)
        guard stops.count >= 2, track.count >= 2 else { return nil }
        let cum = PolylineMath.cumulative(track)
        guard let fit = PolylineMath.fit(position, onto: track, cumulative: cum), !fit.coarse,
              fit.offset <= max(60, accuracy + 25) else { return nil }
        var positions: [Double] = []
        for stop in stops {
            guard let coordinate = stop.coordinate else { return nil }
            positions.append(max(positions.last ?? 0, PolylineMath.project(coordinate, onto: track, cumulative: cum)))
        }
        let base = stops.allSatisfy { $0.baseArrival != nil && $0.baseDeparture != nil }
        func arrival(_ i: Int) -> Date { base ? stops[i].baseArrival! : stops[i].arrival }
        func departure(_ i: Int) -> Date { base ? stops[i].baseDeparture! : stops[i].departure }
        let last = stops.count - 1
        guard fit.along < positions[last] else { return 0 }
        guard let next = positions.firstIndex(where: { $0 > fit.along }), next > 0 else {
            return max(0, arrival(last).timeIntervalSince(departure(0)))
        }
        let length = positions[next] - positions[next - 1]
        let left = length > 1 ? (positions[next] - fit.along) / length : 1
        let segment = max(0, arrival(next).timeIntervalSince(departure(next - 1)))
        return left * segment + max(0, arrival(last).timeIntervalSince(arrival(next)))
    }
}

/// Immobile d'après les positions seules. À l'abri d'un arrêt de bus, iOS donne des positions précises (± 10 m) sans
/// vitesse (en bus : 199 positions sur 210) : l'app ne voyait pas qu'on attendait, les
/// capteurs (iPhone en main) disaient « en marche », la montée n'était pas retenue et le bus était déclaré raté.
public enum Stillness {
    public struct Fix: Equatable, Sendable {
        public var coordinate: Coordinate
        public var accuracy: Double
        public var at: Date
        public init(coordinate: Coordinate, accuracy: Double, at: Date) {
            self.coordinate = coordinate
            self.accuracy = accuracy
            self.at = at
        }
    }

    /// Sur les `window` dernières secondes (au moins), toutes les positions précises tiennent à `radius` m de leur
    /// centre : on ne bouge pas (à quelques pas près). Faux sans assez de positions pour le dire.
    public static func isStill(_ fixes: [Fix], now: Date, window: TimeInterval = 25, radius: Double = 15) -> Bool {
        let recent = fixes.filter { $0.accuracy <= 30 && $0.at <= now && $0.at >= now.addingTimeInterval(-(window + 15)) }
        guard recent.count >= 3, let oldest = recent.map(\.at).min(), let newest = recent.map(\.at).max(),
              oldest <= now.addingTimeInterval(-window), newest >= now.addingTimeInterval(-10) else { return false }
        let center = Coordinate(latitude: recent.map(\.coordinate.latitude).reduce(0, +) / Double(recent.count),
                                longitude: recent.map(\.coordinate.longitude).reduce(0, +) / Double(recent.count))
        return recent.allSatisfy { $0.coordinate.distance(to: center) <= radius }
    }
}
