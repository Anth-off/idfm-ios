// Le guidage du site : mêmes cas que les tests de LigneCore (TripTrackerTests, LiveTripTests…), sur la même
// réponse PRIM enregistrée (Oberkampf → La Défense, métro 9 puis RER A), nettoyée par l'API du serveur.
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import { test } from 'node:test';
// @ts-expect-error le module du serveur est en JavaScript, sans types
import { journeys as mapJourneys } from '../../server/src/navitia.js';
import * as geo from '../src/lib/geo.ts';
import * as live from '../src/lib/live.ts';
import * as tracker from '../src/lib/tracker.ts';
import * as V from '../src/lib/voice.ts';
import { coordinate, hydrateJourney, type Journey, type LatLon, type Line, type Departure } from '../src/lib/types.ts';

const fixture = (name: string) =>
  JSON.parse(readFileSync(new URL(`../../Packages/LigneCore/Tests/LigneCoreTests/Fixtures/${name}`, import.meta.url), 'utf8'));
const all = (): Journey[] => mapJourneys(fixture('journeys.json')).map(hydrateJourney);
const journey = all()[0];
const metro = journey.legs[1];
const rer = journey.legs[4];

test('avant le départ, dans la rame, en correspondance, arrivé', () => {
  const before = tracker.progress(journey, journey.departure - 300_000);
  assert.equal(before.phase, 'notStarted');
  assert.equal(before.targetName, 'Oberkampf');
  assert.equal(before.nextTransitLeg?.line?.code, '9');

  const a = metro.stops[2], b = metro.stops[3];
  const midpoint = a.departure + (b.arrival - a.departure) / 2;
  const p = tracker.progress(journey, midpoint);
  assert.equal(p.phase, 'riding');
  assert.equal(p.legIndex, 1);
  assert.equal(p.stopsRemaining, 5);
  assert.equal(p.nextStop?.id, b.id);
  assert.equal(p.upcomingStops.length, 5);
  assert.equal(p.targetName, 'Havre-Caumartin');
  assert.equal(p.nextLeg?.kind, 'transfer');
  assert.ok(p.positionIsEstimated);
  const ca = coordinate(a) as LatLon, cb = coordinate(b) as LatLon;
  const gap = geo.distance(ca, cb);
  assert.ok(p.position && geo.distance(p.position, ca) < gap && geo.distance(p.position, cb) < gap, 'entre les deux stations');

  const transfer = journey.legs[2];
  const p1 = tracker.progress(journey, transfer.departure + 60_000);
  assert.equal(p1.phase, 'transfer');
  assert.equal(p1.targetName, 'Auber');
  assert.equal(p1.nextTransitLeg?.line?.code, 'A');
  const p2 = tracker.progress(journey, journey.legs[3].departure + 30_000);
  assert.equal(p2.phase, 'waiting');
  assert.equal(p2.targetName, 'Auber');
  const p3 = tracker.progress(journey, journey.arrival + 1000);
  assert.equal(p3.phase, 'arrived');
  assert.equal(p3.journeyFraction, 1);
});

test('dans la rame, le GPS ne compte que sur la voie', () => {
  const a = metro.stops[2], b = metro.stops[3];
  const now = a.departure + (b.arrival - a.departure) / 2;
  const onTrack = metro.path[Math.floor(metro.path.length / 2)];
  const p1 = tracker.progress(journey, now, onTrack);
  assert.ok(p1.position && geo.distance(p1.position, onTrack) < 1);
  assert.equal(p1.positionIsEstimated, false);
  const far: LatLon = [48.8, 2.2];
  const p2 = tracker.progress(journey, now, far);
  assert.notDeepEqual(p2.position, far);
  assert.ok(p2.positionIsEstimated);
});

