// Point d'entrée : lit la configuration (variables d'environnement), ouvre la base et sert l'API.
import { readFileSync } from 'node:fs';
import { createServer } from 'node:http';
import { AppleAuth } from './apple.js';
import { createApp } from './app.js';
import { openStore } from './db.js';

function env(name, fallback = null) {
  const value = process.env[name];
  return value === undefined || value === '' ? fallback : value;
}

const privateKeyFile = env('APPLE_PRIVATE_KEY_FILE');
const privateKey = env('APPLE_PRIVATE_KEY') ?? (privateKeyFile ? readFileSync(privateKeyFile, 'utf8') : null);
const clientIds = env('APPLE_CLIENT_IDS', 'com.anthoff.ligne').split(',').map((id) => id.trim()).filter(Boolean);

const store = openStore(env('DATABASE_PATH', './data/mon-reseau-idf.db'));
const apple = new AppleAuth({ clientIds, teamId: env('APPLE_TEAM_ID'), keyId: env('APPLE_KEY_ID'), privateKey });
const log = (line) => console.log(`${new Date().toISOString()} ${line}`);

const handle = createApp({
  store,
  apple,
  config: {
    sessionDays: Number(env('SESSION_DAYS', '180')),
    trustProxy: env('TRUST_PROXY') === '1',
    contactEmail: env('CONTACT_EMAIL'),
  },
  log,
});

const port = Number(env('PORT', '8080'));
const server = createServer(handle);
server.listen(port, () => {
  log(`Mon Réseau IDF : serveur prêt sur le port ${port} (app${clientIds.length > 1 ? 's' : ''} ${clientIds.join(', ')})`);
  if (!apple.canRevoke) log('Clé « Sign in with Apple » absente : la suppression de compte ne pourra pas révoquer l\'accès Apple.');
});

// Les sessions expirées sont effacées toutes les heures.
const cleanup = setInterval(() => {
  const removed = store.deleteExpiredSessions(Date.now());
  if (removed) log(`${removed} session(s) expirée(s) effacée(s)`);
}, 3600_000);
cleanup.unref();

function stop(signal) {
  log(`${signal} : arrêt`);
  server.close(() => {
    store.close();
    process.exit(0);
  });
  setTimeout(() => process.exit(0), 5000).unref();
}
process.on('SIGTERM', () => stop('SIGTERM'));
process.on('SIGINT', () => stop('SIGINT'));
