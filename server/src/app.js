// L'API HTTP : comptes (Se connecter avec Apple), profil, synchronisation et habitudes.
import { createHash, randomBytes } from 'node:crypto';
import { AuthError } from './apple.js';
import { KINDS } from './db.js';
import { computeHabits } from './habits.js';
import { privacyPage } from './privacy.js';

const DAY = 86400_000;

export class HTTPError extends Error {
  constructor(status, code, message) {
    super(message);
    this.status = status;
    this.code = code;
  }
}

/** Limite simple par adresse : `max` requêtes par fenêtre de `windowMs`. */
export class RateLimiter {
  constructor({ max, windowMs, now = () => Date.now() }) {
    this.max = max;
    this.windowMs = windowMs;
    this.now = now;
    this.hits = new Map();
  }

  allow(key) {
    const now = this.now();
    let entry = this.hits.get(key);
    if (!entry || entry.resetAt <= now) {
      entry = { count: 0, resetAt: now + this.windowMs };
      this.hits.set(key, entry);
    }
    entry.count += 1;
    if (this.hits.size > 10_000) {
      for (const [k, v] of this.hits) if (v.resetAt <= now) this.hits.delete(k);
    }
    return entry.count <= this.max;
  }
}

export function hashToken(token) {
  return createHash('sha256').update(token).digest('hex');
}

function publicUser(user) {
  return { id: user.id, name: user.name, email: user.email, createdAt: new Date(user.createdAt).toISOString() };
}

function cleanString(value, max) {
  if (typeof value !== 'string') return null;
  const trimmed = value.trim().slice(0, max);
  return trimmed.length ? trimmed : null;
}

/**
 * @param {object} deps
 * @param {import('./db.js').Store} deps.store
 * @param {import('./apple.js').AppleAuth} deps.apple
 */
