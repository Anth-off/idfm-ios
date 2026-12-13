import assert from 'node:assert/strict';
import { test } from 'node:test';
import { AlertEngine, computeAlerts } from '../src/alerts.js';
import { activeGroups } from '../src/community.js';
import { openStore } from '../src/db.js';
import { LANGUAGES, language, lineName, shortLine, texts } from '../src/langues.js';
import { summarize } from '../src/planb.js';
import { parisTime } from '../src/prim.js';
import { tripData } from './helpers.js';

const rerC = { id: 'line:IDFM:C01727', code: 'C', mode: 'rer', colorHex: 'F6C813' };
const habits = {
  routes: [{ origin: 'Invalides', destination: 'Pontoise', count: 5, usualDeparture: '08:10', onWeekdays: true, lines: [rerC] }],
  lines: [{ line: rerC, count: 5 }],
};
// Lundi 30 novembre 2026, heure de Paris (UTC+1).
const at = (hhmm, day = '2026-11-30') => Date.parse(`${day}T${hhmm}:00+01:00`);
const statusesWith = (disruption) => new Map([[rerC.id, { line: rerC, disruptions: [disruption] }]]);

test('langue du voyageur : code de l\'app ou de l\'iPhone, le français sinon', () => {
  assert.equal(language('de'), 'de');
  assert.equal(language('de-DE'), 'de');
  assert.equal(language('EN_gb'), 'en');
  assert.equal(language(' it '), 'it');
  assert.equal(language('pt-BR'), 'fr', 'langue que l\'app ne parle pas');
  assert.equal(language(null), 'fr');
  assert.equal(language(42), 'fr');
  assert.deepEqual(LANGUAGES, ['fr', 'en', 'es', 'de', 'it']);
});

test('chaque langue a toutes les phrases des alertes', () => {
  const french = Object.keys(texts('fr')).sort();
  for (const lang of LANGUAGES) {
    assert.deepEqual(Object.keys(texts(lang)).sort(), french, lang);
  }
  assert.equal(shortLine({ mode: 'metro', code: '4' }, 'fr'), 'Métro 4');
  assert.equal(shortLine({ mode: 'metro', code: '4' }, 'de'), 'Metro 4');
  assert.equal(shortLine({ mode: 'train', code: 'P' }, 'es'), 'Línea P');
  assert.equal(shortLine({ mode: 'bus', code: '91' }, 'it'), 'Bus 91');
  assert.equal(lineName('Métro 7', 'en'), 'Metro 7');
  assert.equal(lineName('Métro 7', 'fr'), 'Métro 7');
  assert.equal(lineName('RER A', 'it'), 'RER A');
});

test('rappel de départ dans la langue de l\'app', () => {
  const remind = (lang) => computeAlerts({ now: at('07:56'), habits, statuses: new Map(), settings: { departureReminder: true }, lang })
    .find((a) => a.kind === 'departure');
  const expected = {
    fr: ['Départ vers Pontoise dans 14 min', 'RER C : trafic normal'],
    en: ['Departure to Pontoise in 14 min', 'RER C: good service'],
    es: ['Salida hacia Pontoise en 14 min', 'RER C: servicio normal'],
    de: ['Abfahrt nach Pontoise in 14 Min.', 'RER C: normaler Betrieb'],
    it: ['Partenza verso Pontoise tra 14 min', 'RER C: circolazione regolare'],
    pt: ['Départ vers Pontoise dans 14 min', 'RER C : trafic normal'],
  };
  for (const [lang, [title, body]] of Object.entries(expected)) {
    const alert = remind(lang);
    assert.equal(alert.title, title, lang);
    assert.equal(alert.body, body, lang);
  }
});

