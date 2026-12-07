// Où en est le voyageur sur son trajet, à un instant donné : la même logique que TripTracker côté iPhone
// (horaires en temps réel, recalés par le GPS quand il est bon).
import * as geo from './geo.ts';
import * as F from './format.ts';
import {
  alightingStop, boardingStop, coordinate, destination, duration, origin, typicalAcceleration, atStopTolerance,
  type Journey, type LatLon, type Leg, type Line, type Stop,
} from './types.ts';

export type Phase = 'notStarted' | 'walking' | 'transfer' | 'waiting' | 'riding' | 'arrived';

export interface Progress {
  phase: Phase;
  legIndex: number | null;
  leg: Leg | null;
  /** Prochaine section utile après celle en cours (la ligne « Ensuite »). */
  nextLeg: Leg | null;
  /** Prochaine section en transport, en cours comprise si on attend. */
  nextTransitLeg: Leg | null;
  stopsRemaining: number | null;
  nextStop: Stop | null;
  upcomingStops: Stop[];
  /** Le lieu à rejoindre maintenant : arrêt de descente, quai, destination… */
  targetName: string;
  position: LatLon | null;
  /** Vrai quand la position vient des horaires et non du GPS (sous terre, en rame). */
  positionIsEstimated: boolean;
  currentInstruction: string | null;
  journeyFraction: number;
  legFraction: number;
  legStart: number;
  legEnd: number;
  arrival: number;
  /** Secondes restantes jusqu'à l'arrivée. */
  remaining: number;
  /** Vitesse estimée de la rame (m/s) : accélération, croisière et freinage entre deux arrêts. */
  speed: number | null;
}

/** Écart maximal (m) entre le GPS et le tracé pour croire le GPS dans une rame. */
export const GPS_ON_TRACK_TOLERANCE = 150;

export function fraction(now: number, start: number, end: number): number {
  const total = end - start;
  if (total <= 0) return now >= end ? 1 : 0;
  return Math.min(1, Math.max(0, (now - start) / total));
}

/** Trajet entre deux arrêts : accélération, vitesse de croisière, freinage. */
export function runProfile(elapsed: number, totalSeconds: number, length: number, acceleration: number): { distance: number; speed: number } {
  if (totalSeconds <= 0 || length <= 0) return { distance: elapsed >= totalSeconds ? length : 0, speed: 0 };
  const t = Math.min(totalSeconds, Math.max(0, elapsed));
  let a = Math.max(0.1, acceleration);
  // Trajet trop court pour atteindre une vitesse de croisière : accélérer puis freiner aussitôt.
  if ((a * totalSeconds * totalSeconds) / 4 <= length) a = (4 * length) / (totalSeconds * totalSeconds);
  const disc = Math.max(0, a * a * totalSeconds * totalSeconds - 4 * a * length);
  const cruise = (a * totalSeconds - Math.sqrt(disc)) / 2;
  const t1 = cruise / a;
  if (t < t1) return { distance: 0.5 * a * t * t, speed: a * t };
  if (t <= totalSeconds - t1) return { distance: 0.5 * a * t1 * t1 + cruise * (t - t1), speed: cruise };
  const remaining = totalSeconds - t;
  return { distance: length - 0.5 * a * remaining * remaining, speed: a * remaining };
}

/** Un arrêt ramené sur le tracé (le point PRIM d'une gare est parfois au milieu du bâtiment). */
export function onTrack(c: LatLon | null, path: LatLon[]): LatLon | null {
  if (!c || path.length < 2) return c;
  const cum = geo.cumulative(path);
  const point = geo.pointAt(path, geo.project(c, path, cum), cum);
  return point && geo.distance(point, c) <= 300 ? point : c;
}

export const trackOf = (leg: Leg): LatLon[] => (leg.path.length >= 2 ? leg.path : leg.stops.map(coordinate).filter((c): c is LatLon => Boolean(c)));

/**
 * `accuracy` : précision du GPS en mètres. À pied, seul un GPS précis (≤ 60 m) vaut mieux que l'estimation ;
 * dans une rame, un GPS imprécis (jusqu'à ~150 m) reste utile une fois recalé sur la voie.
 */
