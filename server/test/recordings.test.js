// Enregistrements de trajets de la version de test : tranches compressées sous le compte connecté, quotas, effacement.
import assert from 'node:assert/strict';
import { mkdtempSync, readFileSync, readdirSync, rmSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import test from 'node:test';
import { deflateRawSync, inflateRawSync } from 'node:zlib';
import { Recordings, partNumber, recordingId } from '../src/recordings.js';
import { setup } from './helpers.js';

const ID = '6f1c2a40-9b7e-4c55-8a1d-3e2f10c4b5a6';

function folder() {
  return mkdtempSync(join(tmpdir(), 'enregistrements-'));
}

test('identifiants : un UUID et un numéro de tranche, rien d\'autre', () => {
  assert.equal(recordingId(ID.toUpperCase()), ID);
  assert.equal(recordingId('../../etc'), null);
  assert.equal(recordingId(null), null);
  assert.equal(partNumber('0'), 0);
  assert.equal(partNumber('0042'), 42);
  assert.equal(partNumber('-1'), null);
  assert.equal(partNumber('1000'), null);
  assert.equal(partNumber('1e3'), null);
});

test('envoi d\'une tranche : jeton de l\'app et compte exigés, tranche gardée telle quelle, renvoi sans doublon', async (t) => {
  const dir = folder();
  t.after(() => rmSync(dir, { recursive: true, force: true }));
  const s = await setup({ config: { appToken: 'jeton-app' }, deps: { recordings: new Recordings({ dir }) } });
  t.after(s.close);
  const { body: { token, user } } = await s.signIn();
  const lines = 'h {"v":1,"ligne":"RER C"}\nm 0.02 0.001 -0.002 0.98 0.01 0.02 0.0 0.0 -1.0 22.1 -4.3 -41.0\nl 12.5 a\n';
  const part = deflateRawSync(Buffer.from(lines));
  const send = (path, { auth = token, app = 'jeton-app', body = part, method = 'POST' } = {}) => fetch(s.base + path, {
    method,
    headers: { 'content-type': 'application/octet-stream', ...(auth ? { authorization: `Bearer ${auth}` } : {}), ...(app ? { 'x-ligne-token': app } : {}) },
    body: method === 'POST' ? body : undefined,
  });

  assert.equal((await send(`/v1/recordings?id=${ID}&part=0`, { app: null })).status, 401, 'sans le jeton de l\'app');
  assert.equal((await send(`/v1/recordings?id=${ID}&part=0`, { auth: null })).status, 401, 'sans compte');
  assert.equal((await send('/v1/recordings?id=pas-un-uuid&part=0')).status, 400);
  assert.equal((await send(`/v1/recordings?id=${ID}&part=x`)).status, 400);
  assert.equal((await send(`/v1/recordings?id=${ID}&part=0`, { body: Buffer.alloc(0) })).status, 400, 'tranche vide');

  const first = await send(`/v1/recordings?id=${ID}&part=0`);
  assert.equal(first.status, 201);
  assert.deepEqual(await first.json(), { id: ID, part: 0, bytes: part.length });
  const stored = readFileSync(join(dir, user.id, ID, '0000.z'));
  assert.equal(inflateRawSync(stored).toString(), lines, 'gardée telle quelle');

  // La même tranche renvoyée (réseau coupé avant la réponse) remplace la précédente.
  assert.equal((await send(`/v1/recordings?id=${ID}&part=0`)).status, 201);
  assert.equal((await send(`/v1/recordings?id=${ID}&part=1`)).status, 201);
  assert.deepEqual(readdirSync(join(dir, user.id, ID)).sort(), ['0000.z', '0001.z']);
  const list = await (await send('/v1/recordings', { method: 'GET' })).json();
  assert.equal(list.recordings.length, 1);
  assert.deepEqual(list.recordings[0].parts, [0, 1]);
  assert.equal(list.recordings[0].bytes, part.length * 2);

  // Effacé à la demande, puis avec le compte.
  assert.deepEqual(await (await send(`/v1/recordings?id=${ID}`, { method: 'DELETE' })).json(), { deleted: true });
  assert.deepEqual(await (await send(`/v1/recordings?id=${ID}`, { method: 'DELETE' })).json(), { deleted: false });
  assert.equal((await send(`/v1/recordings?id=${ID}&part=0`)).status, 201);
  assert.equal((await s.call('DELETE', '/v1/me', { token })).status, 200);
  assert.deepEqual(readdirSync(dir), [], 'rien ne reste du compte supprimé');
});

test('quotas : un compte ou tous les comptes ne remplissent pas le disque ; tranche trop grosse refusée', async (t) => {
  const dir = folder();
  t.after(() => rmSync(dir, { recursive: true, force: true }));
  const user = '0d3c8a5e-1f2b-4c7d-9e8f-a1b2c3d4e5f6';
  const other = '7a6b5c4d-3e2f-4a1b-8c9d-0e1f2a3b4c5d';
  const recordings = new Recordings({ dir, accountQuota: 1000, totalQuota: 1500 });
  recordings.store(user, ID, 0, Buffer.alloc(600));
  // Renvoyer la même tranche ne compte pas deux fois.
  recordings.store(user, ID, 0, Buffer.alloc(600));
  assert.throws(() => recordings.store(user, ID, 1, Buffer.alloc(500)), (error) => error.status === 507);
  recordings.store(other, ID, 0, Buffer.alloc(800));
  assert.throws(() => recordings.store(other, ID, 1, Buffer.alloc(200)), (error) => error.status === 507, 'plus de place pour personne');
  recordings.remove(user, ID);
  recordings.store(other, ID, 1, Buffer.alloc(200));
  assert.equal(recordings.usage(other), 1000);

  const s = await setup({ config: { appToken: 'jeton-app' }, deps: { recordings } });
  t.after(s.close);
  const { body: { token } } = await s.signIn();
  const big = await fetch(`${s.base}/v1/recordings?id=${ID}&part=0`, {
    method: 'POST',
    headers: { 'content-type': 'application/octet-stream', authorization: `Bearer ${token}`, 'x-ligne-token': 'jeton-app' },
    body: Buffer.alloc(4 * 1024 * 1024 + 1),
  });
  assert.equal(big.status, 413);
});
