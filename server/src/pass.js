// Pass offerts par le propriétaire. Aucune opération Apple et aucune clé d'administration dans ces routes.
import { randomBytes } from 'node:crypto';
import { HTTPError, RateLimiter } from './http.js';

const DAY = 86_400_000;
const DURATIONS = new Set([0, 7, 30, 90, 365]);

function accountCode(store, id) {
  const found = store.sql('SELECT code FROM pass_codes WHERE user_id = ?').get(id);
  if (found) return found.code;
  const code = randomBytes(8).toString('hex').toUpperCase();
  store.sql('INSERT INTO pass_codes (user_id, code) VALUES (?, ?)').run(id, code);
  return code;
}

export function isPassOwner(store, id) {
  return !!store.sql('SELECT 1 FROM pass_owner WHERE slot = 1 AND user_id = ?').get(id);
}

export function passStatus(store, id, now) {
  const owner = isPassOwner(store, id);
  const grant = store.sql('SELECT expires_at FROM pass_gifts WHERE user_id = ? AND (expires_at IS NULL OR expires_at > ?)').get(id, now);
  const result = {
    code: accountCode(store, id), owner, active: owner || !!grant,
    expiresAt: !owner && grant?.expires_at ? grant.expires_at / 1000 : null,
  };
  if (owner) {
    // Le propriétaire voit seulement les codes auxquels il a accordé un Pass, pas l'annuaire des comptes.
    result.gifts = store.sql(`SELECT code, expires_at FROM pass_gifts JOIN pass_codes USING(user_id)
      WHERE expires_at IS NULL OR expires_at > ? ORDER BY granted_at DESC, code`).all(now)
      .map(row => ({ code: row.code, expiresAt: row.expires_at === null ? null : row.expires_at / 1000 }));
  }
  return result;
}

export function passRoutes({ store, authenticate, readJSON, now }) {
  const limiter = new RateLimiter({ max: 30, windowMs: 60_000, now });
  const denied = () => new HTTPError(403, 'owner_only', 'Accès réservé au propriétaire.');
  const change = revoke => async req => {
    const { user } = authenticate(req);
    if (!isPassOwner(store, user.id)) throw denied();
    if (!limiter.allow(user.id)) throw new HTTPError(429, 'rate_limited', 'Réessayez dans quelques instants.');
    const body = await readJSON(req);
    const code = typeof body?.code === 'string' ? body.code.replace(/[ -]/g, '').toUpperCase() : '';
    if (!/^[0-9A-F]{16}$/.test(code) || (!revoke && !DURATIONS.has(body.days))) {
      throw new HTTPError(400, 'invalid_pass', 'Code de compte ou durée incorrecte.');
    }
    return store.transaction(() => {
      const current = authenticate(req).user;
      if (current.id !== user.id || !isPassOwner(store, current.id)) throw denied();
      const recipient = store.sql('SELECT user_id FROM pass_codes WHERE code = ?').get(code);
      if (!recipient) throw new HTTPError(404, 'unknown_code', 'Code de compte introuvable.');
      if (recipient.user_id === user.id) throw new HTTPError(409, 'owner', 'Le propriétaire dispose déjà du Pass.');
      const time = now();
      if (revoke) {
        store.sql('DELETE FROM pass_gifts WHERE user_id = ?').run(recipient.user_id);
      } else {
        const expires = body.days === 0 ? null : time + body.days * DAY;
        store.sql(`INSERT INTO pass_gifts (user_id, granted_at, expires_at) VALUES (?, ?, ?)
          ON CONFLICT(user_id) DO UPDATE SET granted_at = excluded.granted_at, expires_at = excluded.expires_at`)
          .run(recipient.user_id, time, expires);
      }
      return { status: 200, body: passStatus(store, user.id, time) };
    });
  };
  return {
    'GET /v1/pass': req => ({ status: 200, body: passStatus(store, authenticate(req).user.id, now()) }),
    'POST /v1/pass/gift': change(false),
    'POST /v1/pass/revoke': change(true),
  };
}
