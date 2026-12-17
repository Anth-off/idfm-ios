// Base SQLite (module node:sqlite, sans dépendance) : comptes, sessions et éléments synchronisés.
import { DatabaseSync } from 'node:sqlite';
import { randomUUID } from 'node:crypto';

const SCHEMA_VERSION = 6;

/** Les sortes d'éléments que l'app synchronise. */
export const KINDS = ['place', 'favorite', 'trip', 'validation', 'setting'];

/** Nombre maximal d'éléments par sorte et par compte. */
export const QUOTAS = { place: 200, favorite: 500, trip: 20000, validation: 20000, setting: 200 };

export function openStore(path = ':memory:') {
  const db = new DatabaseSync(path);
  db.exec('PRAGMA foreign_keys = ON; PRAGMA busy_timeout = 5000; PRAGMA temp_store = MEMORY; PRAGMA cache_size = -16000;');
  if (path !== ':memory:') db.exec('PRAGMA journal_mode = WAL; PRAGMA synchronous = NORMAL; PRAGMA mmap_size = 134217728;');
  migrate(db);
  return new Store(db);
}

function migrate(db) {
  db.exec(`CREATE TABLE IF NOT EXISTS meta (key TEXT PRIMARY KEY, value TEXT NOT NULL)`);
  const row = db.prepare(`SELECT value FROM meta WHERE key = 'schema'`).get();
  const version = row ? Number(row.value) : 0;
  if (version < 1) {
    db.exec(`
      CREATE TABLE IF NOT EXISTS users (
        id TEXT PRIMARY KEY,
        apple_sub TEXT NOT NULL UNIQUE,
        apple_client_id TEXT,
        apple_refresh_token TEXT,
        email TEXT,
        name TEXT,
        created_at INTEGER NOT NULL,
        updated_at INTEGER NOT NULL
      );
      CREATE TABLE IF NOT EXISTS sessions (
        token_hash TEXT PRIMARY KEY,
        user_id TEXT NOT NULL REFERENCES users(id) ON DELETE CASCADE,
        device TEXT,
        created_at INTEGER NOT NULL,
        last_used_at INTEGER NOT NULL,
        expires_at INTEGER NOT NULL
      );
      CREATE INDEX IF NOT EXISTS sessions_user ON sessions(user_id);
      CREATE TABLE IF NOT EXISTS items (
        user_id TEXT NOT NULL REFERENCES users(id) ON DELETE CASCADE,
        kind TEXT NOT NULL,
        id TEXT NOT NULL,
        updated_at INTEGER NOT NULL,
        deleted INTEGER NOT NULL DEFAULT 0,
        data TEXT,
        seq INTEGER NOT NULL,
        PRIMARY KEY (user_id, kind, id)
      );
      CREATE INDEX IF NOT EXISTS items_seq ON items(user_id, seq);
    `);
  }
  if (version < 2) {
    db.exec(`
      -- Signalements des voyageurs (retard, train supprimé, trafic interrompu), regroupés par ligne et sens.
      CREATE TABLE IF NOT EXISTS reports (
        id TEXT PRIMARY KEY,
        user_id TEXT NOT NULL REFERENCES users(id) ON DELETE CASCADE,
        group_key TEXT NOT NULL,
        line_key TEXT NOT NULL,
        line TEXT NOT NULL,
        direction TEXT,
        stop TEXT,
        kind TEXT NOT NULL,
        minutes INTEGER,
        created_at INTEGER NOT NULL
      );
      CREATE INDEX IF NOT EXISTS reports_time ON reports(created_at);
      CREATE INDEX IF NOT EXISTS reports_group ON reports(group_key, created_at);
      CREATE TABLE IF NOT EXISTS report_votes (
        group_key TEXT NOT NULL,
        user_id TEXT NOT NULL REFERENCES users(id) ON DELETE CASCADE,
        vote INTEGER NOT NULL,
        created_at INTEGER NOT NULL,
        PRIMARY KEY (group_key, user_id)
      );
      -- iPhone qui reçoivent les notifications.
      CREATE TABLE IF NOT EXISTS devices (
        token TEXT PRIMARY KEY,
        user_id TEXT NOT NULL REFERENCES users(id) ON DELETE CASCADE,
        environment TEXT NOT NULL,
        created_at INTEGER NOT NULL,
        updated_at INTEGER NOT NULL
      );
      CREATE INDEX IF NOT EXISTS devices_user ON devices(user_id);
      -- Ponctualité mesurée : par ligne, arrêt, type de jour (0 semaine, 1 samedi, 2 dimanche) et heure, le nombre de
      -- passages, la somme des retards (s) et les retards de 5 min ou plus. Chaque nuit, tout pèse 3 % de moins.
      CREATE TABLE IF NOT EXISTS punctuality (
        line TEXT NOT NULL,
        stop TEXT NOT NULL,
        daytype INTEGER NOT NULL,
        hour INTEGER NOT NULL,
        n REAL NOT NULL,
        sum REAL NOT NULL,
        late REAL NOT NULL,
        PRIMARY KEY (line, stop, daytype, hour)
      );
      -- Alertes envoyées (une seule fois chacune).
      CREATE TABLE IF NOT EXISTS alerts (
        id TEXT PRIMARY KEY,
        user_id TEXT NOT NULL REFERENCES users(id) ON DELETE CASCADE,
        key TEXT NOT NULL,
        kind TEXT NOT NULL,
        title TEXT NOT NULL,
        body TEXT NOT NULL,
        created_at INTEGER NOT NULL,
        delivered_at INTEGER,
        UNIQUE (user_id, key)
      );
      CREATE INDEX IF NOT EXISTS alerts_user ON alerts(user_id, created_at);
      -- « Où monter dans la rame » : l'avis des voyageurs, par ligne, station, sens et but (sortie, correspondance).
      CREATE TABLE IF NOT EXISTS boarding_tips (
        line_key TEXT NOT NULL,
        stop_key TEXT NOT NULL,
        direction_key TEXT NOT NULL,
        purpose TEXT NOT NULL,
        position TEXT NOT NULL,
        user_id TEXT NOT NULL REFERENCES users(id) ON DELETE CASCADE,
        created_at INTEGER NOT NULL,
        PRIMARY KEY (line_key, stop_key, direction_key, purpose, user_id)
      );
    `);
  }
  if (version < 3) {
    db.exec(`
      -- Stockage clé-valeur avec expiration (trajets partagés du relais).
      CREATE TABLE IF NOT EXISTS kv (
        key TEXT PRIMARY KEY,
        value TEXT NOT NULL,
        expires_at INTEGER
      );
      CREATE INDEX IF NOT EXISTS kv_expiry ON kv(expires_at);
    `);
  }
  if (version < 4) {
    db.exec(`
      -- Statistiques d'utilisation anonymes : un numéro tiré au hasard à l'installation de l'app (jamais relié à un
      -- compte), le jour (heure de Paris), la sorte (installation, session, écran, action), sa durée pour une session.
      -- Ni position, ni recherche, ni adresse IP. Effacées au bout de 13 mois.
      CREATE TABLE IF NOT EXISTS stats_events (
        install TEXT NOT NULL,
        at INTEGER NOT NULL,
        day TEXT NOT NULL,
        kind TEXT NOT NULL,
        name TEXT,
        duration INTEGER,
        version TEXT,
        lang TEXT,
        channel TEXT NOT NULL
      );
      CREATE INDEX IF NOT EXISTS stats_day ON stats_events(channel, day, kind);
      CREATE INDEX IF NOT EXISTS stats_install ON stats_events(install);
      CREATE INDEX IF NOT EXISTS stats_at ON stats_events(at);
    `);
  }
  if (version < 5) {
    // La ponctualité mesurée a été ajoutée à la version 2 après coup (30 novembre) : une base déjà en version 2 ou plus
    // ne l'avait jamais créée (« no such table: punctuality » : le retard habituel n'était jamais enregistré).
    db.exec(`
      CREATE TABLE IF NOT EXISTS punctuality (
        line TEXT NOT NULL,
        stop TEXT NOT NULL,
        daytype INTEGER NOT NULL,
        hour INTEGER NOT NULL,
        n REAL NOT NULL,
        sum REAL NOT NULL,
        late REAL NOT NULL,
        PRIMARY KEY (line, stop, daytype, hour)
      );
    `);
  }
  if (version < 6) {
    // L'identifiant à partager ne permet ni de se connecter ni de réclamer un abonnement.
    db.exec(`
      CREATE TABLE IF NOT EXISTS pass_codes (
        user_id TEXT PRIMARY KEY REFERENCES users(id) ON DELETE CASCADE,
        code TEXT UNIQUE NOT NULL
      );
      CREATE TABLE IF NOT EXISTS pass_owner (
        slot INTEGER PRIMARY KEY CHECK (slot = 1),
        user_id TEXT UNIQUE NOT NULL REFERENCES users(id) ON DELETE CASCADE
      );
      CREATE TABLE IF NOT EXISTS pass_gifts (
        user_id TEXT PRIMARY KEY REFERENCES users(id) ON DELETE CASCADE,
        granted_at INTEGER NOT NULL,
        expires_at INTEGER CHECK (expires_at IS NULL OR expires_at > granted_at)
      );
    `);
  }
  db.prepare(`INSERT INTO meta (key, value) VALUES ('schema', ?) ON CONFLICT(key) DO UPDATE SET value = excluded.value`)
    .run(String(SCHEMA_VERSION));
}

