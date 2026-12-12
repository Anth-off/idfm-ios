// Le site web : données PRIM nettoyées comme sur l'iPhone (mêmes réponses PRIM enregistrées que les
// tests de LigneCore), API du navigateur et fichiers de l'app web.
import assert from 'node:assert/strict';
import { mkdirSync, mkdtempSync, readFileSync, rmSync, writeFileSync } from 'node:fs';
import { createServer, request } from 'node:http';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { test } from 'node:test';
import { AppleAuth } from '../src/apple.js';
import { createApp } from '../src/app.js';
import { openStore } from '../src/db.js';
import * as N from '../src/navitia.js';
import { createRelay } from '../src/relay.js';
import { navitiaDate } from '../src/web.js';

const FIXTURES = new URL('../../Packages/LigneCore/Tests/LigneCoreTests/Fixtures/', import.meta.url);
const fixture = (name) => JSON.parse(readFileSync(new URL(name, FIXTURES), 'utf8'));
const distance = (a, b) => N.distance(a, b);

test('itinéraires : sections, lignes, arrêts et tracés comme dans l\'app iPhone', () => {
  const journeys = N.journeys(fixture('journeys.json'));
  assert.ok(journeys.length > 0);
  const j = journeys[0];
  assert.equal(j.legs.length, 6);
  assert.equal(j.transfers, 1);
  assert.equal(j.fareCents, 255);
  assert.equal(j.walking, 416);
  assert.equal(j.duration, 1519);
  assert.equal(j.legs.filter((l) => l.kind === 'transit' || l.duration >= 1).length, 5, 'la marche de 0 s est masquée');

  const metro = j.legs[1];
  assert.equal(metro.kind, 'transit');
  assert.deepEqual(
    [metro.line.code, metro.line.mode, metro.line.color, metro.line.textColor, metro.line.id, metro.line.name],
    ['9', 'metro', 'D2D200', '000000', 'line:IDFM:C01379', 'Métro 9'],
  );
  assert.equal(N.shortDirection(metro.line.direction), 'Pont de Sèvres');
  assert.equal(metro.stops.length, 8);
  assert.equal(metro.stops[0].name, 'Oberkampf');
  assert.equal(metro.stops.at(-1).name, 'Havre-Caumartin');
  assert.ok(metro.path.length > 10);
  assert.equal(j.legs[2].kind, 'transfer');
  assert.equal(j.legs[3].kind, 'wait');

  const rer = j.legs[4];
  assert.equal(rer.line.name, 'RER A');
  assert.equal(rer.stops[0].name, 'Auber');
  assert.equal(j.legs[5].kind, 'walk');
  assert.equal(j.legs[5].instructions.length, 6);
  // Le tracé PRIM du RER A part dans tous les sens : on ne garde que la voie entre Auber et La Défense.
  assert.ok(Math.max(...rer.path.map((p) => p[1])) < 2.335, 'rien au-delà d\'Auber vers l\'est');
  assert.deepEqual(rer.path[0], [rer.stops[0].lat, rer.stops[0].lon]);
  assert.deepEqual(rer.path.at(-1), [rer.stops.at(-1).lat, rer.stops.at(-1).lon]);
  assert.ok(rer.path.length < 120);
  assert.ok(Date.parse(j.departure) < Date.parse(j.arrival));
  assert.equal(j.departure, '2026-11-28T07:57:56.000Z', 'heure de Paris → UTC');
});

test('tracés : chemin le long de la voie entre les arrêts, sans aller-retour', () => {
  assert.deepEqual(N.cleanTrack([], []), []);
  // Une voie en deux morceaux, donnés dans le désordre, et deux arrêts à côté de la voie.
  const piece1 = Array.from({ length: 11 }, (_, i) => [48.85, 2.30 + i * 0.001]);
  const piece2 = Array.from({ length: 11 }, (_, i) => [48.85, 2.311 + i * 0.001]);
  const path = N.cleanTrack([...piece2, ...piece1], [[48.8502, 2.3005], [48.8502, 2.3195]]);
  const longitudes = path.map((p) => p[1]);
  assert.deepEqual(longitudes, [...longitudes].sort((a, b) => a - b), 'le tracé avance toujours vers l\'est');
  assert.ok(distance(path[0], [48.85, 2.3005]) < 2, 'l\'arrêt est ramené sur la voie');
  assert.ok(path.length >= 20);
});

