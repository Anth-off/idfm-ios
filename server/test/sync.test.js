import assert from 'node:assert/strict';
import { test } from 'node:test';
import { setup, tripData } from './helpers.js';

const home = (updatedAt, name = 'Maison') => ({
  kind: 'place', id: 'home', updatedAt,
  data: JSON.stringify({ id: 'stop_area:IDFM:71591', name, label: name, kind: 'stopArea', coordinate: { latitude: 48.83, longitude: 2.35 } }),
});

test('envoyer puis récupérer : le plus récent gagne, les suppressions suivent', async (t) => {
  const s = await setup();
  t.after(s.close);
  const { body: { token } } = await s.signIn();

  const first = await s.call('POST', '/v1/sync', { token, body: { since: 0, items: [
    home(1000),
    { kind: 'trip', id: 't1', updatedAt: 1000, data: tripData({ start: '2026-11-24T07:10:00Z' }) },
    { kind: 'setting', id: 'pass', updatedAt: 1000, data: '"libertePlus"' },
  ] } });
  assert.equal(first.status, 200);
  assert.equal(first.body.applied, 3);
  assert.equal(first.body.items.length, 3);
  const cursor = first.body.cursor;
  assert.equal(cursor, 3);

  // Un autre appareil, avec une version plus ancienne : ignorée.
  const stale = await s.call('POST', '/v1/sync', { token, body: { since: cursor, items: [home(500, 'Ancienne maison')] } });
  assert.equal(stale.body.applied, 0);
  assert.equal(stale.body.items.length, 0);

  // Plus récente : retenue, et visible des autres appareils.
  const newer = await s.call('POST', '/v1/sync', { token, body: { since: cursor, items: [home(2000, 'Nouvelle maison')] } });
  assert.equal(newer.body.applied, 1);
  const pulled = await s.call('GET', `/v1/sync?since=${cursor}`, { token });
  assert.equal(pulled.body.items.length, 1);
  assert.equal(JSON.parse(pulled.body.items[0].data).name, 'Nouvelle maison');

  // Suppression : un « fantôme » sans contenu.
  await s.call('POST', '/v1/sync', { token, body: { since: 0, items: [{ kind: 'trip', id: 't1', updatedAt: 3000, deleted: true }] } });
  const all = await s.call('GET', '/v1/sync?since=0', { token });
  const trip = all.body.items.find((item) => item.id === 't1');
  assert.equal(trip.deleted, true);
  assert.equal(trip.data, null);
  assert.equal((await s.call('GET', '/v1/me', { token })).body.counts.trip, 0);

  // Chaque compte ne voit que ses données.
  const other = await s.signIn({ claims: { sub: 'utilisateur-apple-2' } });
  assert.equal((await s.call('GET', '/v1/sync?since=0', { token: other.body.token })).body.items.length, 0);
});

test('éléments invalides refusés', async (t) => {
  const s = await setup();
  t.after(s.close);
  const { body: { token } } = await s.signIn();
  const bad = [
    [{ kind: 'inconnu', id: 'a', updatedAt: 1, data: '{}' }],
    [{ kind: 'place', id: '', updatedAt: 1, data: '{}' }],
    [{ kind: 'place', id: 'a', updatedAt: -1, data: '{}' }],
    [{ kind: 'place', id: 'a', updatedAt: 1.5, data: '{}' }],
    [{ kind: 'place', id: 'a', updatedAt: s.clock.now + 3 * 86400_000, data: '{}' }],
    [{ kind: 'place', id: 'a', updatedAt: 1, data: '{pas du json' }],
    [{ kind: 'place', id: 'a', updatedAt: 1 }],
    'pas une liste',
  ];
  for (const items of bad) {
    const response = await s.call('POST', '/v1/sync', { token, body: { since: 0, items } });
    assert.equal(response.status, 400, JSON.stringify(items));
  }
  assert.equal((await s.call('GET', '/v1/sync?since=-2', { token })).status, 400);
});

test('quota par compte', async (t) => {
  const s = await setup();
  t.after(s.close);
  const { body: { token } } = await s.signIn();
  const items = Array.from({ length: 201 }, (_, i) => ({ kind: 'setting', id: `cle-${i}`, updatedAt: 1, data: '1' }));
  const response = await s.call('POST', '/v1/sync', { token, body: { since: 0, items } });
  assert.equal(response.status, 422);
  assert.equal(response.body.error.code, 'quota');
  assert.equal((await s.call('GET', '/v1/sync?since=0', { token })).body.items.length, 0, 'rien n\'est gardé d\'un envoi refusé');
});

test('habitudes : trajet fréquent et heure habituelle, lignes, mois', async (t) => {
  const s = await setup();
  t.after(s.close);
  const { body: { token } } = await s.signIn();
  // Trois lundis-mercredis à 8 h 10 (heure de Paris, UTC+1 en novembre), et un trajet isolé.
  const items = [
    { kind: 'trip', id: 'a', updatedAt: 1, data: tripData({ start: '2026-11-23T07:10:00Z' }) },
    { kind: 'trip', id: 'b', updatedAt: 1, data: tripData({ start: '2026-11-24T07:12:00Z' }) },
    { kind: 'trip', id: 'c', updatedAt: 1, data: tripData({ start: '2026-11-25T07:08:00Z', minutes: 45 }) },
    { kind: 'trip', id: 'd', updatedAt: 1, data: tripData({ start: '2026-11-28T15:00:00Z', origin: 'Châtelet', destination: 'La Défense', lines: [{ code: '1', mode: 'metro', colorHex: 'FFCD00' }] }) },
    { kind: 'validation', id: 'v1', updatedAt: 1, data: JSON.stringify({ date: '2026-11-23T07:05:00Z', station: "Place d'Italie" }) },
    { kind: 'validation', id: 'v2', updatedAt: 1, data: JSON.stringify({ date: '2026-11-24T07:05:00Z', station: "Place d'Italie" }) },
  ];
  await s.call('POST', '/v1/sync', { token, body: { since: 0, items } });
  const habits = (await s.call('GET', '/v1/habits', { token })).body;
  assert.equal(habits.tripCount, 4);
  assert.equal(habits.routes.length, 1, 'un trajet unique n\'est pas une habitude');
  const route = habits.routes[0];
  assert.equal(route.origin, "Place d'Italie");
  assert.equal(route.destination, 'Dourdan');
  assert.equal(route.count, 3);
  assert.equal(route.usualDeparture, '08:10');
  assert.equal(route.onWeekdays, true);
  assert.equal(route.averageMinutes, 38);
  assert.equal(habits.lines[0].line.code, 'C');
  assert.equal(habits.lines[0].count, 3);
  assert.deepEqual(habits.stations, [{ name: "Place d'Italie", count: 2 }]);
  assert.equal(habits.months.length, 6);
  assert.deepEqual(habits.months.at(-1), { month: '2026-11', trips: 4, minutes: 35 + 35 + 45 + 35 });

  const exported = (await s.call('GET', '/v1/me/export', { token })).body;
  assert.equal(exported.data.trip.length, 4);
  assert.equal(exported.data.trip[0].data.origin, "Place d'Italie");
});
