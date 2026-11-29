import assert from 'node:assert/strict';
import { generateKeyPairSync, verify } from 'node:crypto';
import { test } from 'node:test';
import { setup } from './helpers.js';

test('première connexion : compte créé, nom gardé ; la suivante retrouve le même compte', async (t) => {
  const s = await setup();
  t.after(s.close);
  const first = await s.signIn({ body: { name: { givenName: 'Anthony', familyName: null } } });
  assert.equal(first.status, 201);
  assert.equal(first.body.created, true);
  assert.match(first.body.token, /^[A-Za-z0-9_-]{40,}$/);
  assert.equal(first.body.user.name, 'Anthony');
  assert.equal(first.body.user.email, 'abc@privaterelay.appleid.com');

  // Apple n'envoie plus le nom ensuite : il n'est pas effacé.
  const again = await s.signIn();
  assert.equal(again.status, 200);
  assert.equal(again.body.user.id, first.body.user.id);
  assert.equal(again.body.user.name, 'Anthony');
  assert.notEqual(again.body.token, first.body.token, 'une session par connexion');

  const me = await s.call('GET', '/v1/me', { token: again.body.token });
  assert.equal(me.status, 200);
  assert.equal(me.body.user.id, first.body.user.id);
  assert.equal(me.body.counts.trip, 0);
});

test('jetons refusés : autre app, expiré, nonce différent, signature falsifiée, clé inconnue', async (t) => {
  const s = await setup();
  t.after(s.close);
  const cases = [
    { identityToken: s.token({ aud: 'com.autre.app' }), nonce: 'nonce-de-test' },
    { identityToken: s.token({ exp: Math.floor(s.clock.now / 1000) - 3600 }), nonce: 'nonce-de-test' },
    { identityToken: s.token(), nonce: 'un-autre-nonce' },
    { identityToken: s.token(), },
    { identityToken: s.token().slice(0, -4) + 'AAAA', nonce: 'nonce-de-test' },
    { identityToken: s.token({}, { kid: 'inconnue' }), nonce: 'nonce-de-test' },
    { identityToken: s.token({ iss: 'https://pirate.example' }), nonce: 'nonce-de-test' },
    { identityToken: 'pas-un-jeton', nonce: 'nonce-de-test' },
  ];
  for (const body of cases) {
    const response = await s.call('POST', '/v1/auth/apple', { body });
    assert.equal(response.status, 401, JSON.stringify(response.body));
    assert.ok(response.body.error.message.length > 0);
  }
});

test('sans session, ou session fermée ou expirée : 401', async (t) => {
  const s = await setup({ config: { sessionDays: 30 } });
  t.after(s.close);
  assert.equal((await s.call('GET', '/v1/me')).status, 401);
  assert.equal((await s.call('GET', '/v1/me', { token: 'x'.repeat(43) })).status, 401);

  const { body } = await s.signIn();
  assert.equal((await s.call('POST', '/v1/auth/logout', { token: body.token })).status, 204);
  assert.equal((await s.call('GET', '/v1/me', { token: body.token })).status, 401);

  const second = await s.signIn();
  s.clock.now += 31 * 86400_000;
  assert.equal((await s.call('GET', '/v1/me', { token: second.body.token })).status, 401, 'expirée après 30 jours');
});

test('session glissante : prolongée quand on s\'en sert', async (t) => {
  const s = await setup({ config: { sessionDays: 30 } });
  t.after(s.close);
  const { body } = await s.signIn();
  for (let day = 0; day < 4; day += 1) {
    s.clock.now += 20 * 86400_000;
    assert.equal((await s.call('GET', '/v1/me', { token: body.token })).status, 200, `jour ${(day + 1) * 20}`);
  }
});

test('nom modifiable', async (t) => {
  const s = await setup();
  t.after(s.close);
  const { body } = await s.signIn();
  const patched = await s.call('PATCH', '/v1/me', { token: body.token, body: { name: '  N0thyTV  ' } });
  assert.equal(patched.status, 200);
  assert.equal(patched.body.user.name, 'N0thyTV');
});

test('trop de tentatives de connexion : 429', async (t) => {
  const s = await setup({ config: { authRateLimit: 2 } });
  t.after(s.close);
  assert.equal((await s.signIn()).status, 201);
  assert.equal((await s.signIn()).status, 200);
  assert.equal((await s.signIn()).status, 429);
});

test('suppression du compte : données effacées et accès Apple révoqué', async (t) => {
  const { privateKey, publicKey } = generateKeyPairSync('ec', { namedCurve: 'P-256' });
  const s = await setup({
    appleOptions: { teamId: 'EQUIPE1234', keyId: 'CLE1234567', privateKey: privateKey.export({ format: 'pem', type: 'pkcs8' }) },
  });
  t.after(s.close);
  const { body } = await s.signIn({ body: { authorizationCode: 'code-123' } });
  assert.ok(s.calls.some((c) => c.url.endsWith('/auth/token') && c.body.includes('code=code-123')), 'code échangé');
  await s.call('POST', '/v1/sync', { token: body.token, body: { since: 0, items: [{ kind: 'setting', id: 'pass', updatedAt: 1, data: '"libertePlus"' }] } });

  // Le « client secret » est un JWT ES256 signé avec la clé .p8.
  const secret = s.apple.clientSecret('com.anthoff.ligne');
  const [header, payload, signature] = secret.split('.');
  assert.ok(verify('sha256', Buffer.from(`${header}.${payload}`), { key: publicKey, dsaEncoding: 'ieee-p1363' }, Buffer.from(signature, 'base64url')));
  const claims = JSON.parse(Buffer.from(payload, 'base64url').toString());
  assert.equal(claims.iss, 'EQUIPE1234');
  assert.equal(claims.sub, 'com.anthoff.ligne');
  assert.equal(claims.aud, 'https://appleid.apple.com');

  const deleted = await s.call('DELETE', '/v1/me', { token: body.token });
  assert.equal(deleted.status, 200);
  assert.equal(deleted.body.appleRevoked, true);
  assert.ok(s.calls.some((c) => c.url.endsWith('/auth/revoke') && c.body.includes('token=rafraichissement-123')));
  assert.equal((await s.call('GET', '/v1/me', { token: body.token })).status, 401);
  assert.equal(s.store.db.prepare('SELECT COUNT(*) AS n FROM items').get().n, 0);

  const back = await s.signIn();
  assert.equal(back.status, 201, 'nouveau compte vierge');
  assert.notEqual(back.body.user.id, body.user.id);
});

test('pages publiques : santé et confidentialité', async (t) => {
  const s = await setup({ config: { contactEmail: 'contact@example.fr' } });
  t.after(s.close);
  assert.deepEqual((await s.call('GET', '/health')).body, { ok: true });
  const privacy = await s.call('GET', '/confidentialite');
  assert.equal(privacy.status, 200);
  assert.match(privacy.headers.get('content-type'), /text\/html/);
  assert.match(privacy.text, /Supprimer mon compte/);
  assert.match(privacy.text, /contact@example\.fr/);
  const support = await s.call('GET', '/support');
  assert.equal(support.status, 200);
  assert.match(support.text, /Supprimer mon compte/);
  assert.match(support.text, /contact@example\.fr/);
  assert.equal((await s.call('GET', '/inconnu')).status, 404);
  assert.equal((await s.call('PUT', '/v1/me')).status, 405);
});