test('lieux, passages, état des lignes', () => {
  const stop = fixture('places-stop.json').places.map(N.place)[0];
  assert.deepEqual([stop.kind, stop.name, stop.id], ['stopArea', 'Oberkampf', 'stop_area:IDFM:71803']);
  assert.ok(stop.lat && stop.lon);
  const addresses = fixture('places-address.json').places.map(N.place);
  assert.equal(addresses[0].kind, 'address');
  assert.equal(addresses[0].label, '12 Rue Oberkampf (Paris)');
  assert.ok(addresses.some((p) => p.kind === 'poi'));
  assert.equal(N.navitiaPlace('stop_area:IDFM:71803'), 'stop_area:IDFM:71803');
  assert.equal(N.navitiaPlace('48.863135,2.368718'), '2.368718;48.863135');
  assert.equal(N.navitiaPlace('javascript:alert(1)'), null);
  assert.equal(N.navitiaPlace('95,500'), null);

  const departures = fixture('departures.json').departures.map(N.departure);
  assert.equal(departures.length, 4);
  assert.equal(departures[0].direction, 'Pont de Sèvres');
  assert.equal(departures[0].line.code, '9');
  assert.equal(departures[0].line.id, 'line:IDFM:C01379');
  assert.deepEqual(departures.map((d) => d.time), departures.map((d) => d.time).sort());

  const rer = N.statuses(fixture('lines-rer.json'), 'rer');
  assert.deepEqual(rer.map((s) => s.line.code), ['A', 'B', 'C', 'D', 'E']);
  const b = rer.find((s) => s.line.code === 'B');
  assert.equal(b.level, 'disrupted');
  assert.equal(b.messages[0], 'RER B: Samedi 28 et dimanche 29 novembre');
  assert.equal(rer.find((s) => s.line.code === 'A').level, 'normal');
  const metro = N.statuses(fixture('lines-metro.json'), 'metro');
  assert.equal(metro.length, 16);
  assert.equal(metro.find((s) => s.line.code === '1').level, 'normal', 'les travaux à venir ne comptent pas');
  const ordered = N.sortStatuses([...rer, ...metro]).map((s) => s.line.code);
  assert.deepEqual(ordered.slice(0, 5), ['1', '2', '3', '3B', '4']);
  assert.equal(ordered.at(-1), 'E');
});

