// Commande interne ponctuelle, jamais appelée au démarrage ni sur une requête HTTP.
// Seuls les noms des dossiers et la présence de tranches sont vérifiés. Aucun fichier de trajet n'est ouvert.
import { existsSync, readdirSync } from 'node:fs';
import { dirname, join, resolve } from 'node:path';
import { pathToFileURL } from 'node:url';
import { openStore } from './db.js';
import { recordingId } from './recordings.js';
import { passStatus } from './pass.js';

function directories(folder) {
  return readdirSync(folder, { withFileTypes: true })
    .filter(entry => entry.isDirectory() && recordingId(entry.name) === entry.name)
    .map(entry => entry.name);
}

export function assignOwner(store, root) {
  return store.transaction(() => {
    const owner = store.sql('SELECT user_id FROM pass_owner WHERE slot = 1').get();
    if (owner) {
      const current = passStatus(store, owner.user_id, Date.now());
      return current.active && current.owner ? 'already' : 'blocked';
    }
    if (store.sql("SELECT 1 FROM meta WHERE key = 'pass_owner_initialized'").get()) return 'blocked';
    const accounts = existsSync(root) ? directories(root).filter(id =>
      directories(join(root, id)).some(folder =>
        readdirSync(join(root, id, folder), { withFileTypes: true })
          .some(part => part.isFile() && /^\d{4}\.z$/.test(part.name)))) : [];
    if (!accounts.length) return 'none';
    if (accounts.length !== 1) return 'multiple';
    const [id] = accounts;
    if (!store.user(id)) return 'unknown';
    store.sql('INSERT INTO pass_owner (slot, user_id) VALUES (1, ?)').run(id);
    store.sql("INSERT INTO meta (key, value) VALUES ('pass_owner_initialized', '1')").run();
    const status = passStatus(store, id, Date.now());
    if (!status.owner || !status.active || status.expiresAt !== null) throw new Error('Droits non confirmés');
    return 'assigned';
  });
}

if (process.argv[1] && pathToFileURL(resolve(process.argv[1])).href === import.meta.url) {
  const database = process.env.DATABASE_PATH;
  if (!database || !existsSync(database) || process.argv[2] !== '--unique-recording-account') process.exit(1);
  const store = openStore(database);
  try {
    const result = assignOwner(store, join(dirname(database), 'enregistrements'));
    console.log('Droits du propriétaire', result);
    if (!['already', 'assigned'].includes(result)) process.exitCode = 2;
  } finally {
    store.close();
  }
}
