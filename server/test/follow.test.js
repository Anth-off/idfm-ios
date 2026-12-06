import assert from 'node:assert/strict';
import test from 'node:test';
import { activityRequest } from '../src/apns.js';
import { Follows, activityState } from '../src/follow.js';
import { setup } from './helpers.js';

const T0 = 1_765_000_000;
const TOKEN = 'ab'.repeat(40);

function detail({ delay = 60, prev = { name: "Place d'Italie", at: T0 - 60 } } = {}) {
  return {
    id: 'v1',
    line: { id: 'C01377', code: '7', mode: 'metro' },
    dest: 'Villejuif',
    delay,
    ...(prev ? { prev } : {}),
    calls: [
      { name: 'Tolbiac', at: T0 + 60, delay },
      { name: 'Maison Blanche', at: T0 + 150, delay },
      { name: "Porte d'Italie", at: T0 + 240, delay },
      { name: 'Le Kremlin-Bicêtre', at: T0 + 330, delay },
    ],
  };
}

test('suivi : ce qu\'affiche la Live Activity, comme la fiche de l\'app', () => {
  assert.deepEqual(activityState(detail(), T0), {
    previous: "Place d'Italie", previousAt: T0 - 60, next: 'Tolbiac', nextAt: T0 + 60, departAt: null,
    later: ['Maison Blanche', "Porte d'Italie"], delay: 60, done: false,
  });
  // Tolbiac passé depuis plus de 30 s : c'est d'où il vient.
  const later = activityState(detail(), T0 + 100);
  assert.equal(later.previous, 'Tolbiac');
  assert.equal(later.next, 'Maison Blanche');
  // Passé depuis moins de 30 s : encore « à quai ».
  assert.equal(activityState(detail(), T0 + 80).next, 'Tolbiac');
  // Un RER à quai de son arrivée à son départ : l'heure annoncée est son arrivée.
  const rer = detail();
  rer.calls[0] = { ...rer.calls[0], arr: T0 + 20 };
  assert.equal(activityState(rer, T0).nextAt, T0 + 20);
  assert.equal(activityState(rer, T0).departAt, null, 'pas encore arrivé');
  assert.equal(activityState(rer, T0 + 40).next, 'Tolbiac', 'à quai jusqu\'à son départ');
  assert.equal(activityState(rer, T0 + 40).departAt, T0 + 60, 'à quai : l\'heure de son départ');
  // Reparti : l'arrêt est derrière lui dès son départ (son arrivée était connue à part).
  assert.equal(activityState(rer, T0 + 61).next, 'Maison Blanche');
  assert.equal(activityState(rer, T0 + 61).previous, 'Tolbiac');
  // Au terminus d'où il part : à quai en attendant son départ.
  const origin = detail({ prev: null });
  origin.calls[0] = { ...origin.calls[0], arr: T0 + 60 - 600 };
  const waiting = activityState(origin, T0);
  assert.equal(waiting.next, 'Tolbiac');
  assert.equal(waiting.previous, null);
  assert.equal(waiting.departAt, T0 + 60);
  // Plus aucun arrêt devant : terminus.
  const end = activityState(detail(), T0 + 400);
  assert.equal(end.done, true);
  assert.equal(end.previous, 'Le Kremlin-Bicêtre');
  assert.equal(end.next, null);
  // L'arrêt retenu par le serveur, s'il porte le nom du prochain, n'est pas « d'où il vient ».
  assert.equal(activityState(detail({ prev: { name: 'Tolbiac', at: T0 - 10 } }), T0).previous, null);
  assert.equal(activityState(detail({ prev: null, delay: null }), T0).delay, null);
});

test('suivi : la notification d\'une Live Activity', () => {
  const { headers, payload } = activityRequest('com.anthoff.ligne', {
    event: 'update', state: { next: 'Tolbiac' }, priority: 10, staleDate: T0 + 600,
  }, T0);
  assert.equal(headers['apns-topic'], 'com.anthoff.ligne.push-type.liveactivity');
  assert.equal(headers['apns-push-type'], 'liveactivity');
  assert.equal(headers['apns-priority'], '10');
  assert.equal(headers['apns-expiration'], String(T0 + 300));
  assert.deepEqual(JSON.parse(payload), {
    aps: { timestamp: T0, event: 'update', 'content-state': { next: 'Tolbiac' }, 'stale-date': T0 + 600 },
  });
  const end = activityRequest('com.anthoff.ligne', { event: 'end', state: {}, dismissalDate: T0 + 120 }, T0);
  assert.equal(end.headers['apns-priority'], '5');
  assert.equal(JSON.parse(end.payload).aps['dismissal-date'], T0 + 120);
});

function harness() {
  const clock = { now: T0 * 1000 };
  const details = { v1: detail() };
  const sent = [];
  let reply = { ok: true, status: 200 };
  const push = {
    configured: true,
    sendActivity: async (device, options) => {
      sent.push({ token: device.token, environment: device.environment, ...options });
      return reply;
    },
  };
  const vehicles = { detail: (id) => details[id] ?? null };
  const follows = new Follows({ vehicles, push, now: () => clock.now });
  return { clock, details, sent, follows, setReply: (value) => { reply = value; } };
}

