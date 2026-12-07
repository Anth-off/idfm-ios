// Temps réel pendant le trajet : retrouver notre rame parmi les passages annoncés, appliquer un retard,
// voir qu'une correspondance saute ou qu'un train est parti sans nous, savoir qu'on est déjà à bord.
// Même logique que LiveTrip et Siri côté iPhone.
import * as geo from './geo.ts';
import { shortName } from './format.ts';
import { trackOf } from './tracker.ts';
import {
  atStopTolerance, boardingStop, coordinate, duration, platformLength, shortDirection, stopNoun, transitLegs,
  type Departure, type Journey, type LatLon, type Leg, type Line, type Mode, type Place, type Stop,
} from './types.ts';

// --- Notre rame parmi les passages ----------------------------------------------------------------

/** « vehicle_journey:IDFM:…:RealTime:123 » → « vehicle_journey:IDFM:… » */
export function baseVehicleJourney(id: string): string {
  for (const marker of [':RealTime:', ':modified:', ':Adapted:', ':adapted:']) {
    const cut = id.indexOf(marker);
    if (cut >= 0) return id.slice(0, cut);
  }
  return id;
}

export function fold(text: string): string {
  return shortDirection(text).normalize('NFD').replace(/[̀-ͯ]/g, '').toLowerCase().trim();
}

export function sameDirection(line: Line | null, passage: Departure): boolean {
  if (!line) return true;
  if (line.id && passage.line.id && line.id !== passage.line.id) return false;
  const ours = [shortDirection(line.direction), line.headsign ?? ''].map(fold).filter(Boolean);
  const theirs = [passage.direction, shortDirection(passage.line.direction), passage.line.headsign ?? ''].map(fold).filter(Boolean);
  if (!ours.length || !theirs.length) return true;
  return ours.some((a) => theirs.some((b) => a === b || (Math.min(a.length, b.length) >= 4 && (a.includes(b) || b.includes(a)))));
}

/**
 * Notre rame parmi les prochains passages à l'arrêt `stopIndex` : même rame (identifiant), même numéro
 * de train, puis même horaire théorique (± 90 s) et même direction (pas le train d'en face).
 */
export function passage(leg: Leg, stopIndex: number, arrival: boolean, passages: Departure[], tolerance = 90_000): Departure | null {
  const stop = leg.stops[stopIndex];
  if (!stop) return null;
  const reference = arrival
    ? stop.baseArrival ?? stop.baseDeparture ?? stop.arrival
    : stop.baseDeparture ?? stop.baseArrival ?? stop.departure;
  const gap = (p: Departure) => Math.abs((p.baseTime ?? p.time) - reference);
  const closest = (list: Departure[]) => list.reduce<Departure | null>((best, p) => (!best || gap(p) < gap(best) ? p : best), null);

  if (leg.vehicleJourneyId) {
    const ours = baseVehicleJourney(leg.vehicleJourneyId);
    const exact = closest(passages.filter((p) => p.vehicleJourneyId && baseVehicleJourney(p.vehicleJourneyId) === ours));
    if (exact) return exact;
  }
  if (leg.tripName) {
    const same = closest(passages.filter((p) => p.tripName === leg.tripName && gap(p) <= 1_800_000));
    if (same) return same;
  }
  return closest(passages.filter((p) => {
    if (p.baseTime === null || Math.abs(p.baseTime - reference) > tolerance) return false;
    if (leg.vehicleJourneyId && p.vehicleJourneyId && baseVehicleJourney(leg.vehicleJourneyId) !== baseVehicleJourney(p.vehicleJourneyId)) return false;
    if (leg.tripName && p.tripName && leg.tripName !== p.tripName) return false;
    return sameDirection(leg.line, p);
  }));
}

