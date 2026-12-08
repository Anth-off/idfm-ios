// La carte en temps réel côté API : le dernier instantané reçu du fil de calcul, interrogé par zone, et les
// positions GPS des voyageurs à bord, transmises au fil de calcul qui recale leur véhicule.
import { Worker } from 'node:worker_threads';
import { queryObserved, queryVehicles, sectionTrack, vehicleDetail } from './vehicles.js';

export const MODES = new Set(['metro', 'rer', 'train', 'tram', 'bus', 'cable']);

/** Tracés de sections déjà calculés, gardés pour les voyageurs suivants (les mêmes lignes, les mêmes gares). */
const TRACK_CACHE_SIZE = 2000;
/** Le fil de calcul répond en quelques millisecondes, sauf pendant le placement des véhicules (1 à 2 s). */
const TRACK_TIMEOUT = 4000;

/**
 * Les tracés des sections demandées (voir sectionTrack), du cache quand ils y sont ; `compute` calcule les autres
 * (un tableau de résultats, ou null quand le réseau n'est pas prêt).
 */
function cachedTracks(compute) {
  const cache = new Map();
  return async (sections) => {
    const keys = sections.map((s) => `${s.line}|${s.stops.map((p) => p.join(',')).join(';')}`);
    const missing = [];
    keys.forEach((key, i) => {
      if (!cache.has(key)) missing.push(i);
    });
    if (missing.length) {
      const computed = await compute(missing.map((i) => sections[i]));
      if (!computed) return null;
      missing.forEach((i, j) => {
        cache.set(keys[i], computed[j] ?? null);
        if (cache.size > TRACK_CACHE_SIZE) cache.delete(cache.keys().next().value);
      });
    }
    return keys.map((key) => {
      const value = cache.get(key) ?? null;
      // Le plus récent à la fin : le plus ancien part le premier.
      cache.delete(key);
      cache.set(key, value);
      return value;
    });
  };
}

/**
 * Un service sans fil de calcul (tests, ou instantané fourni directement). Avec `tracker`, les positions des
 * voyageurs recalent les véhicules sur place.
 */
export function vehicleService({ snapshot = null, tracker = null, now = () => Date.now() } = {}) {
  const state = { snapshot: null, index: new Map(), usage: null, served: 0, probes: 0, crowding: 0 };
  const service = {
    state,
    ready: () => Boolean(state.snapshot),
    setSnapshot(next) {
      state.snapshot = next;
      state.index = new Map((next?.vehicles ?? []).map((vehicle, i) => [vehicle.id, i]));
    },
    /** Un véhicule recalé par le fil de calcul remplace le sien dans l'instantané. */
    patch(vehicle) {
      const i = state.index.get(vehicle?.id);
      if (i !== undefined && state.snapshot) state.snapshot.vehicles[i] = vehicle;
    },
    probe(probe) {
      state.probes += 1;
      const vehicle = tracker?.observe(probe, now());
      if (vehicle) service.patch(vehicle);
    },
    crowding(report) {
      state.crowding += 1;
      const vehicle = tracker?.reportCrowding(report, now());
      if (vehicle) service.patch(vehicle);
    },
    query: (options) => (state.snapshot ? queryVehicles(state.snapshot, options) : null),
    detail: (id) => (state.snapshot ? vehicleDetail(state.snapshot, id, Math.round(now() / 1000)) : null),
    observed: (options) => (state.snapshot ? queryObserved(state.snapshot, options) : { at: Math.round(now() / 1000), vehicles: [] }),
    /** Le tracé réel de chaque section (voir sectionTrack) ; null quand le réseau n'est pas chargé. */
    tracks: cachedTracks(async (sections) => (tracker ? sections.map((s) => sectionTrack(tracker.network, s.line, s.stops)) : null)),
    stop: () => {},
  };
  service.setSnapshot(snapshot);
  return service;
}

/** Démarre le fil de calcul (redémarré une minute après un arrêt inattendu). */
export function startVehicleService({ primKey, dir, interval = null, log = () => {}, onPunctuality = () => {} }) {
  const service = vehicleService();
  let worker = null;
  let stopped = false;
  // Les demandes de tracés en attente de réponse du fil de calcul.
  const pending = new Map();
  let nextRequest = 0;
  const settle = (id, results) => {
    const request = pending.get(id);
    if (!request) return;
    pending.delete(id);
    clearTimeout(request.timer);
    request.resolve(results);
  };
  const start = () => {
    worker = new Worker(new URL('./vehicles-worker.js', import.meta.url), {
      workerData: { primKey, dir, interval },
      resourceLimits: { maxOldGenerationSizeMb: 1536 },
    });
    worker.on('message', (message) => {
      if (message.type === 'snapshot') {
        service.setSnapshot(message.snapshot);
        service.state.usage = message.usage;
      } else if (message.type === 'patch') {
        service.patch(message.vehicle);
      } else if (message.type === 'tracks') {
        settle(message.id, message.results);
      } else if (message.type === 'punctuality') {
        try {
          onPunctuality(message.rows);
        } catch (error) {
          log(`ponctualité non enregistrée (${error.message})`);
        }
      } else if (message.type === 'log') {
        log(message.line);
      }
    });
    worker.on('error', (error) => log(`carte : erreur du fil de calcul (${error.message})`));
    worker.on('exit', (code) => {
      if (stopped) return;
      log(`carte : fil de calcul arrêté (${code}), redémarrage dans une minute`);
      setTimeout(start, 60_000).unref();
    });
  };
  start();
  service.probe = (probe) => {
    service.state.probes += 1;
    worker?.postMessage({ type: 'probe', probe });
  };
  service.crowding = (report) => {
    service.state.crowding += 1;
    worker?.postMessage({ type: 'crowding', report });
  };
  service.tracks = cachedTracks((sections) => new Promise((resolve) => {
    if (!worker) {
      resolve(null);
      return;
    }
    const id = ++nextRequest;
    pending.set(id, { resolve, timer: setTimeout(() => settle(id, null), TRACK_TIMEOUT) });
    worker.postMessage({ type: 'tracks', id, sections });
  }));
  service.stop = () => {
    stopped = true;
    for (const id of [...pending.keys()]) settle(id, null);
    worker?.terminate();
  };
  return service;
}