test('noms des lignes, voies SIRI, dates de Paris', () => {
  const name = (mode, code, modeName = '') => N.displayName({ mode, code, modeName });
  assert.equal(name('tram', 'T3a'), 'Tram T3a');
  assert.equal(name('tram', '2'), 'Tram T2');
  assert.equal(name('bus', 'N01', 'Noctilien'), 'Noctilien N01');
  assert.equal(name('other', 'CDGVAL', 'CDGVAL'), 'CDGVAL');
  assert.equal(name('train', 'L', 'Transilien'), 'Transilien L');
  assert.equal(N.transitMode('Métro'), 'metro');
  assert.equal(N.transitMode(null, 'Funiculaire'), 'cable');
  assert.equal(N.readableText('FFBE00'), '141414');
  assert.equal(N.readableText('0055C8'), 'FFFFFF');

  assert.equal(N.monitoringRef('stop_point:IDFM:473924'), 'STIF:StopPoint:Q:473924:');
  assert.equal(N.monitoringRef('stop_point:IDFM:monomodalStopPlace:473924'), null);
  const hints = N.siriDepartures({
    Siri: { ServiceDelivery: { StopMonitoringDelivery: [{ MonitoredStopVisit: [{
      MonitoredVehicleJourney: {
        LineRef: { value: 'STIF:Line::C01742:' }, JourneyNote: [{ value: 'QIKI' }],
        MonitoredCall: {
          AimedDepartureTime: '2026-11-28T08:10:00.000Z', ExpectedDepartureTime: '2026-11-28T08:12:00.000Z',
          DeparturePlatformName: { value: '2' }, DestinationDisplay: [{ value: 'Saint-Germain-en-Laye' }],
        },
      },
    }] }] } },
  });
  assert.deepEqual([hints[0].platform, hints[0].mission, hints[0].lineId, hints[0].realtime], ['2', 'QIKI', 'line:IDFM:C01742', true]);
  const line = { id: 'line:IDFM:C01742', code: 'A', mode: 'rer' };
  const ours = { time: '2026-11-28T08:12:00.000Z', baseTime: '2026-11-28T08:10:00.000Z', direction: 'Saint-Germain-en-Laye', line, platform: null, mission: null };
  // Le train d'en face, une minute plus tard : même voie annoncée seulement s'il était à 30 s près.
  const opposite = { ...ours, direction: 'Marne-la-Vallée Chessy', baseTime: '2026-11-28T08:11:00.000Z' };
  const [enriched, other] = N.enrichPlatforms([ours, opposite], hints);
  assert.equal(enriched.platform, '2');
  assert.equal(other.platform, null, 'pas la voie du train d\'en face');

  assert.equal(navitiaDate(Date.parse('2026-11-29T07:00:00Z')), '20261129T080000');
  assert.equal(navitiaDate(Date.parse('2026-07-01T07:00:00Z')), '20260701T090000');
});

// --- API du navigateur et fichiers du site --------------------------------------------------------

async function start({ relay = true, config = {} } = {}) {
  const store = openStore(':memory:');
  const upstream = [];
  const state = { journeys: 'journeys.json' };
  const fakeFetch = async (url) => {
    upstream.push(String(url));
    const { pathname } = new URL(url);
    let body = { error: { id: 'unknown_object', message: 'inconnu' } };
    let status = 404;
    if (pathname.endsWith('/places')) [status, body] = [200, fixture('places-stop.json')];
    else if (pathname.endsWith('/journeys')) [status, body] = [200, fixture(state.journeys)];
    else if (pathname.endsWith('/departures')) [status, body] = [200, fixture('departures.json')];
    else if (pathname.endsWith('physical_mode:Metro/lines')) [status, body] = [200, fixture('lines-metro.json')];
    else if (pathname.endsWith('physical_mode:RapidTransit/lines')) [status, body] = [200, fixture('lines-rer.json')];
    else if (pathname.endsWith('/lines')) [status, body] = [200, { lines: [] }];
    return new Response(JSON.stringify(body), { status, headers: { 'content-type': 'application/json' } });
  };
  const publicDir = mkdtempSync(join(tmpdir(), 'site-'));
  mkdirSync(join(publicDir, 'assets'));
  writeFileSync(join(publicDir, 'index.html'), '<!doctype html><title>Mon Réseau IDF</title><div id="app"></div>');
  writeFileSync(join(publicDir, 'assets', 'app-abc123.js'), 'console.log("ok")');
  writeFileSync(join(publicDir, 'manifest.webmanifest'), '{"name":"Mon Réseau IDF"}');
  const relayInstance = relay ? createRelay({ store, primKey: 'cle-prim', appToken: 'jeton-app', fetch: fakeFetch }) : null;
  const apple = new AppleAuth({ clientIds: ['app'], fetch: async () => new Response('{}') });
  const server = createServer(createApp({ store, apple, relay: relayInstance, config: { publicDir, appToken: 'jeton-app', ...config } }));
  await new Promise((resolve) => server.listen(0, '127.0.0.1', resolve));
  const base = `http://127.0.0.1:${server.address().port}`;
  const get = async (path, headers = {}) => {
    const response = await fetch(base + path, { headers });
    const text = await response.text();
    let json = null;
    try { json = JSON.parse(text); } catch { json = null; }
    return { status: response.status, headers: response.headers, text, json };
  };
  return {
    base, upstream, state, get,
    close: () => new Promise((resolve) => server.close(() => { rmSync(publicDir, { recursive: true, force: true }); resolve(); })),
  };
}

