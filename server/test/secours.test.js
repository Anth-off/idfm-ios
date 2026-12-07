import assert from 'node:assert/strict';
import { test } from 'node:test';
import { DAILY_QUOTA, DAY_POLL, NIGHT_POLL, RESERVE, combinedDelivery, fallbackLines, globalPollInterval, journeysOf, lineURL, nextLineDelay, nightPause, parisMinutes, quotaLeft, untilNextDay, untilServiceEnd } from '../src/carte-secours.js';

const at = (iso) => Date.parse(iso);

test('secours : les courses de plusieurs lignes rassemblées en une réponse globale', () => {
  const a = { DatedVehicleJourneyRef: 'a' }, b = { DatedVehicleJourneyRef: 'b' };
  const siri = combinedDelivery([a, b]);
  assert.deepEqual(journeysOf(siri), [a, b]);
  assert.deepEqual(journeysOf({ Siri: { ServiceDelivery: { EstimatedTimetableDelivery: [{ EstimatedJourneyVersionFrame: [{ EstimatedVehicleJourney: [] }] }] } } }), []);
  assert.deepEqual(journeysOf(null), []);
  assert.equal(lineURL('https://prim/estimated-timetable', 'C01742'), 'https://prim/estimated-timetable?LineRef=STIF:Line::C01742:');
});

test('secours : métro puis RER, seulement les lignes dont on a le tracé', () => {
  const network = {
    lines: new Map([
      ['C01742', { code: 'A', mode: 'rer' }], ['C01383', { code: '14', mode: 'metro' }], ['C01371', { code: '1', mode: 'metro' }],
      ['C01384', { code: '3bis', mode: 'metro' }], ['C01999', { code: '91', mode: 'bus' }], ['C01390', { code: 'T3a', mode: 'tram' }],
      ['C01743', { code: 'B', mode: 'rer' }], ['C09999', { code: '15', mode: 'metro' }],
    ]),
    parts: new Map([['C01742'], ['C01383'], ['C01371'], ['C01384'], ['C01999'], ['C01390'], ['C01743']].map(([id]) => [id, []])),
  };
  assert.deepEqual(fallbackLines(network), ['C01371', 'C01384', 'C01383', 'C01742', 'C01743'],
    'métro 1, 3bis, 14… puis RER A, B ; ni bus, ni tram, ni ligne sans tracé');
});

test('secours : pas de requête la nuit, rythme calé sur le quota restant jusqu\'à la fin du service', () => {
  // Décembre : Paris = UTC + 1.
  assert.equal(parisMinutes(at('2026-12-04T08:19:00Z')), 9 * 60 + 19);
  assert.equal(nightPause(at('2026-12-04T01:00:00Z')), 3 * 3600_000, '2 h à Paris : on attend 5 h');
  assert.equal(nightPause(at('2026-12-04T08:00:00Z')), 0);
  assert.equal(untilServiceEnd(at('2026-12-04T23:00:00Z')), 90 * 60_000, 'minuit à Paris : fin du service à 1 h 30');
  assert.equal(untilNextDay(at('2026-12-04T23:00:00Z')), 3600_000);

  const morning = at('2026-12-04T08:30:00Z'); // 9 h 30 à Paris : 16 h de service restantes
  assert.equal(nextLineDelay({ now: morning, remaining: 1100, filled: false }), 3_000, 'premier tour rapide');
  assert.equal(nextLineDelay({ now: morning, remaining: 1100, filled: true }), Math.round((16 * 3600_000) / (1100 - RESERVE)));
  assert.equal(nextLineDelay({ now: morning, remaining: 5000, filled: true }), 30_000, 'jamais plus d\'une ligne toutes les 30 s');
  assert.equal(nextLineDelay({ now: morning, remaining: 150, filled: true }), 600_000, 'au plus 10 minutes entre deux lignes');
  assert.ok(nextLineDelay({ now: morning, remaining: RESERVE, filled: true }) > 15 * 3600_000, 'quota épuisé : le lendemain');
  assert.equal(nextLineDelay({ now: at('2026-12-04T02:00:00Z'), remaining: 900, filled: true }), 2 * 3600_000, 'la nuit : 5 h');
});

test('secours : sans compteur de PRIM, le quota restant est compté à partir de nos requêtes du jour', () => {
  assert.equal(quotaLeft(812, 40), 812, 'le compteur de PRIM fait foi');
  assert.equal(quotaLeft(null, 300), DAILY_QUOTA - 300);
  assert.equal(quotaLeft(null, 2000), 0);
  assert.ok(nextLineDelay({ now: at('2026-12-04T08:30:00Z'), remaining: quotaLeft(null, DAILY_QUOTA), filled: true }) > 15 * 3600_000,
    'toutes les requêtes du jour faites : le lendemain');
});

test('carte : la requête globale chaque minute le jour, moins souvent le soir, sous le quota de PRIM', () => {
  assert.equal(globalPollInterval(at('2026-12-07T13:30:00Z')), DAY_POLL, '14 h 30 à Paris');
  assert.equal(globalPollInterval(at('2026-12-07T05:00:00Z')), DAY_POLL, '6 h à Paris');
  assert.equal(globalPollInterval(at('2026-12-07T04:59:00Z')), NIGHT_POLL, '5 h 59 à Paris');
  assert.equal(globalPollInterval(at('2026-12-07T21:00:00Z')), NIGHT_POLL, '22 h à Paris');
  // Une journée entière, minute par minute : moins que le quota, réserve comprise.
  let requests = 0;
  for (let t = at('2026-12-07T00:00:00Z'); t < at('2026-12-08T00:00:00Z'); t += globalPollInterval(t)) requests += 1;
  assert.ok(requests <= DAILY_QUOTA - RESERVE - 200, `${requests} requêtes par jour`);
  assert.ok(requests >= 1000, `${requests} requêtes par jour`);
});
