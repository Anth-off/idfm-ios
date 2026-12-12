import assert from 'node:assert/strict';
import { test } from 'node:test';
import { AlertEngine, computeAlerts, parisNow } from '../src/alerts.js';
import { activeGroups } from '../src/community.js';
import { parseLines, parisTime } from '../src/prim.js';
import { openStore } from '../src/db.js';
import { tripData } from './helpers.js';

const rerC = { id: 'line:IDFM:C01727', code: 'C', mode: 'rer', colorHex: 'F6C813' };
const habits = {
  routes: [{ origin: "Invalides", destination: 'Pontoise', count: 5, usualDeparture: '08:10', onWeekdays: true, lines: [rerC] }],
  lines: [{ line: rerC, count: 5 }],
};
// Lundi 30 novembre 2026, heure de Paris (UTC+1).
const at = (hhmm, day = '2026-11-30') => Date.parse(`${day}T${hhmm}:00+01:00`);

function statusesWith(disruption) {
  return new Map([[rerC.id, { line: rerC, disruptions: [disruption] }]]);
}

test('heure de Paris et dates de PRIM', () => {
  assert.equal(parisTime('20261130T081000'), at('08:10'));
  assert.equal(parisTime('20260715T120000'), Date.parse('2026-07-15T12:00:00+02:00'), 'heure d\'été');
  const here = parisNow(at('08:10'));
  assert.equal(here.weekday, 1);
  assert.equal(here.minutes, 490);
  assert.equal(here.date, '2026-11-30');
});

test('lecture de l\'info trafic Navitia', () => {
  const [entry] = parseLines({
    lines: [{ id: rerC.id, code: 'C', color: 'f6c813', commercial_mode: { name: 'RER' }, links: [{ type: 'disruption', id: 'd1' }] }],
    disruptions: [{
      id: 'd1', status: 'active', severity: { effect: 'NO_SERVICE' }, cause: 'travaux',
      messages: [{ text: '<p>Trafic interrompu&nbsp;entre Austerlitz et Juvisy</p>', channel: { name: 'titre' } }],
      application_periods: [{ begin: '20261130T000000', end: '20261201T000000' }],
    }],
  }, 'rer');
  assert.equal(entry.line.colorHex, 'F6C813');
  assert.equal(entry.disruptions[0].level, 'blocked');
  assert.equal(entry.disruptions[0].title, 'Trafic interrompu entre Austerlitz et Juvisy');
  assert.equal(entry.disruptions[0].periods[0].begin, at('00:00'));
});

test('perturbation sur la ligne habituelle : prévenu dans l\'heure avant le départ, pas avant', () => {
  const disruption = { id: 'd1', status: 'active', level: 'disrupted', title: 'Trafic perturbé : malaise voyageur', text: '', periods: [] };
  assert.equal(computeAlerts({ now: at('06:30'), habits, statuses: statusesWith(disruption) }).length, 0, 'trop tôt');
  const alerts = computeAlerts({ now: at('07:30'), habits, statuses: statusesWith(disruption) });
  assert.equal(alerts.length, 1);
  assert.equal(alerts[0].kind, 'disruption');
  assert.equal(alerts[0].title, 'RER C perturbé');
  assert.match(alerts[0].body, /malaise voyageur/);
  assert.match(alerts[0].body, /8 h 10 vers Pontoise/);
  assert.equal(computeAlerts({ now: at('07:30', '2026-11-28'), habits, statuses: statusesWith(disruption) }).length, 0, 'pas le samedi');
  assert.equal(computeAlerts({ now: at('07:30'), habits, statuses: statusesWith(disruption), settings: { alerts: false } }).length, 0);
});

test('signalement confirmé par les voyageurs, rappel de départ', () => {
  const reports = [
    { group_key: `${rerC.id}|pontoise|delay`, line_key: rerC.id, line: JSON.stringify(rerC), direction: 'Pontoise', stop: 'Javel', kind: 'delay', minutes: 15, user_id: 'u1', created_at: at('07:40') },
    { group_key: `${rerC.id}|pontoise|delay`, line_key: rerC.id, line: JSON.stringify(rerC), direction: 'Pontoise', stop: null, kind: 'delay', minutes: 15, user_id: 'u2', created_at: at('07:45') },
  ];
  const groups = activeGroups(reports, [], { now: at('07:50') });
  const alerts = computeAlerts({ now: at('07:56'), habits, statuses: new Map(), groups, settings: { departureReminder: true } });
  const report = alerts.find((a) => a.kind === 'report');
  assert.match(report.body, /2 voyageurs signalent un retard \(~15 min\) sur le RER C vers Pontoise \(Javel\)/);
  const reminder = alerts.find((a) => a.kind === 'departure');
  assert.equal(reminder.title, 'Départ vers Pontoise dans 14 min');
  assert.equal(reminder.body, 'RER C : trafic normal');
});