test('API : recherche, itinéraires, passages et trafic nettoyés, sans clé ni jeton dans le navigateur', async (t) => {
  const s = await start();
  t.after(s.close);
  assert.deepEqual((await s.get('/api/config')).json.live, true);

  const places = await s.get('/api/places?q=oberkampf&near=48.86,2.37');
  assert.equal(places.status, 200);
  assert.equal(places.json.places[0].name, 'Oberkampf');
  assert.match(s.upstream.at(-1), /places\?q=oberkampf&count=12&from=2\.370000;48\.860000$/);

  const journeys = await s.get('/api/journeys?from=stop_area:IDFM:71803&to=48.8924,2.2384&at=2026-11-28T07:55:00Z');
  assert.equal(journeys.status, 200);
  assert.equal(journeys.json.journeys.length, 2);
  assert.equal(journeys.json.journeys[0].legs[4].line.name, 'RER A');
  const searches = s.upstream.filter((u) => u.includes('/journeys?')).map((u) => new URL(u));
  const sent = searches[0];
  assert.equal(sent.searchParams.get('from'), 'stop_area:IDFM:71803');
  assert.equal(sent.searchParams.get('to'), '2.238400;48.892400');
  assert.equal(sent.searchParams.get('datetime'), '20261128T085500');
  assert.equal(sent.searchParams.get('data_freshness'), 'realtime');
  assert.equal(sent.searchParams.get('count'), '6');
  // Plus de solutions : la même recherche sans la ligne principale de la meilleure (mêmes réponses ici : sans doublon).
  assert.ok(searches.length >= 2);
  assert.ok(searches.slice(1).every((u) => u.searchParams.get('forbidden_uris[]')?.startsWith('line:')));
  assert.equal(new Set(journeys.json.journeys.map((j) => j.id)).size, journeys.json.journeys.length);

  s.state.journeys = 'no-solution.json';
  const none = await s.get('/api/journeys?from=stop_area:IDFM:71803&to=48.8924,2.2384');
  assert.deepEqual([none.status, none.json.journeys.length, none.json.error], [200, 0, 'no_solution']);
  assert.equal((await s.get('/api/journeys?from=&to=48.8924,2.2384')).status, 400);

  const departures = await s.get('/api/departures?stop=stop_point:IDFM:463054&line=line:IDFM:C01379');
  assert.equal(departures.json.departures.length, 4);
  assert.equal(departures.json.departures[0].direction, 'Pont de Sèvres');
  assert.equal((await s.get('/api/departures?stop=stop_point:IDFM:463054&line=../../x')).status, 400);
  const board = await s.get('/api/departures?stop=stop_area:IDFM:71803');
  assert.equal(board.json.departures.length, 4);

  const traffic = await s.get('/api/traffic');
  assert.equal(traffic.status, 200);
  assert.equal(traffic.json.lines.length, 21);
  assert.equal(traffic.json.lines.find((l) => l.line.code === 'B').level, 'disrupted');
  assert.ok(s.upstream.every((u) => u.startsWith('https://prim.iledefrance-mobilites.fr/marketplace/')));
});

test('API : refuse les autres sites, garde un budget PRIM pour l\'app iPhone', async (t) => {
  const s = await start({ config: { webBudget: 2 } });
  t.after(s.close);
  const cross = await s.get('/api/places?q=gare', { 'sec-fetch-site': 'cross-site' });
  assert.equal(cross.status, 403);
  assert.equal((await s.get('/api/places?q=gare', { origin: 'https://ailleurs.example' })).status, 403);
  assert.equal((await s.get('/api/places?q=gare', { 'sec-fetch-site': 'same-origin' })).status, 200);
  assert.equal((await s.get('/api/places?q=gare')).status, 200, 'en cache : ne compte pas');
  assert.equal((await s.get('/api/journeys?from=stop_area:IDFM:71803&to=48.8924,2.2384')).status, 200);
  const over = await s.get('/api/journeys?from=stop_area:IDFM:71803&to=48.8924,2.2384');
  assert.equal(over.status, 503);
  assert.equal(over.json.error.code, 'budget');
});

