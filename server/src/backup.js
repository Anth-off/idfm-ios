// Sauvegarde de la base : une copie cohérente datée dans BACKUP_DIR, les 14 plus récentes gardées.
// À lancer chaque nuit : docker compose exec -T api npm run backup
import { mkdirSync, readdirSync, rmSync } from 'node:fs';
import { join } from 'node:path';
import { openStore } from './db.js';

const database = process.env.DATABASE_PATH || './data/mon-reseau-idf.db';
const folder = process.env.BACKUP_DIR || join(database, '..', 'sauvegardes');
const keep = Number(process.env.BACKUP_KEEP || 14);

mkdirSync(folder, { recursive: true });
const stamp = new Date().toISOString().replace(/[:.]/g, '-').slice(0, 19);
const target = join(folder, `mon-reseau-idf-${stamp}.db`);
const store = openStore(database);
store.backup(target);
store.close();
console.log(`Sauvegarde : ${target}`);

const old = readdirSync(folder).filter((name) => name.startsWith('mon-reseau-idf-') && name.endsWith('.db')).sort().reverse().slice(keep);
for (const name of old) rmSync(join(folder, name));
if (old.length) console.log(`${old.length} ancienne(s) sauvegarde(s) supprimée(s)`);
