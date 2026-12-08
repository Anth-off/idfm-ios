// Carte en temps réel : placement des véhicules sur leur ligne d'après les heures de passage, et l'API.
import assert from 'node:assert/strict';
import { mkdtempSync, rmSync } from 'node:fs';
import { createServer } from 'node:http';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { DatabaseSync } from 'node:sqlite';
import { test } from 'node:test';
import { cleanCrowding, cleanProbe, createApp } from '../src/app.js';
import { openStore } from '../src/db.js';
import { vehicleService } from '../src/vehicles-service.js';
import {
  Network, VehicleTracker, decodeTrack, encodeTrack, lineCode, parisSlot, positionAt, queryObserved, queryVehicles, sectionTrack, stopKeyFromId, stopKeyFromRef,
  vehicleDetail,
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
  // Le cap de la voie, dans le sens de la course : plein ouest.
  assert.equal(queryVehicles(snapshot, { bbox: [2.2, 48.8, 2.5, 48.9], nowSec: NOW / 1000 }).vehicles[0].heading, 270);
});

test('le dernier arrêt passé sert de départ à la réponse suivante', () => {
  const tracker = new VehicleTracker(network());
  tracker.update(siri([journey('J1', { id: 3, name: 'C' }, [[2, 60], [3, 240]])]), NOW);
  // 90 s plus tard, B n'est plus annoncé : la rame est entre B (à quai à +60 s, repartie 20 s plus tard, l'arrêt
  // habituel du métro) et C (+240 s).
  const snapshot = tracker.update(siri([journey('J1', { id: 3, name: 'C' }, [[3, 240]])]), NOW + 90_000);
  const [lon] = positionAt(snapshot.vehicles[0], NOW / 1000 + 90);
  assert.ok(Math.abs(lon - (2.35 + 0.05 * (10 / 160))) < 0.002, `un seizième du chemin entre B et C (${lon})`);
  // La fiche dit d'où il vient : B, quitté à +80 s.
  assert.deepEqual(vehicleDetail(snapshot, 'J1').prev, { name: 'B', at: NOW / 1000 + 80 });
  // Et où il est maintenant (la Live Activity touchée y ramène la carte), arrondi au mètre près.
  const [detailLon, detailLat] = vehicleDetail(snapshot, 'J1', NOW / 1000 + 90).pos;
  assert.ok(Math.abs(detailLon - lon) < 2e-5, `même position que la carte (${detailLon})`);
  assert.ok(detailLat > 48 && detailLat < 49);
});

test('l\'arrêt d\'où vient le véhicule : celui qu\'il vient de quitter, sinon aucun', () => {
  const tracker = new VehicleTracker(network());
  // La rame était à A il y a 30 s (encore annoncé) et l'a quitté 20 s plus tard ; B dans deux minutes et demie.
  const snapshot = tracker.update(siri([journey('J1', { id: 3, name: 'C' }, [[1, -30], [2, 150], [3, 330]])]), NOW);
  assert.deepEqual(vehicleDetail(snapshot, 'J1').prev, { name: 'A', at: NOW / 1000 - 10 });
  // Deux rames mêlées par la RATP : A quitté il y a 10 s, mais B (3,7 km plus loin) dans 20 s. Ce n'est pas d'où
  // vient cette rame.
  const mixed = new VehicleTracker(network()).update(siri([journey('J3', { id: 3, name: 'C' }, [[1, -30], [2, 20], [3, 200]])]), NOW);
  assert.equal(vehicleDetail(mixed, 'J3')?.prev, undefined);
  // Au départ du terminus : rien avant.
  const first = new VehicleTracker(network()).update(siri([journey('J2', { id: 3, name: 'C' }, [[1, 30], [2, 150]])]), NOW);
  assert.equal(vehicleDetail(first, 'J2')?.prev, undefined);
});

// Une course dont chaque arrêt a son heure d'arrivée et son heure de départ (null : absente), comme les RER.
function journeyTimes(id, destination, calls) {
  const iso = (seconds) => new Date(NOW + seconds * 1000).toISOString();
  return {
    ...journey(id, destination, []),
    EstimatedCalls: {
      EstimatedCall: calls.map(([stopId, arrival, departure]) => ({
        StopPointRef: { value: `STIF:StopPoint:Q:${stopId}:` },
        ...(arrival !== null ? { ExpectedArrivalTime: iso(arrival) } : {}),
        ...(departure !== null ? { ExpectedDepartureTime: iso(departure) } : {}),
      })),
    },
  };
}

test('retard qui grandit d\'une réponse à l\'autre : le véhicule attend sur place au lieu de reculer', () => {
  const tracker = new VehicleTracker(network());
  tracker.update(siri([journey('J1', { id: 3, name: 'C' }, [[2, 60], [3, 240]])]), NOW);
  // Une minute plus tard, à quai à B d'après la réponse précédente ; la suivante l'y fait arriver 40 s plus tard.
  const held = tracker.update(siri([journey('J1', { id: 3, name: 'C' }, [[2, 100], [3, 280]])]), NOW + 60_000).vehicles[0];
  for (const seconds of [60, 75, 90, 100, 115]) {
    const [lon] = positionAt(held, NOW / 1000 + seconds);
    assert.ok(Math.abs(lon - 2.35) < 0.0005, `reste à quai à B à +${seconds} s (${lon})`);
  }
  const [gone] = positionAt(held, NOW / 1000 + 140);
  assert.ok(gone > 2.352, `repart vers C après son arrêt, à l'heure de la nouvelle réponse (${gone})`);
  let last = 0;
  for (let seconds = 60; seconds <= 240; seconds += 5) {
    const [lon] = positionAt(held, NOW / 1000 + seconds);
    assert.ok(lon >= last - 1e-5, `jamais en arrière (+${seconds} s : ${lon} après ${last})`);
    last = lon;
  }
  // Les positions clés pour l'app partent aussi de B.
  assert.ok(held.k.length >= 4);

  // Une vraie correction (5 min de plus) : la nouvelle position l'emporte, il recule.
  const other = new VehicleTracker(network());
  other.update(siri([journey('J2', { id: 3, name: 'C' }, [[2, 60], [3, 240]])]), NOW);
  const moved = other.update(siri([journey('J2', { id: 3, name: 'C' }, [[2, 400], [3, 580]])]), NOW + 60_000).vehicles[0];
  const [back] = positionAt(moved, NOW / 1000 + 60);
  assert.ok(back < 2.349, `5 min de retard en plus : avant B (${back})`);
});

