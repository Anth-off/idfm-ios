// L'info trafic de toutes les lignes : lecture de vraies réponses de PRIM (sonde du 4 décembre 2026, 13 h), état de
// chaque ligne, détail, API, et alertes des lignes de bus sans requête ligne par ligne.
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import { createServer } from 'node:http';
import { test } from 'node:test';
import { AppleAuth } from '../src/apple.js';
import { createApp } from '../src/app.js';
import { openStore } from '../src/db.js';
import { Prim } from '../src/prim.js';
import { InfoTrafic, detailLigne, etatLigne, lireInfoTrafic, premierePhrase, texteBrut, titreCourt } from '../src/trafic.js';

const reponse = JSON.parse(readFileSync(new URL('./fixtures/info-trafic.json', import.meta.url), 'utf8'));
const A_13H = Date.parse('2026-12-04T12:00:00Z');
const A_16H30 = Date.parse('2026-12-04T15:30:00Z');
const M13 = 'line:IDFM:C01383', M1 = 'line:IDFM:C01371', M7B = 'line:IDFM:C01387', RERB = 'line:IDFM:C01743', T12 = 'line:IDFM:C02529';
const BUS75 = 'line:IDFM:C01110', N151 = 'line:IDFM:C01635';

test('textes : HTML de PRIM nettoyé, titre sans le nom de la ligne', () => {
  const bus = reponse.disruptions.find((d) => d.title.includes('3109'));
  const texte = texteBrut(bus.message);
  assert.match(texte, /En raison de la fermeture de la rue du Limondin/);
  assert.doesNotMatch(texte, /<|&nbsp;|style=/);
  assert.equal(texteBrut('<p>Ligne&nbsp;13&#160;: trafic <b>perturbé</b></p><p>Reprise vers 18 h.</p>'), 'Ligne 13 : trafic perturbé\nReprise vers 18 h.');
  assert.equal(titreCourt('Métro 13 : Incident technique sur un train - Trafic perturbé'), 'Incident technique sur un train - Trafic perturbé');
  assert.equal(titreCourt('RER B: Mouvement Social Local Samedi 5 et dimanche 6 décembre'), 'Mouvement Social Local Samedi 5 et dimanche 6 décembre');
  assert.equal(titreCourt('Tramway T4 - Travaux : Trafic interrompu'), 'Travaux : Trafic interrompu');
  assert.equal(titreCourt('⚠🚍 Lignes 3109, 3146 - Du 08 au 09 décembre 2026'), 'Du 08 au 09 décembre 2026');
  assert.equal(titreCourt('Ligne J : réduction de l’offre de transport'), 'réduction de l’offre de transport');
  assert.equal(titreCourt('☕Terminus Café - Novembre 2026'), 'Terminus Café - Novembre 2026');
});

test('un titre réduit au nom de la ligne (« Ligne H : ») : la première phrase du message le remplace', () => {
  const brute = {
    id: 'h1', cause: 'PERTURBATION', severity: 'PERTURBEE', title: 'Ligne H :', shortMessage: 'Trafic perturbé',
    message: '<p>Le trafic est ralenti entre Paris Gare du Nord et Pontoise dans les 2 sens.<br><br>Motif : accident à un passage à niveau.</p>',
    applicationPeriods: [{ begin: '20261204T175956', end: '20261204T200000' }], lastUpdate: '20261204T180257',
  };
  const ligne = { id: 'line:IDFM:C01737', shortName: 'H', mode: 'LocalTrain', impactedObjects: [{ type: 'line', disruptionIds: ['h1'] }] };
  const { lignes, perturbations } = lireInfoTrafic({ disruptions: [brute], lines: [ligne] });
  const h = etatLigne(lignes.get('line:IDFM:C01737'), perturbations, Date.parse('2026-12-04T18:30:00Z'));
  assert.equal(h.level, 'disrupted');
  assert.equal(h.title, 'Le trafic est ralenti entre Paris Gare du Nord et Pontoise dans les 2 sens.');
  // Sans message : le message court.
  const sans = lireInfoTrafic({ disruptions: [{ ...brute, message: '' }], lines: [ligne] });
  assert.equal(sans.perturbations.get('h1').titre, 'Ligne H : Trafic perturbé');
  // Un vrai titre ne change pas.
  const vrai = lireInfoTrafic({ disruptions: [{ ...brute, title: 'Ligne H : accident à un passage à niveau' }], lines: [ligne] });
  assert.equal(vrai.perturbations.get('h1').titre, 'Ligne H : accident à un passage à niveau');
  assert.equal(premierePhrase('Trafic interrompu entre A et B. Reprise vers 19 h.'), 'Trafic interrompu entre A et B.');
  assert.equal(premierePhrase('\nSans point final'), 'Sans point final');
  assert.equal(premierePhrase(''), null);
  const longue = premierePhrase(`Le trafic est perturbé ${'entre deux gares de la ligne '.repeat(10)}.`);
  assert.ok(longue.length <= 160 && longue.endsWith('…'), longue);
});

