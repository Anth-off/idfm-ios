// Le site web de Mon Réseau IDF : l'API du navigateur (/api/…) et les fichiers de l'app web (public/).
//
// Le navigateur n'a ni clé PRIM ni jeton d'app : l'API appelle PRIM à travers le relais (même cache et
// même quota que l'app iPhone) et renvoie des données déjà nettoyées, avec les règles de LigneCore
// (navitia.js). Sans clé PRIM sur le serveur, l'app web passe d'elle-même en démo.
import { createHash } from 'node:crypto';
import { existsSync, readFileSync, statSync } from 'node:fs';
import { extname, join, resolve, sep } from 'node:path';
import { fileURLToPath } from 'node:url';
import { HTTPError, RateLimiter } from './http.js';
import * as N from './navitia.js';

export const DEFAULT_PUBLIC_DIR = fileURLToPath(new URL('../public/', import.meta.url));

const TYPES = {
  '.html': 'text/html; charset=utf-8',
  '.js': 'text/javascript; charset=utf-8',
  '.mjs': 'text/javascript; charset=utf-8',
  '.css': 'text/css; charset=utf-8',
  '.json': 'application/json; charset=utf-8',
  '.webmanifest': 'application/manifest+json; charset=utf-8',
  '.svg': 'image/svg+xml',
  '.png': 'image/png',
  '.jpg': 'image/jpeg',
  '.webp': 'image/webp',
  '.ico': 'image/x-icon',
  '.woff2': 'font/woff2',
  '.txt': 'text/plain; charset=utf-8',
  '.xml': 'application/xml; charset=utf-8',
};

// Le fond de carte vient d'OpenFreeMap (tuiles vectorielles OpenStreetMap, sans clé).
const TILES = 'https://tiles.openfreemap.org';
export const CONTENT_SECURITY_POLICY = [
  "default-src 'self'",
  "script-src 'self'",
  "style-src 'self' 'unsafe-inline'",
  `img-src 'self' data: blob: ${TILES}`,
  `connect-src 'self' ${TILES}`,
  "worker-src 'self' blob:",
  "child-src blob:",
  "font-src 'self'",
  "manifest-src 'self'",
  "frame-ancestors 'none'",
  "base-uri 'none'",
  "form-action 'self'",
].join('; ');

const PARIS_PARTS = new Intl.DateTimeFormat('en-GB', {
  timeZone: 'Europe/Paris', year: 'numeric', month: '2-digit', day: '2-digit',
  hour: '2-digit', minute: '2-digit', second: '2-digit', hourCycle: 'h23',
});

/** Millisecondes UTC → « 20261129T080000 » (heure de Paris), le format de date de Navitia. */
export function navitiaDate(ms) {
  const parts = Object.fromEntries(PARIS_PARTS.formatToParts(new Date(ms)).map((p) => [p.type, p.value]));
  return `${parts.year}${parts.month}${parts.day}T${parts.hour}${parts.minute}${parts.second}`;
}

// Les adresses des écrans de l'app web (le reste est un fichier, l'API, ou introuvable).
const APP_PAGES = /^\/(itineraires|itineraire\/\d{1,2}|guidage|arret\/[A-Za-z0-9:_.%-]{1,120}|trafic|trafic\/ligne|reglages)\/?$/;

const STOP_POINT = /^stop_point:[A-Za-z0-9:_.\-]{1,80}$/;
const STOP_AREA = /^stop_area:[A-Za-z0-9:_.\-]{1,80}$/;
const LINE = /^line:[A-Za-z0-9:_.\-]{1,80}$/;

function parseNear(value) {
  if (!value) return null;
  const place = N.navitiaPlace(value);
  return place && !place.includes(':') ? place : null;
}

function count(value, fallback, max) {
  const n = Number(value ?? fallback);
  return Number.isInteger(n) && n >= 1 ? Math.min(n, max) : fallback;
}