test('arrêt en gare : le véhicule reste à quai entre son arrivée et son départ', () => {
  const tracker = new VehicleTracker(network());
  // Comme un RER : à B de +60 à +110 s (50 s d'arrêt), puis C (3,7 km plus loin) à +400 s, son terminus (arrivée seule).
  const snapshot = tracker.update(siri([journeyTimes('R1', { id: 3, name: 'C' }, [[2, 60, 110], [3, 400, null]])]), NOW);
  const vehicle = snapshot.vehicles[0];
  for (const seconds of [60, 80, 100, 110]) {
    const [lon] = positionAt(vehicle, NOW / 1000 + seconds);
    assert.ok(Math.abs(lon - 2.35) < 0.0005, `à quai à B à +${seconds} s (${lon})`);
  }
  const [before] = positionAt(vehicle, NOW / 1000 + 30);
  assert.ok(before < 2.349, `en approche de B à +30 s (${before})`);
  // 65 s après son départ de B, sur les 290 s jusqu'à C (la trajectoire couvre les 3 prochaines minutes).
  const [after] = positionAt(vehicle, NOW / 1000 + 175);
  assert.ok(Math.abs(after - (2.35 + 0.05 * (65 / 290))) < 0.002, `en route vers C, 65 s après son départ de B (${after})`);
  // La fiche : le départ de B (l'heure des horaires) et son arrivée à quai.
  const detail = vehicleDetail(snapshot, 'R1');
  assert.deepEqual(detail.calls[0], { name: 'B', at: NOW / 1000 + 110, arr: NOW / 1000 + 60, delay: null });
  assert.deepEqual(detail.calls[1], { name: 'C', at: NOW / 1000 + 400, delay: null });
  // À quai à B : B reste son prochain arrêt jusqu'au départ.
  const docked = new VehicleTracker(network()).update(siri([journeyTimes('R1', { id: 3, name: 'C' }, [[2, -20, 30], [3, 320, null]])]), NOW);
  assert.equal(docked.vehicles[0].next, 'B');
  const [atB] = positionAt(docked.vehicles[0], NOW / 1000);
  assert.ok(Math.abs(atB - 2.35) < 0.0005, `à quai à B (${atB})`);
});

test('arrêt en station : une seule heure (métro), le véhicule repart 20 s après', () => {
  const tracker = new VehicleTracker(network());
  const snapshot = tracker.update(siri([journey('M1', { id: 3, name: 'C' }, [[2, 60], [3, 240]])]), NOW);
  const vehicle = snapshot.vehicles[0];
  const [arrived] = positionAt(vehicle, NOW / 1000 + 60);
  const [stillThere] = positionAt(vehicle, NOW / 1000 + 80);
  const [gone] = positionAt(vehicle, NOW / 1000 + 100);
  assert.ok(Math.abs(arrived - 2.35) < 0.0005 && Math.abs(stillThere - 2.35) < 0.0005, `à quai de +60 à +80 s (${arrived}, ${stillThere})`);
  assert.ok(gone > 2.352, `reparti à +100 s (${gone})`);
  // L'heure annoncée reste celle de PRIM : pas d'heure d'arrivée à part.
  assert.deepEqual(vehicleDetail(snapshot, 'M1').calls[0], { name: 'B', at: NOW / 1000 + 60, delay: null });
});

test('au terminus de sa course, le véhicule reste à quai, même si le tracé continue', () => {
  // Une course qui s'arrête à B, sur le tracé A → C.
  const tracker = new VehicleTracker(network());
  const snapshot = tracker.update(siri([journeyTimes('T1', { id: 2, name: 'B' }, [[1, -100, -90], [2, 60, null]])]), NOW);
  const vehicle = snapshot.vehicles[0];
  for (const seconds of [60, 100, 150]) {
    const [lon] = positionAt(vehicle, NOW / 1000 + seconds);
    assert.ok(Math.abs(lon - 2.35) < 0.0005, `au terminus B à +${seconds} s (${lon})`);
  }
});

test('au terminus d\'où il part : à quai jusqu\'au départ, le long de la voie', () => {
  // Départ de A dans 5 minutes (heure de départ seule, comme le premier arrêt d'un RER), puis B et C (3,7 km plus loin
  // chacun, 5 minutes plus tard).
  const tracker = new VehicleTracker(network());
  const snapshot = tracker.update(siri([
    journeyTimes('O1', { id: 3, name: 'C' }, [[1, null, 300], [2, 600, 610], [3, 900, null]]),
    journeyTimes('O2', { id: 11, name: 'A' }, [[13, null, 300], [12, 600, 610], [11, 900, null]]),
  ]), NOW);
  const east = snapshot.vehicles.find((v) => v.id === 'O1');
  for (const seconds of [0, 150, 290]) {
    const [lon] = positionAt(east, NOW / 1000 + seconds);
    assert.ok(Math.abs(lon - 2.30) < 0.0005, `à quai à A à +${seconds} s (${lon})`);
  }
  // À quai depuis qu'il est montré (10 minutes avant son départ au plus) ; l'heure de départ ne change pas.
  assert.deepEqual(vehicleDetail(snapshot, 'O1').calls[0], { name: 'A', at: NOW / 1000 + 300, arr: NOW / 1000 + 300 - 600, delay: null });
  // Immobile, il est orienté le long de la voie, vers où il va : l'est pour l'un, l'ouest pour l'autre.
  const bbox = [2.2, 48.8, 2.5, 48.9];
  const served = Object.fromEntries(queryVehicles(snapshot, { bbox, nowSec: NOW / 1000 }).vehicles.map((v) => [v.id, v]));
  assert.equal(served.O1.heading, 90);
  assert.equal(served.O2.heading, 270);
  // Un arrêt en cours de route n'a pas d'arrivée inventée.
  assert.deepEqual(vehicleDetail(snapshot, 'O1').calls[1], { name: 'B', at: NOW / 1000 + 610, arr: NOW / 1000 + 600, delay: null });
});

test('deux rames mêlées dans une course (RATP) : la fiche ne garde que les arrêts de cette rame', () => {
  // Vers C : B dans 1 min (cette rame), A dans 2 min (une rame derrière elle : A est déjà passé), C dans 6 min 40.
  const behind = new VehicleTracker(network()).update(siri([journey('M2', { id: 3, name: 'C' }, [[2, 60], [1, 120], [3, 400]])]), NOW);
  assert.deepEqual(vehicleDetail(behind, 'M2').calls.map((c) => c.name), ['B', 'C']);
  // C annoncé 20 s après son départ de B, 3,7 km plus loin : la rame de devant. La fiche s'arrête à B, et la rame ne
  // file pas à C en 20 s.
  const ahead = new VehicleTracker(network()).update(siri([journey('M3', { id: 3, name: 'C' }, [[2, 60], [3, 100]])]), NOW);
  assert.deepEqual(vehicleDetail(ahead, 'M3').calls.map((c) => c.name), ['B']);
  const [lon] = positionAt(ahead.vehicles[0], NOW / 1000 + 100);
  assert.ok(lon < 2.36, `encore près de B à +100 s (${lon})`);
  // A annoncé 9 min après B, à une vitesse possible, mais A est derrière la rame sur son tracé (déjà passé) : c'est la
  // prévision de la rame suivante. La fiche ne le montre pas.
  const passed = new VehicleTracker(network()).update(siri([journey('M5', { id: 3, name: 'C' }, [[2, 60], [1, 600], [3, 1000]])]), NOW);
  assert.deepEqual(vehicleDetail(passed, 'M5').calls.map((c) => c.name), ['B', 'C']);
  // Une course propre garde tous ses arrêts.
  const clean = new VehicleTracker(network()).update(siri([journey('M4', { id: 3, name: 'C' }, [[2, 60], [3, 400]])]), NOW);
  assert.deepEqual(vehicleDetail(clean, 'M4').calls.map((c) => c.name), ['B', 'C']);
});

