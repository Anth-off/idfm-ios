// Le relais PRIM (même code que le Worker Cloudflare de proxy/) servi par ce serveur : l'app n'embarque
// plus la clé PRIM, et un cache commun à tous les voyageurs économise le quota (lieux, état des lignes,
// prochains passages). Le partage de trajet est gardé dans SQLite au lieu de Workers KV.
import { handle as relayHandle } from './relay/index.js';

export function isRelayPath(pathname) {
  return pathname.startsWith('/v2/navitia/') || pathname === '/stop-monitoring'
    || pathname === '/share' || pathname.startsWith('/share/') || pathname.startsWith('/s/');
}

/** Cache des réponses (API Cache du Worker), en mémoire, avec la durée donnée par `cache-control`. */
export class MemoryCache {
  constructor({ maxEntries = 5000, now = () => Date.now() } = {}) {
    this.maxEntries = maxEntries;
    this.now = now;
    this.entries = new Map();
  }

  async match(request) {
    const entry = this.entries.get(request.url);
    if (!entry) return undefined;
    if (entry.expires <= this.now()) {
      this.entries.delete(request.url);
      return undefined;
    }
    // Le plus récemment servi passe en fin de liste (les plus anciens partent en premier).
    this.entries.delete(request.url);
    this.entries.set(request.url, entry);
    return new Response(entry.body, { status: entry.status, headers: entry.headers });
  }

  async put(request, response) {
    const maxAge = /max-age=(\d+)/.exec(response.headers.get('cache-control') ?? '');
    if (!maxAge || Number(maxAge[1]) <= 0) return;
    const body = Buffer.from(await response.arrayBuffer());
    this.entries.set(request.url, {
      body, status: response.status, headers: [...response.headers], expires: this.now() + Number(maxAge[1]) * 1000,
    });
    while (this.entries.size > this.maxEntries) this.entries.delete(this.entries.keys().next().value);
  }
}

/** L'interface Workers KV, sur la base SQLite (avec expiration). */
export class SqliteKV {
  constructor(store, now = () => Date.now()) {
    this.store = store;
    this.now = now;
  }

  async get(key) {
    return this.store.kvGet(key, this.now());
  }

  async put(key, value, { expirationTtl } = {}) {
    this.store.kvPut(key, String(value), expirationTtl ? this.now() + expirationTtl * 1000 : null);
  }

  async delete(key) {
    this.store.kvDelete(key);
  }
}

export function createRelay({ store, primKey, appToken = null, fetch = globalThis.fetch, now = () => Date.now() }) {
  const cache = new MemoryCache({ now });
  const env = { PRIM_API_KEY: primKey, APP_TOKEN: appToken || undefined, SHARES: new SqliteKV(store, now) };
  // Compteur des requêtes réellement envoyées à PRIM (le quota se compte par jour).
  const usage = { day: '', upstream: 0, served: 0 };
  const counted = async (url, init) => {
    usage.upstream += 1;
    return fetch(url, init);
  };
  return {
    cache,
    usage,
    handle: async (request) => {
      const day = new Date(now()).toISOString().slice(0, 10);
      if (usage.day !== day) Object.assign(usage, { day, upstream: 0, served: 0 });
      usage.served += 1;
      return relayHandle(request, env, null, { fetch: counted, cache });
    },
  };
}

/** Requête Node → Request du web (avec l'adresse publique, pour les liens de partage). */
export async function toWebRequest(req, origin, maxBody = 128 * 1024) {
  const headers = new Headers();
  for (const [name, value] of Object.entries(req.headers)) {
    if (typeof value === 'string') headers.set(name, value);
    else if (Array.isArray(value)) headers.set(name, value.join(', '));
  }
  let body;
  if (req.method !== 'GET' && req.method !== 'HEAD') {
    const chunks = [];
    let size = 0;
    for await (const chunk of req) {
      size += chunk.length;
      if (size > maxBody) break;
      chunks.push(chunk);
    }
    body = Buffer.concat(chunks);
  }
  return new Request(new URL(req.url ?? '/', origin), { method: req.method, headers, body });
}

export async function sendWebResponse(res, response) {
  const headers = {};
  response.headers.forEach((value, name) => { headers[name] = value; });
  res.writeHead(response.status, headers);
  res.end(response.body ? Buffer.from(await response.arrayBuffer()) : undefined);
}