/**
 * @param {object} deps
 * @param {{handle: (request: Request) => Promise<Response>} | null} deps.relay  le relais PRIM (null : démo)
 */
export function createWeb({ relay = null, appToken = null, config = {}, now = () => Date.now(), log = () => {} }) {
  const publicDir = resolve(config.publicDir ?? DEFAULT_PUBLIC_DIR);
  const budget = config.webBudget ?? 500;
  const searchLimiter = new RateLimiter({ max: config.webRateLimit ?? 120, windowMs: 60_000, now });
  const shareLimiter = new RateLimiter({ max: 10, windowMs: 10 * 60_000, now });
  // Requêtes envoyées à PRIM pour le site, par jour : au-delà du budget, le site attend le lendemain
  // et le reste du quota PRIM reste à l'app iPhone.
  const usage = { day: '', upstream: 0 };

  async function prim(path, params = {}) {
    if (!relay) throw new HTTPError(503, 'demo', 'Données en direct indisponibles : le site est en démo.');
    const day = new Date(now()).toISOString().slice(0, 10);
    if (usage.day !== day) Object.assign(usage, { day, upstream: 0 });
    const query = new URLSearchParams();
    for (const [key, value] of Object.entries(params)) {
      if (value === undefined || value === null) continue;
      for (const v of Array.isArray(value) ? value : [value]) query.append(key, String(v));
    }
    const search = query.toString().replace(/%3B/gi, ';').replace(/%3A/gi, ':');
    const headers = appToken ? { 'x-ligne-token': appToken } : {};
    const response = await relay.handle(new Request(`http://relais.local${path}${search ? `?${search}` : ''}`, { headers }));
    if (response.headers.get('x-ligne-cache') === 'miss') {
      usage.upstream += 1;
      if (usage.upstream === budget) log(`site web : budget PRIM du jour atteint (${budget} requêtes)`);
    }
    let body = null;
    try {
      body = await response.json();
    } catch {
      body = null;
    }
    if (response.status === 429) throw new HTTPError(429, 'quota', 'Quota PRIM atteint. Réessayez dans un moment.', { 'retry-after': '60' });
    if (response.status >= 500) throw new HTTPError(502, 'upstream', body?.message ?? 'PRIM ne répond pas pour le moment.');
    if (response.status === 401) throw new HTTPError(502, 'upstream', 'Le relais PRIM refuse la requête.');
    return { status: response.status, body };
  }

  function guard(req, address) {
    // Seules les pages du site appellent cette API (pas un autre site qui viderait le quota PRIM).
    const site = req.headers['sec-fetch-site'];
    if (site && site !== 'same-origin' && site !== 'none') throw new HTTPError(403, 'forbidden', 'Requête d\'un autre site refusée.');
    const origin = req.headers.origin;
    if (origin && origin !== 'null') {
      let host = null;
      try { host = new URL(origin).host; } catch { host = null; }
      if (host !== req.headers.host) throw new HTTPError(403, 'forbidden', 'Requête d\'un autre site refusée.');
    }
    if (!searchLimiter.allow(address)) throw new HTTPError(429, 'rate_limited', 'Trop de requêtes, patientez un instant.');
  }

  function checkBudget() {
    if (relay && usage.day === new Date(now()).toISOString().slice(0, 10) && usage.upstream >= budget) {
      throw new HTTPError(503, 'budget', 'Le site a atteint sa limite de requêtes PRIM pour aujourd\'hui. L\'app iPhone continue de fonctionner.');
    }
  }

  async function readJSON(req, max = 64 * 1024) {
    const chunks = [];
    let size = 0;
    for await (const chunk of req) {
      size += chunk.length;
      if (size > max) throw new HTTPError(413, 'too_large', 'Requête trop volumineuse');
      chunks.push(chunk);
    }
    try {
      const body = JSON.parse(Buffer.concat(chunks).toString('utf8') || '{}');
      if (!body || typeof body !== 'object' || Array.isArray(body)) throw new Error('objet attendu');
      return body;
    } catch {
      throw new HTTPError(400, 'invalid_json', 'JSON invalide');
    }
  }

  async function platformHints(stopPointId) {
    const ref = N.monitoringRef(stopPointId);
    if (!ref) return [];
    try {
      const { status, body } = await prim('/stop-monitoring', { MonitoringRef: ref });
      return status === 200 ? N.siriDepartures(body) : [];
    } catch {
      return [];
    }
  }

  const routes = {
    'GET /api/config': () => ({
      body: { live: Boolean(relay), share: Boolean(relay), budget: relay ? { used: usage.day === new Date(now()).toISOString().slice(0, 10) ? usage.upstream : 0, max: budget } : null },
    }),

    'GET /api/places': async (req, url) => {
      const q = (url.searchParams.get('q') ?? '').trim();
      if (q.length < 2) return { body: { places: [] } };
      if (q.length > 100) throw new HTTPError(400, 'invalid_query', 'Recherche trop longue');
      checkBudget();
      const { status, body } = await prim('/v2/navitia/places', { q, count: 12, from: parseNear(url.searchParams.get('near')) });
      const places = status === 200 ? (body?.places ?? []).map(N.place).filter((p) => p.id) : [];
      return { body: { places }, cache: 'private, max-age=300' };
    },

    'GET /api/journeys': async (req, url) => {
      const from = N.navitiaPlace(url.searchParams.get('from'));
      const to = N.navitiaPlace(url.searchParams.get('to'));
      if (!from || !to) throw new HTTPError(400, 'invalid_place', 'Départ ou arrivée manquant');
      const at = url.searchParams.get('at');
      let datetime;
      if (at) {
        const ms = Date.parse(at);
        if (!Number.isFinite(ms) || Math.abs(ms - now()) > 60 * 86_400_000) throw new HTTPError(400, 'invalid_date', 'Date invalide');
        datetime = navitiaDate(ms);
      }
      const represents = url.searchParams.get('mode') === 'arrival' ? 'arrival' : 'departure';
      checkBudget();
      const params = {
        from, to, data_freshness: 'realtime', datetime_represents: represents, datetime,
        wheelchair: url.searchParams.get('wheelchair') === '1' ? 'true' : undefined,
      };
      const { status, body } = await prim('/v2/navitia/journeys', { ...params, count: 6 });
      const error = body?.error;
      if (error) {
        if (['no_solution', 'date_out_of_bounds', 'no_origin', 'no_destination', 'no_origin_nor_destination', 'unknown_object'].includes(error.id)) {
          return { body: { journeys: [], error: 'no_solution' } };
        }
        throw new HTTPError(502, 'upstream', error.message ?? 'PRIM a renvoyé une erreur.');
      }
      if (status !== 200) throw new HTTPError(502, 'upstream', 'PRIM a renvoyé une erreur.');
      let journeys = N.journeys(body);
      // Plus de solutions : la même recherche sans la ligne principale de la meilleure (d'autres lignes, d'autres
      // arrêts), tant que le budget PRIM du site le permet.
      const room = Math.max(0, budget - usage.upstream);
      const avoid = N.linesToAvoid(journeys).slice(0, Math.min(2, room));
      if (avoid.length) {
        const more = await Promise.all(avoid.map((line) => prim('/v2/navitia/journeys', { ...params, count: 4, 'forbidden_uris[]': line })
          .then((r) => (r.status === 200 && !r.body?.error ? N.journeys(r.body) : []))
          .catch(() => [])));
        journeys = N.mergeJourneys([journeys, ...more]);
      }
      return { body: { journeys, error: journeys.length ? null : 'no_solution' } };
    },

    // Prochains passages d'une ligne à un arrêt (avec la voie des RER et trains), ou de tout un arrêt.
    'GET /api/departures': async (req, url) => {
      const stop = url.searchParams.get('stop') ?? '';
      const line = url.searchParams.get('line');
      const n = count(url.searchParams.get('count'), 6, 20);
      checkBudget();
      if (line) {
        if (!STOP_POINT.test(stop) || !LINE.test(line)) throw new HTTPError(400, 'invalid_stop', 'Arrêt ou ligne invalide');
        const { status, body } = await prim(`/v2/navitia/stop_points/${stop}/lines/${line}/departures`, { count: n, data_freshness: 'realtime' });
        let departures = status === 200 ? (body?.departures ?? []).map(N.departure).filter(Boolean) : [];
        if (departures.some((d) => d.line.mode === 'rer' || d.line.mode === 'train')) {
          departures = N.enrichPlatforms(departures, await platformHints(stop));
        }
        return { body: { departures } };
      }
      // Tout un arrêt (le tableau des départs d'une station) : le relais ne l'accepte que pour une zone d'arrêt.
      if (!STOP_AREA.test(stop)) throw new HTTPError(400, 'invalid_stop', 'Arrêt invalide');
      const { status, body } = await prim(`/v2/navitia/stop_areas/${stop}/departures`, { count: Math.max(n, 20), data_freshness: 'realtime' });
      const departures = status === 200 ? (body?.departures ?? []).map(N.departure).filter(Boolean) : [];
      return { body: { departures } };
    },

    // Prochaines arrivées d'une ligne à un arrêt : le retard de notre rame pendant le trajet.
    'GET /api/arrivals': async (req, url) => {
      const stop = url.searchParams.get('stop') ?? '';
      const line = url.searchParams.get('line') ?? '';
      if (!STOP_POINT.test(stop) || !LINE.test(line)) throw new HTTPError(400, 'invalid_stop', 'Arrêt ou ligne invalide');
      checkBudget();
      const { status, body } = await prim(`/v2/navitia/stop_points/${stop}/lines/${line}/arrivals`, {
        count: count(url.searchParams.get('count'), 6, 20), data_freshness: 'realtime',
      });
      return { body: { arrivals: status === 200 ? (body?.arrivals ?? []).map(N.arrival).filter(Boolean) : [] } };
    },

    'GET /api/traffic': async () => {
      checkBudget();
      const query = { depth: 0, count: 50 };
      const fetchMode = async (mode, fallback) => {
        const { status, body } = await prim(`/v2/navitia/physical_modes/physical_mode:${mode}/lines`, query);
        return status === 200 ? N.statuses(body, fallback) : [];
      };
      const [metro, rer] = await Promise.all([fetchMode('Metro', 'metro'), fetchMode('RapidTransit', 'rer')]);
      // Trams et Transilien en plus : une erreur sur ces deux-là ne vide pas la page.
      const [tram, train] = await Promise.all([
        fetchMode('Tramway', 'tram').catch(() => []),
        fetchMode('LocalTrain', 'train').catch(() => []),
      ]);
      return { body: { lines: N.sortStatuses([...metro, ...rer, ...tram, ...train]), updatedAt: new Date(now()).toISOString() }, cache: 'private, max-age=60' };
    },

    // Partage de trajet : la page publique /s/… du relais, créée ici (le jeton d'app reste sur le serveur).
    // Les mises à jour vont ensuite directement à /share/{id}, avec la clé d'édition reçue.
    'POST /api/share': async (req, url, address) => {
      if (!relay) throw new HTTPError(503, 'demo', 'Le partage en direct n\'est pas disponible en démo.');
      if (!shareLimiter.allow(address)) throw new HTTPError(429, 'rate_limited', 'Trop de partages en peu de temps.');
      const snapshot = await readJSON(req);
      const origin = `${url.protocol}//${req.headers.host ?? 'localhost'}`;
      const headers = { 'content-type': 'application/json' };
      if (appToken) headers['x-ligne-token'] = appToken;
      const response = await relay.handle(new Request(`${origin}/share`, { method: 'POST', headers, body: JSON.stringify(snapshot) }));
      const body = await response.json().catch(() => null);
      if (response.status !== 201) throw new HTTPError(response.status === 400 ? 400 : 502, 'share_failed', body?.message ?? 'Partage impossible pour le moment.');
      return { status: 201, body };
    },
  };

  async function handleApi(req, url, address, { proto = 'http' } = {}) {
    const route = routes[`${req.method} ${url.pathname}`];
    if (!route) {
      const known = Object.keys(routes).some((key) => key.endsWith(` ${url.pathname}`));
      throw known ? new HTTPError(405, 'method_not_allowed', 'Méthode non permise') : new HTTPError(404, 'not_found', 'Introuvable');
    }
    guard(req, address);
    const result = await route(req, new URL(url.pathname + url.search, `${proto}://${req.headers.host ?? 'localhost'}`), address);
    return { status: result.status ?? 200, body: result.body, headers: { 'cache-control': result.cache ?? 'no-store' } };
  }

  // --- Fichiers de l'app web ---------------------------------------------------------------------

  // Fichiers gardés en mémoire, relus s'ils changent sur le disque (nouvelle construction du site).
  const files = new Map();

  function load(relative) {
    const full = join(publicDir, relative);
    if (!full.startsWith(publicDir + sep)) return null;
    let stat;
    try {
      stat = statSync(full);
    } catch {
      return null;
    }
    if (!stat.isFile()) return null;
    const cached = files.get(relative);
    if (cached && cached.mtimeMs === stat.mtimeMs && cached.size === stat.size) return cached;
    const body = readFileSync(full);
    const entry = {
      body,
      type: TYPES[extname(full).toLowerCase()] ?? 'application/octet-stream',
      etag: `"${createHash('sha1').update(body).digest('base64url').slice(0, 20)}"`,
      mtimeMs: stat.mtimeMs,
      size: stat.size,
    };
    if (files.size > 2000) files.clear();
    files.set(relative, entry);
    return entry;
  }

  function headersFor(relative, { type, etag }) {
    const headers = { 'content-type': type, 'x-content-type-options': 'nosniff', etag };
    if (relative.startsWith('assets/')) headers['cache-control'] = 'public, max-age=31536000, immutable';
    else if (relative === 'index.html' || relative === 'sw.js' || relative.endsWith('.webmanifest')) headers['cache-control'] = 'no-cache';
    else headers['cache-control'] = 'public, max-age=3600';
    if (type.startsWith('text/html')) {
      headers['content-security-policy'] = CONTENT_SECURITY_POLICY;
      headers['permissions-policy'] = 'geolocation=(self), screen-wake-lock=(self), camera=(), microphone=()';
      headers['x-frame-options'] = 'DENY';
    }
    return headers;
  }

  const hasSite = () => Boolean(load('index.html'));

  /** Un fichier de l'app web, ou sa page d'accueil pour les adresses de l'app (/trajet, /arret/…). */
  function serveStatic(req, url) {
    if (req.method !== 'GET' && req.method !== 'HEAD') return null;
    let path;
    try {
      path = decodeURIComponent(url.pathname);
    } catch {
      return null;
    }
    if (path.includes('\0') || path.split('/').some((s) => s === '..')) return null;
    const relative = path.replace(/^\/+/, '') || 'index.html';
    const reply = (name, file) => ({
      status: req.headers['if-none-match'] === file.etag ? 304 : 200, headers: headersFor(name, file), body: file.body,
    });
    const file = load(relative);
    if (file) return reply(relative, file);
    // Adresse d'un écran de l'app : l'app web s'ouvre et affiche le bon écran.
    if (APP_PAGES.test(url.pathname)) {
      const index = load('index.html');
      if (index) return reply('index.html', index);
    }
    return null;
  }

  return { handleApi, serveStatic, hasSite, usage, publicDir, exists: () => existsSync(join(publicDir, 'index.html')) };
}