// Le tracé d'un sens est faux (comme celui du RER A vers l'ouest, qui part dans les tunnels des autres RER entre
// Auber et Charles de Gaulle - Étoile), celui de l'autre sens est juste : la rame vers A prend le second à l'envers.
test('tracé faux dans un sens : celui de l\'autre sens, à l\'envers', () => {
  const stop = (id, name, lon) => ({ id: 'IDFM:C00001', stop_id: `IDFM:${id}`, stop_name: name, stop_lon: String(lon), stop_lat: '48.85' });
  const line = (coords) => ({ type: 'Feature', properties: { route_id: 'IDFM:C00001' }, geometry: { type: 'LineString', coordinates: coords } });
  const east = [];
  for (let lon = 2.30; lon <= 2.40001; lon += 0.005) east.push([Math.round(lon * 1e5) / 1e5, 48.85]);
  // Vers l'ouest : après B, un détour de 11 km vers le nord avant A.
  const west = [[2.40, 48.85], [2.375, 48.85], [2.35, 48.85], [2.35, 48.90], [2.33, 48.90], [2.33, 48.85], [2.30, 48.85]];
  const net = new Network({
    lines: [{ id_line: 'C00001', shortname_line: '99', transportmode: 'metro', status: 'active' }],
    stops: [stop(1, 'A', 2.30), stop(2, 'B', 2.35), stop(3, 'C', 2.40)],
    shapes: [line(east), line(west)],
  });
  const snapshot = new VehicleTracker(net).update(siri([journey('W1', { id: 1, name: 'A' }, [[2, 60], [1, 300]])]), NOW);
  const vehicle = snapshot.vehicles[0];
  assert.deepEqual(vehicleDetail(snapshot, 'W1').calls.map((c) => c.name), ['B', 'A']);
  const [lon, lat] = positionAt(vehicle, NOW / 1000 + 200);
  assert.ok(lon > 2.30 && lon < 2.35 && Math.abs(lat - 48.85) < 1e-3, `entre B et A, sur la voie (${lon}, ${lat})`);
  // Vers l'est, le bon tracé reste le sien (pas l'autre à l'envers).
  const eastbound = new VehicleTracker(net).update(siri([journey('E1', { id: 3, name: 'C' }, [[2, 60], [3, 300]])]), NOW);
  const [elon, elat] = positionAt(eastbound.vehicles[0], NOW / 1000 + 200);
  assert.ok(elon > 2.35 && elon < 2.40 && Math.abs(elat - 48.85) < 1e-3, `entre B et C (${elon}, ${elat})`);
});

// Certains tracés d'IDFM font l'aller et le retour (métro 7 : jusqu'à La Courneuve, puis retour). Une course mêlée par
// la RATP (B, à 730 m de son terminus C, puis A : la prévision d'une rame 6,6 km derrière) ne fait pas demi-tour à C
// pour aller à A : elle va à son terminus et y reste, et la fiche ne montre pas A.
test('tracé aller-retour : pas de demi-tour avant le terminus de la course', () => {
  const stop = (id, name, lon) => ({ id: 'IDFM:C00001', stop_id: `IDFM:${id}`, stop_name: name, stop_lon: String(lon), stop_lat: '48.85' });
  const line = (coords) => ({ type: 'Feature', properties: { route_id: 'IDFM:C00001' }, geometry: { type: 'LineString', coordinates: coords } });
  const east = [];
  for (let lon = 2.30; lon <= 2.40001; lon += 0.005) east.push([Math.round(lon * 1e5) / 1e5, 48.85]);
  // L'autre voie, 33 m plus au nord.
  const west = [...east].reverse().map(([lon]) => [lon, 48.8503]);
  const net = new Network({
    lines: [{ id_line: 'C00001', shortname_line: '7', transportmode: 'metro', status: 'active' }],
    stops: [stop(1, 'A', 2.30), stop(2, 'B', 2.39), stop(3, 'C', 2.40)],
    shapes: [line(east), line(west), line([...east, ...west.slice(1)])],
  });
  const snapshot = new VehicleTracker(net).update(siri([journey('R7', { id: 3, name: 'C' }, [[2, 60], [1, 700]])]), NOW);
  assert.deepEqual(vehicleDetail(snapshot, 'R7').calls.map((c) => c.name), ['B']);
  let previous = -Infinity;
  for (const seconds of [60, 90, 120, 150, 170]) {
    const [lon, lat] = positionAt(snapshot.vehicles[0], NOW / 1000 + seconds);
    assert.ok(lon >= previous - 1e-6 && Math.abs(lat - 48.85) < 1e-3, `toujours vers l'est à +${seconds} s (${lon})`);
    previous = lon;
  }
  assert.ok(previous > 2.399, `au terminus C (${previous})`);
  // Une course propre sur le même tracé garde ses arrêts : A, puis B et C.
  const clean = new VehicleTracker(net).update(siri([journey('R8', { id: 3, name: 'C' }, [[1, 60], [2, 600], [3, 700]])]), NOW);
  assert.deepEqual(vehicleDetail(clean, 'R8').calls.map((c) => c.name), ['A', 'B', 'C']);
});

// Une ligne qui se sépare en B : une branche vers C (à l'est), l'autre vers D (au nord-est), comme le métro 13.
function forked(kind) {
  const stop = (id, name, lon, lat) => ({ id: 'IDFM:C00001', stop_id: `IDFM:${id}`, stop_name: name, stop_lon: String(lon), stop_lat: String(lat) });
  const line = (coords) => ({ type: 'Feature', properties: { route_id: 'IDFM:C00001' }, geometry: { type: 'LineString', coordinates: coords } });
  return new Network({
    lines: [{ id_line: 'C00001', shortname_line: '13', ...kind, status: 'active' }],
    stops: [stop(1, 'A', 2.30, 48.85), stop(2, 'B', 2.35, 48.85), stop(3, 'C', 2.40, 48.85), stop(4, 'D', 2.40, 48.88)],
    shapes: [line([[2.30, 48.85], [2.35, 48.85], [2.40, 48.85]]), line([[2.30, 48.85], [2.35, 48.85], [2.40, 48.88]])],
  });
}

test('métro : un arrêt de l\'autre branche (une autre rame) n\'est pas sur la fiche ; RER : gardé', () => {
  // Vers C : B dans 1 min, D dans 6 min 40 (la prévision d'une rame vers D), C dans 11 min 40.
  const calls = [[2, 60], [4, 400], [3, 700]];
  const metro = new VehicleTracker(forked({ transportmode: 'metro' })).update(siri([journey('B1', { id: 3, name: 'C' }, calls)]), NOW);
  assert.deepEqual(vehicleDetail(metro, 'B1').calls.map((c) => c.name), ['B', 'C']);
  // Les prévisions des RER et des trains (SNCF) sont propres, et leur tracé peut s'arrêter avant une branche.
  const rer = new VehicleTracker(forked({ transportmode: 'rail', networkname: 'RER' })).update(siri([journey('B2', { id: 3, name: 'C' }, calls)]), NOW);
  assert.deepEqual(vehicleDetail(rer, 'B2').calls.map((c) => c.name), ['B', 'D', 'C']);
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
  // L'heure des données : celle de la dernière réponse de PRIM.
  assert.equal(inside.updated, NOW / 1000);
  // Le véhicule dont la fiche est ouverte revient toujours, même hors de la zone ou d'un mode décoché : la carte qui
  // le suit garde sa vraie position.
  assert.deepEqual(queryVehicles(snapshot, { bbox: [2.5, 48.8, 2.6, 48.9], nowSec: NOW / 1000, include: 'J1' }).vehicles.map((v) => v.id), ['J1']);
  assert.deepEqual(queryVehicles(snapshot, { bbox: [2.2, 48.8, 2.5, 48.9], modes: new Set(['bus']), nowSec: NOW / 1000, include: 'J1' }).vehicles.map((v) => v.id), ['J1']);
  assert.equal(queryVehicles(snapshot, { bbox: [2.5, 48.8, 2.6, 48.9], nowSec: NOW / 1000, include: 'inconnu' }).vehicles.length, 0);
  assert.deepEqual(queryVehicles(snapshot, { bbox: [2.2, 48.8, 2.5, 48.9], nowSec: NOW / 1000, include: 'J1' }).vehicles.map((v) => v.id), ['J1'], 'pas en double');
  // Trajectoire raccourcie à 1 minute : 7 points (maintenant, puis toutes les 10 s), les mêmes que la complète.
  const short = queryVehicles(snapshot, { bbox: [2.2, 48.8, 2.5, 48.9], nowSec: NOW / 1000 + 25, horizon: 60 }).vehicles[0];
  assert.equal(decodeTrack(short.p).length / 2, 7);
  assert.deepEqual(decodeTrack(short.p), decoded.slice(0, 14));
  assert.equal(short.t0, vehicle.t0);
});