function userFromRow(row) {
  if (!row) return null;
  return {
    id: row.id,
    appleSub: row.apple_sub,
    appleClientId: row.apple_client_id,
    appleRefreshToken: row.apple_refresh_token,
    email: row.email,
    name: row.name,
    createdAt: row.created_at,
    updatedAt: row.updated_at,
  };
}

function itemFromRow(row) {
  return { kind: row.kind, id: row.id, updatedAt: row.updated_at, deleted: row.deleted === 1, data: row.data ?? null, seq: row.seq };
}

export class Store {
  constructor(db) {
    this.db = db;
    this.statements = new Map();
  }

  /** Requête préparée une fois puis réutilisée (beaucoup plus rapide sous la charge). */
  sql(text) {
    let statement = this.statements.get(text);
    if (!statement) {
      statement = this.db.prepare(text);
      this.statements.set(text, statement);
    }
    return statement;
  }

  /** Entretien périodique : statistiques de l'optimiseur SQLite. */
  optimize() {
    this.db.exec('PRAGMA optimize');
  }

  close() {
    this.db.close();
  }

  transaction(fn) {
    this.db.exec('BEGIN IMMEDIATE');
    try {
      const result = fn();
      this.db.exec('COMMIT');
      return result;
    } catch (error) {
      this.db.exec('ROLLBACK');
      throw error;
    }
  }

