import assert from 'node:assert/strict';
import { mkdtempSync, readdirSync, rmSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { test } from 'node:test';
import { VOICES, VoiceError, Voices, instructions, voiceKey, voiceRequest } from '../src/voix.js';
import { setup } from './helpers.js';

const APP = { 'x-ligne-token': 'jeton-app' };
const MP3 = Buffer.from('ID3-faux-mp3');

/** Un faux OpenAI : note chaque demande, répond un MP3 (ou ce que `reply` décide). */
function fakeOpenAI(reply = () => new Response(MP3, { status: 200, headers: { 'content-type': 'audio/mpeg' } })) {
  const calls = [];
  const fetch = async (url, init) => {
    const body = JSON.parse(init.body);
    calls.push({ url: String(url), auth: init.headers.authorization, body });
    return reply(body, calls.length);
  };
  return { calls, fetch };
}

function tempDir() {
  return mkdtempSync(join(tmpdir(), 'voix-'));
}

test('une annonce lisible : texte nettoyé, langue de l\'app, ton fun seulement en français', () => {
  assert.deepEqual(voiceRequest({ text: '  Prochain arrêt :\n Châtelet.  ', lang: 'fr-FR', style: 'fun', voice: 'homme' }),
    { text: 'Prochain arrêt : Châtelet.', lang: 'fr', style: 'fun', voice: 'homme' });
  assert.deepEqual(voiceRequest({ text: 'Next stop: Châtelet.', lang: 'en', style: 'fun' }),
    { text: 'Next stop: Châtelet.', lang: 'en', style: 'normal', voice: 'femme' });
  assert.equal(voiceRequest({ text: '', lang: 'fr' }), null);
  assert.equal(voiceRequest({ text: 'x'.repeat(401), lang: 'fr' }), null);
  assert.equal(voiceRequest({ text: 'Olá', lang: 'pt' }), null, 'langue que l\'app ne parle pas');
  assert.equal(voiceRequest({ text: 42 }), null);
  assert.equal(voiceRequest({ text: 'Bonjour', lang: 'fr', voice: 'constructor' }).voice, 'femme');
  assert.match(instructions('fr', 'fun'), /Paris, France.*cheeky/);
  assert.match(instructions('de', 'fun'), /Hochdeutsch.*Calm/, 'le ton fun est réservé au français');
  assert.notEqual(voiceKey({ text: 'a', lang: 'fr', style: 'normal', voice: 'femme' }), voiceKey({ text: 'a', lang: 'fr', style: 'fun', voice: 'femme' }));
});

test('OpenAI n\'est payé qu\'une fois par phrase : la suivante vient du disque, même demandée en même temps', async () => {
  const dir = tempDir();
  try {
    const openai = fakeOpenAI();
    const voices = new Voices({ apiKey: 'sk-test', dir, fetch: openai.fetch });
    const request = { text: 'Prochain arrêt : Châtelet. Préparez-vous à descendre.', lang: 'fr', style: 'normal', voice: 'femme' };
    const [a, b] = await Promise.all([voices.speak(request), voices.speak(request)]);
    assert.deepEqual(a.audio, MP3);
    assert.deepEqual(b.audio, MP3);
    assert.equal(openai.calls.length, 1, 'deux demandes simultanées, un seul appel');
    const again = await voices.speak(request);
    assert.equal(again.cached, true);
    assert.equal(openai.calls.length, 1);
    const [call] = openai.calls;
    assert.equal(call.url, 'https://api.openai.com/v1/audio/speech');
    assert.equal(call.auth, 'Bearer sk-test');
    assert.equal(call.body.model, 'gpt-4o-mini-tts');
    assert.equal(call.body.voice, 'marin');
    assert.equal(call.body.response_format, 'mp3');
    assert.equal(call.body.input, request.text);
    assert.match(call.body.instructions, /French/);
    // Après un redémarrage : le fichier et le compteur du jour sont relus.
    const restarted = new Voices({ apiKey: 'sk-test', dir, fetch: openai.fetch });
    assert.equal((await restarted.speak(request)).cached, true);
    await restarted.prepare();
    assert.equal(restarted.usage.chars, [...request.text].length);
  } finally {
    rmSync(dir, { recursive: true, force: true });
  }
});

test('plafond du jour : au-delà, plus rien n\'est envoyé à OpenAI jusqu\'à minuit (heure de Paris)', async () => {
  const dir = tempDir();
  try {
    const clock = { now: Date.parse('2026-12-13T22:30:00Z') };
    const openai = fakeOpenAI();
    const voices = new Voices({ apiKey: 'sk-test', dir, fetch: openai.fetch, dailyChars: 30, now: () => clock.now });
    await voices.speak({ text: 'Vingt caractères pile', lang: 'fr', style: 'normal', voice: 'femme' });
    await assert.rejects(voices.speak({ text: 'Encore quinze car.', lang: 'fr', style: 'normal', voice: 'femme' }),
      (error) => error instanceof VoiceError && error.code === 'budget');
    assert.equal(openai.calls.length, 1);
    assert.equal(voices.exhausted, false, 'il reste 9 caractères');
    // Minuit passé à Paris (23 h UTC en hiver) : le compteur repart de zéro.
    clock.now = Date.parse('2026-12-13T23:05:00Z');
    await voices.speak({ text: 'Encore quinze car.', lang: 'fr', style: 'normal', voice: 'femme' });
    assert.equal(openai.calls.length, 2);
  } finally {
    rmSync(dir, { recursive: true, force: true });
  }
});

test('voix refusée par OpenAI : la voix de secours ; panne : erreur, et rien n\'est décompté', async () => {
  const dir = tempDir();
  try {
    const openai = fakeOpenAI((body) => (body.voice === 'cedar'
      ? new Response(JSON.stringify({ error: { message: 'Invalid value for voice', param: 'voice' } }), { status: 400 })
      : new Response(MP3, { status: 200 })));
    const voices = new Voices({ apiKey: 'sk-test', dir, fetch: openai.fetch });
    await voices.speak({ text: 'Bonjour', lang: 'fr', style: 'fun', voice: 'homme' });
    assert.deepEqual(openai.calls.map((c) => c.body.voice), ['cedar', VOICES.homme[1]]);
    await voices.speak({ text: 'Bonsoir', lang: 'fr', style: 'fun', voice: 'homme' });
    assert.equal(openai.calls.at(-1).body.voice, VOICES.homme[1], 'la voix refusée n\'est plus demandée');
    assert.equal(openai.calls.length, 3);

    const down = new Voices({ apiKey: 'sk-test', dir: join(dir, 'panne'), fetch: async () => new Response('{}', { status: 500 }) });
    await assert.rejects(down.speak({ text: 'Bonjour', lang: 'fr', style: 'normal', voice: 'femme' }),
      (error) => error instanceof VoiceError && error.code === 'upstream');
    assert.equal(down.usage.chars, 0);
    assert.equal(down.drainStats().failed, 1);
  } finally {
    rmSync(dir, { recursive: true, force: true });
  }
});

test('dossier trop gros : les fichiers les plus anciens partent', async () => {
  const dir = tempDir();
  try {
    const openai = fakeOpenAI(() => new Response(Buffer.alloc(400), { status: 200 }));
    const voices = new Voices({ apiKey: 'sk-test', dir, fetch: openai.fetch, maxBytes: 1000 });
    for (const text of ['un', 'deux', 'trois', 'quatre']) {
      await voices.speak({ text, lang: 'fr', style: 'normal', voice: 'femme' });
    }
    const files = readdirSync(dir).filter((name) => name.endsWith('.mp3'));
    assert.ok(files.length <= 2, `${files.length} fichiers gardés`);
    assert.ok(voices.bytes <= 1000);
  } finally {
    rmSync(dir, { recursive: true, force: true });
  }
});

test('API : réservée à l\'app, dit si les voix naturelles existent, renvoie un MP3', async () => {
  const dir = tempDir();
  const openai = fakeOpenAI();
  const voices = new Voices({ apiKey: 'sk-test', dir, fetch: openai.fetch });
  const app = await setup({ config: { appToken: 'jeton-app' }, deps: { voices } });
  const none = await setup({ config: { appToken: 'jeton-app' } });
  try {
    assert.equal((await app.call('GET', '/v1/voice')).status, 401, 'sans le jeton de l\'app');
    const status = await app.call('GET', '/v1/voice', { headers: APP });
    assert.deepEqual(status.body, { enabled: true, voices: ['femme', 'homme'] });
    assert.deepEqual((await none.call('GET', '/v1/voice', { headers: APP })).body, { enabled: false, voices: ['femme', 'homme'] });

    const response = await fetch(`${app.base}/v1/voice`, {
      method: 'POST',
      headers: { ...APP, 'content-type': 'application/json' },
      body: JSON.stringify({ text: 'Vous êtes arrivé à Châtelet. Bonne journée !', lang: 'fr', style: 'normal', voice: 'femme' }),
    });
    assert.equal(response.status, 200);
    assert.equal(response.headers.get('content-type'), 'audio/mpeg');
    assert.deepEqual(Buffer.from(await response.arrayBuffer()), MP3);

    assert.equal((await app.call('POST', '/v1/voice', { headers: APP, body: { text: '' } })).status, 400);
    const missing = await none.call('POST', '/v1/voice', { headers: APP, body: { text: 'Bonjour', lang: 'fr' } });
    assert.equal(missing.status, 503);
    assert.equal(missing.body.error.code, 'voice_unavailable');
  } finally {
    await app.close();
    await none.close();
    rmSync(dir, { recursive: true, force: true });
  }
});
