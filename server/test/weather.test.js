import assert from 'node:assert/strict';
import test from 'node:test';
import { Weather, weatherFromCode } from '../src/weather.js';
import { setup } from './helpers.js';

test('météo : codes de l\'OMM lus en pluie, neige ou brume', () => {
  assert.deepEqual(weatherFromCode(0), { kind: 'clear', intensity: 0 });
  assert.deepEqual(weatherFromCode(3, 0), { kind: 'clear', intensity: 0 });
  assert.deepEqual(weatherFromCode(63), { kind: 'rain', intensity: 0.6 });
  assert.deepEqual(weatherFromCode(75), { kind: 'snow', intensity: 0.9 });
  assert.deepEqual(weatherFromCode(95), { kind: 'rain', intensity: 0.85 });
  assert.deepEqual(weatherFromCode(45, 0, 150), { kind: 'fog', intensity: 1 });
  assert.deepEqual(weatherFromCode(45, 0, 3000), { kind: 'fog', intensity: 0.45 });
  // Une averse relevée avant que le code ne change.
  assert.deepEqual(weatherFromCode(2, 2), { kind: 'rain', intensity: 0.5 });
});

test('météo : une demande toutes les 10 minutes, l\'ancienne valeur en secours', async () => {
  const clock = { now: Date.parse('2026-12-06T10:00:00Z') };
  let calls = 0;
  let fail = false;
  const fetch = async () => {
    calls += 1;
    if (fail) throw new Error('réseau');
    return new Response(JSON.stringify({ current: { weather_code: 61, precipitation: 0.6, temperature_2m: 7.4, visibility: 9000 } }), { status: 200 });
  };
  const weather = new Weather({ fetch, now: () => clock.now });
  const [a, b] = await Promise.all([weather.current(), weather.current()]);
  assert.equal(calls, 1, 'une seule demande pour deux appels simultanés');
  assert.deepEqual(a, { kind: 'rain', intensity: 0.35, code: 61, temperature: 7.4, at: clock.now / 1000 });
  assert.equal(b, a);
  clock.now += 5 * 60_000;
  await weather.current();
  assert.equal(calls, 1, 'gardée 10 minutes');
  clock.now += 6 * 60_000;
  fail = true;
  assert.equal((await weather.current()).kind, 'rain', 'Open-Meteo en panne : l\'ancienne valeur');
  assert.equal(calls, 2);
  clock.now += 2 * 60 * 60_000;
  assert.equal((await weather.current()).kind, 'clear', 'trop vieille : un temps sec');
});

test('météo : route réservée à l\'app', async (t) => {
  const weather = { current: async () => ({ kind: 'snow', intensity: 0.6, code: 73, temperature: -1, at: 1 }) };
  const app = await setup({ config: { appToken: 'jeton-app' }, deps: { weather } });
  t.after(app.close);
  assert.equal((await app.call('GET', '/v1/weather')).status, 401);
  const ok = await app.call('GET', '/v1/weather', { headers: { 'x-ligne-token': 'jeton-app' } });
  assert.equal(ok.status, 200);
  assert.equal(ok.body.kind, 'snow');
});
