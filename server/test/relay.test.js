import assert from 'node:assert/strict';
import { createServer } from 'node:http';
import { test } from 'node:test';
import { AppleAuth } from '../src/apple.js';
import { createApp } from '../src/app.js';
import { openStore } from '../src/db.js';
import { createRelay } from '../src/relay.js';

async function start() {
  const store = openStore(':memory:');
  const upstream = [];
  const fakeFetch = async (url) => {
    upstream.push(String(url));
    return new Response(JSON.stringify({ places: [{ id: 'stop_area:1', name: 'Châtelet' }] }), {
      status: 200, headers: { 'content-type': 'application/json' },
    });
  };
  const relay = createRelay({ store, primKey: 'cle-prim', appToken: 'jeton-app', fetch: fakeFetch });
  const apple = new AppleAuth({ clientIds: ['app'], fetch: async () => new Response('{}') });
  const server = createServer(createApp({ store, apple, relay }));
  await new Promise((resolve) => server.listen(0, '127.0.0.1', resolve));
  const base = `http://127.0.0.1:${server.address().port}`;
  return { base, upstream, close: () => new Promise((resolve) => server.close(resolve)) };
}

test('relais PRIM : jeton de l\'app exigé, clé ajoutée côté serveur, cache commun', async (t) => {
  const s = await start();
  t.after(s.close);
  assert.equal((await fetch(`${s.base}/v2/navitia/places?q=chatelet`)).status, 401);
  const headers = { 'x-ligne-token': 'jeton-app' };
  const first = await fetch(`${s.base}/v2/navitia/places?q=chatelet`, { headers });
  assert.equal(first.status, 200);
  assert.equal((await first.json()).places[0].name, 'Châtelet');
  assert.equal(first.headers.get('x-ligne-cache'), 'miss');
  const second = await fetch(`${s.base}/v2/navitia/places?q=chatelet`, { headers });
  assert.equal(second.headers.get('x-ligne-cache'), 'hit');
  assert.equal(s.upstream.length, 1, 'une seule requête à PRIM pour deux voyageurs');
  assert.match(s.upstream[0], /^https:\/\/prim\.iledefrance-mobilites\.fr\/marketplace\/v2\/navitia\/places\?q=chatelet$/);
  assert.equal((await fetch(`${s.base}/v2/navitia/autre`, { headers })).status, 404, 'route non autorisée');
});

test('relais : partage de trajet gardé dans SQLite, page publique', async (t) => {
  const s = await start();
  t.after(s.close);
  const snapshot = { destination: 'La Défense', status: 'active', arrival: new Date().toISOString(), legs: [] };
  const created = await fetch(`${s.base}/share`, {
    method: 'POST', headers: { 'x-ligne-token': 'jeton-app', 'content-type': 'application/json' }, body: JSON.stringify(snapshot),
  });
  assert.equal(created.status, 201);
  const { id, editKey, url } = await created.json();
  assert.match(url, new RegExp(`/s/${id}$`));
  const page = await fetch(`${s.base}/s/${id}`);
  assert.equal(page.status, 200);
  assert.match(await page.text(), /La Défense/);
  const stopped = await fetch(`${s.base}/share/${id}`, { method: 'DELETE', headers: { 'x-share-key': editKey } });
  assert.equal(stopped.status, 204);
  assert.equal((await fetch(`${s.base}/s/${id}`)).status, 404);
});
