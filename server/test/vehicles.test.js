// Carte en temps réel : placement des véhicules sur leur ligne d'après les heures de passage, et l'API.
import assert from 'node:assert/strict';
import { createServer } from 'node:http';
import { test } from 'node:test';
import { createApp } from '../src/app.js';
import { openStore } from '../src/db.js';
import { vehicleService } from '../src/vehicles-service.js';
import {
  Network, VehicleTracker, decodeTrack, encodeTrack, lineCode, positionAt, queryVehicles, stopKeyFromId, stopKeyFromRef, vehicleDetail,
} from '../src/vehicles.js';

const NOW = Date.parse('2026-11-30T08:00:00Z');

// Une ligne de métro est-ouest, à 48,85° : arrêts A (2,30), B (2,35) et C (2,40), quais de chaque sens.
// Les tracés d'IDFM sont des parcours dans un sens : un vers l'est, un vers l'ouest.
function network() {
  const stop = (id, name, lon) => ({ id: 'IDFM:C00001', stop_id: `IDFM:${id}`, stop_name: name, stop_lon: String(lon), stop_lat: '48.85' });
  const line = (coords) => ({ type: 'Feature', properties: { route_id: 'IDFM:C00001' }, geometry: { type: 'LineString', coordinates: coords } });
  const east = [];
  for (let lon = 2.30; lon <= 2.40001; lon += 0.005) east.push([Math.round(lon * 1e5) / 1e5, 48.85]);
  return new Network({
    lines: [{ id_line: 'C00001', shortname_line: '99', transportmode: 'metro', colourweb_hexa: 'ffbe00', textcolourweb_hexa: '000000', status: 'active' }],
    stops: [stop(1, 'A', 2.30), stop(2, 'B', 2.35), stop(3, 'C', 2.40), stop(11, 'A', 2.30), stop(12, 'B', 2.35), stop(13, 'C', 2.40)],
    shapes: [line(east), line([...east].reverse())],
  });
}

function siri(journeys) {
  return { Siri: { ServiceDelivery: { EstimatedTimetableDelivery: [{ EstimatedJourneyVersionFrame: [{ EstimatedVehicleJourney: journeys }] }] } } };
}

function journey(id, destination, calls) {
  return {
    LineRef: { value: 'STIF:Line::C00001:' },
    DatedVehicleJourneyRef: { value: id },
    DestinationRef: { value: `STIF:StopPoint:Q:${destination.id}:` },
    DestinationName: [{ value: destination.name }],
    EstimatedCalls: {
      EstimatedCall: calls.map(([stopId, seconds, aimedSeconds]) => ({
        StopPointRef: { value: `STIF:StopPoint:Q:${stopId}:` },
        ExpectedArrivalTime: new Date(NOW + seconds * 1000).toISOString(),
        ExpectedDepartureTime: new Date(NOW + seconds * 1000).toISOString(),
        ...(aimedSeconds !== undefined ? { AimedDepartureTime: new Date(NOW + aimedSeconds * 1000).toISOString() } : {}),
      })),
    },
  };
}

test('identifiants : lignes et arrêts de PRIM et des données ouvertes', () => {
  assert.equal(lineCode('STIF:Line::C01742:'), 'C01742');
  assert.equal(lineCode('IDFM:C01742'), 'C01742');
  assert.equal(stopKeyFromRef('STIF:StopPoint:Q:22084:'), 'Q:22084');
  assert.equal(stopKeyFromRef('STIF:StopArea:SP:45739:'), 'SP:45739');
  assert.equal(stopKeyFromRef('STIF:StopPoint:BP:1:'), null);
  assert.equal(stopKeyFromId('IDFM:22084'), 'Q:22084');
  assert.equal(stopKeyFromId('IDFM:monomodalStopPlace:45739'), 'SP:45739');
});

test('le véhicule est placé avant son prochain arrêt, dans le bon sens, et y arrive à l\'heure', () => {
  const tracker = new VehicleTracker(network());
  // Passages dans le désordre (comme la RATP) : C à +4 min, B à +1 min, avec 30 s de retard sur B.
  const snapshot = tracker.update(siri([journey('J1', { id: 3, name: 'C' }, [[3, 240], [2, 60, 30]])]), NOW);
  assert.equal(snapshot.vehicles.length, 1);
  const vehicle = snapshot.vehicles[0];
  assert.equal(vehicle.next, 'B');
  assert.equal(vehicle.delay, 30);
  assert.equal(vehicle.mode, 'metro');
  const [lon, lat] = positionAt(vehicle, NOW / 1000);
  assert.ok(lon > 2.30 && lon < 2.35, `entre A et B (${lon})`);
  assert.ok(Math.abs(lat - 48.85) < 1e-4);
  const [atB] = positionAt(vehicle, NOW / 1000 + 60);
  assert.ok(Math.abs(atB - 2.35) < 0.001, `à B à l'heure de passage (${atB})`);
  const [later] = positionAt(vehicle, NOW / 1000 + 150);
  assert.ok(later > 2.36 && later < 2.40, `puis vers C (${later})`);
  assert.deepEqual(snapshot.lines.C00001, { code: '99', mode: 'metro', color: 'FFBE00', text: '000000' });
});

test('dans l\'autre sens, le véhicule suit le tracé vers l\'ouest', () => {
  const tracker = new VehicleTracker(network());
  const snapshot = tracker.update(siri([journey('J2', { id: 11, name: 'A' }, [[12, 60]])]), NOW);
  const vehicle = snapshot.vehicles[0];
  const [now] = positionAt(vehicle, NOW / 1000);
  const [after] = positionAt(vehicle, NOW / 1000 + 120);
  assert.ok(now > 2.35, `à l'est de B (${now})`);
  assert.ok(after < 2.35, `puis à l'ouest de B (${after})`);
});