test('RER sans vraie géométrie : un GPS précis loin de la ligne droite est cru', () => {
  // RER C du 07/12 : PRIM ne donne qu'une ligne droite Bibliothèque François-Mitterrand → Juvisy (15,5 km) ; la voie
  // longe la Seine jusqu'à 2,8 km plus à l'est. Comme CoarseTrackTests côté iPhone.
  const t0 = rer.departure;
  const stop = (id: string, name: string, lat: number, lon: number, arrival: number, departure = arrival) => ({
    id, name, lat, lon, arrival: t0 + arrival * 1000, departure: t0 + departure * 1000, baseArrival: null, baseDeparture: null,
  });
  const leg = {
    ...rer, id: 'rer-c', departure: t0, arrival: t0 + 1_200_000, path: [] as LatLon[],
    stops: [
      stop('bfm', 'Bibliothèque François Mitterrand', 48.82888, 2.37776, 0),
      stop('juvisy', 'Juvisy', 48.68971, 2.38334, 600, 630),
      stop('bretigny', 'Brétigny', 48.60665, 2.30196, 1200),
    ],
  };
  const trip: Journey = { ...journey, departure: t0, arrival: t0 + 1_200_000, legs: [leg] };
  const choisy: LatLon = [48.7647, 2.4093];
  const now = t0 + 700_000;

  const f = geo.fit(choisy, leg.stops.map((s) => [s.lat, s.lon] as LatLon));
  assert.ok(f && f.coarse && Math.abs(f.offset - 2120) < 60);

  const p = tracker.progress(trip, now, choisy, 10);
  assert.equal(p.phase, 'riding');
  assert.equal(p.positionIsEstimated, false);
  assert.deepEqual(p.position, choisy);
  assert.equal(p.nextStop?.name, 'Juvisy');
  assert.equal(p.stopsRemaining, 2);

  const far = tracker.progress(trip, now, [48.76, 2.55], 10);
  assert.ok(far.positionIsEstimated, 'à 12 km : une autre ligne');
  assert.equal(far.nextStop?.name, 'Brétigny');
  assert.ok(tracker.progress(trip, now, choisy, 90).positionIsEstimated, 'GPS imprécis loin du tracé');

  assert.equal(live.missedDeparture(leg, t0 + 200_000, choisy, 0), false, 'arrêtée en ligne, loin de la droite');
  assert.equal(live.missedDeparture(leg, t0 + 200_000, [48.82888, 2.37776], 0), true, 'restée sur le quai');
  assert.equal(live.missedDeparture(leg, t0 + 200_000, [48.76, 2.55], 0), true, 'ailleurs');
});

test('textes du bandeau pendant le trajet', () => {
  const now = metro.stops[2].departure + 30_000;
  const t = tracker.texts(tracker.progress(journey, now), journey, now);
  assert.deepEqual([t.caption, t.headline, t.bigValue, t.bigUnit, t.line?.code], ['Descendez à', 'Havre-Caumartin', '5', 'arrêts', '9']);
  assert.ok(t.next?.startsWith('Ensuite'));
});

test('retards : correspondance qui saute, arrivée qui bouge', () => {
  const late = live.delayed(journey, 240_000, 1, 3);
  assert.equal(late.legs[1].arrival, metro.arrival + 240_000);
  assert.equal(late.legs[1].stops[2].departure, metro.stops[2].departure, 'les arrêts déjà passés ne bougent pas');
  assert.equal(late.legs[1].stops[3].arrival, metro.stops[3].arrival + 240_000);
  assert.equal(late.legs[2].arrival, journey.legs[2].arrival + 240_000, 'la correspondance à pied suit');
  assert.equal(late.legs[4].departure, rer.departure, 'le RER ne nous attend pas');
  assert.equal(late.arrival, journey.arrival);
  assert.equal(live.firstBrokenConnection(late, journey.departure), 4);
  assert.equal(live.firstBrokenConnection(live.delayed(journey, 60_000, 1, 3), journey.departure), null, "l'attente sur le quai absorbe 1 min");
  assert.equal(live.firstBrokenConnection(journey, journey.departure), null);

  const lastLine = live.delayed(journey, 120_000, 4);
  assert.equal(lastLine.arrival, journey.arrival + 120_000);
  assert.equal(lastLine.legs[5].departure, journey.legs[5].departure + 120_000);
});

