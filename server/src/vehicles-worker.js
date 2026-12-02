// Fil de calcul de la carte en temps réel : lire 55 Mo de JSON toutes les 90 s et placer 8 000 véhicules ne doit
// pas ralentir l'API. Ce fil charge le réseau, interroge la requête globale de PRIM et envoie chaque instantané.
import { parentPort, workerData } from 'node:worker_threads';
import { loadNetwork } from './opendata.js';
import { VehicleTracker } from './vehicles.js';

const PRIM = 'https://prim.iledefrance-mobilites.fr/marketplace/estimated-timetable';
const { primKey, dir, interval = 90_000 } = workerData;
const log = (line) => parentPort.postMessage({ type: 'log', line });

let tracker = null;
let networkAt = 0;
const usage = { day: '', requests: 0, failures: 0 };
// Une requête globale qui traîne (PRIM lent, réponse au compte-gouttes) est abandonnée au bout de 2 minutes, et
// n'empêche jamais les suivantes : sans cela, la carte pouvait rester vide jusqu'au redémarrage du serveur.
const TIMEOUT = 120_000;
let polling = false;
let placed = false;

async function refreshNetwork() {
  try {
    const network = await loadNetwork({ dir, log });
    if (tracker) tracker.setNetwork(network);
    else tracker = new VehicleTracker(network);
    networkAt = Date.now();
    log(`carte : réseau prêt (${network.lines.size} lignes, ${network.parts.size} tracés)`);
  } catch (error) {
    log(`carte : réseau indisponible (${error.message})`);
  }
}

async function poll() {
  if (!tracker || polling) return;
  const day = new Date().toISOString().slice(0, 10);
  if (usage.day !== day) Object.assign(usage, { day, requests: 0, failures: 0 });
  // La requête globale est limitée à 1 500 par jour : une toutes les 90 s en fait 960.
  if (usage.requests >= 1400) return;
  usage.requests += 1;
  polling = true;
  try {
    const response = await fetch(PRIM, {
      headers: { apikey: primKey, accept: 'application/json', 'accept-encoding': 'gzip' },
      signal: AbortSignal.timeout(TIMEOUT),
    });
    if (!response.ok) throw new Error(`HTTP ${response.status}`);
    const siri = JSON.parse(await response.text());
    const snapshot = tracker.update(siri, Date.now());
    parentPort.postMessage({ type: 'snapshot', snapshot, usage: { ...usage } });
    if (!placed) {
      placed = true;
      log(`carte : ${snapshot.vehicles.length} véhicules placés (première requête globale)`);
    }
  } catch (error) {
    usage.failures += 1;
    log(`carte : requête globale en échec (${error.name === 'TimeoutError' ? 'pas de réponse en 2 minutes' : error.message})`);
  } finally {
    polling = false;
  }
}

// Position GPS d'un voyageur à bord : son véhicule est recalé tout de suite (sans attendre la réponse globale suivante).
// Affluence signalée à bord : rattachée au véhicule, tout de suite aussi.
parentPort.on('message', (message) => {
  if (!tracker) return;
  try {
    let vehicle = null;
    if (message?.type === 'probe') vehicle = tracker.observe(message.probe, Date.now());
    else if (message?.type === 'crowding') vehicle = tracker.reportCrowding(message.report, Date.now());
    if (vehicle) parentPort.postMessage({ type: 'patch', vehicle });
  } catch (error) {
    log(`carte : message de voyageur ignoré (${error.message})`);
  }
});

await refreshNetwork();
poll();
setInterval(poll, interval);
// Ponctualité : les passages mesurés partent au fil principal (qui les garde en base) toutes les 10 minutes.
setInterval(() => {
  const rows = tracker?.drainPunctuality() ?? [];
  if (rows.length) parentPort.postMessage({ type: 'punctuality', rows });
}, 600_000);
// Les données ouvertes changent au plus une fois par jour : on regarde toutes les heures si elles ont un jour.
setInterval(() => {
  if (Date.now() - networkAt > 86_400_000) refreshNetwork();
}, 3_600_000);