test('travaux du week-end le jeudi soir, grève la veille au soir', () => {
  const works = { id: 'w1', status: 'future', level: 'blocked', title: 'Travaux : RER C interrompu entre Austerlitz et Juvisy', text: 'travaux',
    periods: [{ begin: parisTime('20261205T000000'), end: parisTime('20261207T020000') }] };
  const thursday = computeAlerts({ now: at('19:00', '2026-12-03'), habits, statuses: statusesWith(works) });
  assert.deepEqual(thursday.map((a) => a.key), ['travaux:2026-12-05']);
  assert.match(thursday[0].body, /RER C : Travaux/);
  assert.equal(computeAlerts({ now: at('19:00', '2026-12-02'), habits, statuses: statusesWith(works) }).length, 0, 'seulement le jeudi');

  const strike = { id: 's1', status: 'future', level: 'disrupted', title: 'Mouvement social : 1 train sur 2', text: 'grève',
    periods: [{ begin: parisTime('20261201T000000'), end: parisTime('20261202T000000') }] };
  const evening = computeAlerts({ now: at('20:00'), habits, statuses: statusesWith(strike) });
  assert.deepEqual(evening.map((a) => a.key), ['greve:2026-12-01']);
});

test('le moteur envoie chaque alerte une fois, et oublie les iPhone disparus', async () => {
  const store = openStore(':memory:');
  const user = store.createUser({ appleSub: 'x' }, at('07:00'));
  store.createSession({ tokenHash: 'h', userId: user.id, expiresAt: at('07:00') + 86_400_000 }, at('07:00'));
  const items = ['2026-11-23', '2026-11-24', '2026-11-25'].map((day, i) => ({
    kind: 'trip', id: `t${i}`, updatedAt: 1, deleted: false, data: tripData({ start: `${day}T07:10:00Z`, lines: [rerC] }),
  }));
  store.applyItems(user.id, items);
  store.saveDevice('aa'.repeat(32), user.id, 'production', 0);
  store.saveDevice('bb'.repeat(32), user.id, 'production', 0);
  const prim = { configured: true, statuses: async () => statusesWith({ id: 'd1', status: 'active', level: 'blocked', title: 'Trafic interrompu', text: '', periods: [] }) };
  const sent = [];
  const push = { configured: true, send: async (device, alert) => {
    sent.push(device.token);
    return device.token.startsWith('bb') ? { ok: false, status: 410, gone: true } : { ok: true, status: 200 };
  } };
  const engine = new AlertEngine({ store, prim, push, now: () => at('07:40') });
  const first = await engine.run();
  assert.equal(first.length, 1);
  assert.equal(first[0].title, 'RER C interrompu');
  assert.equal(sent.length, 2);
  assert.equal(store.devices(user.id).length, 1, 'l\'iPhone disparu est oublié');
  assert.equal(store.alertsSince(user.id, 0)[0].delivered, true);
  assert.equal((await engine.run()).length, 0, 'pas deux fois la même alerte');

  // Un compte inactif depuis plus de 30 jours n'est plus prévenu.
  const later = new AlertEngine({ store, prim, push, now: () => at('07:40') + 31 * 86_400_000 });
  assert.equal((await later.run()).length, 0);
});

test('info trafic demandée à PRIM seulement quand quelqu\'un est à prévenir', async () => {
  const { needsStatuses } = await import('../src/alerts.js');
  const profiles = [{ habits, settings: { alerts: true } }];
  assert.equal(needsStatuses(profiles, at('03:00')), false, 'la nuit : rien');
  assert.equal(needsStatuses(profiles, at('06:30')), false, 'plus d\'une heure avant le départ');
  assert.equal(needsStatuses(profiles, at('07:30')), true, 'dans l\'heure avant 8 h 10');
  assert.equal(needsStatuses([{ habits, settings: { alerts: false } }], at('07:30')), false, 'alertes coupées');
  assert.equal(needsStatuses([], at('19:30', '2026-12-03')), true, 'point travaux et grèves du soir');
});