test('temps réel : notre rame, pas la précédente ni celle d\'en face', () => {
  const line: Line = { ...(rer.line as Line) };
  const stop = rer.stops[0];
  const base = stop.baseDeparture ?? stop.departure;
  // Comme dans les réponses PRIM : chaque passage porte la direction de son propre train.
  const passage = (time: number, baseTime: number, direction: string): Departure => ({
    time, baseTime, direction, line: { ...line, direction, headsign: null }, stopPointId: stop.id, stopName: stop.name, realtime: true,
    vehicleJourneyId: null, tripName: null, platform: '2', mission: null,
  });
  const ours = passage(base + 180_000, base + 20_000, line.direction);
  const passages = [
    passage(base - 200_000, base - 300_000, line.direction),
    passage(base + 30_000, base + 10_000, 'Marne-la-Vallée Chessy'),
    ours,
  ];
  const leg = { ...rer, vehicleJourneyId: null, tripName: null };
  assert.equal(live.passage(leg, 0, false, passages), ours);
  assert.equal(live.delta(leg, 0, false, passages), ours.time - stop.departure);
  assert.equal(live.boardingInfo(leg, passages)?.platform, '2');
  assert.equal(live.boardingTitle({ direction: 'Pont de Sèvres', mission: null, platform: null, mode: 'metro' }), 'Quai direction Pont de Sèvres');
  assert.equal(live.boardingTitle({ direction: 'Gare de Lyon', mission: null, platform: null, mode: 'bus' }), 'Arrêt direction Gare de Lyon');
});

test('recalcul depuis la rame : le bout de trajet en rame est gardé', () => {
  const [current, alternative] = all();
  const ride = current.legs[1];
  const spliced = live.splicing(ride, 3, alternative);
  assert.equal(spliced.legs.length, alternative.legs.length + 1);
  assert.equal(spliced.legs[0].stops.length, 4);
  assert.equal(spliced.legs[0].arrival, ride.stops[3].arrival);
  assert.equal(spliced.legs[0].to?.id, ride.stops[3].id);
  assert.deepEqual(spliced.legs[0].path.at(-1), coordinate(ride.stops[3]));
  assert.equal(spliced.arrival, alternative.arrival);
  assert.ok(live.isSameRoute(current, current));
  assert.equal(live.isSameRoute(current, alternative), false);
});

function pointOnMetro(): [LatLon, number] {
  const a = coordinate(metro.stops[2]) as LatLon, b = coordinate(metro.stops[3]) as LatLon;
  const mid: LatLon = [(a[0] + b[0]) / 2, (a[1] + b[1]) / 2];
  const cum = geo.cumulative(metro.path);
  return [geo.pointAt(metro.path, geo.project(mid, metro.path, cum), cum) as LatLon, geo.bearing(a, b)];
}

test('déjà dans un train plus tôt : le trajet se recale dessus', () => {
  const [position, course] = pointOnMetro();
  const now = metro.stops[2].departure - 20 * 60_000;
  const match = live.detectOnBoard(journey, position, course, 12, now);
  assert.equal(match?.legIndex, 1);
  assert.ok(match && Math.abs(match.delta + 20 * 60_000) <= 120_000);
  const recaled = live.boarding(journey, 1, (match as { delta: number }).delta);
  const p = tracker.progress(recaled, now, position);
  assert.equal(p.phase, 'riding', 'on suit le train réel, pas une marche vers la gare');
  assert.equal(p.legIndex, 1);
  assert.equal(recaled.legs[4].departure, rer.departure, 'le RER garde son horaire');

  const at = metro.stops[2].departure;
  assert.equal(live.detectOnBoard(journey, position, course, 1.4, at), null, 'à pied');
  assert.equal(live.detectOnBoard(journey, position, (course + 180) % 360, 12, at), null, "train d'en face");
  assert.equal(live.detectOnBoard(journey, [48.8, 2.2], course, 12, at), null, 'loin de la ligne');
  assert.notEqual(live.detectOnBoard(journey, position, null, 12, at), null, 'sans cap, on se fie au tracé');

  // Un RER de 225 m encore le long du quai d'Auber n'est pas « parti ».
  const cum = geo.cumulative(rer.path);
  assert.equal(live.detectOnBoard(journey, geo.pointAt(rer.path, 90, cum) as LatLon, null, 6, rer.departure, 2), null);
  assert.equal(live.detectOnBoard(journey, geo.pointAt(rer.path, 400, cum) as LatLon, null, 12, rer.departure + 60_000, 2)?.legIndex, 4);
});