test('perturbation en allemand : le texte d\'Île-de-France Mobilités reste tel quel', () => {
  const disruption = { id: 'd1', status: 'active', level: 'disrupted', title: 'Trafic perturbé : malaise voyageur', text: '', periods: [] };
  const [alert] = computeAlerts({ now: at('07:30'), habits, statuses: statusesWith(disruption), lang: 'de' });
  assert.equal(alert.title, 'RER C: Störung');
  assert.equal(alert.body, 'Trafic perturbé : malaise voyageur — Deine Fahrt um 8:10 nach Pontoise: Fahr lieber früher los oder nimm einen anderen Weg.');
  const blocked = computeAlerts({ now: at('07:30'), habits, statuses: statusesWith({ ...disruption, level: 'blocked', title: null }), lang: 'en' })[0];
  assert.equal(blocked.title, 'RER C: service suspended');
  assert.match(blocked.body, /^Disrupted service — Your 8:10 trip to Pontoise: consider leaving earlier/);
});

test('signalement des voyageurs en anglais, en allemand, en espagnol et en italien', () => {
  const reports = [
    { group_key: `${rerC.id}|pontoise|delay`, line_key: rerC.id, line: JSON.stringify(rerC), direction: 'Pontoise', stop: 'Javel', kind: 'delay', minutes: 15, user_id: 'u1', created_at: at('07:40') },
    { group_key: `${rerC.id}|pontoise|delay`, line_key: rerC.id, line: JSON.stringify(rerC), direction: 'Pontoise', stop: null, kind: 'delay', minutes: 15, user_id: 'u2', created_at: at('07:45') },
  ];
  const groups = activeGroups(reports, [], { now: at('07:50') });
  const report = (lang) => computeAlerts({ now: at('07:56'), habits, statuses: new Map(), groups, lang }).find((a) => a.kind === 'report');
  assert.equal(report('en').title, 'RER C: reported by travellers');
  assert.equal(report('en').body, '2 travellers report a delay (~15 min) on RER C towards Pontoise (Javel), 11 min ago. Your 8:10 trip to Pontoise.');
  assert.equal(report('de').title, 'RER C: von Fahrgästen gemeldet');
  assert.equal(report('de').body, '2 Fahrgäste melden eine Verspätung (~15 Min.) – RER C Richtung Pontoise (Javel), vor 11 Min. Deine Fahrt um 8:10 nach Pontoise.');
  assert.equal(report('es').body, '2 viajeros avisan de un retraso (~15 min) – RER C hacia Pontoise (Javel), hace 11 min. Tu trayecto de las 8:10 hacia Pontoise.');
  assert.equal(report('it').body, '2 viaggiatori segnalano un ritardo (~15 min) – RER C direzione Pontoise (Javel), 11 min fa. Il tuo viaggio delle 8:10 verso Pontoise.');
  assert.equal(report('fr').body, '2 voyageurs signalent un retard (~15 min) sur le RER C vers Pontoise (Javel), il y a 11 min. Ton trajet de 8 h 10 vers Pontoise.');
});

test('travaux et grève dans la langue de l\'app', () => {
  const works = { id: 'w1', status: 'future', level: 'blocked', title: 'Travaux : RER C interrompu', text: 'travaux',
    periods: [{ begin: parisTime('20261205T000000'), end: parisTime('20261207T020000') }] };
  const thursday = computeAlerts({ now: at('19:00', '2026-12-03'), habits, statuses: statusesWith(works), lang: 'it' });
  assert.equal(thursday[0].title, 'Lavori questo fine settimana sulle tue linee');
  assert.equal(thursday[0].body, 'RER C: Travaux : RER C interrompu');
  const strike = { id: 's1', status: 'future', level: 'disrupted', title: 'Mouvement social', text: 'grève',
    periods: [{ begin: parisTime('20261201T000000'), end: parisTime('20261202T000000') }] };
  assert.equal(computeAlerts({ now: at('20:00'), habits, statuses: statusesWith(strike), lang: 'es' })[0].title, 'Huelga mañana en tus líneas');
  assert.equal(computeAlerts({ now: at('20:00'), habits, statuses: statusesWith(strike), lang: 'de' })[0].title, 'Streik morgen auf deinen Linien');
  assert.equal(computeAlerts({ now: at('20:00'), habits, statuses: statusesWith(strike), lang: 'en' })[0].title, 'Strike tomorrow on your lines');
});