/** Écart (ms) entre l'heure en temps réel de notre rame à l'arrêt `stopIndex` et l'heure retenue. */
export function delta(leg: Leg, stopIndex: number, arrival: boolean, passages: Departure[]): number | null {
  const match = passage(leg, stopIndex, arrival, passages);
  if (!match) return null;
  const stop = leg.stops[stopIndex];
  const d = match.time - (arrival ? stop.arrival : stop.departure);
  // Rame reconnue avec certitude : on accepte un gros retard. Sinon, prudence.
  const sure = Boolean(leg.vehicleJourneyId && match.vehicleJourneyId);
  return Math.abs(d) <= (sure ? 3_600_000 : 900_000) ? d : null;
}

/** Métro, tram : la première rame annoncée (même sens) qui part une fois sur le quai, au plus 2 min 30 avant la prévue. */
export function catchableTrain(planned: number, readyAt: number, line: Line | null, passages: Departure[]): Departure | null {
  const earliest = Math.max(readyAt - 20_000, planned - 150_000);
  return passages.filter((p) => p.time >= earliest && sameDirection(line, p)).sort((a, b) => a.time - b.time)[0] ?? null;
}

// --- La voie à rejoindre --------------------------------------------------------------------------

export interface BoardingInfo {
  direction: string;
  mission: string | null;
  platform: string | null;
  mode: Mode;
}

/** « Voie 2 » quand elle est connue, sinon « Quai direction Pont de Sèvres » (« Arrêt » pour un bus). */
export const boardingTitle = (b: BoardingInfo) => (b.platform ? `Voie ${b.platform}` : `${stopNoun(b.mode)} direction ${b.direction}`);

export function boardingDetail(b: BoardingInfo): string | null {
  const parts: string[] = [];
  if (b.platform) parts.push(`direction ${b.direction}`);
  if (b.mission) parts.push(`mission ${b.mission}`);
  return parts.length ? parts.join(' · ') : null;
}

/** La voie n'est retenue que si elle correspond au train prévu. */
export function boardingInfo(leg: Leg, realtime: Departure[] = []): BoardingInfo | null {
  const line = leg.line;
  if (!line) return null;
  let mission: string | null = null;
  if ((line.mode === 'rer' || line.mode === 'train') && line.headsign && /^[A-Z]{4}$/.test(line.headsign)) mission = line.headsign;
  let platform: string | null = null;
  const ours = passage(leg, 0, false, realtime.filter((d) => d.platform));
  if (ours) {
    platform = ours.platform;
    mission = mission ?? ours.mission;
  }
  return { direction: shortDirection(line.direction), mission, platform, mode: line.mode };
}

// --- Retards et correspondances -------------------------------------------------------------------

const retimeStop = (s: Stop, d: number): Stop => ({ ...s, arrival: s.arrival + d, departure: s.departure + d });

export function retimeLeg(leg: Leg, d: number, fromStop = 0): Leg {
  return {
    ...leg,
    departure: fromStop === 0 ? leg.departure + d : leg.departure,
    arrival: leg.arrival + d,
    stops: leg.stops.map((s, i) => (i >= fromStop ? retimeStop(s, d) : s)),
  };
}

function pullEarlierLegs(legs: Leg[], before: number, notAfter: number): Leg[] {
  return legs.map((l, j) => (j < before && l.arrival > notAfter ? retimeLeg(l, notAfter - l.arrival) : l));
}

/**
 * Applique un retard à partir de l'arrêt `stop` de la section `legIndex`. La marche et l'attente qui suivent
 * sont décalées, mais pas la prochaine ligne : elle ne nous attend pas (voir `firstBrokenConnection`).
 */
