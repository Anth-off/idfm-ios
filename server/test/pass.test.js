import assert from 'node:assert/strict';
import { randomUUID } from 'node:crypto';
import { mkdirSync, mkdtempSync, rmSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { test } from 'node:test';
import { setup } from './helpers.js';
import { assignOwner } from '../src/pass-owner.js';

async function fixture(t) {
  const app = await setup();
  t.after(app.close);
  const root = mkdtempSync(join(tmpdir(), 'pass-test-'));
  t.after(() => rmSync(root, { recursive: true, force: true }));
  const account = async sub => (await app.signIn({ claims: { sub } })).body;
  const owner = await account('proprietaire');
  const recipient = await account('invité');
  const record = id => {
    const folder = join(root, id, randomUUID());
    mkdirSync(folder, { recursive: true });
    writeFileSync(join(folder, '0000.z'), 'fichier factice');
  };
  const get = token => app.call('GET', '/v1/pass', { token });
  const post = (token, body, action = 'gift') => app.call('POST', '/v1/pass/' + action, { token, body });
  return { ...app, root, owner, recipient, get, post, record };
}

test('aucune désignation si le compte manque ou si plusieurs comptes enregistrent', async t => {
  const { store, root, owner, recipient, record, get } = await fixture(t);
  assert.equal(assignOwner(store, root), 'none');
  record(randomUUID());
  assert.equal(assignOwner(store, root), 'unknown');
  record(owner.user.id);
  record(recipient.user.id);
  assert.equal(assignOwner(store, root), 'multiple');
  assert.equal((await get(owner.token)).body.owner, false);
});

test('la désignation est unique, même après suppression du compte', async t => {
  const { store, root, owner, recipient, record, get } = await fixture(t);
  record(owner.user.id);
  record(owner.user.id);
  assert.equal(assignOwner(store, root), 'assigned');
  record(recipient.user.id);
  assert.equal(assignOwner(store, root), 'already');
  const status = (await get(owner.token)).body;
  assert.ok(status.active && status.owner);
  assert.equal(status.expiresAt, null);
  store.deleteUser(owner.user.id);
  assert.equal(assignOwner(store, root), 'blocked');
  assert.equal((await get(recipient.token)).body.active, false);
});

test('seul le propriétaire authentifié peut donner le Pass, indépendamment du profil et de la clé de statistiques', async t => {
  const { store, root, owner, recipient, record, get, post, call } = await fixture(t);
  record(owner.user.id);
  assignOwner(store, root);
  const me = (await get(recipient.token)).body;
  const gift = { code: me.code, days: 30, owner: true };
  assert.equal(me.active, false);
  assert.equal(me.gifts, undefined);
  assert.equal((await get()).status, 401);
  assert.equal((await post(null, gift)).status, 401);
  assert.equal((await call('POST', '/v1/pass/gift', { headers: { 'x-admin-token': 'test' }, body: gift })).status, 401);
  await call('PATCH', '/v1/me', { token: recipient.token, body: { owner: true, active: true } });
  assert.equal((await post(recipient.token, gift)).status, 403);
  assert.equal((await post(recipient.token, gift, 'revoke')).status, 403);
  assert.equal((await post(owner.token, { code: (await get(owner.token)).body.code, days: 30 })).status, 409);
  for (const days of [true, -1, 1, '0', 3.5, null, 600]) {
    assert.equal((await post(owner.token, { code: me.code, days })).status, 400);
  }
  assert.equal((await post(owner.token, { code: 'illisible', days: 30 })).status, 400);
  assert.equal((await get(recipient.token)).body.active, false);
});

test('expiration, cadeau permanent, retrait et suppression en cascade', async t => {
  const { store, root, clock, owner, recipient, record, get, post } = await fixture(t);
  record(owner.user.id);
  assignOwner(store, root);
  const code = (await get(recipient.token)).body.code;
  const granted = await post(owner.token, { code: code.toLowerCase(), days: 7 });
  assert.equal(granted.status, 200);
  assert.equal(granted.body.gifts[0].code, code);
  const time = clock.now + 7 * 86400_000;
  clock.now = time - 1;
  assert.equal((await get(recipient.token)).body.active, true);
  clock.now = time;
  assert.equal((await get(recipient.token)).body.active, false);
  assert.deepEqual((await get(owner.token)).body.gifts, []);
  await post(owner.token, { code, days: 0 });
  assert.deepEqual((await get(recipient.token)).body, { active: true, code, owner: false, expiresAt: null });
  await post(owner.token, { code }, 'revoke');
  assert.equal((await get(recipient.token)).body.active, false);
  await post(owner.token, { code, days: 365 });
  store.deleteUser(recipient.user.id);
  assert.deepEqual((await get(owner.token)).body.gifts, []);
  assert.equal((await post(owner.token, { code, days: 30 })).status, 404);
});