test('état des lignes : toute la ligne, arrêts non desservis, à venir, simples informations', () => {
  const { lignes, perturbations } = lireInfoTrafic(reponse);
  const etat = (id, t) => etatLigne(lignes.get(id), perturbations, t);

  const m13 = etat(M13, A_13H);
  assert.equal(m13.level, 'disrupted');
  assert.equal(m13.title, 'Incident technique sur un train - Trafic perturbé');
  assert.equal(m13.mode, 'metro');
  assert.equal(m13.code, '13');

  // Métro 1 : un arrêt fermé à partir de 17 h (heure de Paris) ; la ligne roule.
  assert.deepEqual([etat(M1, A_13H).level, etat(M1, A_13H).partial, etat(M1, A_13H).upcoming], ['normal', false, 1]);
  const m1 = etat(M1, A_16H30 + 3_600_000);
  assert.deepEqual([m1.level, m1.partial], ['normal', true]);
  assert.match(m1.title, /Arrêt non desservi/);

  assert.equal(etat(M7B, A_13H).level, 'disrupted');
  // RER B : grève annoncée pour le week-end, rien en cours à 13 h.
  const rerb = etat(RERB, A_13H);
  assert.equal(rerb.level, 'normal');
  assert.ok(rerb.upcoming >= 1);
  // T12 : une simple information, jamais une perturbation.
  const t12 = etat(T12, A_13H);
  assert.deepEqual([t12.level, t12.infos, t12.active], ['normal', 1, 0]);
  assert.equal(m13.since, '2026-12-04T11:55:40Z');
  assert.equal(m13.works, false);
});

test('fermetures d\'arrêts rattachées à la ligne : la ligne n\'est pas « interrompue »', () => {
  const { lignes, perturbations } = lireInfoTrafic(reponse);
  // Bus 75 : PRIM met « Travaux - Arrêt(s) non desservi(s) » (bloquante) sur la ligne et sur les arrêts ; la ligne
  // roule, déviée par des travaux depuis septembre.
  const bus75 = etatLigne(lignes.get(BUS75), perturbations, A_13H);
  assert.deepEqual([bus75.level, bus75.works, bus75.partial], ['disrupted', true, true]);
  assert.equal(bus75.since, '2026-09-14T02:00:00Z');
  // N151 : travaux boulevard Calmette (bloquante, sans message court) sur un arrêt de Mantes : arrêt seulement.
  const n151 = etatLigne(lignes.get(N151), perturbations, A_13H);
  assert.deepEqual([n151.level, n151.partial], ['normal', true]);
  const detail = detailLigne(lignes.get(BUS75), perturbations, A_13H);
  assert.ok(detail.some((d) => !d.wholeLine && d.stops.includes('Colonel Fabien')));
});

