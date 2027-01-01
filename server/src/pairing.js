// Jumelage d'un appareil Android avec un compte ouvert sur l'iPhone. Aucun secret dans une URL.
import { randomBytes, randomInt } from 'node:crypto';
import { HTTPError, RateLimiter } from './http.js';

export const ANDROID_DEVICE = 'Android (jumelage)';
const LIFETIME = 180_000;
const digits = n => String(randomInt(10 ** n)).padStart(n, '0');
const unavailable = () => new HTTPError(410, 'pair_expired', 'Jumelage expiré ou indisponible. Recommencez sur Android.');

export function pairingRoutes({ store, authenticate, readJSON, clientAddress, hashToken, publicUser, now, sessionLifetime }) {
  // Une seule instance de l'API. Un redémarrage invalide les demandes, sans déconnecter les appareils déjà liés.
  const pending = new Map();
  const starts = new RateLimiter({ max: 10, windowMs: LIFETIME, now });
  const matches = new RateLimiter({ max: 6, windowMs: LIFETIME, now });
  const checks = new RateLimiter({ max: 120, windowMs: 60_000, now });
  function check(limiter, key) {
    if (!limiter.allow(key)) throw new HTTPError(429, 'rate_limited', 'Patientez avant de réessayer.');
  }
  function clean() {
    for (const [key, request] of pending) if (request.end <= now()) pending.delete(key);
  }
  function primary(req) {
    const auth = authenticate(req);
    if (store.session(auth.tokenHash).device === ANDROID_DEVICE) {
      throw new HTTPError(403, 'primary_only', 'Confirmez cette opération sur l’iPhone.');
    }
    return auth;
  }
  function byCode(code) {
    clean();
    const item = typeof code === 'string' && /^\d{8}$/.test(code) && pending.get(code);
    if (!item) throw unavailable();
    return item;
  }
  return {
    'POST /v1/pair/start': req => {
      check(starts, clientAddress(req));
      clean();
      if (pending.size >= 1000) throw new HTTPError(429, 'rate_limited', 'Réessayez plus tard.');
      let code;
      do { code = digits(8); } while (pending.has(code));
      const key = randomBytes(32).toString('base64url');
      const checkCode = digits(6);
      pending.set(code, { digest: hashToken(key), checkCode, end: now() + LIFETIME });
      return { status: 201, body: { key, code, checkCode, expiresIn: LIFETIME / 1000 } };
    },
    'POST /v1/pair/match': async req => {
      const { code } = await readJSON(req);
      const { user, tokenHash } = primary(req);
      check(matches, 'user:' + user.id);
      check(matches, 'ip:' + clientAddress(req));
      const item = byCode(code);
      if (item.approved || (item.parent && item.parent !== tokenHash)) throw unavailable();
      item.userId = user.id;
      item.parent = tokenHash;
      return { status: 200, body: { checkCode: item.checkCode } };
    },
    'POST /v1/pair/confirm': async req => {
      const { code, checkCode, allow } = await readJSON(req);
      const { tokenHash } = primary(req);
      const item = byCode(code);
      if (item.approved || item.parent !== tokenHash || checkCode !== item.checkCode) throw unavailable();
      if (allow === true) item.approved = true;
      else pending.delete(code);
      return { status: 204 };
    },
    'POST /v1/pair/claim': async req => {
      check(checks, clientAddress(req));
      const { code, key } = await readJSON(req);
      const item = byCode(code);
      if (typeof key !== 'string' || key.length !== 43 || hashToken(key) !== item.digest) throw unavailable();
      if (!item.approved) return { status: 202, body: { pending: true } };
      pending.delete(code);
      const parent = store.session(item.parent);
      const user = store.user(item.userId);
      if (!user || parent?.userId !== user.id || parent.expiresAt <= now()) throw unavailable();
      const token = randomBytes(32).toString('base64url');
      const expiresAt = now() + sessionLifetime;
      store.createSession({ tokenHash: hashToken(token), userId: user.id, device: ANDROID_DEVICE, expiresAt }, now());
      return { status: 200, body: { token, user: publicUser(user), expiresAt: new Date(expiresAt).toISOString() } };
    },
    'DELETE /v1/pair': req => {
      const { user } = primary(req);
      for (const [key, value] of pending) if (value.userId === user.id) pending.delete(key);
      store.sql('DELETE FROM sessions WHERE user_id = ? AND device = ?').run(user.id, ANDROID_DEVICE);
      return { status: 204 };
    },
  };
}