// Mètres par degré, comme le serveur (à 48,85°).
const KX = (Math.cos((48.85 * Math.PI) / 180) * Math.PI * 6371008.8) / 180;
const KY = (Math.PI * 6371008.8) / 180;

/** Où l'app met le véhicule à `t` (s) : la part de `g` parcourue d'après les positions clés `k`, sur le tracé. */
function onPath(vehicle, t) {
  const g = decodeTrack(vehicle.g);
  const cum = [0];
  for (let i = 2; i < g.length; i += 2) cum.push(cum[cum.length - 1] + Math.hypot((g[i] - g[i - 2]) * KX, (g[i + 1] - g[i - 1]) * KY));
  const total = cum[cum.length - 1];
  const k = vehicle.k;
  const x = t - vehicle.kt;
  let f = k[k.length - 1];
  if (x <= k[0]) f = k[1];
  for (let i = 2; i < k.length; i += 2) {
    if (x <= k[i]) {
      f = k[i] > k[i - 2] ? k[i - 1] + ((k[i + 1] - k[i - 1]) * (x - k[i - 2])) / (k[i] - k[i - 2]) : k[i + 1];
      break;
    }
  }
  const s = f * total;
  for (let i = 1; i < cum.length; i++) {
    if (s <= cum[i] || i === cum.length - 1) {
      const u = cum[i] > cum[i - 1] ? Math.min(1, (s - cum[i - 1]) / (cum[i] - cum[i - 1])) : 0;
      return [g[2 * i - 2] + (g[2 * i] - g[2 * i - 2]) * u, g[2 * i - 1] + (g[2 * i + 1] - g[2 * i - 1]) * u];
    }
  }
  return [g[0], g[1]];
}

test('trajectoire exacte : le tracé sous le véhicule et ses positions clés, arrêt en station compris', () => {
  const snapshot = new VehicleTracker(network()).update(siri([journey('J1', { id: 3, name: 'C' }, [[2, 60], [3, 240]])]), NOW);
  const vehicle = snapshot.vehicles[0];
  assert.equal(vehicle.kt, NOW / 1000);
  const keys = [];
  for (let i = 0; i < vehicle.k.length; i += 2) keys.push([vehicle.k[i], vehicle.k[i + 1]]);
  assert.equal(keys[0][0], 0, 'à partir de maintenant');
  assert.equal(keys[keys.length - 1][0], 180, 'jusqu\'à 3 minutes');
  assert.ok(keys.every(([t, f], i) => i === 0 || (t > keys[i - 1][0] && f >= keys[i - 1][1])), 'dans l\'ordre, sans recul');
  // Métro : une heure à B (+60 s), la rame y reste 20 s : deux positions clés au même endroit.
  const atB = keys.filter(([t]) => t === 60 || t === 80);
  assert.equal(atB.length, 2);
  assert.equal(atB[0][1], atB[1][1]);
  const [lon] = onPath(vehicle, NOW / 1000 + 70);
  assert.ok(Math.abs(lon - 2.35) < 2e-5, `à quai à B (${lon})`);
  // L'API les donne telles quelles.
  const listed = queryVehicles(snapshot, { bbox: [2.2, 48.8, 2.5, 48.9], nowSec: NOW / 1000 + 25 }).vehicles[0];
  assert.deepEqual([listed.g, listed.k, listed.kt], [vehicle.g, vehicle.k, vehicle.kt]);
});

// Une ligne de bus qui tourne : vers l'est le long de 48,85° (2,300 à 2,330), puis vers le nord jusqu'à 48,855.
// Un arrêt tous les 4 millièmes de degré (environ 290 m) ; « Poste » et « Gare » ont leur vis-à-vis de l'autre côté de
// la rue (11 m), et « Lointain » est dans une autre rue (220 m).
function busNetwork() {
  const stop = (id, name, lon, lat = 48.85) => ({ id: 'IDFM:C00002', stop_id: `IDFM:${id}`, stop_name: name, stop_lon: String(lon), stop_lat: String(lat) });
  const line = (coords) => ({ type: 'Feature', properties: { route_id: 'IDFM:C00002' }, geometry: { type: 'LineString', coordinates: coords } });
  const route = [];
  for (let i = 0; i <= 30; i++) route.push([Math.round((2.3 + i * 0.001) * 1e5) / 1e5, 48.85]);
  for (let i = 1; i <= 5; i++) route.push([2.33, Math.round((48.85 + i * 0.001) * 1e5) / 1e5]);
  return new Network({
    lines: [{ id_line: 'C00002', shortname_line: '68', transportmode: 'bus', colourweb_hexa: '82c8e6', textcolourweb_hexa: '000000', status: 'active' }],
    stops: [
      stop(21, 'Mairie', 2.3), stop(22, 'École', 2.304), stop(23, 'Marché', 2.308), stop(24, 'Poste', 2.312), stop(25, 'Gare', 2.316),
      stop(26, 'Parc', 2.32), stop(27, 'Église', 2.33, 48.852), stop(28, 'Terminus', 2.33, 48.855),
      stop(34, 'Poste', 2.312, 48.8501), stop(35, 'Gare', 2.316, 48.8501), stop(36, 'Lointain', 2.306, 48.852),
    ],
    shapes: [line(route), line([...route].reverse())],
  });
}

// Comme les bus de la RATP : l'heure de départ seule, et souvent un seul arrêt à venir.
function busJourney(id, destination, calls) {
  return {
    LineRef: { value: 'STIF:Line::C00002:' },
    DatedVehicleJourneyRef: { value: id },
    DestinationRef: { value: `STIF:StopPoint:Q:${destination.id}:` },
    DestinationName: [{ value: destination.name }],
    EstimatedCalls: {
      EstimatedCall: calls.map(([stopId, seconds]) => ({
        StopPointRef: { value: `STIF:StopPoint:Q:${stopId}:` },
        ...(seconds === 'origin' ? {} : { ExpectedArrivalTime: new Date(NOW + seconds * 1000).toISOString() }),
        ExpectedDepartureTime: new Date(NOW + seconds * 1000).toISOString(),
      })),
    },
  };
}

