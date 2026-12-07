// Secours de la carte en temps réel : quand la requête globale de PRIM (tout le réseau) répond vide, le fil de calcul
// interroge les lignes de métro et de RER une par une (même requête, filtrée par ligne) et rassemble leurs courses.
// Le quota de PRIM pour cette requête est de 1 500 par jour, filtrée ou non : le rythme est calculé pour tenir jusqu'à
// la fin du service (vers 1 h 30), d'après ce que PRIM dit qu'il reste (x-ratelimit-remaining-day), et rien n'est
// demandé la nuit, sans métro. La requête globale est retentée toutes les 30 minutes : dès qu'elle revient, le
// secours s'arrête.

/** La limite quotidienne de PRIM pour cette requête, globale ou filtrée par ligne. */
export const DAILY_QUOTA = 1500;
/** Requêtes gardées pour la fin de journée (sondes, contrôles) : le secours n'y touche pas. */
export const RESERVE = 100;
/** En secours, la requête globale est retentée toutes les 30 minutes. */
export const GLOBAL_RECHECK = 30 * 60_000;
/** Une ligne qui n'a pas pu être relue depuis 90 minutes est oubliée. */
export const LINE_TTL = 90 * 60_000;

/** Les courses d'une réponse SIRI Estimated Timetable. */
export function journeysOf(siri) {
  const journeys = [];
  for (const holder of siri?.Siri?.ServiceDelivery?.EstimatedTimetableDelivery ?? []) {
    for (const frame of holder?.EstimatedJourneyVersionFrame ?? []) {
      for (const journey of frame?.EstimatedVehicleJourney ?? []) journeys.push(journey);
    }
  }
  return journeys;
}

/** Une réponse globale reconstituée à partir des courses de plusieurs lignes. */
export function combinedDelivery(journeys) {
  return { Siri: { ServiceDelivery: { EstimatedTimetableDelivery: [{ EstimatedJourneyVersionFrame: [{ EstimatedVehicleJourney: journeys }] }] } } };
}

/** Les lignes interrogées en secours : métro puis RER, celles dont on a le tracé. */
export function fallbackLines(network) {
  const order = { metro: 0, rer: 1 };
  return [...network.lines]
    .filter(([id, line]) => line.mode in order && network.parts.has(id))
    .sort(([a, la], [b, lb]) => order[la.mode] - order[lb.mode] || String(la.code).localeCompare(String(lb.code), 'fr', { numeric: true }) || a.localeCompare(b))
    .map(([id]) => id);
}

/** Ce qu'il reste aujourd'hui : d'après PRIM quand il le dit, sinon d'après nos propres requêtes du jour. */
export function quotaLeft(remaining, requests) {
  return remaining ?? Math.max(0, DAILY_QUOTA - requests);
}

/** La requête filtrée sur une ligne (même format que la sonde de PRIM). */
export function lineURL(base, id) {
  return `${base}?LineRef=STIF:Line::${id}:`;
}

const parisClock = new Intl.DateTimeFormat('en-GB', { timeZone: 'Europe/Paris', hour: '2-digit', minute: '2-digit', hourCycle: 'h23' });

/** Minutes depuis minuit, heure de Paris. */
export function parisMinutes(ms) {
  const [hours, minutes] = parisClock.format(new Date(ms)).split(':').map(Number);
  return hours * 60 + minutes;
}

const SERVICE_END = 90;    // 1 h 30
const SERVICE_START = 300; // 5 h

/** La requête globale, de 6 h à 22 h : une par minute (les positions et les retards qu'on regarde se recalent vite). */
export const DAY_POLL = 60_000;
/** Le soir et la nuit : une toutes les 2 min 30. En tout 16 h × 60 + 8 h × 24 = 1 152 par jour, sous le quota. */
export const NIGHT_POLL = 150_000;

/** Le délai jusqu'à la prochaine requête globale, selon l'heure à Paris. */
export function globalPollInterval(ms) {
  const minutes = parisMinutes(ms);
  return minutes >= 6 * 60 && minutes < 22 * 60 ? DAY_POLL : NIGHT_POLL;
}

/** La nuit (1 h 30 – 5 h), pas de métro : le temps à attendre ; sinon 0. */
export function nightPause(ms) {
  const minutes = parisMinutes(ms);
  return minutes >= SERVICE_END && minutes < SERVICE_START ? (SERVICE_START - minutes) * 60_000 : 0;
}

/** Le temps jusqu'à la fin du service (1 h 30 la nuit suivante). */
export function untilServiceEnd(ms) {
  const minutes = parisMinutes(ms);
  const current = minutes < SERVICE_END ? minutes + 1440 : minutes;
  return Math.max(60_000, (SERVICE_END + 1440 - current) * 60_000);
}

/** Le temps jusqu'au jour suivant (UTC), quand le quota de PRIM repart. */
export function untilNextDay(ms) {
  const next = new Date(ms);
  next.setUTCHours(24, 0, 0, 0);
  return next.getTime() - ms;
}

/**
 * Le délai avant la ligne suivante : vite pour remplir la carte au premier tour, puis au rythme qui fait tenir le quota
 * restant (moins la réserve) jusqu'à la fin du service, entre 30 secondes et 10 minutes.
 */
export function nextLineDelay({ now, remaining, filled, reserve = RESERVE }) {
  const pause = nightPause(now);
  if (pause) return pause;
  const left = (remaining ?? DAILY_QUOTA) - reserve;
  if (left <= 0) return untilNextDay(now) + 60_000;
  if (!filled) return 3_000;
  return Math.round(Math.max(30_000, Math.min(600_000, untilServiceEnd(now) / left)));
}
