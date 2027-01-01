// L'API HTTP : comptes (Se connecter avec Apple), profil, synchronisation et habitudes.
import { createHash, randomBytes, timingSafeEqual } from 'node:crypto';
import { AuthError } from './apple.js';
import { HTTPError, RateLimiter } from './http.js';
import { KINDS as REPORT_KINDS, POSITIONS, activeGroups, cleanLine, groupKey, lineKey, normalized } from './community.js';
import { accountStats, cleanInstall, cleanStats, summarizeStats } from './usage.js';
import { KINDS } from './db.js';
import { computeHabits } from './habits.js';
import { cheminSansCle } from './pont.js';
import { privacyPage } from './privacy.js';
import { isRelayPath, sendWebResponse, toWebRequest } from './relay.js';
import { supportPage } from './support.js';
import { PART_MAX_BYTES, Recordings, partNumber, readBytes, recordingId } from './recordings.js';
import { MODES as VEHICLE_MODES } from './vehicles-service.js';
import { VOICES, VoiceError, voiceRequest } from './voix.js';
import { SECTIONS_MAX, SECTION_MAX_STOPS, encodeTrack, parisSlot } from './vehicles.js';
import { createWeb } from './web.js';
import { passRoutes } from './pass.js';
import { ANDROID_DEVICE, pairingRoutes } from './pairing.js';
import { androidRoutes } from './android-updates.js';
import { pipeline } from 'node:stream/promises';

const DAY = 86400_000;

export { HTTPError, RateLimiter };

export function hashToken(token) {
  return createHash('sha256').update(token).digest('hex');
}

function publicUser(user) {
  return { id: user.id, name: user.name, email: user.email, createdAt: new Date(user.createdAt).toISOString() };
}

/** Requêtes fréquentes, comptées à l'heure plutôt qu'écrites une à une dans le journal. */
// Les statistiques d'utilisation ne laissent aucune trace dans le journal (ni adresse, ni heure de requête).
const journalise = (chemin) => (chemin.startsWith('/pont/') ? cheminSansCle(chemin) : chemin);
const QUIET_PATHS = new Set(['/health', '/v1/vehicles', '/v1/probes', '/v1/observed', '/v1/crowding', '/v1/reliability', '/v1/stats', '/v1/weather', '/v1/tracks', '/v1/voice']);

/**
 * L'affluence signalée à bord : la ligne, l'arrêt de descente (« Q:22084 » ou « SP:45739 ») et l'heure d'arrivée qui
 * y est prévue (s), le niveau (1 places assises, 2 debout, 3 bondé). null si elle est illisible.
 */
export function cleanCrowding(body, nowMs) {
  const line = typeof body?.line === 'string' ? /C\d{5}/.exec(body.line)?.[0] ?? null : null;
  const stop = typeof body?.stop === 'string' && /^(Q|SP):\d{1,10}$/.test(body.stop) ? body.stop : null;
  const at = Number(body?.at);
  const level = Number(body?.level);
  if (!line || !stop || !Number.isFinite(at) || ![1, 2, 3].includes(level)) return null;
  if (at * 1000 < nowMs - 600_000 || at * 1000 > nowMs + 7_200_000) return null;
  const ride = typeof body.ride === 'string' && /^[A-Za-z0-9-]{8,64}$/.test(body.ride) ? body.ride : null;
  return { ride, line, stop, at, level, trip: cleanString(body.trip, 32) };
}

/**
 * Les sections d'un trajet dont l'app veut le tracé réel : la ligne (« C01727 ») et ses arrêts desservis, dans l'ordre
 * ([lat, lon], en Île-de-France, arrondis au mètre). null si la demande est illisible.
 */
export function cleanSections(body) {
  if (!Array.isArray(body?.sections) || !body.sections.length || body.sections.length > SECTIONS_MAX) return null;
  const sections = [];
  for (const section of body.sections) {
    const line = typeof section?.line === 'string' ? /^C\d{5}$/.exec(section.line)?.[0] ?? null : null;
    if (!line || !Array.isArray(section.stops) || section.stops.length < 2 || section.stops.length > SECTION_MAX_STOPS) return null;
    const stops = [];
    for (const stop of section.stops) {
      const lat = Number(Array.isArray(stop) ? stop[0] : NaN);
      const lon = Number(Array.isArray(stop) ? stop[1] : NaN);
      if (!(lat >= 47.9 && lat <= 49.5 && lon >= 1.2 && lon <= 3.8)) return null;
      stops.push([Math.round(lat * 1e5) / 1e5, Math.round(lon * 1e5) / 1e5]);
    }
    sections.push({ line, stops });
  }
  return sections;
}

