import assert from 'node:assert/strict';
import { test } from 'node:test';
import { cleanStats, parisDay } from '../src/usage.js';
import { setup } from './helpers.js';

const NOW = Date.parse('2026-12-03T10:00:00Z');
const DAY = 86_400_000;
const A = '6f9c1c1e-3d1a-4b5e-9c3f-2a7b8c9d0e1f';
const B = '0b1c2d3e-4f50-4617-8293-a4b5c6d7e8f9';
const C = '11111111-2222-4333-8444-555555555555';
const APP = { 'x-ligne-token': 'jeton-app' };
const ADMIN = { 'x-ligne-admin': 'cle-admin' };

function lot(install, events, channel = 'appstore') {
  return { install, channel, version: '1.1 (57)', lang: 'fr', events };
}

test('statistiques : le jour à Paris, les événements mal formés écartés un à un', () => {
  assert.equal(parisDay(Date.parse('2026-12-02T23:30:00Z')), '2026-12-03', 'minuit passé à Paris');
  const clean = cleanStats(lot(A.toUpperCase(), [
    { kind: 'install', at: NOW },
    { kind: 'session', at: NOW, duration: 95.4 },
    { kind: 'screen', at: NOW, name: 'carte' },
    { kind: 'screen', at: NOW, name: 'Carte !' },
    { kind: 'session', at: NOW, duration: 0 },
    { kind: 'action', at: NOW - 40 * DAY, name: 'recherche' },
    { kind: 'action', at: NOW + DAY, name: 'recherche' },
    { kind: 'autre', at: NOW },
  ]), NOW);
  assert.equal(clean.install, A, 'le numéro en minuscules');
  assert.deepEqual(clean.events.map((e) => `${e.kind}:${e.name ?? ''}:${e.duration ?? ''}`), ['install::', 'session::95', 'screen:carte:']);
  assert.equal(cleanStats({ ...lot('pas-un-numero', []) }, NOW), null);
  assert.equal(cleanStats({ ...lot(A, []), channel: 'autre' }, NOW), null);
  assert.equal(cleanStats({ ...lot(A, new Array(201).fill({ kind: 'install', at: NOW })) }, NOW), null, 'lot trop gros');
});

test('statistiques : reçues avec le jeton de l\'app, effacées au refus, purgées après 13 mois', async (t) => {
  const app = await setup({ clock: { now: NOW }, config: { appToken: 'jeton-app', adminToken: 'cle-admin' } });
  t.after(app.close);
  const events = [{ kind: 'install', at: NOW }, { kind: 'session', at: NOW, duration: 60 }, { kind: 'screen', at: NOW, name: 'trajet' }];
  assert.equal((await app.call('POST', '/v1/stats', { body: lot(A, events) })).status, 401, 'sans le jeton de l\'app');
  assert.equal((await app.call('POST', '/v1/stats', { body: lot(A, events), headers: APP })).status, 204);
  assert.equal((await app.call('POST', '/v1/stats', { body: lot('x', events), headers: APP })).status, 400);
  const count = (install) => Number(app.store.sql('SELECT COUNT(*) AS n FROM stats_events WHERE install = ?').get(install).n);
  assert.equal(count(A), 3);

  assert.equal((await app.call('DELETE', `/v1/stats?install=${A}`, { headers: APP })).status, 204);
  assert.equal(count(A), 0, 'refus : tout est effacé');

  app.store.addStats({ ...cleanStats(lot(B, [{ kind: 'install', at: NOW - 29 * DAY }]), NOW), version: null, lang: null });
  assert.equal(app.store.purgeStats(NOW - 28 * DAY), 1);
  assert.equal(count(B), 0);
});

test('tableau de bord : des nombres seulement, avec la clé d\'administration', async (t) => {
  const app = await setup({ clock: { now: NOW }, config: { appToken: 'jeton-app', adminToken: 'cle-admin' } });
  t.after(app.close);
  // A : installée avant-hier, revenue hier (J+1). B : installée aujourd'hui. C : la version de test.
  await app.call('POST', '/v1/stats', { headers: APP, body: lot(A, [
    { kind: 'install', at: NOW - 2 * DAY }, { kind: 'session', at: NOW - 2 * DAY, duration: 100 },
    { kind: 'screen', at: NOW - 2 * DAY, name: 'carte' }, { kind: 'screen', at: NOW - 2 * DAY + 1000, name: 'carte' },
    { kind: 'session', at: NOW - DAY, duration: 300 },
  ]) });
  await app.call('POST', '/v1/stats', { headers: APP, body: lot(B, [
    { kind: 'install', at: NOW }, { kind: 'session', at: NOW, duration: 50 },
    { kind: 'screen', at: NOW, name: 'trajet' }, { kind: 'action', at: NOW, name: 'recherche' },
  ]) });
  await app.call('POST', '/v1/stats', { headers: APP, body: lot(C, [{ kind: 'install', at: NOW }, { kind: 'session', at: NOW, duration: 30 }], 'testflight') });

  assert.equal((await app.call('GET', '/v1/admin/stats')).status, 401, 'sans la clé');
  assert.equal((await app.call('GET', '/v1/admin/stats', { headers: { 'x-ligne-admin': 'mauvaise-cle' } })).status, 401);
  const { status, body } = await app.call('GET', '/v1/admin/stats', { headers: ADMIN });
  assert.equal(status, 200);
  assert.deepEqual(body.totals, { installs: 2, installsToday: 1, installs7: 2, active1: 1, active7: 2, active30: 2 });
  assert.deepEqual(body.sessions7, { count: 3, avgSeconds: 150, medianSeconds: 100, perUser: 1.5 });
  assert.deepEqual(body.retention, { cohort: 1, returned: 1, day1: 1, day1Cohort: 1, day7: null, day7Cohort: 0 });
  assert.equal(body.days.length, 30);
  assert.deepEqual(body.days.at(-1), { day: '2026-12-03', installs: 1, active: 1, sessions: 1, avgSeconds: 50 });
  assert.deepEqual(body.screens, [{ name: 'carte', count: 2, users: 1 }, { name: 'trajet', count: 1, users: 1 }]);
  assert.deepEqual(body.actions, [{ name: 'recherche', count: 1, users: 1 }]);
  assert.deepEqual(body.versions, [{ value: '1.1 (57)', users: 2 }]);
  assert.equal(body.accounts.total, 0);
  const text = JSON.stringify(body);
  for (const install of [A, B, C]) assert.ok(!text.includes(install), 'jamais le numéro d\'une installation');

  const test = await app.call('GET', '/v1/admin/stats?channel=testflight', { headers: ADMIN });
  assert.equal(test.body.totals.installs, 1, 'la version de test à part');
});

test('tableau de bord : sans clé configurée sur le serveur, la route n\'existe pas', async (t) => {
  const app = await setup({ clock: { now: NOW } });
  t.after(app.close);
  assert.equal((await app.call('GET', '/v1/admin/stats', { headers: ADMIN })).status, 404);
});