test('train raté : resté sur le quai, ou loin de la ligne', () => {
  const auber = coordinate(rer.stops[0]) as LatLon;
  const after = rer.departure + 90_000;
  assert.ok(live.missedDeparture(rer, after, auber, 0), 'resté sur le quai');
  assert.equal(live.missedDeparture(rer, rer.departure + 20_000, auber, 0), false, 'trop tôt pour conclure');
  assert.equal(live.missedDeparture(rer, after, auber, 10), false, 'le train roule : on est dedans');
  assert.equal(live.missedDeparture(rer, after, geo.pointAtFraction(rer.path, 0.4), 0), false, 'train arrêté en ligne');
  assert.ok(live.missedDeparture(rer, after, [48.8, 2.45], 1), 'ailleurs');
});

test('à quai, départ, arrivée, en route', () => {
  const state = (at: number, position: LatLon | null = null, speed: number | null = null) =>
    tracker.stopState(tracker.progress(journey, at), at, position, speed);
  let index = 2;
  while (index < metro.stops.length - 1 && metro.stops[index].arrival - tracker.dwellEnd(metro.stops[index - 1]) < 70_000) index++;
  const station = metro.stops[index];
  const previous = metro.stops[index - 1];
  assert.deepEqual(state(station.arrival + 2000), { kind: 'docked', stop: station });
  assert.deepEqual(state(tracker.dwellEnd(station) + 5000), { kind: 'departing', stop: station });
  assert.deepEqual(state(station.arrival - 20_000), { kind: 'arriving', stop: station });
  assert.deepEqual(state(tracker.dwellEnd(previous) + 20_000), { kind: 'moving' });
  assert.deepEqual(state(station.arrival - 40_000, coordinate(station), 0), { kind: 'docked', stop: station }, 'immobile à la station, en avance');
  assert.equal(tracker.stopStateKey({ kind: 'docked', stop: station }), `docked-${station.id}`);
});

test('géométrie : quai de 225 m, cap, accélération de la rame', () => {
  const path: LatLon[] = [[48.85, 2.3], [48.85, 2.32]];
  const slice = geo.slice(path, 100, 325);
  assert.equal(slice.length, 2);
  assert.ok(Math.abs(geo.distance(slice[0], slice[1]) - 225) < 1);
  const here: LatLon = [48.85, 2.35];
  assert.ok(Math.abs(geo.bearing(here, [48.86, 2.35])) < 0.5);
  assert.ok(Math.abs(geo.bearing(here, [48.85, 2.36]) - 90) < 0.5);
  assert.ok(Math.abs(geo.bearing(here, [48.84, 2.35]) - 180) < 0.5);
  const run = tracker.runProfile(30, 60, 600, 1);
  assert.ok(Math.abs(run.distance - 300) < 1, 'à mi-temps, à mi-chemin');
  assert.ok(tracker.runProfile(5, 60, 600, 1).speed < run.speed, 'la rame accélère au départ');
  assert.equal(tracker.runProfile(60, 60, 600, 1).distance, 600);
});

test('annonces vocales', () => {
  assert.equal(V.spokenLine(rer.line as Line), 'le RER A');
  assert.equal(V.spokenLine(metro.line as Line), 'le métro 9');
  assert.match(V.start(journey), /^C'est parti pour 14 Place Carpeaux\. Arrivée prévue à \d+ h \d{2}\. Prenez le métro 9 à Oberkampf/);
  const now = metro.stops[2].departure + 30_000;
  assert.equal(V.step(tracker.progress(journey, now), journey, null, now), 'Vous êtes dans le métro 9. Descendez à Havre-Caumartin, dans 5 arrêts.');
  assert.equal(V.docked(metro.stops.at(-1)!, 0, true), 'Havre-Caumartin. Descendez ici.');
});
