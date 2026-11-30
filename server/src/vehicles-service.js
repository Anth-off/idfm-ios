// La carte en temps réel côté API : le dernier instantané reçu du fil de calcul, interrogé par zone, et les
// positions GPS des voyageurs à bord, transmises au fil de calcul qui recale leur véhicule.
import { Worker } from 'node:worker_threads';
import { queryObserved, queryVehicles, vehicleDetail } from './vehicles.js';

export const MODES = new Set(['metro', 'rer', 'train', 'tram', 'bus', 'cable']);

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
    stop: () => {},
  };
  service.setSnapshot(snapshot);
  return service;
}

/** Démarre le fil de calcul (redémarré une minute après un arrêt inattendu). */
export function startVehicleService({ primKey, dir, interval = 90_000, log = () => {}, onPunctuality = () => {} }) {
  const service = vehicleService();
  let worker = null;
  let stopped = false;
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
  service.stop = () => {
    stopped = true;
    worker?.terminate();
  };
  return service;
}
