// L'info trafic d'Île-de-France Mobilités (PRIM, API Navitia), lue par le serveur pour les alertes :
// l'état de chaque ligne, ses perturbations en cours et à venir (travaux, grèves) avec leurs périodes.

const BASE_URL = 'https://prim.iledefrance-mobilites.fr/marketplace/';
const MODES = ['Metro', 'RapidTransit', 'Tramway', 'LocalTrain'];

const offsetFormatter = new Intl.DateTimeFormat('en-US', { timeZone: 'Europe/Paris', timeZoneName: 'shortOffset' });

function parisOffsetMinutes(utc) {
  const name = offsetFormatter.formatToParts(new Date(utc)).find((part) => part.type === 'timeZoneName')?.value ?? 'GMT';
  const match = /GMT([+-])(\d{1,2})(?::(\d{2}))?/.exec(name);
  if (!match) return 0;
  const minutes = Number(match[2]) * 60 + Number(match[3] ?? 0);
  return match[1] === '-' ? -minutes : minutes;
}

/** « 20261129T080000 » (heure de Paris) → millisecondes UTC. */
export function parisTime(text) {
  const match = /^(\d{4})(\d{2})(\d{2})T(\d{2})(\d{2})(\d{2})$/.exec(String(text ?? ''));
  if (!match) return null;
  const naive = Date.UTC(+match[1], +match[2] - 1, +match[3], +match[4], +match[5], +match[6]);
  const first = naive - parisOffsetMinutes(naive) * 60_000;
  return naive - parisOffsetMinutes(first) * 60_000;
}

export function level(effect) {
  if (effect === 'NO_SERVICE') return 'blocked';
  if (!effect || ['UNKNOWN_EFFECT', 'OTHER_EFFECT', 'ADDITIONAL_SERVICE'].includes(effect)) return 'normal';
  return 'disrupted';
}