test('suivi : une notification seulement quand l\'affichage change', async () => {
  const { clock, details, sent, follows } = harness();
  assert.equal(follows.add({ token: TOKEN, vehicle: 'inconnu' }), null);
  const added = follows.add({ token: TOKEN, vehicle: 'v1', environment: 'sandbox' });
  assert.equal(added.until, T0 + 3 * 3600);
  assert.equal(added.state.next, 'Tolbiac');

  await follows.tick();
  assert.equal(sent.length, 0, 'l\'app affiche déjà cet état');

  // Tolbiac est passé : nouvel arrêt, tout de suite.
  clock.now += 100_000;
  await follows.tick();
  assert.equal(sent.length, 1);
  assert.equal(sent[0].event, 'update');
  assert.equal(sent[0].priority, 10);
  assert.equal(sent[0].environment, 'sandbox');
  assert.equal(sent[0].state.previous, 'Tolbiac');
  assert.equal(sent[0].state.next, 'Maison Blanche');
  assert.equal(sent[0].staleDate, T0 + 100 + 600);

  // Rien de neuf 15 s plus tard.
  clock.now += 15_000;
  await follows.tick();
  assert.equal(sent.length, 1);

  // Deux minutes de retard en plus sur les arrêts à venir : sans urgence.
  details.v1 = {
    ...detail({ delay: 180 }),
    calls: detail({ delay: 180 }).calls.map((call) => (call.name === 'Tolbiac' ? call : { ...call, at: call.at + 120 })),
  };
  await follows.tick();
  assert.equal(sent.length, 2);
  assert.equal(sent[1].priority, 5);
  assert.equal(sent[1].state.next, 'Maison Blanche');
  assert.equal(sent[1].state.delay, 180);
});

test('suivi : sans changement, l\'affichage est rafraîchi toutes les 10 minutes', async () => {
  const { clock, details, sent, follows } = harness();
  details.v1 = { ...detail(), calls: [{ name: 'Tolbiac', at: T0 + 3600 }, { name: 'Maison Blanche', at: T0 + 3700 }] };
  follows.add({ token: TOKEN, vehicle: 'v1' });
  clock.now += 5 * 60_000;
  await follows.tick();
  assert.equal(sent.length, 0);
  clock.now += 5 * 60_000 + 1000;
  await follows.tick();
  assert.equal(sent.length, 1, 'sinon la Live Activity se dirait plus à jour');
  assert.equal(sent[0].priority, 5);
  assert.equal(sent[0].state.next, 'Tolbiac');
});

test('suivi : terminus, véhicule perdu de vue, Live Activity fermée', async () => {
  const { clock, details, sent, follows, setReply } = harness();
  follows.add({ token: TOKEN, vehicle: 'v1' });
  clock.now += 400_000;
  await follows.tick();
  assert.equal(sent.at(-1).event, 'end');
  assert.equal(sent.at(-1).state.done, true);
  assert.equal(sent.at(-1).dismissalDate, T0 + 400 + 120);
  assert.equal(follows.size, 0);

  // Disparu de la carte : gardé 5 minutes, puis fermé avec le dernier état connu.
  clock.now = T0 * 1000;
  follows.add({ token: TOKEN, vehicle: 'v1' });
  delete details.v1;
  await follows.tick();
  clock.now += 4 * 60_000;
  await follows.tick();
  assert.equal(follows.size, 1);
  clock.now += 61_000;
  await follows.tick();
  assert.equal(follows.size, 0);
  assert.equal(sent.at(-1).event, 'end');
  assert.equal(sent.at(-1).state.next, 'Tolbiac');
  assert.equal(sent.at(-1).state.done, true);

  // L'iPhone dit que la Live Activity n'existe plus : le suivi s'arrête.
  details.v1 = detail();
  clock.now = T0 * 1000;
  follows.add({ token: TOKEN, vehicle: 'v1' });
  setReply({ ok: false, status: 410, gone: true });
  clock.now += 100_000;
  await follows.tick();
  assert.equal(follows.size, 0);

  // Au bout de 3 heures, le suivi s'arrête de lui-même.
  setReply({ ok: true, status: 200 });
  clock.now = T0 * 1000;
  follows.add({ token: TOKEN, vehicle: 'v1' });
  details.v1 = { ...detail(), calls: [{ name: 'Tolbiac', at: T0 + 4 * 3600 }] };
  clock.now += 3 * 3600_000;
  await follows.tick();
  assert.equal(follows.size, 0);
  assert.equal(sent.at(-1).event, 'end');
  assert.deepEqual(follows.drainStats(), { follows: 0, sent: 3, failed: 1 });
});

test('suivi : routes de l\'app', async (t) => {
  const { follows } = harness();
  const app = await setup({ config: { appToken: 'jeton-app' }, deps: { follows } });
  t.after(app.close);
  const headers = { 'x-ligne-token': 'jeton-app' };
  assert.equal((await app.call('POST', '/v1/follow', { body: { token: TOKEN, vehicle: 'v1' } })).status, 401);
  assert.equal((await app.call('POST', '/v1/follow', { headers, body: { token: 'pas-un-jeton', vehicle: 'v1' } })).status, 400);
  const gone = await app.call('POST', '/v1/follow', { headers, body: { token: TOKEN, vehicle: 'inconnu' } });
  assert.equal(gone.status, 404);
  assert.equal(gone.body.error.code, 'vehicle_gone', 'pas « not_found » : l\'app le confondrait avec un serveur pas à jour');
  const ok = await app.call('POST', '/v1/follow', { headers, body: { token: TOKEN.toUpperCase(), vehicle: 'v1', environment: 'sandbox' } });
  assert.equal(ok.status, 200);
  assert.equal(ok.body.state.next, 'Tolbiac');
  assert.equal(follows.size, 1);
  assert.equal((await app.call('DELETE', '/v1/follow', { headers, body: { token: TOKEN } })).status, 204);
  assert.equal(follows.size, 0);

  const none = await setup({ deps: { follows: null } });
  t.after(none.close);
  assert.equal((await none.call('POST', '/v1/follow', { body: { token: TOKEN, vehicle: 'v1' } })).status, 503);
});
