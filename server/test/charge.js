// Test de charge local : `node --disable-warning=ExperimentalWarning test/charge.js`
// (pas lancé par `npm test`). Mesure le débit de l'API avec de nombreux comptes et requêtes simultanées.
import { createServer } from 'node:http';
import { mkdtempSync, rmSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { generateKeyPairSync, sign } from 'node:crypto';
import { AppleAuth, base64url, sha256hex } from '../src/apple.js';
import { createApp } from '../src/app.js';
import { openStore } from '../src/db.js';
import { tripData } from './helpers.js';

const folder = mkdtempSync(join(tmpdir(), 'charge-'));
const store = openStore(join(folder, 'charge.db'));
const { privateKey, publicKey } = generateKeyPairSync('rsa', { modulusLength: 2048 });
const jwk = { ...publicKey.export({ format: 'jwk' }), kid: 'k', alg: 'RS256' };
const apple = new AppleAuth({ clientIds: ['app'], fetch: async () => new Response(JSON.stringify({ keys: [jwk] })) });
const server = createServer(createApp({ store, apple, config: { authRateLimit: 1e9, rateLimit: 1e9 } }));
await new Promise((resolve) => server.listen(0, '127.0.0.1', resolve));
const base = `http://127.0.0.1:${server.address().port}`;

async function run(label, total, concurrency, request) {
  const started = performance.now();
  const durations = [];
  let next = 0;
  let failures = 0;
  await Promise.all(Array.from({ length: concurrency }, async () => {
    while (next < total) {
      const index = next++;
      const t0 = performance.now();
      const response = await request(index);
      if (!response.ok) failures += 1;
      await response.arrayBuffer();
      durations.push(performance.now() - t0);
    }
  }));
  const seconds = (performance.now() - started) / 1000;
  durations.sort((a, b) => a - b);
  const p = (q) => durations[Math.floor(q * (durations.length - 1))].toFixed(1);
  console.log(`${label.padEnd(34)} ${Math.round(total / seconds).toString().padStart(6)} req/s · médiane ${p(0.5)} ms · 99 % ${p(0.99)} ms · échecs ${failures}`);
}

const users = 300;
const tokens = [];
await run(`connexion de ${users} comptes`, users, 20, async (i) => {
  const seconds = Math.floor(Date.now() / 1000);
  const input = `${base64url(JSON.stringify({ alg: 'RS256', kid: 'k' }))}.${base64url(JSON.stringify({ iss: 'https://appleid.apple.com', aud: 'app', sub: `u${i}`, iat: seconds, exp: seconds + 600, nonce: sha256hex('n') }))}`;
  const token = `${input}.${base64url(sign('RSA-SHA256', Buffer.from(input), privateKey))}`;
  const response = await fetch(`${base}/v1/auth/apple`, { method: 'POST', headers: { 'content-type': 'application/json' }, body: JSON.stringify({ identityToken: token, nonce: 'n' }) });
  const clone = response.clone();
  tokens[i] = (await clone.json()).token;
  return response;
});
const trips = (i) => Array.from({ length: 40 }, (_, k) => ({ kind: 'trip', id: `t${i}-${k}`, updatedAt: Date.now(), data: tripData({ start: new Date(Date.now() - k * 86_400_000).toISOString() }) }));
await run('envoi de 40 trajets par compte', users, 30, (i) => fetch(`${base}/v1/sync`, {
  method: 'POST', headers: { 'content-type': 'application/json', authorization: `Bearer ${tokens[i]}` }, body: JSON.stringify({ since: 0, items: trips(i) }),
}));
await run('synchronisation (rien de neuf)', 5000, 50, (i) => fetch(`${base}/v1/sync?since=40`, { headers: { authorization: `Bearer ${tokens[i % users]}` } }));
await run('habitudes', 2000, 50, (i) => fetch(`${base}/v1/habits`, { headers: { authorization: `Bearer ${tokens[i % users]}` } }));
await run('signaler un retard', 1500, 30, (i) => fetch(`${base}/v1/reports`, {
  method: 'POST', headers: { 'content-type': 'application/json', authorization: `Bearer ${tokens[i % users]}` },
  body: JSON.stringify({ line: { code: String(i % 30), mode: 'bus' }, kind: 'delay', minutes: 5 }),
}));
await run('lire les signalements (sans compte)', 5000, 50, () => fetch(`${base}/v1/reports`));

server.close();
store.close();
rmSync(folder, { recursive: true, force: true });