test('bus : un seul arrêt donné par PRIM, ceux au bord du tracé complètent la fiche et le bus s\'y arrête', () => {
  const snapshot = new VehicleTracker(busNetwork()).update(siri([busJourney('K1', { id: 28, name: 'Terminus' }, [[25, 180]])]), NOW);
  const vehicle = snapshot.vehicles[0];
  assert.equal(vehicle.mode, 'bus');
  // Le prochain arrêt : celui qu'il va atteindre, pas le seul que PRIM connaisse.
  assert.equal(vehicle.next, 'Marché');
  const detail = vehicleDetail(snapshot, 'K1', NOW / 1000);
  // Jusqu'au terminus, dans l'ordre ; un arrêt et son vis-à-vis comptent une fois ; ni ceux d'une autre rue, ni
  // ceux déjà passés.
  assert.deepEqual(detail.calls.map((c) => c.name), ['Marché', 'Poste', 'Gare', 'Parc', 'Église', 'Terminus']);
  assert.ok(detail.calls.every((c, i) => i === 0 || c.at > detail.calls[i - 1].at), 'heures croissantes');
  // L'heure de PRIM ne bouge pas (il y arrive, et repart 15 s après) ; les autres en sont déduites (vitesse d'un bus
  // en ville), avec 15 s d'arrêt à chacun ; au terminus, il reste : une seule heure.
  assert.equal(detail.calls[2].at, NOW / 1000 + 180);
  for (const call of [0, 1, 3, 4].map((i) => detail.calls[i])) assert.equal(call.at - call.arr, 15, call.name);
  assert.equal(detail.calls[5].arr, undefined);
  // Il est bien arrêté à « Marché » pendant ce temps, sur le tracé exact comme sur sa trajectoire de 10 s.
  const marche = detail.calls[0];
  const [lon] = onPath(vehicle, marche.arr + 7);
  assert.ok(Math.abs(lon - 2.308) < 2e-5, `à l'arrêt Marché (${lon})`);
  assert.deepEqual(onPath(vehicle, marche.arr + 2), onPath(vehicle, marche.at - 2));
  const sample = Math.ceil((marche.arr - NOW / 1000) / 10) * 10;
  assert.ok(sample <= marche.at - NOW / 1000);
  assert.ok(Math.abs(positionAt(vehicle, NOW / 1000 + sample)[0] - 2.308) < 2e-5);
  // Après « Gare » (+180 s), il y reste 15 s.
  assert.deepEqual(onPath(vehicle, NOW / 1000 + 181), onPath(vehicle, NOW / 1000 + 179 + 15));
});

test('bus : un arrêt avec l\'heure de départ seule, au milieu de la course, n\'est pas un terminus où attendre', () => {
  // PRIM : départ seul à « Poste » (+120 s), puis arrivée et départ à « Parc ». Le bus roule vers « Poste ».
  const middle = busJourney('K3', { id: 28, name: 'Terminus' }, [[24, 120], [26, 300]]);
  delete middle.EstimatedCalls.EstimatedCall[0].ExpectedArrivalTime;
  middle.RecordedCalls = { RecordedCall: [{ StopPointRef: { value: 'STIF:StopPoint:Q:23:' } }] };
  const moving = new VehicleTracker(busNetwork()).update(siri([middle]), NOW).vehicles[0];
  const [start] = onPath(moving, NOW / 1000);
  const [later] = onPath(moving, NOW / 1000 + 60);
  assert.ok(later > start + 0.001, `il roule (${start} → ${later})`);
  // Le premier arrêt d'une course qui donne des arrivées ailleurs, lui, est son terminus de départ : il y attend.
  const origin = busJourney('K4', { id: 28, name: 'Terminus' }, [[24, 120], [26, 300]]);
  delete origin.EstimatedCalls.EstimatedCall[0].ExpectedArrivalTime;
  const waiting = new VehicleTracker(busNetwork()).update(siri([origin]), NOW).vehicles[0];
  assert.deepEqual(onPath(waiting, NOW / 1000), onPath(waiting, NOW / 1000 + 60));
  assert.ok(Math.abs(onPath(waiting, NOW / 1000)[0] - 2.312) < 2e-5, 'à « Poste »');
});

