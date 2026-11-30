// Plan B : l'itinéraire qui évite la ligne perturbée d'un trajet habituel, calculé avant d'envoyer l'alerte.
import assert from 'node:assert/strict';
import { test } from 'node:test';
import { computeAlerts } from '../src/alerts.js';
import { PlanB, clockText, describe, navitiaDate } from '../src/planb.js';

// Lundi 30 novembre 2026, heure de Paris (UTC+1).
const at = (hhmm) => Date.parse(`2026-11-30T${hhmm}:00+01:00`);
const rerC = { id: 'line:IDFM:C01727', code: 'C', mode: 'rer', colorHex: 'F6C813' };

function section(type, from, to, extra = {}) {
  return { type, departure_date_time: from, arrival_date_time: to, ...extra };
}

function ride(code, mode, lineId, from, to) {
  return section('public_transport', from, to, {
    display_informations: { code, commercial_mode: mode, physical_mode: mode, color: '000000', direction: 'Terminus' },
    links: [{ type: 'line', id: lineId }],
  });
}

/** Un faux PRIM : la gare du nom demandé, et des itinéraires (avec ou sans la ligne évitée). */
function fakePrim(journeys) {
  const calls = [];
  return {
    calls,
    configured: true,
    async get(path) {
      calls.push(path);
      if (path.startsWith('v2/navitia/places')) {
        const q = new URLSearchParams(path.split('?')[1]).get('q');
        return { places: [{ embedded_type: 'stop_area', id: `stop_area:IDFM:${q.length}` }] };
      }
      return { journeys };
    },
  };
}

test('format des heures (Paris) pour le Calculateur et les messages', () => {
  assert.equal(navitiaDate(at('08:10')), '20261130T081000');
  assert.equal(clockText(at('09:02')), '9:02');
});

test('plan B : l\'itinéraire le plus tôt arrivé qui évite la ligne, résumé pour la notification', async () => {
  const journeys = [
    { departure_date_time: '20261130T081000', arrival_date_time: '20261130T084500', sections: [ride('C', 'RER', rerC.id, '20261130T081000', '20261130T084500')] },
    {
      departure_date_time: '20261130T081200',
      arrival_date_time: '20261130T090200',
      sections: [
        ride('7', 'Métro', 'line:IDFM:C01377', '20261130T081200', '20261130T083000'),
        section('street_network', '20261130T083000', '20261130T083500', { mode: 'walking' }),
        ride('10', 'Métro', 'line:IDFM:C01380', '20261130T083500', '20261130T090200'),
      ],
    },
  ];
  const prim = fakePrim(journeys);
  const planB = new PlanB({ prim, now: () => at('07:30') });
  const plan = await planB.compute({ origin: "Place d'Italie", destination: 'Javel', avoid: [rerC.id], at: at('08:10'), usualDuration: 34 * 60 });
  assert.equal(plan.summary, 'Métro 7 puis Métro 10, arrivée 9:02 (50 min, +16)');
  const journeysCall = prim.calls.find((p) => p.startsWith('v2/navitia/journeys'));
  const query = new URLSearchParams(journeysCall.split('?')[1]);
  assert.deepEqual(query.getAll('forbidden_uris[]'), [rerC.id], 'la ligne perturbée est évitée');
  assert.equal(query.get('datetime'), '20261130T081000');
  // Gardé dix minutes : pas de nouvelle requête.
  const count = prim.calls.length;
  await planB.compute({ origin: "Place d'Italie", destination: 'Javel', avoid: [rerC.id], at: at('08:10') });
  assert.equal(prim.calls.length, count);
});

test('plan B : rien sans itinéraire de remplacement, ni sans PRIM', async () => {
  const onlyRerC = [{ departure_date_time: '20261130T081000', arrival_date_time: '20261130T084500', sections: [ride('C', 'RER', rerC.id, '20261130T081000', '20261130T084500')] }];
  assert.equal(await new PlanB({ prim: fakePrim(onlyRerC), now: () => at('07:30') }).compute({ origin: 'A', destination: 'B', avoid: [rerC.id] }), null);
  assert.equal(await new PlanB({ prim: { configured: false } }).compute({ origin: 'A', destination: 'B', avoid: [rerC.id] }), null);
  assert.equal(describe({ legs: [], duration: 600, arrival: '2026-11-30T08:10:00.000Z' }), 'à pied, arrivée 9:10 (10 min)');
});

test('alerte de perturbation : de quoi calculer le plan B', () => {
  const habits = {
    routes: [{ origin: "Place d'Italie", destination: 'Dourdan', count: 5, usualDeparture: '08:10', onWeekdays: true, lines: [rerC], averageMinutes: 70 }],
    lines: [{ line: rerC, count: 5 }],
  };
  const disruption = { id: 'd1', level: 'blocked', title: 'Trafic interrompu', status: 'active', periods: [{ begin: at('06:00'), end: at('12:00') }] };
  const statuses = new Map([[rerC.id, { line: rerC, disruptions: [disruption] }]]);
  const [alert] = computeAlerts({ now: at('07:30'), habits, statuses });
  assert.equal(alert.kind, 'disruption');
  assert.deepEqual(alert.planB.avoid, [rerC.id]);
  assert.equal(alert.planB.origin, "Place d'Italie");
  assert.equal(alert.planB.at, at('08:10'), 'au départ habituel');
  assert.equal(alert.planB.usualDuration, 70 * 60);
});