  // Comptes

  userByAppleSub(sub) {
    return userFromRow(this.sql('SELECT * FROM users WHERE apple_sub = ?').get(sub));
  }

  user(id) {
    return userFromRow(this.sql('SELECT * FROM users WHERE id = ?').get(id));
  }

  createUser({ appleSub, appleClientId = null, email = null, name = null }, now) {
    const id = randomUUID();
    this.sql(`INSERT INTO users (id, apple_sub, apple_client_id, email, name, created_at, updated_at)
                     VALUES (?, ?, ?, ?, ?, ?, ?)`)
      .run(id, appleSub, appleClientId, email, name, now, now);
    return this.user(id);
  }

  updateUser(id, fields, now) {
    const columns = { email: 'email', name: 'name', appleClientId: 'apple_client_id', appleRefreshToken: 'apple_refresh_token' };
    const sets = [];
    const values = [];
    for (const [key, column] of Object.entries(columns)) {
      if (fields[key] !== undefined) {
        sets.push(`${column} = ?`);
        values.push(fields[key]);
      }
    }
    if (sets.length === 0) return this.user(id);
    sets.push('updated_at = ?');
    values.push(now, id);
    this.sql(`UPDATE users SET ${sets.join(', ')} WHERE id = ?`).run(...values);
    return this.user(id);
  }

  deleteUser(id) {
    this.sql('DELETE FROM users WHERE id = ?').run(id);
  }

  // Sessions (seule l'empreinte du jeton est gardée)

  createSession({ tokenHash, userId, device = null, expiresAt }, now) {
    this.sql(`INSERT INTO sessions (token_hash, user_id, device, created_at, last_used_at, expires_at)
                     VALUES (?, ?, ?, ?, ?, ?)`)
      .run(tokenHash, userId, device, now, now, expiresAt);
  }

  session(tokenHash) {
    const row = this.sql('SELECT * FROM sessions WHERE token_hash = ?').get(tokenHash);
    if (!row) return null;
    return { tokenHash: row.token_hash, userId: row.user_id, device: row.device, createdAt: row.created_at,
             lastUsedAt: row.last_used_at, expiresAt: row.expires_at };
  }

