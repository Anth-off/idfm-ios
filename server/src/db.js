// Base SQLite (module node:sqlite, sans dépendance) : comptes, sessions et éléments synchronisés.
import { DatabaseSync } from 'node:sqlite';
import { randomUUID } from 'node:crypto';

const SCHEMA_VERSION = 1;

/** Les sortes d'éléments que l'app synchronise. */
export const KINDS = ['place', 'favorite', 'trip', 'validation', 'setting'];

/** Nombre maximal d'éléments par sorte et par compte. */
export const QUOTAS = { place: 200, favorite: 500, trip: 20000, validation: 20000, setting: 200 };

export function openStore(path = ':memory:') {
  const db = new DatabaseSync(path);
  db.exec('PRAGMA foreign_keys = ON; PRAGMA busy_timeout = 5000;');
  if (path !== ':memory:') db.exec('PRAGMA journal_mode = WAL; PRAGMA synchronous = NORMAL;');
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
    return userFromRow(this.db.prepare('SELECT * FROM users WHERE apple_sub = ?').get(sub));
  }

  user(id) {
    return userFromRow(this.db.prepare('SELECT * FROM users WHERE id = ?').get(id));
  }

  createUser({ appleSub, appleClientId = null, email = null, name = null }, now) {
    const id = randomUUID();
    this.db.prepare(`INSERT INTO users (id, apple_sub, apple_client_id, email, name, created_at, updated_at)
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
    this.db.prepare(`UPDATE users SET ${sets.join(', ')} WHERE id = ?`).run(...values);
    return this.user(id);
  }

  deleteUser(id) {
    this.db.prepare('DELETE FROM users WHERE id = ?').run(id);
  }

  // Sessions (seule l'empreinte du jeton est gardée)

  createSession({ tokenHash, userId, device = null, expiresAt }, now) {
    this.db.prepare(`INSERT INTO sessions (token_hash, user_id, device, created_at, last_used_at, expires_at)
                     VALUES (?, ?, ?, ?, ?, ?)`)
      .run(tokenHash, userId, device, now, now, expiresAt);
  }

  session(tokenHash) {
    const row = this.db.prepare('SELECT * FROM sessions WHERE token_hash = ?').get(tokenHash);
    if (!row) return null;
    return { tokenHash: row.token_hash, userId: row.user_id, device: row.device, createdAt: row.created_at,
             lastUsedAt: row.last_used_at, expiresAt: row.expires_at };
  }

  touchSession(tokenHash, now, expiresAt) {
    this.db.prepare('UPDATE sessions SET last_used_at = ?, expires_at = ? WHERE token_hash = ?').run(now, expiresAt, tokenHash);
  }

  deleteSession(tokenHash) {
    this.db.prepare('DELETE FROM sessions WHERE token_hash = ?').run(tokenHash);
  }

  deleteExpiredSessions(now) {
    return Number(this.db.prepare('DELETE FROM sessions WHERE expires_at < ?').run(now).changes);
  }

  // Éléments synchronisés : le plus récent gagne (horodatage de l'appareil qui l'a modifié).

  count(userId, kind) {
    return Number(this.db.prepare('SELECT COUNT(*) AS n FROM items WHERE user_id = ? AND kind = ? AND deleted = 0').get(userId, kind).n);
  }

  /** Applique des éléments ; renvoie le nombre retenu (les plus anciens que ceux du serveur sont ignorés). */
  applyItems(userId, items) {
    return this.transaction(() => {
      const existing = this.db.prepare('SELECT updated_at, deleted FROM items WHERE user_id = ? AND kind = ? AND id = ?');
      const upsert = this.db.prepare(`INSERT INTO items (user_id, kind, id, updated_at, deleted, data, seq)
                                      VALUES (?, ?, ?, ?, ?, ?, ?)
                                      ON CONFLICT(user_id, kind, id) DO UPDATE SET
                                        updated_at = excluded.updated_at, deleted = excluded.deleted,
                                        data = excluded.data, seq = excluded.seq`);
      let seq = Number(this.db.prepare('SELECT COALESCE(MAX(seq), 0) AS s FROM items WHERE user_id = ?').get(userId).s);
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
    return this.db.prepare('SELECT * FROM items WHERE user_id = ? AND seq > ? ORDER BY seq LIMIT ?')
      .all(userId, since, limit).map(itemFromRow);
  }

  /** Les éléments présents (non supprimés) d'une sorte. */
  items(userId, kind) {
    return this.db.prepare('SELECT * FROM items WHERE user_id = ? AND kind = ? AND deleted = 0 ORDER BY seq')
      .all(userId, kind).map(itemFromRow);
  }

  /** Sauvegarde cohérente de la base (même pendant qu'elle sert). */
  backup(path) {
    this.db.prepare('VACUUM INTO ?').run(path);
  }
}
