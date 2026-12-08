// Fil de calcul de la carte en temps réel : lire 55 Mo de JSON toutes les 90 s et placer 8 000 véhicules ne doit
// pas ralentir l'API. Ce fil charge le réseau, interroge la requête globale de PRIM et envoie chaque instantané.
import { parentPort, workerData } from 'node:worker_threads';
import { GLOBAL_RECHECK, LINE_TTL, RESERVE, combinedDelivery, fallbackLines, globalPollInterval, journeysOf, lineURL, nextLineDelay, nightPause, quotaLeft, untilNextDay } from './carte-secours.js';
import { loadNetwork } from './opendata.js';
import { VehicleTracker, sectionTrack } from './vehicles.js';

const PRIM = 'https://prim.iledefrance-mobilites.fr/marketplace/estimated-timetable';
// La requête globale : depuis décembre 2026, PRIM répond vide sans `LineRef=ALL` (constaté le 6 décembre : 0 octet sans
// le paramètre, 9 360 courses sur 657 lignes avec).
const GLOBAL = `${PRIM}?LineRef=ALL`;
// `interval` fixe (VEHICLES_INTERVAL_SECONDS) ; sinon, une par minute le jour, toutes les 2 min 30 le soir.
const { primKey, dir, interval = null } = workerData;
const log = (line) => parentPort.postMessage({ type: 'log', line });

let tracker = null;
let networkAt = 0;
const usage = { day: '', requests: 0, failures: 0 };
// Une requête globale qui traîne (PRIM lent, réponse au compte-gouttes) est abandonnée au bout de 2 minutes, et
// n'empêche jamais les suivantes : sans cela, la carte pouvait rester vide jusqu'au redémarrage du serveur.
const TIMEOUT = 120_000;
let polling = false;
let placed = false;
// Secours (voir carte-secours.js) : la réponse globale de PRIM est vide, les lignes de métro et de RER sont lues une par
// une et rassemblées.
let fallback = false;
let lastGlobal = 0;
let filled = false;
let queue = [];
let lineTimer = null;
let remaining = null;
const lineCache = new Map();

async function fetchSiri(url) {
  const response = await fetch(url, {
    headers: { apikey: primKey, accept: 'application/json', 'accept-encoding': 'gzip' },
    signal: AbortSignal.timeout(TIMEOUT),
  });
  const left = Number(response.headers.get('x-ratelimit-remaining-day'));
  if (response.headers.has('x-ratelimit-remaining-day') && Number.isFinite(left)) remaining = left;
  if (!response.ok) throw new Error(`HTTP ${response.status}`);
  return JSON.parse(await response.text());
}

function newDay() {
  const day = new Date().toISOString().slice(0, 10);
  if (usage.day !== day) {
    Object.assign(usage, { day, requests: 0, failures: 0 });
    remaining = null;
  }
}

function publish(siri) {
  const snapshot = tracker.update(siri, Date.now());
  parentPort.postMessage({ type: 'snapshot', snapshot, usage: { ...usage, fallback } });
  return snapshot;
}

function scheduleLine(delay) {
  clearTimeout(lineTimer);
  lineTimer = setTimeout(pollLine, delay);
}

async function pollLine() {
  if (!fallback || !tracker) return;
  newDay();
  // La nuit, pas de métro : on attend 5 h. Quota du jour presque épuisé : on attend le lendemain.
  // Au réveil, la carte se remplit vite (un premier tour rapide), comme au démarrage.
  const night = nightPause(Date.now());
  if (night) {
    filled = false;
    queue = [];
    scheduleLine(night);
    return;
  }
  if (quotaLeft(remaining, usage.requests) <= RESERVE) {
    filled = false;
    queue = [];
    scheduleLine(untilNextDay(Date.now()) + 60_000);
    return;
  }
  if (!queue.length) queue = fallbackLines(tracker.network);
  const id = queue.shift();
  if (!id) return;
  usage.requests += 1;
  try {
    const siri = await fetchSiri(lineURL(PRIM, id));
    // La réponse globale est revenue pendant cette requête : elle seule remplit la carte.
    if (!fallback) return;
    const now = Date.now();
    lineCache.set(id, { journeys: journeysOf(siri), at: now });
    for (const [code, entry] of lineCache) if (now - entry.at > LINE_TTL) lineCache.delete(code);
    const snapshot = publish(combinedDelivery([...lineCache.values()].flatMap((entry) => entry.journeys)));
    if (!filled && !queue.length) {
      filled = true;
      log(`carte : ${snapshot.vehicles.length} véhicules placés ligne par ligne (${lineCache.size} lignes de métro et de RER)`);
    }
  } catch (error) {
    usage.failures += 1;
    log(`carte : ligne ${id} en échec (${error.name === 'TimeoutError' ? 'pas de réponse en 2 minutes' : error.message})`);
  }
  if (fallback) scheduleLine(nextLineDelay({ now: Date.now(), remaining: quotaLeft(remaining, usage.requests), filled }));
}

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
  newDay();
  // En secours, la requête globale n'est retentée que toutes les 30 minutes.
  if (fallback && Date.now() - lastGlobal < GLOBAL_RECHECK) return;
  // La requête est limitée à 1 500 par jour (globale ou par ligne) : au rythme de globalPollInterval, 1 152.
  if (usage.requests >= 1450 || (remaining != null && remaining <= 20)) return;
  usage.requests += 1;
  polling = true;
  lastGlobal = Date.now();
  try {
    const siri = await fetchSiri(GLOBAL);
    // Réponse globale vide (PRIM en panne, ou qui change encore ses paramètres) : secours, ligne par ligne.
    if (journeysOf(siri).length === 0) {
      if (!fallback) {
        fallback = true;
        filled = false;
        queue = [];
        log(`carte : réponse globale de PRIM vide, secours ligne par ligne (métro et RER)${remaining != null ? ` ; quota restant aujourd'hui : ${remaining}` : ''}`);
        scheduleLine(1_000);
      }
      return;
    }
    if (fallback) {
      fallback = false;
      clearTimeout(lineTimer);
      lineCache.clear();
      log('carte : la réponse globale de PRIM est revenue, fin du secours');
    }
    const snapshot = publish(siri);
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
// Le tracé réel des sections d'un trajet guidé (les voies de la ligne entre ses arrêts) : réponse à chaque demande,
// vide tant que le réseau n'est pas chargé.
parentPort.on('message', (message) => {
  if (message?.type === 'tracks') {
    let results = null;
    try {
      results = tracker ? message.sections.map((section) => sectionTrack(tracker.network, section.line, section.stops)) : null;
    } catch (error) {
      log(`carte : tracé de section non calculé (${error.message})`);
    }
    parentPort.postMessage({ type: 'tracks', id: message.id, results });
    return;
  }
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

// Au rythme de l'heure (voir globalPollInterval), à cadence fixe : une requête qui traîne n'en décale pas la suite.
function schedulePoll() {
  setTimeout(() => {
    poll();
    schedulePoll();
  }, interval ?? globalPollInterval(Date.now()));
}

await refreshNetwork();
poll();
schedulePoll();
// Ponctualité : les passages mesurés partent au fil principal (qui les garde en base) toutes les 10 minutes.
setInterval(() => {
  const rows = tracker?.drainPunctuality() ?? [];
  if (rows.length) parentPort.postMessage({ type: 'punctuality', rows });
}, 600_000);
// Les données ouvertes changent au plus une fois par jour : on regarde toutes les heures si elles ont un jour.
setInterval(() => {
  if (Date.now() - networkAt > 86_400_000) refreshNetwork();
}, 3_600_000);
