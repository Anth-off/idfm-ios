// L'info trafic du site : mêmes cas que TrafficFeedTests côté iPhone, sur la même sortie du serveur (Fixtures/
// traffic-feed.json : une vraie réponse de PRIM, le 4 décembre 2026 à 13 h, heure de Paris).
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import { test } from 'node:test';
import * as T from '../src/lib/traffic.ts';
import type { Line, LineStatus, Mode } from '../src/lib/types.ts';

const fixture: { resume: T.TrafficFeed; metro13: T.LineTraffic; rerB: T.LineTraffic; bus75: T.LineTraffic; inconnue: T.LineTraffic } =
  JSON.parse(readFileSync(new URL('../../Packages/LigneCore/Tests/LigneCoreTests/Fixtures/traffic-feed.json', import.meta.url), 'utf8'));
const feed = fixture.resume;
const now = Date.parse('2026-12-04T12:00:00Z');
const find = (code: string) => {
  const found = feed.lines.find((l) => l.code === code);
  assert.ok(found, code);
  return found;
};
const line = (code: string, mode: Mode, id: string | null = null): Line =>
  ({ id, code, mode, modeName: '', color: '000000', textColor: 'FFFFFF', direction: '', name: T.displayName({ mode, code, modeName: '' }) });

test('le résumé du serveur : état, couleurs, textes', () => {
  const m13 = find('13');
  assert.equal(m13.id, 'line:IDFM:C01383');
  assert.equal(m13.level, 'disrupted');
  assert.equal(m13.works, false);
  assert.equal(T.summary(m13), 'Trafic perturbé');
  assert.equal(T.asLine(m13).color, '82C8E6');
  assert.equal(T.asLine(m13).name, 'Métro 13');

  // Bus 75 : déviation pour travaux depuis septembre, et des arrêts fermés ; couleur pas encore connue : gris.
  const bus75 = find('75');
  assert.equal(bus75.works, true);
  assert.equal(bus75.partial, true);
  assert.equal(T.summary(bus75), 'Travaux en cours');
  assert.equal(T.asLine(bus75).color, '8A93A3');
  assert.equal(T.asLine(bus75).name, 'Bus 75');

  assert.equal(T.summary(find('N151')), 'Arrêts non desservis');
  assert.equal(T.summary(find('T12')), 'Information');
  assert.equal(T.summary(find('B')), '3 perturbations à venir');
});

test('ce qui arrive en ce moment : les incidents du jour, pas les vieux travaux', () => {
  assert.deepEqual(T.current(feed, ['metro', 'bus'], now).map((l) => l.code), ['7B', '13']);
  assert.deepEqual(T.current(feed, ['bus'], now), []);
  assert.equal(T.isNews(find('13'), now + 3 * 86_400_000), false, 'deux jours plus tard, plus une nouvelle');
  const blocked: T.TrafficLine = { ...find('13'), level: 'blocked', works: true, since: '2026-11-01T00:00:00Z' };
  assert.equal(T.isNews(blocked, now), true, 'une interruption reste toujours visible');
});

test('rapprochement et recherche', () => {
  assert.equal(T.lineFor(feed, line('13', 'metro'))?.id, 'line:IDFM:C01383');
  assert.equal(T.lineFor(feed, line('75', 'bus', 'line:IDFM:C01110'))?.code, '75');
  assert.equal(T.lineFor(feed, line('75', 'bus', 'line:IDFM:C09999')), null, 'pas de rapprochement par numéro pour les bus');
  assert.equal(T.lineFor(feed, line('14', 'metro')), null);

  const codes = (query: string) => T.search(feed, query).map((l) => l.code);
  assert.deepEqual(codes('bus 75'), ['75']);
  assert.deepEqual(codes('n151'), ['N151']);
  assert.deepEqual(codes('RER B'), ['B']);
  assert.deepEqual(codes('métro 7b'), ['7B']);
  assert.deepEqual(codes('7'), ['7B', '75'], "l'incident avant les travaux");
  assert.equal(codes('13')[0], '13');
  assert.deepEqual(codes('   '), []);
  assert.equal(T.match('14', 'metro', '14'), 0);
  assert.equal(T.match('14', 'metro', 'métro 1'), 1);
  assert.equal(T.match('14', 'metro', 'bus 14'), null);
  assert.equal(T.match('14', 'metro', '4'), null);
});