export function progress(journey: Journey, now: number, userLocation: LatLon | null = null, accuracy: number | null = null): Progress {
  const legs = journey.legs;
  const useful = legs.map((_, i) => i).filter((i) => legs[i].kind === 'transit' || duration(legs[i]) >= 1);
  const riderLocation = userLocation;
  const precise = (accuracy ?? 0) <= 60 ? userLocation : null;
  const firstTransit = legs.find((l) => l.kind === 'transit') ?? null;
  const first = useful.length ? useful[0] : null;
  const dest = destination(journey);

  const p: Progress = {
    phase: 'notStarted',
    legIndex: first,
    leg: first === null ? null : legs[first],
    nextLeg: null,
    nextTransitLeg: firstTransit,
    stopsRemaining: null,
    nextStop: null,
    upcomingStops: [],
    targetName: (firstTransit && boardingStop(firstTransit)?.name) || dest?.name || '',
    position: precise ?? coordinate(origin(journey)) ?? legs[0]?.path[0] ?? null,
    positionIsEstimated: precise === null,
    currentInstruction: null,
    journeyFraction: fraction(now, journey.departure, journey.arrival),
    legFraction: 0,
    legStart: journey.departure,
    legEnd: first === null ? journey.arrival : legs[first].arrival,
    arrival: journey.arrival,
    remaining: Math.max(0, (journey.arrival - now) / 1000),
    speed: null,
  };

  if (now >= journey.arrival) {
    return {
      ...p, phase: 'arrived', legIndex: null, leg: null, nextTransitLeg: null, targetName: dest?.name ?? '',
      position: precise ?? coordinate(dest) ?? legs.at(-1)?.path.at(-1) ?? null,
      journeyFraction: 1, legFraction: 1, legStart: journey.arrival, legEnd: journey.arrival,
    };
  }

  if (now < journey.departure) {
    const second = useful[1];
    p.nextLeg = second === undefined ? null : legs[second];
    if (p.leg?.kind === 'walk') p.targetName = p.leg.to?.name || p.targetName;
    p.legStart = now;
    p.legEnd = journey.departure;
    return p;
  }

  const index = useful.find((i) => legs[i].arrival > now);
  if (index === undefined) return { ...p, phase: 'arrived' };
  const leg = legs[index];
  p.legIndex = index;
  p.leg = leg;
  p.legStart = leg.departure;
  p.legEnd = leg.arrival;
  p.legFraction = fraction(now, leg.departure, leg.arrival);
  const next = useful.find((i) => i > index && legs[i].kind !== 'wait');
  p.nextLeg = next === undefined ? null : legs[next];
  p.nextTransitLeg = legs.slice(index).find((l) => l.kind === 'transit') ?? null;

  if (leg.kind === 'transit' && now >= leg.departure) {
    p.phase = 'riding';
    fillRiding(p, leg, now);
    // En surface (RER, train, tram), le vrai GPS est plus juste que l'horaire, s'il est bien sur la ligne.
    if (riderLocation) {
      const track = trackOf(leg);
      const acc = accuracy ?? 0;
      const tolerance = Math.max(GPS_ON_TRACK_TOLERANCE, acc * 1.5);
      if (track.length >= 2) {
        const cum = geo.cumulative(track);
        const f = geo.fit(riderLocation, track, cum);
        if (f && f.offset <= tolerance) {
          p.position = geo.pointAt(track, f.along, cum);
          p.positionIsEstimated = false;
          if (acc <= 65) alignStops(p, leg, f.along, track, cum);
        } else if (f && acc <= 65 && f.offset <= geo.allowance(f, tolerance)) {
          // Tracé grossier (ligne droite d'une gare à l'autre, faute de géométrie PRIM) : c'est le tracé qui est faux,
          // pas le GPS. Le 07/12, le RER C roulait à 130 km/h, GPS à ± 10 m, à 2 km de la droite Bibliothèque → Juvisy.
          p.position = riderLocation;
          p.positionIsEstimated = false;
          alignStops(p, leg, f.along, track, cum);
        }
      } else if (track[0] && geo.distance(riderLocation, track[0]) <= tolerance) {
        p.position = riderLocation;
        p.positionIsEstimated = false;
      }
    }
  } else if (leg.kind === 'transit' || leg.kind === 'wait') {
    p.phase = 'waiting';
    const boarding = p.nextTransitLeg ? boardingStop(p.nextTransitLeg) : null;
    p.targetName = boarding?.name || leg.from?.name || '';
    p.position = precise ?? coordinate(boarding) ?? coordinate(leg.from);
    p.positionIsEstimated = precise === null;
    if (leg.kind === 'transit') {
      p.legStart = previousArrival(index, legs) ?? now;
      p.legEnd = leg.departure;
    }
  } else {
    p.phase = leg.kind === 'walk' ? 'walking' : 'transfer';
    p.targetName = leg.to?.name ?? '';
    if (precise) {
      p.position = precise;
      p.positionIsEstimated = false;
    } else {
      p.position = geo.pointAtFraction(leg.path, p.legFraction) ?? coordinate(leg.from);
      p.positionIsEstimated = true;
    }
    if (leg.instructions.length) {
      const i = Math.min(leg.instructions.length - 1, Math.floor(p.legFraction * leg.instructions.length));
      p.currentInstruction = leg.instructions[i];
    }
  }
  return p;
}