test('le dernier arrêt passé sert de départ à la réponse suivante', () => {
  const tracker = new VehicleTracker(network());
  tracker.update(siri([journey('J1', { id: 3, name: 'C' }, [[2, 60], [3, 240]])]), NOW);
  // 90 s plus tard, B n'est plus annoncé : la rame est entre B (passée à +60 s) et C (+240 s).
  const snapshot = tracker.update(siri([journey('J1', { id: 3, name: 'C' }, [[3, 240]])]), NOW + 90_000);
  const [lon] = positionAt(snapshot.vehicles[0], NOW / 1000 + 90);
  assert.ok(Math.abs(lon - (2.35 + 0.05 * (30 / 180))) < 0.002, `un sixième du chemin entre B et C (${lon})`);
});

test('pas encore en service : rien sur la carte', () => {
  const tracker = new VehicleTracker(network());
  const snapshot = tracker.update(siri([journey('J3', { id: 3, name: 'C' }, [[2, 1800], [3, 1980]])]), NOW);
  assert.equal(snapshot.vehicles.length, 0);
});

test('zone, modes et trajectoire compacte', () => {
  const snapshot = new VehicleTracker(network()).update(siri([journey('J1', { id: 3, name: 'C' }, [[2, 60], [3, 240]])]), NOW);
  const inside = queryVehicles(snapshot, { bbox: [2.2, 48.8, 2.5, 48.9], nowSec: NOW / 1000 + 25 });
  assert.equal(inside.vehicles.length, 1);
  assert.equal(inside.lines.C00001.code, '99');
  const vehicle = inside.vehicles[0];
  assert.ok(vehicle.t0 <= NOW / 1000 + 25 && vehicle.t0 > NOW / 1000 + 10, 'la trajectoire commence maintenant');
  const decoded = decodeTrack(vehicle.p);
  const full = snapshot.vehicles[0].p;
  assert.deepEqual(decoded, full.slice(full.length - decoded.length), 'les écarts redonnent les mêmes points');
  assert.ok(vehicle.p.slice(2).every((v) => Math.abs(v) < 1000), 'écarts de quelques chiffres');
  assert.deepEqual(decodeTrack(encodeTrack([2.3, 48.85, 2.30012, 48.85001])), [2.3, 48.85, 2.30012, 48.85001]);
  assert.equal(queryVehicles(snapshot, { bbox: [2.5, 48.8, 2.6, 48.9], nowSec: NOW / 1000 }).vehicles.length, 0);
  assert.equal(queryVehicles(snapshot, { bbox: [2.2, 48.8, 2.5, 48.9], modes: new Set(['bus']), nowSec: NOW / 1000 }).vehicles.length, 0);
  const detail = vehicleDetail(snapshot, 'J1');
  assert.deepEqual(detail.calls.map((c) => c.name), ['B', 'C']);
  // Trajectoire raccourcie à 1 minute : 7 points (maintenant, puis toutes les 10 s), les mêmes que la complète.
  const short = queryVehicles(snapshot, { bbox: [2.2, 48.8, 2.5, 48.9], nowSec: NOW / 1000 + 25, horizon: 60 }).vehicles[0];
  assert.equal(decodeTrack(short.p).length / 2, 7);
  assert.deepEqual(decodeTrack(short.p), decoded.slice(0, 14));
  assert.equal(short.t0, vehicle.t0);
});

test('API : jeton de l\'app, zone valide, carte prête', async () => {
  const snapshot = new VehicleTracker(network()).update(siri([journey('J1', { id: 3, name: 'C' }, [[2, 60], [3, 240]])]), NOW);
  const store = openStore(':memory:');
  const ready = vehicleService({ snapshot });
  const server = createServer(createApp({ store, apple: null, vehicles: ready, config: { appToken: 'jeton-app' }, now: () => NOW }));
  await new Promise((resolve) => server.listen(0, '127.0.0.1', resolve));
  const base = `http://127.0.0.1:${server.address().port}`;
  const get = (path, token = 'jeton-app') => fetch(base + path, { headers: token ? { 'x-ligne-token': token } : {} });
  try {
    assert.equal((await get('/v1/vehicles?bbox=2.2,48.8,2.5,48.9', null)).status, 401);
    assert.equal((await get('/v1/vehicles?bbox=2.2,48.8,2.5', 'jeton-app')).status, 400);
    assert.equal((await get('/v1/vehicles?bbox=1,40,9,50')).status, 400, 'zone trop grande');
    const ok = await get('/v1/vehicles?bbox=2.2,48.8,2.5,48.9&modes=metro,rer');
    assert.equal(ok.status, 200);
    const body = await ok.json();
    assert.equal(body.vehicles.length, 1);
    assert.equal(body.step, 10);
    const short = await (await get('/v1/vehicles?bbox=2.2,48.8,2.5,48.9&horizon=60&limit=1200')).json();
    assert.equal(decodeTrack(short.vehicles[0].p).length / 2, 7, 'trajectoire d\'une minute');
    assert.equal((await get('/v1/vehicle?id=J1')).status, 200);
    assert.equal((await get('/v1/vehicle?id=inconnu')).status, 404);
    ready.state.snapshot = null;
    assert.equal((await get('/v1/vehicles?bbox=2.2,48.8,2.5,48.9')).status, 503, 'carte en préparation');
  } finally {
    await new Promise((resolve) => server.close(resolve));
    store.close();
  }
});