test("la recherche du site : l'état officiel d'abord, puis l'info trafic, sans doublon", () => {
  const status = (l: Line, level: LineStatus['level'] = 'normal'): LineStatus => ({ line: l, level, messages: [] });
  const statuses = [status(line('13', 'metro', 'line:IDFM:C01383')), status(line('14', 'metro', 'line:IDFM:C01384')), status(line('B', 'rer', 'line:IDFM:C01743'))];
  assert.deepEqual(T.searchLines(statuses, feed, '13').map((l) => l.name), ['Métro 13']);
  assert.deepEqual(T.searchLines(statuses, feed, '14').map((l) => l.name), ['Métro 14'], 'une ligne qui roule normalement se trouve aussi');
  assert.deepEqual(T.searchLines(statuses, feed, 'bus 75').map((l) => l.name), ['Bus 75']);
  assert.deepEqual(T.searchLines(statuses, null, 'bus 75'), [], "sans l'info trafic, pas de bus");
  assert.deepEqual(T.searchLines(statuses, feed, '1').map((l) => l.name).slice(0, 2), ['Métro 13', 'Métro 14']);
});

test("ce qu'une ligne affiche : l'info trafic d'abord, l'état officiel s'il est seul ou plus grave", () => {
  const m13 = line('13', 'metro', 'line:IDFM:C01383');
  assert.deepEqual(T.describe(m13, { line: m13, level: 'blocked', messages: ['Accident'] }, feed), { headline: 'Trafic interrompu', details: ['Accident'], tone: 'blocked' });
  assert.deepEqual(T.describe(m13, { line: m13, level: 'normal', messages: [] }, feed),
    { headline: 'Trafic perturbé', details: ['Incident technique sur un train - Trafic perturbé'], tone: 'warning' });
  const bus75 = T.describe(line('75', 'bus', 'line:IDFM:C01110'), null, feed);
  assert.equal(bus75.headline, 'Travaux en cours');
  assert.equal(bus75.tone, 'warning');
  assert.equal(T.describe(line('N151', 'bus', 'line:IDFM:C01635'), null, feed).headline, 'Arrêts non desservis');
  assert.deepEqual(T.describe(line('B', 'rer', 'line:IDFM:C01743'), null, feed), { headline: 'Trafic normal', details: ['3 perturbations à venir'], tone: 'live' });
  assert.deepEqual(T.describe(line('14', 'metro'), null, feed), { headline: 'Trafic normal', details: [], tone: 'live' });
  assert.deepEqual(bus75.details, ["Travaux aux abords des points d'arrêts : service perturbé du 14/09 au 01/07"], 'avec une majuscule');

  // Les lignes perturbées (accueil et onglet Trafic) : le 13 (état officiel) et le 7B (info trafic).
  const statuses = ['7B', '13', '14'].map((code) => ({ line: line(code, 'metro'), level: code === '13' ? 'disrupted' as const : 'normal' as const, messages: [] }));
  assert.deepEqual(T.perturbed(statuses, feed).map((s) => s.line.code), ['7B', '13']);
  assert.deepEqual(T.perturbed(statuses, null).map((s) => s.line.code), ['13']);

  // RER C, le 4 décembre à 18 h 42 : l'état officiel ne voyait que les travaux de Saint-Michel, l'info trafic avait la
  // panne de signalisation depuis 18 h 15. L'incident passe devant.
  const travaux = { line: m13, level: 'disrupted' as const, messages: ['Saint-Michel du 14/09 au 19/12.'] };
  assert.deepEqual(T.describe(m13, travaux, feed), { headline: 'Trafic perturbé', details: ['Incident technique sur un train - Trafic perturbé'], tone: 'warning' });
  assert.equal(T.levelOf(m13, travaux, feed), 'disrupted');
  // Des arrêts fermés seulement : « Arrêts non desservis », pas une ligne perturbée.
  const n151 = line('N151', 'bus', 'line:IDFM:C01635');
  assert.equal(T.describe(n151, { line: n151, level: 'disrupted', messages: ['Arrêt Châtelet fermé'] }, feed).headline, 'Arrêts non desservis');
  assert.equal(T.levelOf(n151, { line: n151, level: 'disrupted', messages: [] }, feed), 'normal');
  // L'info trafic ne dit rien de la ligne en ce moment (à venir seulement, ou absente) : l'état officiel.
  const rerB = line('B', 'rer', 'line:IDFM:C01743');
  assert.deepEqual(T.describe(rerB, { line: rerB, level: 'disrupted', messages: ['Grève'] }, feed), { headline: 'Trafic perturbé', details: ['Grève'], tone: 'warning' });
  assert.equal(T.levelOf(line('14', 'metro'), { line: line('14', 'metro'), level: 'blocked', messages: [] }, feed), 'blocked');
  // La page d'une ligne passe sa propre ligne de l'info trafic (plus fraîche) : même règle.
  assert.equal(T.describeLine(travaux, find('13')).details[0], 'Incident technique sur un train - Trafic perturbé');
  assert.equal(T.describeLine(travaux, null).details[0], 'Saint-Michel du 14/09 au 19/12.');
});