test('classement : message court, temps réel manquant, déviation, tronçon', () => {
  const perturbation = (id, severity, title, shortMessage, cause = 'PERTURBATION') => ({
    id, severity, cause, title, shortMessage, message: '', applicationPeriods: [{ begin: '20261204T080000', end: '20261204T200000' }],
  });
  const ligne = (id, mode, objets) => ({ id, shortName: id.slice(-3), mode, impactedObjects: objets });
  const surLigne = (...ids) => ({ type: 'line', id: 'l', name: 'l', disruptionIds: ids });
  const surArret = (nom, ...ids) => ({ type: 'stop_point', id: nom, name: nom, disruptionIds: ids });
  const { lignes, perturbations } = lireInfoTrafic({
    disruptions: [
      perturbation('attente', 'PERTURBEE', 'Incident d\'exploitation : temps d\'attente indisponibles.'),
      perturbation('deviation', 'BLOQUANTE', 'Déviation - Ligne 408 : travaux du vendredi 4 au lundi 7 décembre'),
      perturbation('troncon', 'PERTURBEE', 'Métro 13 : Incident technique', 'Trafic perturbé'),
      perturbation('ferme', 'BLOQUANTE', 'Métro 4 : Travaux - Arrêt non desservi', 'Arrêt non desservi', 'TRAVAUX'),
      perturbation('interrompu', 'BLOQUANTE', 'Métro 12 : Travaux - Trafic interrompu', 'Trafic interrompu', 'TRAVAUX'),
    ],
    lines: [
      ligne('line:IDFM:B01', 'Bus', [surLigne('attente')]),
      ligne('line:IDFM:B02', 'Bus', [surLigne('deviation')]),
      ligne('line:IDFM:M13', 'Metro', [surLigne('troncon'), surArret('La Fourche', 'troncon')]),
      ligne('line:IDFM:M04', 'Metro', [surLigne('ferme'), surArret('Cité', 'ferme')]),
      ligne('line:IDFM:M12', 'Metro', [surLigne('interrompu')]),
    ],
  });
  const etat = (id) => etatLigne(lignes.get(id), perturbations, A_13H);
  assert.deepEqual([etat('line:IDFM:B01').level, etat('line:IDFM:B01').infos], ['normal', 1], 'temps d\'attente : une information');
  assert.deepEqual([etat('line:IDFM:B02').level, etat('line:IDFM:B02').works], ['disrupted', true], 'déviation : perturbée, pas interrompue');
  assert.deepEqual([etat('line:IDFM:M13').level, etat('line:IDFM:M13').partial], ['disrupted', false], 'tronçon : toute la ligne');
  assert.deepEqual([etat('line:IDFM:M04').level, etat('line:IDFM:M04').partial], ['normal', true], 'arrêt fermé : la ligne roule');
  assert.deepEqual([etat('line:IDFM:M12').level, etat('line:IDFM:M12').works], ['blocked', true]);
});

test('détail d\'une ligne : en cours d\'abord, puis à venir, dates ISO, arrêts touchés', () => {
  const { lignes, perturbations } = lireInfoTrafic(reponse);
  const detail = detailLigne(lignes.get(M7B), perturbations, A_13H);
  assert.ok(detail.length >= 1);
  assert.equal(detail[0].active, true);
  assert.equal(detail[0].level, 'disrupted');
  assert.match(detail[0].periods[0].begin, /^2026-12-04T\d\d:\d\d:\d\dZ$/);
  const rerb = detailLigne(lignes.get(RERB), perturbations, A_13H);
  const greve = rerb.find((d) => /Mouvement Social/i.test(d.title));
  assert.ok(greve, 'la grève à venir est dans le détail');
  assert.equal(greve.active, false);
  assert.ok(rerb.some((d) => d.stops.length > 0), 'les arrêts non desservis sont nommés');
  assert.ok(rerb.findIndex((d) => d.active) <= 0, 'ce qui est en cours passe avant');
});

function infoTrafic(now = A_13H) {
  const trafic = new InfoTrafic({ apiKey: 'cle', now: () => now, couleurs: (id) => (id === M13 ? { color: '82C8E6', textColor: '000000' } : null) });
  trafic.charger(reponse);
  return trafic;
}