export function delayed(journey: Journey, d: number, legIndex: number, stop = 0): Journey {
  if (Math.abs(d) < 1000 || !journey.legs[legIndex]) return journey;
  const legs = [...journey.legs];
  let current = retimeLeg(legs[legIndex], d, stop);
  // En avance : les arrêts d'avant ne peuvent pas être plus tardifs que celui-ci.
  if (d < 0 && stop > 0 && current.stops[stop]) {
    const limit = current.stops[stop].arrival;
    current = {
      ...current,
      stops: current.stops.map((s, k) => (k < stop ? { ...s, arrival: Math.min(s.arrival, limit), departure: Math.min(s.departure, limit) } : s)),
    };
    if (current.stops[0]) current.departure = Math.min(current.departure, current.stops[0].departure);
  }
  legs[legIndex] = current;
  let index = legIndex + 1;
  while (index < legs.length && legs[index].kind !== 'transit') {
    legs[index] = retimeLeg(legs[index], d);
    index++;
  }
  return {
    ...journey,
    legs,
    arrival: index >= legs.length ? journey.arrival + d : journey.arrival,
    departure: legIndex === 0 && stop === 0 ? journey.departure + d : journey.departure,
  };
}

/** Avant de monter : la rame à prendre part à `time` (temps réel, ou rame d'avant au métro). */
export function boardingRetimed(journey: Journey, legIndex: number, time: number): Journey {
  const leg = journey.legs[legIndex];
  if (!leg) return journey;
  const copy = delayed(journey, time - leg.departure, legIndex);
  const legs = pullEarlierLegs(copy.legs, legIndex, copy.legs[legIndex].departure);
  return { ...copy, legs, departure: Math.min(copy.departure, copy.legs[legIndex].departure) };
}

/** À bord de la section `legIndex` avec `d` ms d'écart : elle et tout ce qui précède sont décalés. */
export function boarding(journey: Journey, legIndex: number, d: number): Journey {
  if (!journey.legs[legIndex] || Math.abs(d) < 1000) return journey;
  let legs = journey.legs.map((l, j) => (j <= legIndex ? retimeLeg(l, d) : l));
  let index = legIndex + 1;
  while (index < legs.length && legs[index].kind !== 'transit') {
    legs[index] = retimeLeg(legs[index], d);
    index++;
  }
  legs = pullEarlierLegs(legs, legIndex, legs[legIndex].departure);
  return {
    ...journey, legs, departure: journey.departure + d,
    arrival: index >= legs.length ? journey.arrival + d : journey.arrival,
  };
}

/** Heure à partir de laquelle on peut monter dans la section `index` (fin de ce qui la précède). */
export function readyTime(journey: Journey, index: number, now: number): number {
  for (let i = index - 1; i >= 0; i--) {
    const l = journey.legs[i];
    if (l.kind !== 'wait' && duration(l) > 0) return Math.max(now, l.arrival);
  }
  return now;
}

/** Index de la première ligne à prendre qu'on ne peut plus attraper. */
export function firstBrokenConnection(journey: Journey, now: number, margin = 20_000): number | null {
  for (let index = 0; index < journey.legs.length; index++) {
    const leg = journey.legs[index];
    if (leg.kind !== 'transit' || leg.departure <= now) continue;
    for (let i = index - 1; i >= 0; i--) {
      const previous = journey.legs[i];
      if (previous.kind === 'wait' || duration(previous) <= 0) continue;
      if (previous.arrival > leg.departure + margin) return index;
      break;
    }
  }
  return null;
}

/** Même itinéraire (mêmes lignes, mêmes arrêts de montée, départs à 2 min près). */
export function isSameRoute(a: Journey, b: Journey, tolerance = 120_000): boolean {
  const x = transitLegs(a), y = transitLegs(b);
  if (x.length !== y.length) return false;
  return x.every((l, i) => {
    const m = y[i];
    return l.line?.id === m.line?.id && l.line?.code === m.line?.code
      && shortName(boardingStop(l)?.name) === shortName(boardingStop(m)?.name)
      && Math.abs(l.departure - m.departure) <= tolerance;
  });
}

// --- Recalcul en route ----------------------------------------------------------------------------

const sameLine = (a: Line | null, b: Line | null) =>
  Boolean(a && b && ((a.id && a.id === b.id) || (a.mode === b.mode && a.code === b.code)));