test("le détail d'une ligne : en cours, à venir, et les arrêts fermés en orange", () => {
  const incident = T.currentOf(fixture.metro13)[0];
  assert.equal(T.currentOf(fixture.metro13).length, 1);
  assert.equal(incident.level, 'disrupted');
  assert.equal(incident.cause, 'disruption');
  assert.equal(incident.wholeLine, true);
  assert.equal(T.titleOf(incident), 'Incident technique sur un train - Trafic perturbé');
  assert.ok(T.disruptionText(incident).startsWith('Le trafic est perturbé entre Saint-Denis'), T.disruptionText(incident));
  assert.deepEqual(T.upcomingOf(fixture.metro13), []);

  assert.deepEqual(T.currentOf(fixture.rerB), []);
  assert.equal(T.upcomingOf(fixture.rerB).length, 3);
  assert.ok(T.upcomingOf(fixture.rerB).some((d) => d.title.startsWith('Mouvement Social')));

  const first = T.currentOf(fixture.bus75)[0];
  assert.equal(first.wholeLine, true, 'la déviation (toute la ligne) avant les arrêts fermés');
  const closure = T.currentOf(fixture.bus75).find((d) => !d.wholeLine);
  assert.ok(closure);
  assert.equal(closure.level, 'blocked');
  assert.equal(T.disruptionLevel(closure), 'disrupted');
  assert.equal(closure.cause, 'works');

  assert.equal(fixture.inconnue.line, null);
  assert.deepEqual(fixture.inconnue.disruptions, []);
});

test('les heures des perturbations, à l\'heure de Paris', () => {
  const incident = T.currentOf(fixture.metro13)[0];
  assert.equal(T.when(incident, now), "jusqu'à demain 4:30");
  const evening = T.upcomingOf(fixture.rerB).find((d) => d.periods[0]?.begin === '2026-12-04T21:45:00Z');
  assert.ok(evening);
  assert.equal(T.when(evening, now), 'à partir de 22:45');
  const strike = T.upcomingOf(fixture.rerB).find((d) => d.title.startsWith('Mouvement Social'));
  assert.ok(strike);
  assert.equal(T.when(strike, now), 'à partir de demain 3:00');
  assert.equal(T.moment(Date.parse('2026-12-07T06:00:00Z'), now), 'lun. 7 déc. 7:00');
  assert.equal(T.range({ begin: '2026-12-04T21:45:00Z', end: '2026-12-05T02:00:00Z' }, now), '22:45 → demain 3:00');

  const closure = T.currentOf(fixture.bus75).find((d) => !d.wholeLine && d.stops.length > 1);
  assert.ok(closure);
  assert.match(T.stopsText(closure) ?? '', /^Arrêts touchés : /);
  const many = { ...closure, stops: Array.from({ length: 15 }, (_, i) => `Arrêt ${i + 1}`) };
  assert.match(T.stopsText(many) ?? '', /Arrêt 12 et 3 autres$/);
  assert.equal(T.stopsText({ ...closure, stops: ['Châtelet'] }), 'Arrêt touché : Châtelet');
});

test('ce qu\'en disent les voyageurs sur X', () => {
  const query = (l: Line) => new URL(T.liveSearch(l) ?? 'https://x.com').searchParams;
  assert.equal(query(line('B', 'rer')).get('q'), '#RERB OR "RER B"');
  assert.equal(query(line('B', 'rer')).get('f'), 'live');
  assert.equal(new URL(T.liveSearch(line('B', 'rer')) ?? '').host, 'x.com');
  assert.equal(query(line('7B', 'metro')).get('q'), '#Ligne7B OR "ligne 7B" OR "métro 7B"');
  assert.equal(query(line('3a', 'tram')).get('q'), '#T3a OR "tram T3a"');
  assert.equal(T.liveSearch(line(' ', 'bus')), null);
});