  touchSession(tokenHash, now, expiresAt) {
    this.sql('UPDATE sessions SET last_used_at = ?, expires_at = ? WHERE token_hash = ?').run(now, expiresAt, tokenHash);
  }

  deleteSession(tokenHash) {
    this.sql('DELETE FROM sessions WHERE token_hash = ?').run(tokenHash);
  }

  deleteExpiredSessions(now) {
    return Number(this.sql('DELETE FROM sessions WHERE expires_at < ?').run(now).changes);
  }

  // Éléments synchronisés : le plus récent gagne (horodatage de l'appareil qui l'a modifié).

  count(userId, kind) {
    return Number(this.sql('SELECT COUNT(*) AS n FROM items WHERE user_id = ? AND kind = ? AND deleted = 0').get(userId, kind).n);
  }

  /** Applique des éléments ; renvoie le nombre retenu (les plus anciens que ceux du serveur sont ignorés). */
  applyItems(userId, items) {
    return this.transaction(() => {
      const existing = this.sql('SELECT updated_at, deleted FROM items WHERE user_id = ? AND kind = ? AND id = ?');
      const upsert = this.sql(`INSERT INTO items (user_id, kind, id, updated_at, deleted, data, seq)
                                      VALUES (?, ?, ?, ?, ?, ?, ?)
                                      ON CONFLICT(user_id, kind, id) DO UPDATE SET
                                        updated_at = excluded.updated_at, deleted = excluded.deleted,
                                        data = excluded.data, seq = excluded.seq`);
      let seq = Number(this.sql('SELECT COALESCE(MAX(seq), 0) AS s FROM items WHERE user_id = ?').get(userId).s);
      const counts = {};
      let applied = 0;
      for (const item of items) {
        const current = existing.get(userId, item.kind, item.id);
        if (current && current.updated_at >= item.updatedAt) continue;
        if (!item.deleted && (!current || current.deleted === 1)) {
          counts[item.kind] ??= this.count(userId, item.kind);
          if (counts[item.kind] >= QUOTAS[item.kind]) {
            const error = new Error(`Trop d'éléments « ${item.kind} » pour ce compte`);
            error.code = 'quota';
            throw error;
          }
          counts[item.kind] += 1;
        }
        seq += 1;
        upsert.run(userId, item.kind, item.id, item.updatedAt, item.deleted ? 1 : 0, item.deleted ? null : item.data, seq);
        applied += 1;
      }
      return applied;
    });
  }

  /** Les éléments modifiés après `since` (numéro de version), dans l'ordre. */
  itemsSince(userId, since, limit = 5000) {
    return this.sql('SELECT * FROM items WHERE user_id = ? AND seq > ? ORDER BY seq LIMIT ?')
      .all(userId, since, limit).map(itemFromRow);
  }

  /** Les éléments présents (non supprimés) d'une sorte. */
  items(userId, kind) {
    return this.sql('SELECT * FROM items WHERE user_id = ? AND kind = ? AND deleted = 0 ORDER BY seq')
      .all(userId, kind).map(itemFromRow);
  }

  /** Les comptes qui ont des trajets et se sont servis de l'app depuis `activeSince` : ceux à prévenir. */
  usersWithTrips(activeSince = 0) {
    return this.sql(`SELECT DISTINCT i.user_id AS id FROM items i
                     WHERE i.kind = 'trip' AND i.deleted = 0
                       AND EXISTS (SELECT 1 FROM sessions s WHERE s.user_id = i.user_id AND s.last_used_at >= ?)`)
      .all(activeSince).map((row) => row.id);
  }

  /** Version des trajets d'un compte (change à chaque ajout ou suppression) : pour garder ses habitudes en cache. */
  tripsVersion(userId) {
    return Number(this.sql(`SELECT COALESCE(MAX(seq), 0) AS v FROM items WHERE user_id = ? AND kind IN ('trip', 'validation')`).get(userId).v);
  }

  /** Un réglage synchronisé (élément « setting »), décodé ; `fallback` s'il est absent. */
  setting(userId, id, fallback) {
    const row = this.sql(`SELECT data FROM items WHERE user_id = ? AND kind = 'setting' AND id = ? AND deleted = 0`).get(userId, id);
    if (!row) return fallback;
    try {
      return JSON.parse(row.data);
    } catch {
      return fallback;
    }
  }