/** Le point de départ d'un recalcul : l'arrêt où la rame arrive ensuite. */
export const replanStart = (stop: Stop): Place => ({ id: stop.id, name: stop.name, label: stop.name, kind: 'stopPoint', lat: stop.lat, lon: stop.lon });

/**
 * Nouvel itinéraire calculé depuis le prochain arrêt, précédé du bout de trajet en cours dans la rame
 * (le guidage continue sans trou jusqu'à cet arrêt).
 */
export function splicing(ride: Leg, stopIndex: number, next: Journey): Journey {
  if (stopIndex <= 0 || !ride.stops[stopIndex]) return next;
  const end = ride.stops[stopIndex];
  const target = coordinate(end);
  let path = ride.path;
  if (target && ride.path.length) {
    const cum = geo.cumulative(ride.path);
    const cut = geo.project(target, ride.path, cum);
    path = [...ride.path.filter((_, i) => cum[i] <= cut), target];
  }
  const part: Leg = { ...ride, stops: ride.stops.slice(0, stopIndex + 1), arrival: end.arrival, to: replanStart(end), path };
  const rest = [...next.legs];
  while (rest.length && rest[0].kind !== 'transit' && duration(rest[0]) < 1) rest.shift();
  const first = rest[0];
  const boarding = first ? boardingStop(first) : null;
  // Le nouvel itinéraire continue dans la même rame : une seule section, pas « RER B puis RER B ».
  if (first && first.kind === 'transit' && sameLine(first.line, ride.line) && boarding
    && (boarding.id === end.id || shortName(boarding.name) === shortName(end.name))
    && first.departure - end.arrival <= 180_000) {
    const stops = [...part.stops];
    stops[stops.length - 1] = { ...stops[stops.length - 1], departure: boarding.departure };
    rest[0] = {
      ...part, stops: [...stops, ...first.stops.slice(1)], arrival: first.arrival, to: first.to,
      path: [...part.path, ...first.path], realtime: part.realtime || first.realtime,
    };
    return { ...next, departure: Math.min(ride.departure, next.departure), legs: rest };
  }
  const firstLine = transitLegs(next)[0]?.line ?? null;
  return {
    ...next,
    departure: Math.min(ride.departure, next.departure),
    transfers: next.transfers + (firstLine?.id === ride.line?.id ? 0 : 1),
    legs: [part, ...next.legs],
  };
}

/**
 * Recalcul depuis la rame : l'itinéraire qui continue dans notre rame, sauf si un autre arrive au moins
 * 3 min plus tôt ; sinon le plus rapide de ceux qui partent après notre arrivée à cette gare.
 */
export function bestContinuation(options: Journey[], ride: Leg, index: number): Journey | null {
  const earliest = (list: Journey[]) => list.reduce<Journey | null>((best, j) => (!best || j.arrival < best.arrival ? j : best), null);
  const stop = ride.stops[index];
  if (!stop || !ride.line) return earliest(options);
  const gap = (j: Journey) => {
    const first = transitLegs(j)[0];
    const boarding = first ? boardingStop(first) : null;
    if (!first || !sameLine(first.line, ride.line) || !boarding) return null;
    if (boarding.id !== stop.id && shortName(boarding.name) !== shortName(stop.name)) return null;
    const g = Math.abs(first.departure - stop.departure);
    return g <= 300_000 ? g : null;
  };
  const catchable = options.filter((j) => (transitLegs(j)[0]?.departure ?? j.departure) >= stop.arrival - 60_000);
  const fastest = earliest(catchable.length ? catchable : options);
  let continuing: Journey | null = null;
  let best = Infinity;
  for (const j of options) {
    const g = gap(j);
    if (g !== null && g < best) { best = g; continuing = j; }
  }
  if (!continuing) return fastest;
  if (fastest && fastest.arrival < continuing.arrival - 180_000) return fastest;
  return continuing;
}