export function createApp({ store, apple, config = {}, now = () => Date.now(), log = () => {} }) {
  const sessionDays = config.sessionDays ?? 180;
  const trustProxy = Boolean(config.trustProxy);
  const maxBody = config.maxBodyBytes ?? 4 * 1024 * 1024;
  const authLimiter = new RateLimiter({ max: config.authRateLimit ?? 20, windowMs: 10 * 60_000, now });
  const globalLimiter = new RateLimiter({ max: config.rateLimit ?? 600, windowMs: 60_000, now });

  function clientAddress(req) {
    if (trustProxy) {
      const forwarded = req.headers['x-forwarded-for'];
      if (typeof forwarded === 'string' && forwarded.length) return forwarded.split(',')[0].trim();
    }
    return req.socket?.remoteAddress ?? 'inconnue';
  }

  async function readJSON(req) {
    const chunks = [];
    let size = 0;
    for await (const chunk of req) {
      size += chunk.length;
      if (size > maxBody) throw new HTTPError(413, 'too_large', 'Requête trop volumineuse');
      chunks.push(chunk);
    }
    if (size === 0) return {};
    try {
      const body = JSON.parse(Buffer.concat(chunks).toString('utf8'));
      if (body === null || typeof body !== 'object' || Array.isArray(body)) throw new Error('objet attendu');
      return body;
    } catch {
      throw new HTTPError(400, 'invalid_json', 'JSON invalide');
    }
  }

  function authenticate(req) {
    const header = req.headers.authorization ?? '';
    const match = /^Bearer\s+([A-Za-z0-9_-]{20,200})$/.exec(header);
    if (!match) throw new HTTPError(401, 'unauthorized', 'Connexion requise');
    const tokenHash = hashToken(match[1]);
    const session = store.session(tokenHash);
    const time = now();
    if (!session || session.expiresAt < time) throw new HTTPError(401, 'unauthorized', 'Session expirée, reconnectez-vous');
    const user = store.user(session.userId);
    if (!user) throw new HTTPError(401, 'unauthorized', 'Compte introuvable');
    // Session glissante : prolongée à l'usage, au plus une fois par jour.
    if (time - session.lastUsedAt > DAY) store.touchSession(tokenHash, time, time + sessionDays * DAY);
    return { user, tokenHash };
  }

  function validateItems(items) {
    if (!Array.isArray(items)) throw new HTTPError(400, 'invalid_items', '« items » doit être une liste');
    if (items.length > 2000) throw new HTTPError(413, 'too_many_items', 'Pas plus de 2 000 éléments par envoi');
    const latest = now() + DAY;
    return items.map((item, index) => {
      const where = `élément ${index + 1}`;
      if (!item || typeof item !== 'object') throw new HTTPError(400, 'invalid_item', `${where} : objet attendu`);
      if (!KINDS.includes(item.kind)) throw new HTTPError(400, 'invalid_item', `${where} : sorte inconnue`);
      if (typeof item.id !== 'string' || item.id.length === 0 || item.id.length > 200) {
        throw new HTTPError(400, 'invalid_item', `${where} : identifiant invalide`);
      }
      if (!Number.isInteger(item.updatedAt) || item.updatedAt < 0 || item.updatedAt > latest) {
        throw new HTTPError(400, 'invalid_item', `${where} : date de modification invalide`);
      }
      const deleted = item.deleted === true;
      if (!deleted) {
        if (typeof item.data !== 'string' || item.data.length > 32_768) {
          throw new HTTPError(400, 'invalid_item', `${where} : contenu manquant ou trop long`);
        }
        try {
          JSON.parse(item.data);
        } catch {
          throw new HTTPError(400, 'invalid_item', `${where} : contenu JSON invalide`);
        }
      }
      return { kind: item.kind, id: item.id, updatedAt: item.updatedAt, deleted, data: deleted ? null : item.data };
    });
  }

  function syncResponse(userId, since) {
    const limit = 5000;
    const items = store.itemsSince(userId, since, limit);
    const cursor = items.length ? items[items.length - 1].seq : since;
    return {
      items: items.map(({ seq, ...item }) => item),
      cursor,
      more: items.length === limit,
    };
  }

  function parseSince(value) {
    const since = Number(value ?? 0);
    if (!Number.isInteger(since) || since < 0) throw new HTTPError(400, 'invalid_cursor', 'Curseur invalide');
    return since;
  }

  const routes = {
    'GET /health': () => ({ status: 200, body: { ok: true } }),

    'GET /': () => ({ status: 200, body: { name: 'Mon Réseau IDF', developer: 'N0thyTV', privacy: '/confidentialite' } }),

    'GET /confidentialite': () => ({
      status: 200,
      html: privacyPage({ contactEmail: config.contactEmail }),
    }),

    'POST /v1/auth/apple': async (req) => {
      if (!authLimiter.allow(clientAddress(req))) throw new HTTPError(429, 'rate_limited', 'Trop de tentatives, réessayez dans quelques minutes');
      const body = await readJSON(req);
      let claims;
      try {
        claims = await apple.verifyIdentityToken(body.identityToken, body.nonce ?? undefined);
      } catch (error) {
        if (error instanceof AuthError) {
          throw new HTTPError(error.code === 'apple_unavailable' ? 503 : 401, error.code, error.message);
        }
        throw error;
      }
      const time = now();
      const givenName = cleanString(body.name?.givenName, 80);
      const familyName = cleanString(body.name?.familyName, 80);
      const name = [givenName, familyName].filter(Boolean).join(' ') || null;
      const email = cleanString(claims.email, 320);
      let user = store.userByAppleSub(claims.sub);
      let created = false;
      if (!user) {
        // Apple ne donne le nom qu'à la toute première connexion : on le garde.
        user = store.createUser({ appleSub: claims.sub, appleClientId: claims.clientId, email, name }, time);
        created = true;
      } else {
        user = store.updateUser(user.id, {
          email: email ?? undefined,
          name: user.name ? undefined : (name ?? undefined),
          appleClientId: claims.clientId,
        }, time);
      }
      if (body.authorizationCode && apple.canRevoke) {
        const refreshToken = await apple.exchangeCode(body.authorizationCode, claims.clientId);
        if (refreshToken) user = store.updateUser(user.id, { appleRefreshToken: refreshToken }, time);
      }
      const token = randomBytes(32).toString('base64url');
      const expiresAt = time + sessionDays * DAY;
      store.createSession({ tokenHash: hashToken(token), userId: user.id, device: cleanString(body.device, 120), expiresAt }, time);
      log(`connexion ${created ? '(nouveau compte) ' : ''}${user.id}`);
      return { status: created ? 201 : 200, body: { token, expiresAt: new Date(expiresAt).toISOString(), user: publicUser(user), created } };
    },

    'POST /v1/auth/logout': (req) => {
      const { tokenHash } = authenticate(req);
      store.deleteSession(tokenHash);
      return { status: 204 };
    },

    'GET /v1/me': (req) => {
      const { user } = authenticate(req);
      const counts = Object.fromEntries(KINDS.map((kind) => [kind, store.count(user.id, kind)]));
      return { status: 200, body: { user: publicUser(user), counts } };
    },

    'PATCH /v1/me': async (req) => {
      const { user } = authenticate(req);
      const body = await readJSON(req);
      const fields = {};
      if (body.name !== undefined) fields.name = cleanString(body.name, 160);
      const updated = store.updateUser(user.id, fields, now());
      return { status: 200, body: { user: publicUser(updated) } };
    },

    'DELETE /v1/me': async (req) => {
      const { user } = authenticate(req);
      // Apple demande de révoquer l'accès de l'app quand le compte est supprimé.
      let revoked = false;
      if (user.appleRefreshToken && user.appleClientId) revoked = await apple.revoke(user.appleRefreshToken, user.appleClientId);
      store.deleteUser(user.id);
      log(`compte supprimé ${user.id}${revoked ? ' (accès Apple révoqué)' : ''}`);
      return { status: 200, body: { deleted: true, appleRevoked: revoked } };
    },

    'GET /v1/me/export': (req) => {
      const { user } = authenticate(req);
      const data = {};
      for (const kind of KINDS) {
        data[kind] = store.items(user.id, kind).map((item) => ({ id: item.id, updatedAt: new Date(item.updatedAt).toISOString(), data: JSON.parse(item.data) }));
      }
      return { status: 200, body: { exportedAt: new Date(now()).toISOString(), user: publicUser(user), data } };
    },

    'GET /v1/sync': (req, url) => {
      const { user } = authenticate(req);
      return { status: 200, body: syncResponse(user.id, parseSince(url.searchParams.get('since'))) };
    },

    'POST /v1/sync': async (req) => {
      const { user } = authenticate(req);
      const body = await readJSON(req);
      const since = parseSince(body.since);
      const items = validateItems(body.items ?? []);
      let applied;
      try {
        applied = store.applyItems(user.id, items);
      } catch (error) {
        if (error.code === 'quota') throw new HTTPError(422, 'quota', error.message);
        throw error;
      }
      return { status: 200, body: { applied, ...syncResponse(user.id, since) } };
    },

    'GET /v1/habits': (req) => {
      const { user } = authenticate(req);
      return { status: 200, body: computeHabits(store.items(user.id, 'trip'), store.items(user.id, 'validation'), { now: now() }) };
    },
  };

  return async function handle(req, res) {
    const started = now();
    const url = new URL(req.url ?? '/', 'http://localhost');
    let status = 500;
    try {
      if (!globalLimiter.allow(clientAddress(req))) throw new HTTPError(429, 'rate_limited', 'Trop de requêtes');
      const route = routes[`${req.method} ${url.pathname}`];
      if (!route) {
        const known = Object.keys(routes).some((key) => key.endsWith(` ${url.pathname}`));
        throw known ? new HTTPError(405, 'method_not_allowed', 'Méthode non permise') : new HTTPError(404, 'not_found', 'Introuvable');
      }
      const result = await route(req, url);
      status = result.status;
      if (result.html) {
        res.writeHead(status, { 'content-type': 'text/html; charset=utf-8', 'cache-control': 'public, max-age=3600' });
        res.end(result.html);
      } else if (result.body === undefined) {
        res.writeHead(status);
        res.end();
      } else {
        res.writeHead(status, { 'content-type': 'application/json; charset=utf-8', 'cache-control': 'no-store' });
        res.end(JSON.stringify(result.body));
      }
    } catch (error) {
      const known = error instanceof HTTPError;
      status = known ? error.status : 500;
      if (!known) log(`erreur ${req.method} ${url.pathname} : ${error.stack ?? error}`);
      if (!res.headersSent) {
        res.writeHead(status, { 'content-type': 'application/json; charset=utf-8', 'cache-control': 'no-store' });
        res.end(JSON.stringify({ error: { code: known ? error.code : 'server_error', message: known ? error.message : 'Erreur du serveur' } }));
      }
    } finally {
      log(`${req.method} ${url.pathname} ${status} ${now() - started} ms`);
    }
  };
}
