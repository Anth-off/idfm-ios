// Sonde de la requête globale de PRIM (SIRI Estimated Timetable, tout le réseau en une réponse), demandée de
// l'intérieur du serveur avec sa clé, comme la carte en temps réel (`LineRef=ALL` : sans lui, PRIM répond vide depuis
// décembre 2026) : le statut, la taille, les courses, les lignes, le quota qui reste, et les heures données aux arrêts
// (arrivée, départ : le temps d'arrêt en gare). Une requête ; rien de secret n'est écrit. Sur le serveur, sans même
// que ce fichier y soit déployé :
//   docker compose exec -T api node --input-type=module - < src/sonde-globale.js
const BASE = 'https://prim.iledefrance-mobilites.fr/marketplace/estimated-timetable';
const key = process.env.PRIM_API_KEY || '';

// Quelques lignes connues, pour le temps d'arrêt par ligne.
const KNOWN = {
  C01742: 'RER A', C01743: 'RER B', C01727: 'RER C', C01728: 'RER D', C01729: 'RER E',
  C01371: 'Métro 1', C01374: 'Métro 4', C01383: 'Métro 13', C01384: 'Métro 14', C01737: 'Transilien H',
};

const text = (value) => {
  if (Array.isArray(value)) return value.map((item) => item?.value ?? '').join(',');
  if (value && typeof value === 'object') return value.value ?? '';
  return value ?? '';
};
const time = (value) => {
  const t = Date.parse(value ?? '');
  return Number.isFinite(t) ? t : null;
};
const number = (n) => n.toLocaleString('fr-FR');
const percentile = (values, p) => {
  if (!values.length) return null;
  const sorted = [...values].sort((a, b) => a - b);
  return sorted[Math.min(sorted.length - 1, Math.floor(p * sorted.length))];
};
const spread = (values) => values.length
  ? `médiane ${percentile(values, 0.5)} s, 90 % sous ${percentile(values, 0.9)} s (${number(values.length)} arrêts)`
  : 'aucun';

function* journeysOf(siri) {
  for (const delivery of siri?.Siri?.ServiceDelivery?.EstimatedTimetableDelivery ?? []) {
    for (const frame of delivery?.EstimatedJourneyVersionFrame ?? []) {
      for (const journey of frame?.EstimatedVehicleJourney ?? []) yield journey;
    }
  }
}