// --- Train raté, déjà à bord ----------------------------------------------------------------------

/** Le train est parti sans nous : resté sur le quai, ou ni dans le train ni sur la ligne (45 s à 10 min après). */
export function missedDeparture(leg: Leg, now: number, position: LatLon | null, speed: number | null, grace = 45_000): boolean {
  const elapsed = now - leg.departure;
  const mode = leg.line?.mode;
  const boardingPoint = coordinate(boardingStop(leg));
  if (leg.kind !== 'transit' || elapsed < grace || elapsed > 600_000 || !position || !mode || !boardingPoint) return false;
  if ((speed ?? 0) >= 3) return false;
  if (geo.distance(position, boardingPoint) <= atStopTolerance(mode) + 20) return true;
  // Sur route, le tracé ne colle pas toujours aux rues : seul « resté à l'arrêt » compte.
  if (mode === 'bus' || mode === 'tram') return false;
  const track = trackOf(leg);
  if (track.length < 2) return geo.distanceToPath(position, track) > 250;
  // Une rame arrêtée en ligne, loin d'une ligne droite tirée faute de géométrie, n'est pas un train raté.
  const f = geo.fit(position, track);
  return !f || f.offset > geo.allowance(f, 250);
}

/** Temps de marche (s) jusqu'au quai : à vol d'oiseau × 1,3 pour les détours, à 1,25 m/s. */
export const walkingTime = (from: LatLon, quay: LatLon, tolerance: number) => (Math.max(0, geo.distance(from, quay) - tolerance) * 1.3) / 1.25;

/**
 * Le voyageur est-il dans la rame d'une des lignes du trajet ? Vitesse de véhicule, GPS près du tracé, déjà
 * passé le quai de départ, cap dans le sens de la ligne. Renvoie la section et l'écart avec l'horaire prévu
 * à cet endroit (négatif : un train plus tôt que prévu).
 */
export function detectOnBoard(journey: Journey, position: LatLon, course: number | null, speed: number | null, now: number,
  fromLeg = 0, maxDistance = 80, minSpeed = 5): { legIndex: number; delta: number } | null {
  if (speed === null || speed < minSpeed) return null;
  for (let index = fromLeg; index < journey.legs.length; index++) {
    const leg = journey.legs[index];
    if (leg.kind !== 'transit') continue;
    const track = trackOf(leg);
    if (track.length < 2) continue;
    const cum = geo.cumulative(track);
    const total = cum.at(-1) ?? 0;
    if (total <= 100) continue;
    const along = geo.project(position, track, cum);
    const edge = Math.max(30, platformLength(leg.line?.mode ?? 'other') / 2 + 20);
    const nearest = geo.pointAt(track, along, cum);
    if (along <= edge || along >= total - 30 || !nearest || geo.distance(position, nearest) > maxDistance) continue;
    if (course !== null && course >= 0) {
      const behind = geo.pointAt(track, along - 40, cum), ahead = geo.pointAt(track, along + 40, cum);
      if (behind && ahead && geo.headingGap(course, geo.bearing(behind, ahead)) > 60) continue;
    }
    const marks = leg.stops
      .map((s) => ({ c: coordinate(s), s }))
      .filter((m): m is { c: LatLon; s: Stop } => Boolean(m.c))
      .map(({ c, s }) => ({ along: geo.project(c, track, cum), departure: s.departure, arrival: s.arrival }))
      .sort((a, b) => a.along - b.along);
    let planned: number | null = null;
    for (let k = 0; k < marks.length - 1; k++) {
      if (marks[k].along <= along && along <= marks[k + 1].along) {
        const span = marks[k + 1].along - marks[k].along;
        const f = span > 0 ? (along - marks[k].along) / span : 0;
        planned = marks[k].departure + (marks[k + 1].arrival - marks[k].departure) * f;
        break;
      }
    }
    if (planned === null) continue;
    return { legIndex: index, delta: now - planned };
  }
  return null;
}