function cleanString(value, max) {
  if (typeof value !== 'string') return null;
  const trimmed = value.trim().slice(0, max);
  return trimmed.length ? trimmed : null;
}

/**
 * Une position de voyageur à bord, réduite à ce qui sert : la ligne, le sens, le numéro du train et quelques
 * positions récentes en Île-de-France. null si elle est illisible.
 */
export function cleanProbe(body, nowMs) {
  const ride = typeof body?.ride === 'string' && /^[A-Za-z0-9-]{8,64}$/.test(body.ride) ? body.ride : null;
  const line = typeof body?.line === 'string' ? /C\d{5}/.exec(body.line)?.[0] ?? null : null;
  if (!ride || !line || !Array.isArray(body.points)) return null;
  const points = [];
  for (const point of body.points.slice(0, 20)) {
    const t = Number(point?.t);
    const lat = Number(point?.lat);
    const lon = Number(point?.lon);
    const acc = Number(point?.acc ?? 0);
    if (![t, lat, lon, acc].every(Number.isFinite)) continue;
    if (lat < 47.8 || lat > 49.6 || lon < 1 || lon > 4 || acc < 0 || acc > 200) continue;
    if (t * 1000 > nowMs + 60_000 || nowMs - t * 1000 > 300_000) continue;
    points.push({ t, lat, lon, acc });
  }
  if (!points.length) return null;
  return { ride, line, trip: cleanString(body.trip, 32), dest: cleanString(body.dest, 120), points };
}

/**
 * @param {object} deps
 * @param {import('./db.js').Store} deps.store
 * @param {import('./apple.js').AppleAuth} deps.apple
 */