async function probe(label, url) {
  const started = Date.now();
  let response;
  try {
    response = await fetch(url, {
      headers: { apikey: key, accept: 'application/json', 'accept-encoding': 'gzip' },
      signal: AbortSignal.timeout(150_000),
    });
  } catch (error) {
    console.log(`- ${label} : pas de réponse (${error.name === 'TimeoutError' ? 'rien en 150 s' : error.message})`);
    return;
  }
  const body = await response.text();
  const seconds = ((Date.now() - started) / 1000).toFixed(1);
  const quota = [...response.headers].filter(([name]) => name.includes('ratelimit'))
    .map(([name, value]) => `${name.replace('x-ratelimit-', '')} ${value}`).join(', ');
  const compressed = response.headers.get('content-length');
  console.log(`- ${label} : HTTP ${response.status} en ${seconds} s, ${(body.length / 1e6).toFixed(1)} Mo`
    + `${compressed ? ` (${(Number(compressed) / 1e6).toFixed(1)} Mo compressés)` : ''}${quota ? ` ; quota : ${quota}` : ''}`);
  if (!response.ok) {
    console.log(`  - réponse : ${body.slice(0, 200).replace(/\s+/g, ' ')}`);
    return;
  }
  let siri;
  try {
    siri = JSON.parse(body);
  } catch {
    console.log(`  - réponse illisible : ${body.slice(0, 200).replace(/\s+/g, ' ')}`);
    return;
  }

  const lines = new Set();
  let journeys = 0;
  let recorded = 0;
  // Arrêts intermédiaires (ni le premier ni le dernier de la liste) : quelles heures sont données ?
  const kinds = { both: 0, differ: 0, departure: 0, arrival: 0, none: 0, aimedDiffer: 0, atStop: 0 };
  const dwell = [];
  const aimedDwell = [];
  const byLine = new Map();
  // Combien d'arrêts à venir chaque course donne-t-elle (une course qui n'en donne qu'un laisse la fiche sans prochain
  // arrêt dès qu'il est passé) ; et les courses d'une ligne étudiée (« 68 » par défaut), en détail.
  const callCounts = { 1: 0, '2-3': 0, '4-9': 0, '10+': 0 };
  const studied = [];
  const wanted = process.env.SONDE_LIGNE || '68';
  for (const journey of journeysOf(siri)) {
    journeys += 1;
    const line = (text(journey.LineRef).match(/C\d{5}/) ?? [''])[0];
    lines.add(line);
    if (journey.RecordedCalls?.RecordedCall?.length) recorded += 1;
    const calls = journey.EstimatedCalls?.EstimatedCall ?? [];
    const n = calls.length;
    if (n) callCounts[n === 1 ? 1 : n <= 3 ? '2-3' : n <= 9 ? '4-9' : '10+'] += 1;
    if (text(journey.PublishedLineName) === wanted && studied.length < 6) studied.push({ line, journey, calls });
    calls.forEach((call, index) => {
      if (call.VehicleAtStop === true || call.VehicleAtStop === 'true') kinds.atStop += 1;
      if (index === 0 || index === calls.length - 1) return;
      const arrival = time(call.ExpectedArrivalTime);
      const departure = time(call.ExpectedDepartureTime);
      const aimedArrival = time(call.AimedArrivalTime);
      const aimedDeparture = time(call.AimedDepartureTime);
      if (aimedArrival != null && aimedDeparture != null && aimedDeparture - aimedArrival >= 1000) {
        kinds.aimedDiffer += 1;
        if (aimedDeparture - aimedArrival <= 600_000) aimedDwell.push(Math.round((aimedDeparture - aimedArrival) / 1000));
      }
      if (arrival != null && departure != null) {
        kinds.both += 1;
        const seconds = Math.round((departure - arrival) / 1000);
        if (seconds >= 1) {
          kinds.differ += 1;
          if (seconds <= 600) dwell.push(seconds);
        }
        if (KNOWN[line]) {
          const entry = byLine.get(line) ?? { both: 0, dwell: [] };
          entry.both += 1;
          if (seconds >= 1 && seconds <= 600) entry.dwell.push(seconds);
          byLine.set(line, entry);
        }
      } else if (departure != null) {
        kinds.departure += 1;
      } else if (arrival != null) {
        kinds.arrival += 1;
      } else {
        kinds.none += 1;
      }
    });
  }
  const stamp = siri?.Siri?.ServiceDelivery?.ResponseTimestamp ?? '?';
  console.log(`  - ${number(journeys)} courses sur ${number(lines.size)} lignes (horodatage ${stamp}),`
    + ` dont ${number(recorded)} avec leurs arrêts passés`);
  if (!journeys) return;
  console.log(`  - arrêts intermédiaires à venir : arrivée et départ ${number(kinds.both)} (différents ${number(kinds.differ)}),`
    + ` départ seul ${number(kinds.departure)}, arrivée seule ${number(kinds.arrival)}, sans heure ${number(kinds.none)} ;`
    + ` véhicule à quai signalé ${number(kinds.atStop)}`);
  console.log(`  - arrêts à venir par course : 1 → ${number(callCounts[1])}, 2 à 3 → ${number(callCounts['2-3'])},`
    + ` 4 à 9 → ${number(callCounts['4-9'])}, 10 et plus → ${number(callCounts['10+'])}`);
  const now = Date.now();
  for (const { line, journey, calls } of studied) {
    const rel = (value) => {
      const t = time(value);
      return t === null ? '-' : `${t - now >= 0 ? '+' : ''}${Math.round((t - now) / 1000)} s`;
    };
    const shown = calls.slice(0, 6).map((call) => `${text(call.StopPointName) || text(call.StopPointRef).split(':').slice(-2).join(':')}`
      + ` ${rel(call.ExpectedArrivalTime ?? call.ExpectedDepartureTime ?? call.AimedArrivalTime ?? call.AimedDepartureTime)}`).join(' · ');
    console.log(`  - ${wanted} (${line}) vers ${text(journey.DestinationName) || text(journey.DirectionName)} :`
      + ` ${calls.length} arrêts à venir, ${journey.RecordedCalls?.RecordedCall?.length ?? 0} passés ; ${shown}`);
  }
  console.log(`  - arrêt en gare prévu en temps réel (départ − arrivée) : ${spread(dwell)}`);
  console.log(`  - arrêt en gare théorique : ${spread(aimedDwell)}`);
  for (const [id, label] of Object.entries(KNOWN)) {
    const entry = byLine.get(id);
    console.log(`  - ${label} : ${entry ? `${number(entry.both)} arrêts avec arrivée et départ, ${spread(entry.dwell)}` : 'aucun arrêt avec arrivée et départ'}`);
  }
}

if (!key) {
  console.log('- Requête globale de PRIM : pas de clé PRIM sur le serveur');
} else {
  await probe('Requête globale (LineRef=ALL)', `${BASE}?LineRef=ALL`);
}
