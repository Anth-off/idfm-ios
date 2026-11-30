// La carte en temps réel côté API : le dernier instantané reçu du fil de calcul, interrogé par zone.
import { Worker } from 'node:worker_threads';
import { queryVehicles, vehicleDetail } from './vehicles.js';

export const MODES = new Set(['metro', 'rer', 'train', 'tram', 'bus', 'cable']);

/** Un service sans fil de calcul (tests, ou instantané fourni directement). */
export function vehicleService({ snapshot = null } = {}) {
  const state = { snapshot, usage: null, served: 0 };
  return {
    state,
    ready: () => Boolean(state.snapshot),
    query: (options) => (state.snapshot ? queryVehicles(state.snapshot, options) : null),
    detail: (id) => (state.snapshot ? vehicleDetail(state.snapshot, id) : null),
    stop: () => {},
  };
}

/** Démarre le fil de calcul (redémarré une minute après un arrêt inattendu). */
export function startVehicleService({ primKey, dir, interval = 90_000, log = () => {} }) {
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
        service.state.snapshot = message.snapshot;
        service.state.usage = message.usage;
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
  service.stop = () => {
    stopped = true;
    worker?.terminate();
  };
  return service;
}
