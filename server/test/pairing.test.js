import assert from 'node:assert/strict';
import { test } from 'node:test';
import { setup } from './helpers.js';

async function pair(t) {
  const app = await setup();
  t.after(app.close);
  const primary = (await app.signIn({ claims: { sub: 'titulaire' } })).body;
  const other = (await app.signIn({ claims: { sub: 'autre' } })).body;
  const post = (name, body, token) => app.call('POST', '/v1/pair/' + name, { token, body });
  const start = await post('start', {});
  assert.equal(start.status, 201);
  assert.equal(start.headers.get('cache-control'), 'no-store');
  const { code, key, checkCode } = start.body;
  const match = (token = primary.token) => post('match', { code }, token);
  const confirm = (allow = true, token = primary.token) => post('confirm', { code, checkCode, allow }, token);
  const claim = () => post('claim', { code, key });
  const revoke = token => app.call('DELETE', '/v1/pair', { token });
  return { ...app, primary, other, post, code, key, checkCode, match, confirm, claim, revoke };
}

test('jumelage à usage unique, confirmation sur le même iPhone et retrait limité au compte', async t => {
  const p = await pair(t);
  assert.equal((await p.post('match', { code: p.code })).status, 401);
  assert.equal((await p.confirm()).status, 410);
  assert.equal((await p.claim()).status, 202);
  assert.equal((await p.match()).body.checkCode, p.checkCode);
  assert.equal((await p.match(p.other.token)).status, 410);
  assert.equal((await p.confirm(true, p.other.token)).status, 410);
  assert.equal((await p.claim()).status, 202);
  assert.equal((await p.confirm()).status, 204);
  assert.equal((await p.post('claim', { code: p.code, key: p.checkCode })).status, 410);
  const results = await Promise.all([p.claim(), p.claim()]);
  assert.deepEqual(results.map(r => r.status).sort(), [200, 410]);
  const linked = results.find(r => r.status === 200).body;
  assert.equal(linked.user.id, p.primary.user.id);
  assert.notEqual(linked.token, p.primary.token);
  const sync = token => p.call('GET', '/v1/sync', { token });
  assert.equal((await sync(linked.token)).status, 200);
  assert.equal((await p.match(linked.token)).status, 403);
  assert.equal((await p.revoke(linked.token)).status, 403);
  assert.equal((await p.revoke(p.other.token)).status, 204);
  assert.equal((await sync(linked.token)).status, 200);
  assert.equal((await p.revoke(p.primary.token)).status, 204);
  assert.equal((await sync(linked.token)).status, 401);
  assert.equal((await sync(p.primary.token)).status, 200);
});

for (const action of ['refus', 'expiration', 'déconnexion', 'révocation']) {
  test('jumelage impossible après ' + action, async t => {
    const p = await pair(t);
    await p.match();
    await p.confirm(action !== 'refus');
    if (action === 'expiration') p.clock.now += 181_000;
    if (action === 'déconnexion') await p.call('POST', '/v1/auth/logout', { token: p.primary.token });
    if (action === 'révocation') await p.revoke(p.primary.token);
    assert.equal((await p.claim()).status, 410);
  });
}

test('tentatives de jumelage limitées même avec un compte ouvert', async t => {
  const p = await pair(t);
  for (let i = 0; i < 6; i++) await p.post('match', { code: 'invalide' }, p.primary.token);
  assert.equal((await p.match()).status, 429);
});