/** Recompte les arrêts d'après la position sur la voie (`along`, en mètres depuis le début du tracé). */
function alignStops(p: Progress, leg: Leg, along: number, track: LatLon[], cum: number[]) {
  const stops = leg.stops;
  if (stops.length < 2) return;
  const coords = stops.map(coordinate);
  if (coords.some((c) => !c)) return;
  const positions = coords.map((c) => geo.project(c as LatLon, track, cum));
  // Tracé en désordre (boucle) : on ne s'y fie pas.
  if (positions.some((x, i) => i > 0 && positions[i - 1] > x + 1)) return;
  let passed = 0;
  positions.forEach((x, i) => { if (x <= along + 30) passed = i; });
  const k = Math.min(passed, stops.length - 2);
  p.nextStop = stops[k + 1];
  p.stopsRemaining = stops.length - 1 - k;
  p.upcomingStops = stops.slice(k + 1);
}

function fillRiding(p: Progress, leg: Leg, now: number) {
  const stops = leg.stops;
  p.positionIsEstimated = true;
  p.targetName = alightingStop(leg)?.name || leg.to?.name || '';
  if (stops.length < 2) {
    p.stopsRemaining = stops.length ? 0 : null;
    p.position = geo.pointAtFraction(leg.path, p.legFraction);
    return;
  }
  // Dernier arrêt déjà quitté (ou en cours de stationnement).
  let k = 0;
  stops.forEach((s, i) => { if (s.arrival <= now) k = i; });
  k = Math.min(k, stops.length - 2);
  const current = stops[k];
  const next = stops[k + 1];
  p.nextStop = next;
  p.stopsRemaining = stops.length - 1 - k;
  p.upcomingStops = stops.slice(k + 1);
  const a = coordinate(current), b = coordinate(next);

  if (now < current.departure) {
    p.position = onTrack(a, leg.path);
    p.speed = 0;
  } else if (now >= next.arrival) {
    p.position = onTrack(b, leg.path);
    p.speed = 0;
  } else {
    const total = (next.arrival - current.departure) / 1000;
    const elapsed = (now - current.departure) / 1000;
    const acceleration = typicalAcceleration(leg.line?.mode ?? 'other');
    if (leg.path.length >= 2 && a && b) {
      const cum = geo.cumulative(leg.path);
      const da = geo.project(a, leg.path, cum);
      const db = geo.project(b, leg.path, cum);
      if (db > da) {
        const run = runProfile(elapsed, total, db - da, acceleration);
        p.position = geo.pointAt(leg.path, da + run.distance, cum);
        p.speed = run.speed;
        return;
      }
    }
    if (a && b) {
      const length = geo.distance(a, b);
      const run = runProfile(elapsed, total, length, acceleration);
      p.position = geo.interpolate([], a, b, run.distance / Math.max(1, length));
      p.speed = run.speed;
    } else {
      p.position = geo.interpolate(leg.path, a, b, fraction(now, current.departure, next.arrival));
    }
  }
}

function previousArrival(index: number, legs: Leg[]): number | null {
  for (let i = index - 1; i >= 0; i--) if (duration(legs[i]) > 0) return legs[i].arrival;
  return null;
}

// --- À quai, départ, arrivée ----------------------------------------------------------------------

export type StopState =
  | { kind: 'moving' }
  | { kind: 'arriving'; stop: Stop }
  | { kind: 'docked'; stop: Stop }
  | { kind: 'departing'; stop: Stop };

/** Fin de l'arrêt à quai, avec au moins 15 s d'arrêt affiché (les horaires indiquent souvent 0 s). */
export const dwellEnd = (stop: Stop) => Math.max(stop.departure, stop.arrival + 15_000);

