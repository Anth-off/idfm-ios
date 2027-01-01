import assert from 'node:assert/strict';
import { test } from 'node:test';
import { mkdtempSync, rmSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { createHash, generateKeyPairSync, sign } from 'node:crypto';
import { ANDROID_DEVICE } from '../src/pairing.js';
import { setup } from './helpers.js';

const hash = data => createHash('sha256').update(data).digest('hex');
const partSize = 4 * 1024 * 1024;

async function fixture(t, audience = 'owner') {
  const dir = mkdtempSync(join(tmpdir(), 'maj-'));
  const keys = generateKeyPairSync('ed25519');
  const publicKey = keys.publicKey.export({ type: 'spki', format: 'der' }).toString('base64');
  writeFileSync(join(dir, 'canal.json'), JSON.stringify({ publicKey, audience }));
  const app = await setup({ config: { androidDir: dir, appToken: 'test' } });
  t.after(async () => { await app.close(); rmSync(dir, { recursive: true, force: true }); });
  const primary = (await app.signIn({ body: { device: ANDROID_DEVICE } })).body;
  const other = (await app.signIn({ claims: { sub: 'second' } })).body;
  app.store.sql('INSERT INTO pass_owner (slot,user_id) VALUES (1,?)').run(primary.user.id);
  async function pair(token) {
    const post = (name, body) => app.call('POST', '/v1/pair/' + name, { token, body });
    const { code, key, checkCode } = (await post('start', {})).body;
    await post('match', { code });
    assert.equal((await post('confirm', { code, checkCode, allow: true })).status, 204);
    return (await post('claim', { code, key })).body.token;
  }
  async function get(name, token, appToken = 'test') {
    const headers = { 'x-ligne-token': appToken };
    if (token) headers.authorization = 'Bearer ' + token;
    return fetch(app.base + '/v1/android/' + name, { headers });
  }
  async function send(data, versionCode = 1, offset = 0, patch = {}, signer = keys.privateKey) {
    const part = data.subarray(offset, offset + partSize);
    const manifest = { packageName: 'com.anthoff.ligne', versionName: '1.0.0', versionCode, offset,
      partHash: hash(part), size: data.length, sha256: hash(data), expires: app.clock.now + 60000, ...patch };
    const descriptor = Buffer.from(JSON.stringify(manifest)).toString('base64url');
    const signature = sign(null, Buffer.from(descriptor), signer).toString('base64url');
    const response = await fetch(app.base + '/v1/android/publication', {
      method: 'PUT', body: part, headers: { 'x-android-update': descriptor, 'x-android-signature': signature },
    });
    await response.arrayBuffer();
    return response.status;
  }
  return { app, primary, other, pair, get, send };
}

test('Sans canal configuré, aucune publication ni lecture', async t => {
  const app = await setup();
  t.after(app.close);
  assert.equal((await app.call('GET', '/v1/android/update')).status, 404);
  assert.equal((await app.call('PUT', '/v1/android/publication')).status, 404);
});

test('Le canal propriétaire contrôle les deux requêtes et respecte la révocation', async t => {
  const { app, primary, other, pair, get, send } = await fixture(t);
  const a = await pair(primary.token);
  const b = await pair(other.token);
  const bytes = Buffer.from('archive simulée');
  assert.equal(await send(bytes), 201);
  for (const route of ['update', 'apk?version=1']) {
    assert.equal((await get(route)).status, 401);
    assert.equal((await get(route, a, 'absent')).status, 401);
    assert.equal((await get(route, primary.token)).status, 403);
    assert.equal((await get(route, b)).status, 403);
  }
  assert.equal((await (await get('update', a)).json()).sha256, hash(bytes));
  const result = await get('apk?version=1', a);
  assert.equal(result.headers.get('cache-control'), 'private, no-store');
  assert.deepEqual(Buffer.from(await result.arrayBuffer()), bytes);
  await app.call('DELETE', '/v1/pair', { token: primary.token });
  assert.equal((await get('apk?version=1', a)).status, 401);
});

test('Les mises à jour restent atomiques et la version ne peut pas reculer', async t => {
  const { send, pair, other, get } = await fixture(t, 'paired');
  const token = await pair(other.token);
  const data = Buffer.alloc(partSize + 280, 46);
  const initial = Buffer.from('archive initiale');
  assert.equal(await send(initial), 201);
  assert.equal(await send(data, 2, partSize), 409);
  assert.equal(await send(data, 2), 202);
  assert.deepEqual(Buffer.from(await (await get('apk?version=1', token)).arrayBuffer()), initial);
  assert.equal(await send(data, 2, partSize), 201);
  assert.equal((await get('apk?version=1', token)).status, 409);
  assert.deepEqual(Buffer.from(await (await get('apk?version=2', token)).arrayBuffer()), data);
  assert.equal(await send(initial), 409);
  assert.equal(await send(initial, 2), 409);
});

test('Un envoi non signé, périmé, altéré ou incomplet ne remplace jamais le fichier', async t => {
  const { app, send } = await fixture(t);
  const data = Buffer.from('nouvelle version');
  assert.equal((await app.call('PUT', '/v1/android/publication')).status, 403);
  assert.equal(await send(data, 1, 0, {}, generateKeyPairSync('ed25519').privateKey), 403);
  assert.equal(await send(data, 1, 0, { expires: app.clock.now - 1 }), 403);
  for (const patch of [{ sha256: hash('autre') }, { partHash: hash('autre') }, { size: 0 },
    { size: 201 * 1024 * 1024 }, { packageName: 'autre' }, { offset: 2 }, { versionCode: -5 }]) {
    assert.equal(await send(data, 1, 0, patch), 400);
  }
  assert.equal(await send(data), 201);
});