  // Signalements

  addReport(report) {
    this.sql(`INSERT INTO reports (id, user_id, group_key, line_key, line, direction, stop, kind, minutes, created_at)
                     VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?)`)
      .run(randomUUID(), report.userId, report.groupKey, report.lineKey, report.line, report.direction, report.stop,
           report.kind, report.minutes, report.createdAt);
  }

  /** Le dernier signalement d'un voyageur dans un groupe, depuis `since`. */
  lastReport(userId, groupKey, since) {
    return this.sql('SELECT * FROM reports WHERE user_id = ? AND group_key = ? AND created_at >= ? ORDER BY created_at DESC LIMIT 1')
      .get(userId, groupKey, since) ?? null;
  }

  countReportsSince(userId, since) {
    return Number(this.sql('SELECT COUNT(*) AS n FROM reports WHERE user_id = ? AND created_at >= ?').get(userId, since).n);
  }

  updateReport(id, fields) {
    this.sql('UPDATE reports SET minutes = ?, stop = COALESCE(?, stop), created_at = ? WHERE id = ?')
      .run(fields.minutes, fields.stop, fields.createdAt, id);
  }

  reportsSince(since) {
    return this.sql('SELECT * FROM reports WHERE created_at >= ? ORDER BY created_at').all(since);
  }

  votesSince(since) {
    return this.sql('SELECT * FROM report_votes WHERE created_at >= ?').all(since);
  }

  vote(groupKey, userId, vote, now) {
    this.sql(`INSERT INTO report_votes (group_key, user_id, vote, created_at) VALUES (?, ?, ?, ?)
                     ON CONFLICT(group_key, user_id) DO UPDATE SET vote = excluded.vote, created_at = excluded.created_at`)
      .run(groupKey, userId, vote, now);
  }

  deleteReportsBefore(time) {
    this.sql('DELETE FROM reports WHERE created_at < ?').run(time);
    this.sql('DELETE FROM report_votes WHERE created_at < ?').run(time);
  }

  // Appareils (notifications)

  saveDevice(token, userId, environment, now) {
    this.sql(`INSERT INTO devices (token, user_id, environment, created_at, updated_at) VALUES (?, ?, ?, ?, ?)
                     ON CONFLICT(token) DO UPDATE SET user_id = excluded.user_id, environment = excluded.environment,
                       updated_at = excluded.updated_at`)
      .run(token, userId, environment, now, now);
  }

  deleteDevice(token, userId = null) {
    if (userId) this.sql('DELETE FROM devices WHERE token = ? AND user_id = ?').run(token, userId);
    else this.sql('DELETE FROM devices WHERE token = ?').run(token);
  }

  devices(userId) {
    return this.sql('SELECT token, environment FROM devices WHERE user_id = ?').all(userId);
  }

  // Alertes

  /** Enregistre une alerte si elle est nouvelle ; renvoie l'alerte, ou null si elle existait déjà. */
  addAlert(userId, alert, now) {
    const id = randomUUID();
    const result = this.sql(`INSERT OR IGNORE INTO alerts (id, user_id, key, kind, title, body, created_at)
                                    VALUES (?, ?, ?, ?, ?, ?, ?)`)
      .run(id, userId, alert.key, alert.kind, alert.title, alert.body, now);
    return Number(result.changes) === 1 ? { id, ...alert, createdAt: now } : null;
  }

  /** Ajoute des passages mesurés (relevé du fil de calcul de la carte). */
  addPunctuality(rows) {
    const statement = this.sql(`INSERT INTO punctuality (line, stop, daytype, hour, n, sum, late) VALUES (?, ?, ?, ?, ?, ?, ?)
      ON CONFLICT (line, stop, daytype, hour) DO UPDATE SET n = n + excluded.n, sum = sum + excluded.sum, late = late + excluded.late`);
    for (const row of rows) statement.run(row.line, row.stop, row.daytype, row.hour, row.n, row.sum, row.late);
  }

  /** La ponctualité de lignes à des arrêts, chacune pour son créneau : [{ key, line, stop, daytype, hour }]. */
  punctuality(entries) {
    const statement = this.sql('SELECT n, sum, late FROM punctuality WHERE line = ? AND stop = ? AND daytype = ? AND hour = ?');
    const result = {};
    for (const { key, line, stop, daytype, hour } of entries) {
      const row = statement.get(line, stop, daytype, hour);
      if (row) result[key] = { n: row.n, sum: row.sum, late: row.late };
    }
    return result;
  }