function plain(text) {
  return String(text ?? '')
    .replace(/<[^>]+>/g, ' ')
    .replace(/&nbsp;/g, ' ')
    .replace(/&#39;|&apos;/g, "'")
    .replace(/&amp;/g, '&')
    .replace(/\s+/g, ' ')
    .trim();
}

function title(messages = []) {
  const chosen = messages.find((m) => m.channel?.name?.toLowerCase() === 'titre')
    ?? messages.find((m) => m.channel?.content_type === 'text/plain')
    ?? messages[0];
  const text = plain(chosen?.text);
  return text || null;
}

function mode(commercialMode, fallback) {
  const name = String(commercialMode ?? '').toLowerCase();
  if (name.includes('métro') || name.includes('metro')) return 'metro';
  if (name.includes('rer')) return 'rer';
  if (name.includes('tram')) return 'tram';
  if (name.includes('bus') || name.includes('noctilien')) return 'bus';
  if (name.includes('câble') || name.includes('cable')) return 'cable';
  if (name.includes('train') || name.includes('transilien') || name.includes('ter')) return 'train';
  return fallback;
}

function hex(value) {
  const clean = String(value ?? '').replace('#', '');
  return /^[0-9A-Fa-f]{6}$/.test(clean) ? clean.toUpperCase() : null;
}

export function parseDisruption(raw) {
  const texts = (raw.messages ?? []).map((m) => plain(m.text)).filter(Boolean);
  return {
    id: raw.id,
    status: raw.status ?? null,
    effect: raw.severity?.effect ?? null,
    level: level(raw.severity?.effect),
    title: title(raw.messages),
    text: [raw.cause, raw.category, ...(raw.tags ?? []), ...texts].filter(Boolean).join(' · '),
    periods: (raw.application_periods ?? [])
      .map((period) => ({ begin: parisTime(period.begin), end: parisTime(period.end) }))
      .filter((period) => period.begin !== null && period.end !== null),
  };
}

/** Les lignes d'une réponse Navitia, chacune avec ses perturbations. */
export function parseLines(body, fallbackMode = 'other') {
  const disruptions = new Map((body.disruptions ?? []).map((d) => [d.id, d]));
  return (body.lines ?? []).map((raw) => {
    const color = hex(raw.color) ?? '8A93A3';
    return {
      key: raw.id,
      line: {
        id: raw.id, code: raw.code ?? raw.name ?? '?', mode: mode(raw.commercial_mode?.name, fallbackMode),
        modeName: raw.commercial_mode?.name ?? '', colorHex: color, textColorHex: hex(raw.text_color) ?? 'FFFFFF', direction: '',
      },
      disruptions: (raw.links ?? [])
        .filter((link) => link.type === 'disruption')
        .map((link) => disruptions.get(link.id))
        .filter(Boolean)
        .map(parseDisruption),
    };
  });
}

/** Perturbation en cours à `time` (statut « active », ou une période qui couvre ce moment). */
export function isActive(disruption, time) {
  if (disruption.periods.length === 0) return disruption.status === 'active';
  return disruption.periods.some((period) => period.begin <= time && time < period.end);
}

export function overlaps(disruption, from, to) {
  return disruption.periods.some((period) => period.begin < to && from < period.end);
}

export class Prim {
  constructor({ apiKey, fetch = globalThis.fetch, now = () => Date.now(), baseURL = BASE_URL, headers = {}, cacheMs = 540_000 }) {
    this.apiKey = apiKey;
    this.fetch = fetch;
    this.now = now;
    this.baseURL = baseURL;
    this.extraHeaders = headers;
    this.cacheMs = cacheMs;
    this.cache = null;
  }

  get configured() {
    return Boolean(this.apiKey);
  }

  async get(path) {
    const response = await this.fetch(new URL(path, this.baseURL), {
      headers: { apikey: this.apiKey, accept: 'application/json', 'accept-language': 'fr', ...this.extraHeaders },
      signal: AbortSignal.timeout(15_000),
    });
    if (!response.ok) throw new Error(`PRIM ${response.status} sur ${path}`);
    return response.json();
  }

  /**
   * L'état des lignes de métro, RER, tram et Transilien, plus celui des autres lignes demandées (bus…).
   * Gardé deux minutes.
   * @returns {Promise<Map<string, {line: object, disruptions: object[]}>>}
   */
  async statuses(extraLineIds = []) {
    if (!this.configured) return new Map();
    const time = this.now();
    const wanted = [...new Set(extraLineIds)].filter((id) => /^line:[A-Za-z0-9:_-]+$/.test(id));
    if (this.cache && time - this.cache.at < this.cacheMs && wanted.every((id) => this.cache.map.has(id))) return this.cache.map;
    const map = new Map();
    const fallbacks = { Metro: 'metro', RapidTransit: 'rer', Tramway: 'tram', LocalTrain: 'train' };
    // Même adresse que l'app (depth puis count=50) : la réponse est partagée par le cache du relais.
    const results = await Promise.allSettled(
      MODES.map((m) => this.get(`v2/navitia/physical_modes/physical_mode:${m}/lines?depth=0&count=50`).then((body) => parseLines(body, fallbacks[m]))),
    );
    for (const result of results) {
      if (result.status === 'fulfilled') for (const entry of result.value) map.set(entry.key, entry);
    }
    // Les autres lignes (bus…) : dans l'info trafic de toutes les lignes s'il y en a une, sinon une par une (vingt au plus).
    for (const id of wanted.filter((id) => !map.has(id))) {
      const entry = this.bulk?.entree(id);
      if (entry) map.set(entry.key, entry);
    }
    for (const id of wanted.filter((id) => !map.has(id) && !this.bulk?.pret).slice(0, 20)) {
      try {
        for (const entry of parseLines(await this.get(`v2/navitia/lines/${encodeURIComponent(id)}?depth=0`), 'bus')) map.set(entry.key, entry);
      } catch {
        // Une ligne illisible n'empêche pas les autres.
      }
    }
    if (map.size === 0 && results.every((r) => r.status === 'rejected')) throw results[0].reason;
    this.cache = { at: time, map };
    return map;
  }
}
