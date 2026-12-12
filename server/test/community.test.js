import assert from 'node:assert/strict';
import { test } from 'node:test';
import { setup } from './helpers.js';

const rerC = { id: 'line:IDFM:C01727', code: 'C', mode: 'rer', colorHex: 'F6C813', textColorHex: '000000' };

async function twoUsers(s) {
  const a = (await s.signIn({ claims: { sub: 'voyageur-a' } })).body.token;
  const b = (await s.signIn({ claims: { sub: 'voyageur-b' } })).body.token;
  const c = (await s.signIn({ claims: { sub: 'voyageur-c' } })).body.token;
  return { a, b, c };
}

test('signaler : visible de tous, confirmé à deux, oublié avec le temps', async (t) => {
  const s = await setup();
  t.after(s.close);
  const { a, b } = await twoUsers(s);

  assert.equal((await s.call('POST', '/v1/reports', { body: { line: rerC, kind: 'delay' } })).status, 401, 'il faut un compte');
  const first = await s.call('POST', '/v1/reports', { token: a, body: { line: rerC, direction: 'Pontoise', stop: 'Javel', kind: 'delay', minutes: 10 } });
  assert.equal(first.status, 201);
  assert.equal(first.body.report.count, 1);
  assert.equal(first.body.report.confirmed, false);
  assert.equal(first.body.report.mine, true);

  // Lisible sans compte, filtrable par ligne.
  const open = await s.call('GET', `/v1/reports?lines=${encodeURIComponent(rerC.id)}`);
  assert.equal(open.body.reports.length, 1);
  assert.equal(open.body.reports[0].minutes, 10);
  assert.equal(open.body.reports[0].mine, false);
  assert.equal((await s.call('GET', '/v1/reports?lines=line:IDFM:autre')).body.reports.length, 0);

  // Le même voyageur précise : toujours un seul voyageur.
  await s.call('POST', '/v1/reports', { token: a, body: { line: rerC, direction: 'Pontoise', kind: 'delay', minutes: 20 } });
  assert.equal((await s.call('GET', '/v1/reports')).body.reports[0].count, 1);

  // Un deuxième voyageur confirme : signalement confirmé.
  const key = first.body.report.key;
  const voted = await s.call('POST', '/v1/reports/vote', { token: b, body: { key, vote: 'confirm' } });
  assert.equal(voted.body.report.count, 2);
  assert.equal(voted.body.report.confirmed, true);
  assert.equal(voted.body.report.myVote, 'confirm');

  // 31 minutes sans nouvelle : un retard est oublié.
  s.clock.now += 31 * 60_000;
  assert.equal((await s.call('GET', '/v1/reports')).body.reports.length, 0);
});

test('contesté par plus de voyageurs qu\'il n\'en a convaincu : retiré', async (t) => {
  const s = await setup();
  t.after(s.close);
  const { a, b, c } = await twoUsers(s);
  const { body } = await s.call('POST', '/v1/reports', { token: a, body: { line: rerC, kind: 'cancelled' } });
  await s.call('POST', '/v1/reports/vote', { token: b, body: { key: body.report.key, vote: 'deny' } });
  assert.equal((await s.call('GET', '/v1/reports')).body.reports.length, 0);
  assert.equal((await s.call('POST', '/v1/reports/vote', { token: c, body: { key: body.report.key, vote: 'confirm' } })).status, 404);
});

test('signalements refusés : nature inconnue, ligne manquante, trop nombreux', async (t) => {
  const s = await setup();
  t.after(s.close);
  const { a } = await twoUsers(s);
  assert.equal((await s.call('POST', '/v1/reports', { token: a, body: { line: rerC, kind: 'pluie' } })).status, 400);
  assert.equal((await s.call('POST', '/v1/reports', { token: a, body: { line: {}, kind: 'delay' } })).status, 400);
  const lines = ['A', 'B', 'D', 'E', 'H', 'J', 'K'].map((code) => ({ code, mode: 'rer' }));
  const statuses = [];
  for (const line of lines) statuses.push((await s.call('POST', '/v1/reports', { token: a, body: { line, kind: 'delay' } })).status);
  assert.deepEqual(statuses.slice(0, 6), [201, 201, 201, 201, 201, 201]);
  assert.equal(statuses[6], 429);
});

test('notifications : jeton enregistré puis retiré ; alertes relevées par l\'app', async (t) => {
  const s = await setup();
  t.after(s.close);
  const { a } = await twoUsers(s);
  const token = 'ab'.repeat(32);
  assert.equal((await s.call('POST', '/v1/devices', { token: a, body: { token: 'pas-un-jeton' } })).status, 400);
  assert.equal((await s.call('POST', '/v1/devices', { token: a, body: { token, environment: 'production' } })).status, 204);
  const user = (await s.call('GET', '/v1/me', { token: a })).body.user;
  assert.equal(s.store.devices(user.id).length, 1);
  await s.call('POST', '/v1/devices', { token: a, body: { token, enabled: false } });
  assert.equal(s.store.devices(user.id).length, 0);

  const alert = s.store.addAlert(user.id, { key: 'k1', kind: 'disruption', title: 'RER C perturbé', body: 'Détail' }, s.clock.now);
  assert.equal(s.store.addAlert(user.id, { key: 'k1', kind: 'disruption', title: 'x', body: 'y' }, s.clock.now), null, 'une seule fois');
  const listed = await s.call('GET', '/v1/alerts', { token: a });
  assert.equal(listed.body.alerts.length, 1);
  assert.equal(listed.body.alerts[0].delivered, false);
  await s.call('POST', '/v1/alerts/seen', { token: a, body: { ids: [alert.id] } });
  assert.equal((await s.call('GET', '/v1/alerts', { token: a })).body.alerts[0].delivered, true);
});

test('où monter dans la rame : l\'avis le plus partagé', async (t) => {
  const s = await setup();
  t.after(s.close);
  const { a, b, c } = await twoUsers(s);
  const tip = (position) => ({ line: rerC, stop: 'Gare d\'Austerlitz', direction: 'Pontoise', purpose: 'correspondance 10', position });
  assert.equal((await s.call('POST', '/v1/tips', { token: a, body: tip('tete') })).status, 204);
  await s.call('POST', '/v1/tips', { token: b, body: tip('tete') });
  await s.call('POST', '/v1/tips', { token: c, body: tip('queue') });
  assert.equal((await s.call('POST', '/v1/tips', { token: a, body: tip('nulle-part') })).status, 400);
  const url = `/v1/tips?line=${encodeURIComponent(rerC.id)}&stop=${encodeURIComponent('Gare d’Austerlitz')}&direction=Pontoise`;
  const { body } = await s.call('GET', url);
  assert.deepEqual(body.tips, [{ purpose: 'correspondance 10', position: 'tete', count: 2, total: 3 }]);
});