export function createApp({ store, apple, engine = null, relay = null, web = null, vehicles = null, traffic = null, weather = null, follows = null, recordings = null, pont = null, voices = null, config = {}, now = () => Date.now(), log = () => {} }) {
  // Le site web (app web et son API) : servi à la même adresse que l'API des comptes et le relais.
  const site = web ?? createWeb({ relay, appToken: config.appToken ?? null, config, now, log });
  const sessionDays = config.sessionDays ?? 180;
  const trustProxy = Boolean(config.trustProxy);
  const maxBody = config.maxBodyBytes ?? 4 * 1024 * 1024;
  const authLimiter = new RateLimiter({ max: config.authRateLimit ?? 20, windowMs: 10 * 60_000, now });
  // Habitudes en cache par compte, recalculées seulement quand ses trajets changent (1 000 comptes au plus).
  const habitsCache = new Map();
  function habitsOf(userId) {
    const version = store.tripsVersion(userId);
    const cached = habitsCache.get(userId);
    if (cached && cached.version === version && now() - cached.at < 3_600_000) return cached.habits;
    const habits = computeHabits(store.items(userId, 'trip'), store.items(userId, 'validation'), { now: now() });
    habitsCache.delete(userId);
    habitsCache.set(userId, { version, at: now(), habits });
    if (habitsCache.size > 1000) habitsCache.delete(habitsCache.keys().next().value);
    return habits;
  }
  const globalLimiter = new RateLimiter({ max: config.rateLimit ?? 600, windowMs: 60_000, now });
  // Le relais PRIM sert toute l'app (recherches, passages, trafic) : une adresse partagée par beaucoup
  // d'abonnés mobiles (CGNAT) doit passer.
  const relayLimiter = new RateLimiter({ max: config.relayRateLimit ?? 3000, windowMs: 60_000, now });
  // Une app envoie la position de sa rame toutes les 20 s ; une adresse partagée (CGNAT) en porte beaucoup.
  const probeLimiter = new RateLimiter({ max: config.probeRateLimit ?? 300, windowMs: 60_000, now });
  const statsLimiter = new RateLimiter({ max: config.statsRateLimit ?? 120, windowMs: 60_000, now });
  const followLimiter = new RateLimiter({ max: config.followRateLimit ?? 60, windowMs: 60_000, now });
  // Une recherche demande ses tracés en une ou deux fois (et les garde) ; une demande au maximum occupe le fil de
  // calcul de la carte près d'une seconde : un abus ne doit pas figer les véhicules de tout le monde.
  const tracksLimiter = new RateLimiter({ max: config.tracksRateLimit ?? 30, windowMs: 60_000, now });
  // Enregistrements de trajets (version de test) : une tranche toutes les 5 minutes pendant le trajet, et celles en
  // attente envoyées d'un coup en retrouvant le réseau.
  const recordingLimiter = new RateLimiter({ max: config.recordingRateLimit ?? 120, windowMs: 60_000, now });
  // Voix naturelles : une vingtaine d'annonces préparées d'un coup au départ d'un trajet, puis une par minute environ ;
  // une adresse partagée (CGNAT) en porte beaucoup.
  const voiceLimiter = new RateLimiter({ max: config.voiceRateLimit ?? 240, windowMs: 60_000, now });
  const recordingStore = recordings ?? (config.recordingsDir ? new Recordings({ dir: config.recordingsDir, now }) : null);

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

  /** Le voyageur connecté s'il y en a un (sans exiger la connexion). */
  function viewer(req) {
    try {
      return authenticate(req).user;
    } catch {
      return null;
    }
  }

  function reportGroups(viewerId, lineKeys = null) {
    const since = now() - 2 * 3_600_000;
    return activeGroups(store.reportsSince(since), store.votesSince(since), { now: now(), viewerId, lineKeys })
      .map(({ lineKey: _key, ...group }) => group);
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
    ...pairingRoutes({ store, authenticate, readJSON, clientAddress, hashToken, publicUser, now, sessionLifetime: sessionDays * DAY }),
    ...passRoutes({ store, authenticate, readJSON, now }),
    ...androidRoutes({ store, config, authenticate, requireAppToken, now }),
    'GET /health': () => {
      store.sql('SELECT 1').get();
      return { status: 200, body: { ok: true } };
    },

    // Un navigateur reçoit le site web ; l'app et les outils, la carte d'identité du serveur.
    'GET /': (req, url) => {
      const file = /text\/html/.test(req.headers.accept ?? '') ? site.serveStatic(req, url) : null;
      if (file) return { status: 200, file };
      return { status: 200, body: { name: 'Mon Réseau IDF', developer: 'N0thyTV', site: site.hasSite(), privacy: '/confidentialite', support: '/support' } };
    },

    'GET /confidentialite': () => ({
      status: 200,
      html: privacyPage({ contactEmail: config.contactEmail }),
    }),

    'GET /support': () => ({
      status: 200,
      html: supportPage({ contactEmail: config.contactEmail }),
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
      // Seul le jumelage confirmé peut émettre une session de ce type.
      const device = cleanString(body.device, 120);
      store.createSession({ tokenHash: hashToken(token), userId: user.id, device: device === ANDROID_DEVICE ? null : device, expiresAt }, time);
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
      recordingStore?.removeAccount(user.id);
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

    // Signalements des voyageurs : lisibles par tous, écrits par les voyageurs connectés.
    'GET /v1/reports': (req, url) => {
      const lines = url.searchParams.get('lines');
      const keys = lines ? new Set(lines.split(',').map((key) => key.trim()).filter(Boolean).slice(0, 50)) : null;
      return { status: 200, body: { reports: reportGroups(viewer(req)?.id ?? null, keys) } };
    },

    'POST /v1/reports': async (req) => {
      const { user } = authenticate(req);
      const body = await readJSON(req);
      if (!REPORT_KINDS[body.kind]) throw new HTTPError(400, 'invalid_report', 'Nature du signalement inconnue');
      const line = cleanLine(body.line);
      if (!line.code) throw new HTTPError(400, 'invalid_report', 'Ligne manquante');
      const minutes = body.kind === 'delay' && Number.isInteger(body.minutes) && body.minutes > 0 && body.minutes <= 180 ? body.minutes : null;
      const direction = cleanString(body.direction, 120);
      const stop = cleanString(body.stop, 120);
      const key = lineKey(line);
      const group = groupKey(key, direction, body.kind);
      const time = now();
      const previous = store.lastReport(user.id, group, time - 10 * 60_000);
      if (previous) {
        // Le même voyageur précise son signalement plutôt que de le compter deux fois.
        store.updateReport(previous.id, { minutes: minutes ?? previous.minutes, stop, createdAt: time });
      } else {
        if (store.countReportsSince(user.id, time - 30 * 60_000) >= 6) {
          throw new HTTPError(429, 'rate_limited', 'Trop de signalements en peu de temps : réessayez plus tard');
        }
        store.addReport({ userId: user.id, groupKey: group, lineKey: key, line: JSON.stringify(line), direction, stop, kind: body.kind, minutes, createdAt: time });
      }
      const current = reportGroups(user.id).find((g) => g.key === group);
      if (current?.confirmed) engine?.kick();
      return { status: 201, body: { report: current ?? null } };
    },

    'POST /v1/reports/vote': async (req) => {
      const { user } = authenticate(req);
      const body = await readJSON(req);
      if (typeof body.key !== 'string' || body.key.length > 300) throw new HTTPError(400, 'invalid_vote', 'Signalement inconnu');
      if (body.vote !== 'confirm' && body.vote !== 'deny') throw new HTTPError(400, 'invalid_vote', 'Vote inconnu');
      const before = reportGroups(user.id).find((g) => g.key === body.key);
      if (!before) throw new HTTPError(404, 'not_found', 'Ce signalement est terminé');
      store.vote(body.key, user.id, body.vote === 'confirm' ? 1 : -1, now());
      const after = reportGroups(user.id).find((g) => g.key === body.key) ?? null;
      if (after?.confirmed && !before.confirmed) engine?.kick();
      return { status: 200, body: { report: after } };
    },

    // Info trafic de toutes les lignes, bus compris (PRIM « Info trafic », relue toutes les 2 minutes) : publique.
    'GET /v1/traffic': () => {
      if (!traffic?.pret) throw new HTTPError(503, 'traffic_unavailable', 'Info trafic indisponible pour le moment');
      return { status: 200, body: traffic.resume(), cache: 'public, max-age=60' };
    },

    'GET /v1/traffic/line': (req, url) => {
      const id = url.searchParams.get('id') ?? '';
      if (!/^line:[A-Za-z0-9:_.-]{1,80}$/.test(id)) throw new HTTPError(400, 'invalid_line', 'Ligne invalide');
      if (!traffic?.pret) throw new HTTPError(503, 'traffic_unavailable', 'Info trafic indisponible pour le moment');
      return { status: 200, body: traffic.ligne(id), cache: 'public, max-age=60' };
    },

    // Notifications : l'iPhone donne son jeton (ou le retire).
    'POST /v1/devices': async (req) => {
      const { user } = authenticate(req);
      const body = await readJSON(req);
      if (typeof body.token !== 'string' || !/^[0-9a-fA-F]{32,200}$/.test(body.token)) {
        throw new HTTPError(400, 'invalid_device', 'Jeton de notification invalide');
      }
      if (body.enabled === false) {
        store.deleteDevice(body.token.toLowerCase(), user.id);
      } else {
        store.saveDevice(body.token.toLowerCase(), user.id, body.environment === 'sandbox' ? 'sandbox' : 'production', now());
      }
      return { status: 204 };
    },

    'GET /v1/alerts': (req) => {
      const { user } = authenticate(req);
      return { status: 200, body: { alerts: store.alertsSince(user.id, now() - 86_400_000).map((a) => ({ ...a, createdAt: new Date(a.createdAt).toISOString() })) } };
    },

    'POST /v1/alerts/seen': async (req) => {
      const { user } = authenticate(req);
      const body = await readJSON(req);
      const ids = Array.isArray(body.ids) ? body.ids.filter((id) => typeof id === 'string').slice(0, 100) : [];
      store.markDelivered(user.id, ids, now());
      return { status: 204 };
    },

    // Où monter dans la rame : l'avis des voyageurs, par ligne, station et sens.
    'GET /v1/tips': (req, url) => {
      const line = url.searchParams.get('line') ?? '';
      const stop = url.searchParams.get('stop') ?? '';
      const direction = url.searchParams.get('direction') ?? '';
      if (!line || line.length > 120 || !stop) throw new HTTPError(400, 'invalid_tip', 'Ligne et station nécessaires');
      const counts = store.tips(line, normalized(stop), normalized(direction));
      const byPurpose = new Map();
      for (const { purpose, position, count } of counts) {
        const entry = byPurpose.get(purpose) ?? { purpose, positions: {}, total: 0 };
        entry.positions[position] = count;
        entry.total += count;
        byPurpose.set(purpose, entry);
      }
      const tips = [...byPurpose.values()].map((entry) => {
        const [best, bestCount] = Object.entries(entry.positions).sort((a, b) => b[1] - a[1])[0];
        return { purpose: entry.purpose, position: best, count: bestCount, total: entry.total };
      });
      return { status: 200, body: { tips } };
    },

    'POST /v1/tips': async (req) => {
      const { user } = authenticate(req);
      const body = await readJSON(req);
      const line = cleanLine(body.line);
      const stop = cleanString(body.stop, 120);
      const purpose = cleanString(body.purpose, 80);
      if (!line.code || !stop || !purpose || !POSITIONS.includes(body.position)) {
        throw new HTTPError(400, 'invalid_tip', 'Conseil incomplet');
      }
      store.saveTip({
        lineKey: lineKey(line), stopKey: normalized(stop), directionKey: normalized(body.direction),
        purpose: normalized(purpose), position: body.position, userId: user.id,
      }, now());
      return { status: 204 };
    },

    'GET /v1/habits': (req) => {
      const { user } = authenticate(req);
      return { status: 200, body: habitsOf(user.id) };
    },

    // Carte en temps réel : les véhicules d'une zone (bbox = ouest,sud,est,nord), avec leur trajectoire des
    // 3 prochaines minutes. Réservée à l'app (son jeton, comme le relais PRIM).
    'GET /v1/vehicles': (req, url) => {
      requireAppToken(req);
      if (!vehicles?.ready()) throw new HTTPError(503, 'not_ready', 'Carte en temps réel en préparation : réessayez dans une minute.', { 'retry-after': '60' });
      const bbox = (url.searchParams.get('bbox') ?? '').split(',').map(Number);
      if (bbox.length !== 4 || bbox.some((v) => !Number.isFinite(v)) || bbox[0] >= bbox[2] || bbox[1] >= bbox[3]
          || bbox[2] - bbox[0] > 1.5 || bbox[3] - bbox[1] > 1) {
        throw new HTTPError(400, 'bad_bbox', 'Zone invalide (ouest,sud,est,nord ; au plus 1,5° × 1°)');
      }
      const wanted = (url.searchParams.get('modes') ?? '').split(',').filter((m) => VEHICLE_MODES.has(m));
      // Paris entier compte 600 à 800 métros, RER, trains et trams en journée : jusqu'à 1 500 par réponse.
      const limit = Math.max(1, Math.min(1500, Number(url.searchParams.get('limit')) || 400));
      const horizon = Number(url.searchParams.get('horizon'));
      // Le véhicule dont la fiche est ouverte : renvoyé même hors de la zone (la carte le suit).
      const include = url.searchParams.get('include');
      const body = vehicles.query({
        bbox,
        modes: wanted.length ? new Set(wanted) : null,
        limit,
        horizon: Number.isFinite(horizon) && horizon > 0 ? Math.max(30, Math.min(600, horizon)) : null,
        nowSec: Math.round(now() / 1000),
        include: include && include.length <= 200 ? include : null,
      });
      vehicles.state.served = (vehicles.state.served ?? 0) + 1;
      // Le suivi sur l'écran verrouillé n'est possible qu'avec la clé des notifications Apple : sans elle, l'app cache
      // son bouton plutôt que d'annoncer un suivi qui ne démarrera pas.
      return { status: 200, body: { ...body, follow: Boolean(follows?.configured) } };
    },

    // Le tracé réel des sections d'un trajet (les voies de la ligne entre ses arrêts), quand le calculateur
    // d'itinéraires ne donne que des lignes droites d'une gare à l'autre (RER, trains). Pour chaque section, dans
    // l'ordre : `g` (trajectoire compacte, comme celle des véhicules), le nombre de paires d'arrêts et celles posées
    // sur les voies ; null quand aucune ne l'est.
    'POST /v1/tracks': async (req) => {
      requireAppToken(req);
      if (!tracksLimiter.allow(clientAddress(req))) throw new HTTPError(429, 'rate_limited', 'Trop de demandes de tracés');
      const sections = cleanSections(await readJSON(req));
      if (!sections) throw new HTTPError(400, 'invalid_sections', 'Sections illisibles');
      const results = await vehicles?.tracks?.(sections);
      if (!results) throw new HTTPError(503, 'not_ready', 'Tracés en préparation : réessayez dans une minute.', { 'retry-after': '60' });
      return {
        status: 200,
        body: { sections: results.map((r) => (r ? { g: encodeTrack(r.points), pairs: r.pairs, matched: r.matched } : null)) },
      };
    },

    // Enregistrements de trajets de la version de test (voir recordings.js) : une tranche compressée à la fois, sous le
    // compte connecté ; la même tranche renvoyée remplace la précédente.
    'POST /v1/recordings': async (req, url) => {
      requireAppToken(req);
      const { user } = authenticate(req);
      if (!recordingStore) throw new HTTPError(503, 'unavailable', 'Enregistrements indisponibles sur ce serveur');
      if (!recordingLimiter.allow(user.id)) throw new HTTPError(429, 'rate_limited', 'Trop d\'envois : réessayez dans une minute');
      const id = recordingId(url.searchParams.get('id'));
      const part = partNumber(url.searchParams.get('part'));
      if (!id || part === null) throw new HTTPError(400, 'invalid_recording', 'Enregistrement illisible');
      const data = await readBytes(req, PART_MAX_BYTES);
      return { status: 201, body: recordingStore.store(user.id, id, part, data) };
    },

    'GET /v1/recordings': (req) => {
      requireAppToken(req);
      const { user } = authenticate(req);
      return { status: 200, body: { recordings: recordingStore ? recordingStore.list(user.id) : [] } };
    },

    'DELETE /v1/recordings': (req, url) => {
      requireAppToken(req);
      const { user } = authenticate(req);
      const id = recordingId(url.searchParams.get('id'));
      if (!id) throw new HTTPError(400, 'invalid_recording', 'Enregistrement illisible');
      return { status: 200, body: { deleted: recordingStore ? recordingStore.remove(user.id, id) : false } };
    },

    // Voix naturelles des annonces (OpenAI, voir voix.js) : sont-elles disponibles, et lesquelles ? L'app les propose
    // seulement si oui.
    'GET /v1/voice': (req) => {
      requireAppToken(req);
      return { status: 200, body: { enabled: Boolean(voices?.configured) && !voices.exhausted, voices: Object.keys(VOICES) } };
    },

    // Le fichier audio (MP3) d'une annonce : { text, lang, style, voice }. 503 sans clé OpenAI, plafond du jour atteint
    // ou OpenAI injoignable : l'app dit alors l'annonce avec la voix de l'iPhone.
    'POST /v1/voice': async (req) => {
      requireAppToken(req);
      if (!voices?.configured) throw new HTTPError(503, 'voice_unavailable', 'Voix naturelles non configurées sur ce serveur.');
      if (!voiceLimiter.allow(clientAddress(req))) throw new HTTPError(429, 'rate_limited', 'Trop d\'annonces demandées');
      const request = voiceRequest(await readJSON(req));
      if (!request) throw new HTTPError(400, 'invalid_voice', 'Annonce illisible');
      try {
        const { audio } = await voices.speak(request);
        return {
          status: 200,
          file: { status: 200, headers: { 'content-type': 'audio/mpeg', 'content-length': String(audio.length), 'cache-control': 'private, max-age=31536000, immutable' }, body: audio },
        };
      } catch (error) {
        if (error instanceof VoiceError) throw new HTTPError(503, 'voice_unavailable', 'Voix naturelle indisponible pour le moment.', { 'retry-after': '300' });
        throw error;
      }
    },

    // Le temps qu'il fait à Paris (pluie, neige, brume), pour la carte en relief de l'app. Gardé 10 minutes.
    'GET /v1/weather': async (req) => {
      requireAppToken(req);
      if (!weather) throw new HTTPError(404, 'not_found', 'Météo indisponible sur ce serveur.');
      return { status: 200, body: await weather.current() };
    },

    // Position GPS d'un voyageur à bord, pendant un trajet guidé, s'il l'a accepté : sans compte ni identifiant de
    // l'appareil (un identifiant tiré au hasard pour chaque trajet), jamais écrite sur disque ni dans le journal.
    'POST /v1/probes': async (req) => {
      requireAppToken(req);
      if (!probeLimiter.allow(clientAddress(req))) throw new HTTPError(429, 'rate_limited', 'Trop de positions');
      const probe = cleanProbe(await readJSON(req), now());
      if (!probe) throw new HTTPError(400, 'invalid_probe', 'Position illisible');
      vehicles?.probe(probe);
      return { status: 202, body: { accepted: probe.points.length } };
    },

    // Affluence à bord (places assises, debout, bondé), donnée d'un toucher par un voyageur pendant un trajet guidé :
    // sans compte ni position, rattachée au véhicule qui passe à son arrêt de descente à l'heure dite.
    'POST /v1/crowding': async (req) => {
      requireAppToken(req);
      if (!probeLimiter.allow(clientAddress(req))) throw new HTTPError(429, 'rate_limited', 'Trop de signalements');
      const report = cleanCrowding(await readJSON(req), now());
      if (!report) throw new HTTPError(400, 'invalid_crowding', 'Affluence illisible');
      vehicles?.crowding(report);
      return { status: 202, body: { accepted: true } };
    },

    // Ponctualité mesurée : « d'habitude 4 min de retard à cette heure », d'après les passages relevés par la carte
    // (heures prévues et réelles), au moins 20 passages pour le créneau d'une heure.
    // Chaque clé : « ligne|arrêt@heure de passage (s) », par exemple « C01742|SP:45739@1796112000 ».
    'GET /v1/reliability': (req, url) => {
      requireAppToken(req);
      const entries = [];
      for (const key of (url.searchParams.get('keys') ?? '').split(',').slice(0, 30)) {
        const match = /^(C\d{5})\|((?:Q|SP):\d{1,10})@(\d{9,11})$/.exec(key);
        if (match) entries.push({ key, line: match[1], stop: match[2], ...parisSlot(Number(match[3]) * 1000) });
      }
      const results = {};
      for (const [key, row] of Object.entries(store.punctuality(entries))) {
        if (row.n < 20) continue;
        results[key] = { n: Math.round(row.n), delay: Math.round(row.sum / row.n), late: Math.round((row.late / row.n) * 100) / 100 };
      }
      return { status: 200, body: { results } };
    },

    // Les véhicules recalés par les voyageurs, pour corriger les horaires affichés dans l'app.
    'GET /v1/observed': (req, url) => {
      requireAppToken(req);
      const lines = new Set((url.searchParams.get('lines') ?? '').split(',').map((v) => v.trim()).filter((v) => /^C\d{5}$/.test(v)).slice(0, 30));
      const nowSec = Math.round(now() / 1000);
      const body = vehicles?.ready() ? vehicles.observed({ lines: lines.size ? lines : null, nowSec }) : { at: nowSec, vehicles: [] };
      return { status: 200, body };
    },

    // Statistiques d'utilisation anonymes de l'app (voir usage.js) : un lot d'événements d'une installation.
    'POST /v1/stats': async (req) => {
      requireAppToken(req);
      if (!statsLimiter.allow(clientAddress(req))) throw new HTTPError(429, 'rate_limited', 'Trop de statistiques');
      const batch = cleanStats(await readJSON(req), now());
      if (!batch) throw new HTTPError(400, 'invalid_stats', 'Statistiques illisibles');
      if (batch.events.length) store.addStats(batch);
      return { status: 204 };
    },

    // Refus des statistiques dans l'app : tout ce qui vient de cette installation est effacé.
    'DELETE /v1/stats': (req, url) => {
      requireAppToken(req);
      const install = cleanInstall(url.searchParams.get('install'));
      if (!install) throw new HTTPError(400, 'invalid_install', 'Installation inconnue');
      store.deleteStats(install);
      return { status: 204 };
    },

    // Le tableau de bord de la version TestFlight : des nombres seulement, avec la clé d'administration.
    'GET /v1/admin/stats': (req, url) => {
      requireAdmin(req);
      const channel = url.searchParams.get('channel') === 'testflight' ? 'testflight' : 'appstore';
      return { status: 200, body: { ...summarizeStats(store, { now: now(), channel }), accounts: accountStats(store, now()) } };
    },

    'GET /v1/vehicle': (req, url) => {
      requireAppToken(req);
      const detail = vehicles?.detail(url.searchParams.get('id') ?? '');
      if (!detail) throw new HTTPError(404, 'not_found', 'Véhicule introuvable (il a peut-être fini sa course).');
      return { status: 200, body: detail };
    },

    // Suivre un véhicule sur l'écran verrouillé : le jeton de la Live Activity de l'app et le véhicule. Le serveur
    // pousse ensuite son prochain arrêt et son retard jusqu'au terminus (3 heures au plus). Sans compte.
    'POST /v1/follow': async (req) => {
      requireAppToken(req);
      if (!follows?.configured) throw new HTTPError(503, 'unavailable', 'Suivi sur l\'écran verrouillé indisponible pour le moment.');
      if (!followLimiter.allow(clientAddress(req))) throw new HTTPError(429, 'rate_limited', 'Trop de demandes de suivi');
      const body = await readJSON(req);
      const token = followToken(body);
      if (typeof body.vehicle !== 'string' || !body.vehicle || body.vehicle.length > 200) {
        throw new HTTPError(400, 'invalid_vehicle', 'Véhicule invalide');
      }
      const followed = follows.add({ token, vehicle: body.vehicle, environment: body.environment });
      // Un code à part : l'app ne le confond pas avec la route absente d'un serveur pas encore à jour.
      if (!followed) throw new HTTPError(404, 'vehicle_gone', 'Véhicule introuvable (il a peut-être fini sa course).');
      return { status: 200, body: followed };
    },

    // Fin du suivi (Live Activity fermée sur l'iPhone, ou bouton de la fiche).
    'DELETE /v1/follow': async (req) => {
      requireAppToken(req);
      follows?.remove(followToken(await readJSON(req)));
      return { status: 204 };
    },
  };

  /** Le tableau de bord : la clé d'administration (seulement dans la version TestFlight). Sans clé configurée sur le
   * serveur, la route n'existe pas. */
  function requireAdmin(req) {
    const expected = config.adminToken;
    if (!expected) throw new HTTPError(404, 'not_found', 'Introuvable');
    const given = req.headers['x-ligne-admin'];
    const a = Buffer.from(typeof given === 'string' ? given : '');
    const b = Buffer.from(expected);
    if (a.length !== b.length || !timingSafeEqual(a, b)) throw new HTTPError(401, 'unauthorized', 'Clé d\'administration invalide.');
  }

  /** Le jeton d'une Live Activity (ActivityKit), en hexadécimal. */
  function followToken(body) {
    const token = typeof body?.token === 'string' ? body.token.toLowerCase() : '';
    if (!/^[0-9a-f]{32,512}$/.test(token)) throw new HTTPError(400, 'invalid_token', 'Jeton de Live Activity invalide');
    return token;
  }

  /** L'app s'identifie par son jeton (le même que pour le relais PRIM), quand le serveur en a un. */
  function requireAppToken(req) {
    const expected = config.appToken;
    if (!expected) return;
    const given = req.headers['x-ligne-token'];
    const a = Buffer.from(typeof given === 'string' ? given : '');
    const b = Buffer.from(expected);
    if (a.length !== b.length || !timingSafeEqual(a, b)) throw new HTTPError(401, 'unauthorized', 'Jeton d\'application manquant ou invalide.');
  }

  return async function handle(req, res) {
    const started = now();
    const url = new URL(req.url ?? '/', 'http://localhost');
    let status = 500;
    // Les fichiers du site (scripts, images) n'encombrent pas le journal.
    let quiet = false;
    try {
      if (relay && isRelayPath(url.pathname)) {
        if (!relayLimiter.allow(clientAddress(req))) throw new HTTPError(429, 'rate_limited', 'Trop de requêtes');
        const proto = trustProxy ? (req.headers['x-forwarded-proto'] ?? 'https') : 'http';
        const response = await relay.handle(await toWebRequest(req, `${proto}://${req.headers.host ?? 'localhost'}`));
        status = response.status;
        await sendWebResponse(res, response);
        return;
      }
      if (!globalLimiter.allow(clientAddress(req))) throw new HTTPError(429, 'rate_limited', 'Trop de requêtes');
      // Pont MCP entre Claude et l'agent IA de l'utilisateur (voir pont.js) : ses longues attentes (jusqu'à 25 s)
      // n'encombrent pas le journal, seules ses erreurs y vont, sans la clé de l'agent.
      if (pont && (url.pathname === '/pont' || url.pathname.startsWith('/pont/'))) {
        const proto = trustProxy ? (req.headers['x-forwarded-proto'] ?? 'https') : 'http';
        const response = await pont.fetch(await toWebRequest(req, `${proto}://${req.headers.host ?? 'localhost'}`));
        status = response.status;
        quiet = status < 400;
        await sendWebResponse(res, response);
        return;
      }
      if (url.pathname.startsWith('/api/')) {
        const proto = trustProxy ? (req.headers['x-forwarded-proto'] ?? 'https') : 'http';
        const result = await site.handleApi(req, url, clientAddress(req), { proto });
        status = result.status;
        res.writeHead(status, { 'content-type': 'application/json; charset=utf-8', ...result.headers });
        res.end(JSON.stringify(result.body));
        return;
      }
      const route = routes[`${req.method} ${url.pathname}`];
      if (!route) {
        const file = site.serveStatic(req, url);
        if (file) {
          status = file.status;
          quiet = true;
          res.writeHead(status, file.headers);
          res.end(status === 304 ? undefined : file.body);
          return;
        }
        const known = Object.keys(routes).some((key) => key.endsWith(` ${url.pathname}`));
        throw known ? new HTTPError(405, 'method_not_allowed', 'Méthode non permise') : new HTTPError(404, 'not_found', 'Introuvable');
      }
      const result = await route(req, url);
      status = result.status;
      if (result.stream) {
        res.writeHead(status, {
          'content-type': 'application/vnd.android.package-archive',
          'content-length': result.size,
          'cache-control': 'private, no-store',
          'x-content-type-options': 'nosniff',
        });
        await pipeline(result.stream, res);
      } else if (result.file) {
        status = result.file.status;
        res.writeHead(status, result.file.headers);
        res.end(status === 304 ? undefined : result.file.body);
      } else if (result.html) {
        res.writeHead(status, { 'content-type': 'text/html; charset=utf-8', 'cache-control': 'public, max-age=3600' });
        res.end(result.html);
      } else if (result.body === undefined) {
        res.writeHead(status);
        res.end();
      } else {
        res.writeHead(status, { 'content-type': 'application/json; charset=utf-8', 'cache-control': result.cache ?? 'no-store' });
        res.end(JSON.stringify(result.body));
      }
    } catch (error) {
      const known = error instanceof HTTPError;
      status = known ? error.status : 500;
      if (!known) log(`erreur ${req.method} ${journalise(url.pathname)} : ${error.stack ?? error}`);
      if (!res.headersSent) {
        res.writeHead(status, { 'content-type': 'application/json; charset=utf-8', 'cache-control': 'no-store', ...(known ? error.headers : {}) });
        res.end(JSON.stringify({ error: { code: known ? error.code : 'server_error', message: known ? error.message : 'Erreur du serveur' } }));
      }
    } finally {
      // Le contrôle de santé (toutes les 30 s), la carte et les positions des voyageurs (comptées à l'heure)
      // n'encombrent pas le journal.
      if (!quiet && !(QUIET_PATHS.has(url.pathname) && status < 300)) log(`${req.method} ${journalise(url.pathname)} ${status} ${now() - started} ms`);
    }
  };
}