  /** Chaque nuit : l'ancien pèse un peu moins (les travaux finis, les horaires changés s'effacent en quelques semaines). */
  decayPunctuality(factor = 0.97) {
    this.sql('UPDATE punctuality SET n = n * ?, sum = sum * ?, late = late * ?').run(factor, factor, factor);
    this.sql('DELETE FROM punctuality WHERE n < 0.5').run();
  }

  alertExists(userId, key) {
    return Boolean(this.sql('SELECT 1 FROM alerts WHERE user_id = ? AND key = ?').get(userId, key));
  }

  markDelivered(userId, ids, now) {
    const statement = this.sql('UPDATE alerts SET delivered_at = COALESCE(delivered_at, ?) WHERE user_id = ? AND id = ?');
    for (const id of ids) statement.run(now, userId, id);
  }

  alertsSince(userId, since) {
    return this.sql('SELECT * FROM alerts WHERE user_id = ? AND created_at >= ? ORDER BY created_at DESC LIMIT 50')
      .all(userId, since)
      .map((row) => ({ id: row.id, kind: row.kind, title: row.title, body: row.body, createdAt: row.created_at, delivered: row.delivered_at !== null }));
  }

  deleteAlertsBefore(time) {
    this.sql('DELETE FROM alerts WHERE created_at < ?').run(time);
  }

  // Où monter dans la rame

  saveTip(tip, now) {
    this.sql(`INSERT INTO boarding_tips (line_key, stop_key, direction_key, purpose, position, user_id, created_at)
                     VALUES (?, ?, ?, ?, ?, ?, ?)
                     ON CONFLICT(line_key, stop_key, direction_key, purpose, user_id) DO UPDATE SET
                       position = excluded.position, created_at = excluded.created_at`)
      .run(tip.lineKey, tip.stopKey, tip.directionKey, tip.purpose, tip.position, tip.userId, now);
  }

  tips(lineKey, stopKey, directionKey) {
    return this.sql(`SELECT purpose, position, COUNT(*) AS n FROM boarding_tips
                            WHERE line_key = ? AND stop_key = ? AND direction_key = ? GROUP BY purpose, position`)
      .all(lineKey, stopKey, directionKey)
      .map((row) => ({ purpose: row.purpose, position: row.position, count: Number(row.n) }));
  }

  // Clé-valeur (trajets partagés)

  kvGet(key, now) {
    const row = this.sql('SELECT value, expires_at FROM kv WHERE key = ?').get(key);
    if (!row || (row.expires_at !== null && row.expires_at <= now)) return null;
    return row.value;
  }

  kvPut(key, value, expiresAt) {
    this.sql(`INSERT INTO kv (key, value, expires_at) VALUES (?, ?, ?)
              ON CONFLICT(key) DO UPDATE SET value = excluded.value, expires_at = excluded.expires_at`)
      .run(key, value, expiresAt);
  }

  kvDelete(key) {
    this.sql('DELETE FROM kv WHERE key = ?').run(key);
  }

  kvCleanup(now) {
    this.sql('DELETE FROM kv WHERE expires_at IS NOT NULL AND expires_at <= ?').run(now);
  }

  // Statistiques d'utilisation anonymes (voir usage.js)

  addStats({ install, channel, version, lang, events }) {
    const insert = this.sql(`INSERT INTO stats_events (install, at, day, kind, name, duration, version, lang, channel)
                             VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?)`);
    this.transaction(() => {
      for (const e of events) insert.run(install, e.at, e.day, e.kind, e.name, e.duration, version, lang, channel);
    });
    return events.length;
  }

  /** Refus des statistiques dans l'app : tout ce qui vient de cette installation est effacé. */
  deleteStats(install) {
    return Number(this.sql('DELETE FROM stats_events WHERE install = ?').run(install).changes);
  }

  purgeStats(before) {
    return Number(this.sql('DELETE FROM stats_events WHERE at < ?').run(before).changes);
  }

  /** Sauvegarde cohérente de la base (même pendant qu'elle sert). */
  backup(path) {
    this.sql('VACUUM INTO ?').run(path);
  }
}