test('plan B résumé dans chaque langue', () => {
  const facts = { lines: ['Métro 7', 'Métro 10'], arrival: at('09:02'), minutes: 50, extra: 16 };
  assert.equal(summarize(facts, 'fr'), 'Métro 7 puis Métro 10, arrivée 9:02 (50 min, +16)');
  assert.equal(summarize(facts, 'en'), 'Metro 7 then Metro 10, arriving 9:02 (50 min, +16)');
  assert.equal(summarize(facts, 'es'), 'Metro 7 y luego Metro 10, llegada a las 9:02 (50 min, +16)');
  assert.equal(summarize(facts, 'de'), 'Metro 7, dann Metro 10, Ankunft 9:02 (50 Min., +16)');
  assert.equal(summarize(facts, 'it'), 'Metro 7 poi Metro 10, arrivo alle 9:02 (50 min, +16)');
  assert.equal(summarize({ lines: [], arrival: at('09:10'), minutes: 10, extra: null }, 'en'), 'on foot, arriving 9:10 (10 min)');
});

test('le moteur écrit les alertes dans la langue envoyée par l\'app (réglage synchronisé)', async () => {
  const store = openStore(':memory:');
  const user = store.createUser({ appleSub: 'x' }, at('07:00'));
  store.createSession({ tokenHash: 'h', userId: user.id, expiresAt: at('07:00') + 86_400_000 }, at('07:00'));
  const trips = ['2026-11-23', '2026-11-24', '2026-11-25'].map((day, i) => ({
    kind: 'trip', id: `t${i}`, updatedAt: 1, deleted: false, data: tripData({ start: `${day}T07:10:00Z`, lines: [rerC] }),
  }));
  store.applyItems(user.id, [...trips, { kind: 'setting', id: 'language', updatedAt: 1, deleted: false, data: JSON.stringify('de') }]);
  store.saveDevice('aa'.repeat(32), user.id, 'production', 0);
  const prim = { configured: true, statuses: async () => statusesWith({ id: 'd1', status: 'active', level: 'blocked', title: 'Trafic interrompu', text: '', periods: [] }) };
  const planB = { configured: true, compute: async () => ({ summary: 'Métro 7, arrivée 9:02 (50 min, +16)', facts: { lines: ['Métro 7'], arrival: at('09:02'), minutes: 50, extra: 16 } }) };
  const pushed = [];
  const push = { configured: true, send: async (device, alert) => { pushed.push(alert); return { ok: true, status: 200 }; } };
  const [alert] = await new AlertEngine({ store, prim, push, planB, now: () => at('07:40') }).run();
  assert.equal(alert.title, 'RER C: Verkehr unterbrochen');
  assert.equal(alert.body, 'Trafic interrompu — Deine Fahrt um 8:10 nach Pontoise. Plan B: Metro 7, Ankunft 9:02 (50 Min., +16).');
  assert.equal(pushed[0].body, alert.body, 'la notification est dans la même langue');
  assert.equal(store.alertsSince(user.id, 0)[0].title, 'RER C: Verkehr unterbrochen', 'la boîte de l\'app aussi');

  // Sans réglage de langue (app plus ancienne) : en français.
  const other = store.createUser({ appleSub: 'y' }, at('07:00'));
  store.createSession({ tokenHash: 'h2', userId: other.id, expiresAt: at('07:00') + 86_400_000 }, at('07:00'));
  store.applyItems(other.id, trips);
  const sent = await new AlertEngine({ store, prim, push: null, planB, now: () => at('07:41') }).run();
  assert.equal(sent.find((a) => a.userId === other.id).body, 'Trafic interrompu — Ton trajet de 8 h 10 vers Pontoise. Plan B : Métro 7, arrivée 9:02 (50 min, +16).');
});