test('bus : il suit exactement la route dans un virage, sans couper', () => {
  // Le bus vient de l'ouest et tourne vers le nord (à 2,33) avant « Église ».
  const snapshot = new VehicleTracker(busNetwork()).update(siri([busJourney('K2', { id: 28, name: 'Terminus' }, [[27, 120]])]), NOW);
  const vehicle = snapshot.vehicles[0];
  const g = decodeTrack(vehicle.g);
  const corner = [];
  for (let i = 0; i < g.length; i += 2) if (g[i] === 2.33 && g[i + 1] === 48.85) corner.push(i);
  assert.equal(corner.length, 1, 'le coin de la rue est dans le tracé');
  let turned = false;
  for (let t = 0; t <= 180; t++) {
    const [lon, lat] = onPath(vehicle, NOW / 1000 + t);
    const onRoad = Math.abs(lat - 48.85) < 2e-5 || Math.abs(lon - 2.33) < 2e-5;
    assert.ok(onRoad, `sur la route à +${t} s (${lon}, ${lat})`);
    if (lat > 48.8505) turned = true;
  }
  assert.ok(turned, 'il a tourné');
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
    assert.equal(body.follow, false, 'sans clé des notifications Apple, pas de suivi sur l\'écran verrouillé');
    const elsewhere = await (await get('/v1/vehicles?bbox=2.5,48.8,2.6,48.9&include=J1')).json();
    assert.deepEqual(elsewhere.vehicles.map((v) => v.id), ['J1'], 'le véhicule de la fiche ouverte, hors de la zone');
    assert.equal(elsewhere.updated, NOW / 1000);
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

// Positions GPS des voyageurs à bord : la rame J1 (vers l'est, B à +60 s, C à +240 s) est estimée vers 2,333 ;
// le GPS d'un voyageur la voit en réalité à 2,32, en retard.
function probe({ ride = 'trajet-0001', lons = [2.3185, 2.32], seconds = [-15, 0], trip = null, dest = 'C' } = {}) {
  return {
    ride,
    line: 'IDFM:C00001',
    trip,
    dest,
    points: lons.map((lon, i) => ({ t: NOW / 1000 + seconds[i], lat: 48.85, lon, acc: 10 })),
  };
}

test('le GPS d\'un voyageur recale sa rame : position réelle et heures de passage décalées', () => {
  const tracker = new VehicleTracker(network());
  const snapshot = tracker.update(siri([journey('J1', { id: 3, name: 'C' }, [[2, 60], [3, 240]])]), NOW);
  const [estimated] = positionAt(snapshot.vehicles[0], NOW / 1000);
  assert.ok(estimated > 2.325, `estimée devant le voyageur (${estimated})`);
  const vehicle = tracker.observe(probe(), NOW);
  assert.ok(vehicle, 'rame retrouvée');
  assert.equal(vehicle.id, 'J1');
  const [lon] = positionAt(vehicle, NOW / 1000);
  assert.ok(Math.abs(lon - 2.32) < 0.0005, `à la position du GPS (${lon})`);
  // Estimée à 2,331 à 23 m/s (de son départ de B, 20 s après son arrivée, à C), elle n'est qu'à 2,32 : 824 m,
  // soit 36 s de retard.
  assert.ok(Math.abs(vehicle.observed.shift - 37) <= 3, `en retard (${vehicle.observed.shift} s)`);
  const b = vehicle.calls[0];
  assert.equal(b.key, 'Q:2');
  assert.equal(b.was, NOW / 1000 + 60, 'heure annoncée gardée');
  assert.equal(b.at, b.was + vehicle.observed.shift, 'heure corrigée');
  assert.equal(vehicle.nextAt, b.at);
  // La rame avance ensuite vers B, qu'elle atteint à l'heure corrigée.
  const [atB] = positionAt(vehicle, b.at);
  assert.ok(Math.abs(atB - 2.35) < 0.001, `à B à l'heure corrigée (${atB})`);
});

test('voyageur : autre sens, autre train ou position trop courte, rien n\'est recalé', () => {
  const tracker = new VehicleTracker(network());
  tracker.update(siri([journey('J1', { id: 3, name: 'C' }, [[2, 60], [3, 240]])]), NOW);
  assert.equal(tracker.observe(probe({ lons: [2.3215, 2.32] }), NOW), null, 'il recule sur le tracé : autre sens');
  assert.equal(tracker.observe(probe({ lons: [2.32], seconds: [0] }), NOW), null, 'nouveau trajet : 10 s de positions au moins');
  assert.equal(tracker.observe({ ...probe(), line: 'IDFM:C99999' }, NOW), null, 'ligne inconnue');
  const far = probe();
  far.points = far.points.map((p) => ({ ...p, lat: 48.86 }));
  assert.equal(tracker.observe(far, NOW), null, 'à 1 km du tracé');
});

test('voyageur : le numéro du train tranche', () => {
  const tracker = new VehicleTracker(network());
  const named = journey('J1', { id: 3, name: 'C' }, [[2, 60], [3, 240]]);
  named.VehicleJourneyName = [{ value: 'PAKO12' }];
  tracker.update(siri([named]), NOW);
  assert.equal(tracker.observe(probe({ trip: 'ZOZO99' }), NOW), null, 'autre train');
  assert.equal(tracker.observe(probe({ trip: 'pako12' }), NOW)?.trip, 'PAKO12');
});

test('voyageur : le recalage tient d\'une réponse globale à l\'autre, puis expire sans GPS', () => {
  const tracker = new VehicleTracker(network());
  const j1 = () => siri([journey('J1', { id: 3, name: 'C' }, [[2, 60], [3, 240]])]);
  tracker.update(j1(), NOW);
  const observed = tracker.observe(probe(), NOW);
  const next = tracker.update(j1(), NOW + 30_000);
  assert.equal(next.vehicles[0].observed.at, observed.observed.at, 'toujours recalée');
  assert.ok(Math.abs(next.vehicles[0].observed.shift - observed.observed.shift) <= 3, 'avec le même retard');
  assert.equal(next.stats.observed, 1);
  const later = tracker.update(j1(), NOW + 200_000);
  assert.equal(later.vehicles.find((v) => v.id === 'J1')?.observed, undefined, 'plus de GPS depuis 3 min : horaires seuls');
  assert.equal(queryObserved(later, { nowSec: NOW / 1000 + 200 }).vehicles.length, 0);
});

test('positions des voyageurs : nettoyage de ce qui est reçu', () => {
  const now = NOW;
  const ok = cleanProbe({ ...probe(), extra: 'ignoré' }, now);
  assert.deepEqual(Object.keys(ok).sort(), ['dest', 'line', 'points', 'ride', 'trip']);
  assert.equal(ok.line, 'C00001');
  assert.equal(ok.points.length, 2);
  assert.equal(cleanProbe({ ...probe(), ride: 'x' }, now), null, 'identifiant de trajet trop court');
  assert.equal(cleanProbe({ ...probe(), line: 'RER A' }, now), null);
  const outside = probe();
  outside.points = [{ t: NOW / 1000, lat: 43.3, lon: 5.4, acc: 5 }];
  assert.equal(cleanProbe(outside, now), null, 'hors d\'Île-de-France');
  const old = probe();
  old.points = [{ t: NOW / 1000 - 3600, lat: 48.85, lon: 2.32, acc: 5 }];
  assert.equal(cleanProbe(old, now), null, 'position d\'il y a une heure');
});

test('API : positions des voyageurs et horaires corrigés', async () => {
  const tracker = new VehicleTracker(network());
  const snapshot = tracker.update(siri([journey('J1', { id: 3, name: 'C' }, [[2, 60], [3, 240]])]), NOW);
  const store = openStore(':memory:');
  const service = vehicleService({ snapshot, tracker, now: () => NOW });
  const server = createServer(createApp({ store, apple: null, vehicles: service, config: { appToken: 'jeton-app' }, now: () => NOW }));
  await new Promise((resolve) => server.listen(0, '127.0.0.1', resolve));
  const base = `http://127.0.0.1:${server.address().port}`;
  const post = (body, token = 'jeton-app') => fetch(`${base}/v1/probes`, {
    method: 'POST',
    headers: { 'content-type': 'application/json', ...(token ? { 'x-ligne-token': token } : {}) },
    body: JSON.stringify(body),
  });
  const get = (path) => fetch(base + path, { headers: { 'x-ligne-token': 'jeton-app' } });
  try {
    assert.equal((await post(probe(), null)).status, 401);
    assert.equal((await post({ ride: 'trajet-0001' })).status, 400);
    assert.equal((await get('/v1/observed?lines=C00001')).status, 200);
    assert.equal((await (await get('/v1/observed?lines=C00001')).json()).vehicles.length, 0, 'personne à bord pour l\'instant');
    const accepted = await post(probe());
    assert.equal(accepted.status, 202);
    assert.equal((await accepted.json()).accepted, 2);
    const observed = await (await get('/v1/observed?lines=C00001,C12345')).json();
    assert.equal(observed.vehicles.length, 1);
    const [vehicle] = observed.vehicles;
    assert.equal(vehicle.calls[0].key, 'Q:2');
    assert.equal(vehicle.calls[0].was, NOW / 1000 + 60);
    assert.ok(vehicle.calls[0].at > vehicle.calls[0].was, 'en retard');
    const map = await (await get('/v1/vehicles?bbox=2.2,48.8,2.5,48.9')).json();
    assert.ok(map.vehicles[0].observed, 'position réelle sur la carte');
    assert.ok((await (await get('/v1/vehicle?id=J1')).json()).observed, 'et dans la fiche');
    assert.equal(service.state.probes, 1);
    const crowding = (body) => fetch(`${base}/v1/crowding`, {
      method: 'POST',
      headers: { 'content-type': 'application/json', 'x-ligne-token': 'jeton-app' },
      body: JSON.stringify(body),
    });
    assert.equal((await crowding({ line: 'C00001', stop: 'Q:3', at: NOW / 1000 + 240, level: 9 })).status, 400);
    assert.equal((await crowding({ ride: 'trajet-0001', line: 'C00001', stop: 'Q:3', at: NOW / 1000 + 240, level: 3 })).status, 202);
    const crowded = await (await get('/v1/observed?lines=C00001')).json();
    assert.equal(crowded.vehicles[0].crowd.level, 3, 'bondé, pour ceux qui l\'attendent');
  } finally {
    await new Promise((resolve) => server.close(resolve));
    store.close();
  }
});

test('affluence à bord : rattachée au véhicule de l\'arrêt de descente, ou à celui du trajet partagé', () => {
  const tracker = new VehicleTracker(network());
  const snapshot = tracker.update(siri([
    journey('J1', { id: 3, name: 'C' }, [[2, 60], [3, 240]]),
    journey('J4', { id: 3, name: 'C' }, [[2, 420], [3, 600]]),
  ]), NOW);
  assert.equal(snapshot.vehicles.length, 2);
  // Sans partage de position : le véhicule qui arrive à C vers +4 min (à 2 min 30 près).
  const full = tracker.reportCrowding({ line: 'C00001', stop: 'Q:3', at: NOW / 1000 + 250, level: 3 }, NOW);
  assert.equal(full.id, 'J1');
  assert.deepEqual(full.crowd, { level: 3, at: NOW / 1000 });
  assert.equal(tracker.reportCrowding({ line: 'C00001', stop: 'Q:3', at: NOW / 1000 + 900, level: 2 }, NOW), null, 'aucun véhicule à cette heure');
  assert.equal(tracker.reportCrowding({ line: 'C00001', stop: 'Q:3', at: NOW / 1000 + 600, level: 7 }, NOW), null, 'niveau inconnu');
  // Avec partage de position : le véhicule du trajet, même sans heure juste.
  tracker.observe(probe({ ride: 'trajet-0002' }), NOW);
  const seated = tracker.reportCrowding({ ride: 'trajet-0002', line: 'C00001', stop: 'Q:3', at: NOW / 1000 + 9999, level: 1 }, NOW);
  assert.equal(seated.id, 'J1');
  assert.equal(seated.crowd.level, 1);
  assert.ok(seated.observed, 'toujours recalé');
  // Elle tient d'une réponse globale à l'autre, un quart d'heure.
  const next = tracker.update(siri([journey('J1', { id: 3, name: 'C' }, [[2, 60], [3, 240]])]), NOW + 60_000);
  assert.equal(next.vehicles[0].crowd.level, 1);
  const observed = queryObserved(next, { nowSec: NOW / 1000 + 60 });
  assert.equal(observed.vehicles[0].crowd.level, 1);
  assert.equal(queryVehicles(next, { bbox: [2.2, 48.8, 2.5, 48.9], nowSec: NOW / 1000 + 60 }).vehicles[0].crowd.level, 1);
  const later = tracker.update(siri([journey('J1', { id: 3, name: 'C' }, [[3, 1240]])]), NOW + 1_000_000);
  assert.equal(later.vehicles[0]?.crowd, undefined, 'oubliée après un quart d\'heure');
});

test('affluence : nettoyage de ce qui est reçu', () => {
  assert.deepEqual(cleanCrowding({ line: 'line:IDFM:C00001', stop: 'Q:3', at: NOW / 1000 + 60, level: 2, extra: 1 }, NOW),
    { ride: null, line: 'C00001', stop: 'Q:3', at: NOW / 1000 + 60, level: 2, trip: null });
  assert.equal(cleanCrowding({ line: 'C00001', stop: 'gare', at: NOW / 1000, level: 2 }, NOW), null);
  assert.equal(cleanCrowding({ line: 'C00001', stop: 'Q:3', at: NOW / 1000, level: 0 }, NOW), null);
  assert.equal(cleanCrowding({ line: 'C00001', stop: 'Q:3', at: NOW / 1000 - 3600, level: 2 }, NOW), null, 'arrivée passée depuis une heure');
});

test('ponctualité : le retard mesuré à chaque arrêt passé, par créneau d\'une heure', () => {
  assert.deepEqual(parisSlot(Date.parse('2026-11-30T08:10:00+01:00')), { daytype: 0, hour: 8 }, 'lundi 8 h');
  assert.deepEqual(parisSlot(Date.parse('2026-12-05T23:30:00+01:00')), { daytype: 1, hour: 23 }, 'samedi');
  assert.deepEqual(parisSlot(Date.parse('2026-12-06T00:30:00+01:00')), { daytype: 2, hour: 0 }, 'dimanche');
  const tracker = new VehicleTracker(network());
  // B prévu à +30 s, attendu à +60 s (30 s de retard) ; puis B disparaît : il est passé.
  tracker.update(siri([journey('J1', { id: 3, name: 'C' }, [[2, 60, 30], [3, 240, 200]])]), NOW);
  tracker.update(siri([journey('J1', { id: 3, name: 'C' }, [[3, 600, 200]])]), NOW + 90_000);
  const rows = tracker.drainPunctuality();
  assert.equal(rows.length, 1);
  assert.deepEqual(rows[0], { line: 'C00001', stop: 'Q:2', daytype: 0, hour: 9, n: 1, sum: 30, late: 0 });
  assert.equal(tracker.drainPunctuality().length, 0, 'relevé vidé');
});

test('API : ponctualité habituelle (au moins 20 passages)', async () => {
  const store = openStore(':memory:');
  const slot = parisSlot(NOW);
  store.addPunctuality([{ line: 'C01742', stop: 'SP:45739', daytype: slot.daytype, hour: slot.hour, n: 30, sum: 30 * 240, late: 9 }]);
  store.addPunctuality([{ line: 'C01742', stop: 'SP:45739', daytype: slot.daytype, hour: slot.hour, n: 10, sum: 0, late: 0 }]);
  store.addPunctuality([{ line: 'C01384', stop: 'Q:22084', daytype: slot.daytype, hour: slot.hour, n: 5, sum: 600, late: 1 }]);
  const server = createServer(createApp({ store, apple: null, config: { appToken: 'jeton-app' }, now: () => NOW }));
  await new Promise((resolve) => server.listen(0, '127.0.0.1', resolve));
  const base = `http://127.0.0.1:${server.address().port}`;
  try {
    const at = NOW / 1000;
    const keys = encodeURIComponent(`C01742|SP:45739@${at},C01384|Q:22084@${at},C01742|SP:45739@${at + 7200},n'importe quoi`);
    const response = await fetch(`${base}/v1/reliability?keys=${keys}`, { headers: { 'x-ligne-token': 'jeton-app' } });
    assert.equal(response.status, 200);
    const body = await response.json();
    assert.deepEqual(body.results[`C01742|SP:45739@${at}`], { n: 40, delay: 180, late: 0.23 });
    assert.equal(body.results[`C01384|Q:22084@${at}`], undefined, 'trop peu de passages');
    assert.equal(body.results[`C01742|SP:45739@${at + 7200}`], undefined, 'autre créneau');
    store.decayPunctuality(0.5);
    const [row] = Object.values(store.punctuality([{ key: 'k', line: 'C01742', stop: 'SP:45739', ...slot }]));
    assert.equal(row.n, 20, 'l\'ancien pèse moins');
  } finally {
    await new Promise((resolve) => server.close(resolve));
    store.close();
  }
});

// En production, la base était déjà en version 4 quand la ponctualité a été ajoutée à la version 2 : la table manquait
// (« no such table: punctuality » toutes les 10 minutes). La migration 5 la crée.
test('base déjà en version 4 sans la table de ponctualité : créée à l\'ouverture', () => {
  const dir = mkdtempSync(join(tmpdir(), 'ligne-base-'));
  const path = join(dir, 'ligne.sqlite');
  const old = new DatabaseSync(path);
  old.exec(`CREATE TABLE meta (key TEXT PRIMARY KEY, value TEXT NOT NULL); INSERT INTO meta (key, value) VALUES ('schema', '4');`);
  old.close();
  const store = openStore(path);
  try {
    store.addPunctuality([{ line: 'C01742', stop: 'SP:1', daytype: 0, hour: 8, n: 1, sum: 120, late: 0 }]);
    assert.deepEqual({ ...store.punctuality([{ key: 'k', line: 'C01742', stop: 'SP:1', daytype: 0, hour: 8 }]).k }, { n: 1, sum: 120, late: 0 });
  } finally {
    store.close();
    rmSync(dir, { recursive: true, force: true });
  }
});

// Le tracé réel d'une section guidée : PRIM ne donne pour un RER qu'une ligne droite d'une gare à l'autre. Ligne en L :
// d'A (2,30 ; 48,85) vers l'est jusqu'au coude (2,35 ; 48,85), puis vers le nord jusqu'à C (2,35 ; 48,88). La ligne
// droite d'A à C coupe le coude de 2,4 km.
function curvedNetwork() {
  const line = (coords) => ({ type: 'Feature', properties: { route_id: 'IDFM:C00002' }, geometry: { type: 'LineString', coordinates: coords } });
  const out = [];
  for (let lon = 2.30; lon <= 2.35001; lon += 0.005) out.push([Math.round(lon * 1e5) / 1e5, 48.85]);
  for (let lat = 48.855; lat <= 48.88001; lat += 0.005) out.push([2.35, Math.round(lat * 1e5) / 1e5]);
  return new Network({
    lines: [{ id_line: 'C00002', shortname_line: 'C', transportmode: 'rail', networkname: 'RER', colourweb_hexa: 'ffbe00', textcolourweb_hexa: '000000', status: 'active' }],
    stops: [],
    shapes: [line(out)],
  });
}

function pointsOf(flat) {
  const points = [];
  for (let i = 0; i < flat.length; i += 2) points.push([flat[i], flat[i + 1]]);
  return points;
}

test('tracé d\'une section : la voie d\'un arrêt à l\'autre, coude compris, au lieu de la ligne droite', () => {
  const network = curvedNetwork();
  // Les gares à quelques dizaines de mètres de la voie (bâtiment de la gare), une gare au milieu de la branche nord.
  const result = sectionTrack(network, 'C00002', [[48.8502, 2.3001], [48.8651, 2.3498], [48.8799, 2.3502]]);
  assert.equal(result.pairs, 2);
  assert.equal(result.matched, 2);
  const points = pointsOf(result.points);
  assert.ok(points.some(([lon, lat]) => Math.abs(lon - 2.35) < 1e-4 && Math.abs(lat - 48.85) < 1e-4), 'il passe par le coude');
  assert.ok(points.every(([lon, lat]) => Math.abs(lat - 48.85) < 1e-4 || Math.abs(lon - 2.35) < 1e-4), 'toujours sur la voie');
  assert.ok(Math.abs(points[0][0] - 2.3001) < 1e-4 && Math.abs(points[0][1] - 48.85) < 1e-4, 'part de la gare, ramenée sur la voie');
  const [lastLon, lastLat] = points[points.length - 1];
  assert.ok(Math.abs(lastLon - 2.35) < 1e-4 && Math.abs(lastLat - 48.8799) < 1e-4, 'finit à la dernière gare');
});

test('tracé d\'une section : dans l\'autre sens, le même tracé à l\'envers ; une gare loin des voies garde sa ligne droite', () => {
  const network = curvedNetwork();
  const back = sectionTrack(network, 'C00002', [[48.88, 2.35], [48.85, 2.30]]);
  assert.equal(back.matched, 1);
  const points = pointsOf(back.points);
  assert.ok(points.some(([lon, lat]) => Math.abs(lon - 2.35) < 1e-4 && Math.abs(lat - 48.85) < 1e-4), 'par le coude, vers l\'ouest');
  assert.ok(points[0][1] > points[points.length - 1][1], 'du nord vers le sud');

  // Une gare à 2 km des voies : la paire qui y mène reste droite, l'autre suit la voie.
  const partly = sectionTrack(network, 'C00002', [[48.85, 2.30], [48.85, 2.35], [48.87, 2.38]]);
  assert.equal(partly.pairs, 2);
  assert.equal(partly.matched, 1);
  assert.deepEqual(pointsOf(partly.points).at(-1), [2.38, 48.87]);

  assert.equal(sectionTrack(network, 'C00002', [[48.80, 2.40], [48.79, 2.41]]), null, 'rien sur les voies');
  assert.equal(sectionTrack(network, 'C99999', [[48.85, 2.30], [48.85, 2.35]]), null, 'ligne inconnue');
});

test('API des tracés de sections : jeton de l\'app, demande lisible, trajectoire compacte', async () => {
  const store = openStore(':memory:');
  const tracker = new VehicleTracker(curvedNetwork());
  const service = vehicleService({ snapshot: null, tracker, now: () => NOW });
  const server = createServer(createApp({ store, apple: null, vehicles: service, config: { appToken: 'jeton-app', tracksRateLimit: 7 }, now: () => NOW }));
  await new Promise((resolve) => server.listen(0, '127.0.0.1', resolve));
  const base = `http://127.0.0.1:${server.address().port}`;
  const post = (body, token = 'jeton-app') => fetch(`${base}/v1/tracks`, {
    method: 'POST',
    headers: { 'content-type': 'application/json', ...(token ? { 'x-ligne-token': token } : {}) },
    body: JSON.stringify(body),
  });
  const section = { line: 'C00002', stops: [[48.85, 2.30], [48.88, 2.35]] };
  try {
    assert.equal((await post({ sections: [section] }, null)).status, 401);
    assert.equal((await post({ sections: [] })).status, 400);
    assert.equal((await post({ sections: [{ line: 'C00002', stops: [[48.85, 2.30]] }] })).status, 400, 'un seul arrêt');
    assert.equal((await post({ sections: [{ line: 'C00002', stops: [[40.0, 2.30], [48.88, 2.35]] }] })).status, 400, 'hors d\'Île-de-France');
    assert.equal((await post({ sections: [{ line: 'métro', stops: section.stops }] })).status, 400);
    const response = await post({ sections: [section, { line: 'C00002', stops: [[48.80, 2.40], [48.79, 2.41]] }] });
    assert.equal(response.status, 200);
    const body = await response.json();
    assert.equal(body.sections.length, 2);
    assert.equal(body.sections[1], null, 'loin des voies');
    assert.equal(body.sections[0].matched, 1);
    const points = pointsOf(decodeTrack(body.sections[0].g));
    assert.ok(points.some(([lon, lat]) => Math.abs(lon - 2.35) < 1e-4 && Math.abs(lat - 48.85) < 1e-4), 'par le coude');
    // Gardé : la même demande ne recalcule rien.
    tracker.network.parts.clear();
    const again = await (await post({ sections: [section] })).json();
    assert.deepEqual(again.sections[0], body.sections[0]);
    // Au-delà de la limite par adresse (ici 7 demandes par minute) : 429, le fil de calcul de la carte reste libre.
    assert.equal((await post({ sections: [section] })).status, 200);
    assert.equal((await post({ sections: [section] })).status, 429);
  } finally {
    await new Promise((resolve) => server.close(resolve));
    store.close();
  }
});