test('API : partage de trajet créé par le serveur, mis à jour avec la clé d\'édition', async (t) => {
  const s = await start();
  t.after(s.close);
  const snapshot = { destination: 'La Défense', status: 'active', arrival: new Date().toISOString(), legs: [] };
  const created = await fetch(`${s.base}/api/share`, { method: 'POST', headers: { 'content-type': 'application/json' }, body: JSON.stringify(snapshot) });
  assert.equal(created.status, 201);
  const { id, editKey, url } = await created.json();
  assert.match(url, new RegExp(`/s/${id}$`));
  const updated = await fetch(`${s.base}/share/${id}`, {
    method: 'PUT', headers: { 'content-type': 'application/json', 'x-share-key': editKey }, body: JSON.stringify({ ...snapshot, headline: 'Auber' }),
  });
  assert.equal(updated.status, 200);
  assert.equal((await s.get(`/share/${id}.json`)).json.snapshot.headline, 'Auber');
});

test('site : app web servie à la même adresse, en-têtes de sécurité, adresses de l\'app', async (t) => {
  const s = await start();
  t.after(s.close);
  const page = await s.get('/', { accept: 'text/html,application/xhtml+xml' });
  assert.equal(page.status, 200);
  assert.match(page.text, /<div id="app">/);
  assert.match(page.headers.get('content-security-policy'), /default-src 'self'/);
  assert.equal(page.headers.get('cache-control'), 'no-cache');
  assert.equal((await s.get('/', { accept: 'text/html', 'if-none-match': page.headers.get('etag') })).status, 304);
  const json = await s.get('/');
  assert.equal(json.json.name, 'Mon Réseau IDF', 'l\'app et les outils gardent la réponse JSON');
  assert.equal(json.json.site, true);

  for (const path of ['/itineraires', '/itineraire/2', '/guidage', '/arret/stop_area:IDFM:71803?nom=Oberkampf', '/trafic', '/trafic/ligne?mode=bus&ligne=75&id=line%3AIDFM%3AC01110', '/reglages']) {
    assert.match((await s.get(path)).text, /<div id="app">/, `${path} : la page de l'app web`);
  }
  assert.equal((await s.get('/inconnu')).status, 404, 'adresse inconnue : introuvable, même avec le site');
  const asset = await s.get('/assets/app-abc123.js');
  assert.equal(asset.headers.get('cache-control'), 'public, max-age=31536000, immutable');
  assert.match(asset.headers.get('content-type'), /javascript/);
  assert.equal((await s.get('/assets/inconnu.js')).status, 404);
  const raw = (path) => new Promise((resolve, reject) => {
    request(`${s.base}${path}`, (res) => {
      let text = '';
      res.on('data', (c) => { text += c; });
      res.on('end', () => resolve({ status: res.statusCode, text }));
    }).on('error', reject).end();
  });
  assert.equal((await raw('/..%2F..%2Fetc%2Fpasswd')).status, 404, 'pas de sortie du dossier du site');
  assert.doesNotMatch((await raw('/../../etc/passwd')).text, /root:/);
  assert.equal((await s.get('/api/inconnu')).status, 404);
  assert.match((await s.get('/confidentialite')).text, /onfidentialit/);
  assert.equal((await s.get('/health')).json.ok, true);
});

test('site sans clé PRIM : l\'app web passe en démo', async (t) => {
  const s = await start({ relay: false });
  t.after(s.close);
  assert.equal((await s.get('/api/config')).json.live, false);
  const journeys = await s.get('/api/journeys?from=stop_area:IDFM:71803&to=48.8924,2.2384');
  assert.equal(journeys.status, 503);
  assert.equal(journeys.json.error.code, 'demo');
});