/** État de la rame d'après les horaires, corrigé par le GPS quand il est disponible. */
export function stopState(p: Progress, now: number, position: LatLon | null = null, speed: number | null = null): StopState {
  const leg = p.leg;
  const mode = leg?.line?.mode;
  if (p.phase !== 'riding' || !leg || !mode) return { kind: 'moving' };
  const stops = leg.stops;
  const dist = (s: Stop) => {
    const c = coordinate(s);
    return c && position ? geo.distance(position, c) : Infinity;
  };
  const departedFrom = () => {
    const left = [...stops].reverse().find((s) => dwellEnd(s) <= now);
    return left && now - dwellEnd(left) < 15_000 ? left : null;
  };

  if (speed !== null && position) {
    if (speed < 0.8) {
      const nearest = stops.reduce<Stop | null>((best, s) => (!best || dist(s) < dist(best) ? s : best), null);
      if (nearest && dist(nearest) <= atStopTolerance(mode) && (nearest.id !== stops[0]?.id || now >= leg.departure)) {
        return { kind: 'docked', stop: nearest };
      }
    }
    if (speed > 3) {
      const left = departedFrom();
      if (left) return { kind: 'departing', stop: left };
      if (p.nextStop && p.nextStop.arrival - now < 30_000) return { kind: 'arriving', stop: p.nextStop };
      return { kind: 'moving' };
    }
  }
  for (const stop of stops.slice(1)) {
    if (stop.arrival - 5_000 <= now && now < dwellEnd(stop)) return { kind: 'docked', stop };
  }
  const left = departedFrom();
  if (left) return { kind: 'departing', stop: left };
  if (p.nextStop && p.nextStop.arrival - now < 30_000) return { kind: 'arriving', stop: p.nextStop };
  return { kind: 'moving' };
}

export const stopStateKey = (s: StopState) => (s.kind === 'moving' ? 'moving' : `${s.kind}-${s.stop.id}`);

// --- Textes courts de l'étape en cours (bandeau du guidage, page partagée) -------------------------

export interface TripTexts {
  phase: Phase;
  line: Line | null;
  caption: string;
  headline: string;
  bigValue: string;
  bigUnit: string;
  next: string | null;
}

export function texts(p: Progress, journey: Journey, now: number): TripTexts {
  const line = (p.phase === 'riding' ? p.leg?.line : p.nextTransitLeg?.line) ?? null;
  const target = F.shortName(p.targetName);
  const t: TripTexts = { phase: p.phase, line, caption: '', headline: target, bigValue: '', bigUnit: 'min', next: null };
  const mins = (to: number) => String(F.minutes((to - now) / 1000));

  switch (p.phase) {
    case 'riding': {
      const n = p.stopsRemaining ?? 0;
      t.caption = 'Descendez à';
      t.bigValue = String(n);
      t.bigUnit = n <= 1 ? 'arrêt' : 'arrêts';
      break;
    }
    case 'walking':
      t.caption = "Marchez jusqu'à";
      t.bigValue = String(Math.max(1, F.minutes((p.legEnd - now) / 1000)));
      break;
    case 'transfer':
      t.caption = `Correspondance · ${line?.name ?? 'à pied'}`;
      t.bigValue = String(Math.max(1, F.minutes((p.legEnd - now) / 1000)));
      break;
    case 'waiting':
      t.caption = `Prochain départ · ${line?.name ?? ''}`;
      t.bigValue = mins(p.nextTransitLeg?.departure ?? p.legEnd);
      break;
    case 'notStarted':
      t.caption = 'Départ dans';
      t.headline = target || 'Votre trajet';
      t.bigValue = mins(journey.departure);
      break;
    case 'arrived':
      t.caption = 'Arrivé';
      t.headline = F.shortName(destination(journey)?.name) || 'Destination';
      t.bigUnit = '';
      break;
  }
  if (p.nextLeg && p.phase !== 'arrived') {
    if (p.nextLeg.line) {
      const stop = boardingStop(p.nextLeg);
      t.next = `Ensuite ${p.nextLeg.line.name}${stop ? ` · ${F.shortName(stop.name)}` : ''}`;
    } else {
      t.next = `Ensuite ${F.duration(duration(p.nextLeg))} à pied`;
    }
  }
  return t;
}