test('lecture de PRIM : une requête, gardée si PRIM ne répond plus', async () => {
  const appels = [];
  let panne = false;
  const trafic = new InfoTrafic({
    apiKey: 'cle', now: () => A_13H, log: () => {},
    fetch: async (url, init) => {
      appels.push({ url: String(url), cle: init.headers.apikey, langue: init.headers['accept-language'] });
      if (panne) throw new Error('réseau');
      return new Response(JSON.stringify(reponse), { status: 200 });
    },
  });
  await trafic.refresh();
  assert.equal(appels.length, 1);
  assert.match(appels[0].url, /disruptions_bulk\/disruptions\/v2$/);
  assert.equal(appels[0].cle, 'cle');
  assert.match(appels[0].langue, /^fr/, 'les textes en français (PRIM répond en anglais à « * »)');
  panne = true;
  await trafic.refresh();
  assert.ok(trafic.pret, 'l\'info d\'avant sert encore');
  const resume = trafic.resume();
  assert.ok(resume.lines.find((l) => l.id === M13));
  assert.match(resume.updatedAt, /Z$/);
});

async function demarrer(traffic) {
  const store = openStore(':memory:');
  const apple = new AppleAuth({ clientIds: ['app'], fetch: async () => new Response('{}') });
  const server = createServer(createApp({ store, apple, traffic }));
  await new Promise((resolve) => server.listen(0, '127.0.0.1', resolve));
  const base = `http://127.0.0.1:${server.address().port}`;
  return { base, close: () => new Promise((resolve) => server.close(resolve)) };
}

test('API : toutes les lignes, le détail d\'une ligne, publique et en cache une minute', async (t) => {
  const s = await demarrer(infoTrafic());
  t.after(s.close);
  const toutes = await fetch(`${s.base}/v1/traffic`);
  assert.equal(toutes.status, 200);
  assert.equal(toutes.headers.get('cache-control'), 'public, max-age=60');
  const corps = await toutes.json();
  const m13 = corps.lines.find((l) => l.id === M13);
  assert.deepEqual([m13.level, m13.color, m13.textColor, m13.modeName], ['disrupted', '82C8E6', '000000', 'Métro']);
  assert.ok(corps.lines.some((l) => l.mode === 'bus'), 'les bus aussi');

  const ligne = await (await fetch(`${s.base}/v1/traffic/line?id=${encodeURIComponent(M13)}`)).json();
  assert.equal(ligne.line.code, '13');
  assert.equal(ligne.disruptions[0].active, true);
  assert.equal(ligne.disruptions[0].wholeLine, true);
  const inconnue = await (await fetch(`${s.base}/v1/traffic/line?id=line:IDFM:C99999`)).json();
  assert.deepEqual([inconnue.line, inconnue.disruptions], [null, []]);
  assert.equal((await fetch(`${s.base}/v1/traffic/line?id=../../etc`)).status, 400);
});

test('API : sans clé PRIM, l\'info trafic est indisponible (503)', async (t) => {
  const s = await demarrer(null);
  t.after(s.close);
  const reponseVide = await fetch(`${s.base}/v1/traffic`);
  assert.equal(reponseVide.status, 503);
  assert.equal((await reponseVide.json()).error.code, 'traffic_unavailable');
});

test('alertes : les lignes de bus viennent de l\'info trafic, sans requête ligne par ligne', async () => {
  const appels = [];
  const prim = new Prim({
    apiKey: 'cle', now: () => A_13H,
    fetch: async (url) => {
      appels.push(String(url));
      return new Response(JSON.stringify({ lines: [], disruptions: [] }), { status: 200 });
    },
  });
  prim.bulk = infoTrafic();
  const bus = 'line:IDFM:C01635';
  const statuts = await prim.statuses([bus, M13, BUS75]);
  assert.ok(statuts.has(bus), 'le N151 vient de l\'info trafic');
  assert.ok(!appels.some((u) => u.includes('C01635')), 'aucune requête pour cette ligne');
  // Un arrêt fermé ne prévient pas toute la ligne ; des travaux qui durent depuis septembre non plus. Les travaux
  // d'une journée prévus lundi restent (alerte le jour venu).
  assert.deepEqual(statuts.get(bus).disruptions, []);
  const bus75 = statuts.get(BUS75).disruptions;
  assert.ok(bus75.every((d) => d.periods[0].begin > A_13H), 'rien de déjà connu');
  assert.ok(bus75.some((d) => /lundi 7 décembre/.test(d.title)));
  const m13 = statuts.get(M13);
  assert.equal(m13.line.code, '13');
  assert.equal(m13.disruptions[0].level, 'disrupted');
  assert.ok(m13.disruptions[0].periods[0].begin < A_13H);
});
