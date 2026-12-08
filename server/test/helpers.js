// Un serveur de test complet, avec de fausses clés Apple (on signe nous-mêmes les jetons d'identité).
import { generateKeyPairSync, sign } from 'node:crypto';
import { createServer } from 'node:http';
import { AppleAuth, base64url, sha256hex } from '../src/apple.js';
import { createApp } from '../src/app.js';
import { openStore } from '../src/db.js';

export const CLIENT_ID = 'com.anthoff.ligne';

export function identityToken(privateKey, claims, kid = 'cle-test') {
  const input = `${base64url(JSON.stringify({ alg: 'RS256', kid }))}.${base64url(JSON.stringify(claims))}`;
  return `${input}.${base64url(sign('RSA-SHA256', Buffer.from(input), privateKey))}`;
}

export async function setup({ clock = { now: Date.parse('2026-11-30T10:00:00Z') }, appleOptions = {}, config = {}, deps = {} } = {}) {
  const now = () => clock.now;
  const { privateKey, publicKey } = generateKeyPairSync('rsa', { modulusLength: 2048 });
  const jwk = { ...publicKey.export({ format: 'jwk' }), kid: 'cle-test', alg: 'RS256', use: 'sig' };
  const calls = [];
  const fakeFetch = async (url, init) => {
    calls.push({ url: String(url), body: init?.body ? String(init.body) : null });
    if (String(url).endsWith('/auth/keys')) return new Response(JSON.stringify({ keys: [jwk] }), { status: 200 });
    if (String(url).endsWith('/auth/token')) return new Response(JSON.stringify({ refresh_token: 'rafraichissement-123' }), { status: 200 });
    if (String(url).endsWith('/auth/revoke')) return new Response('', { status: 200 });
    return new Response('', { status: 404 });
  };
  const store = openStore(':memory:');
  const apple = new AppleAuth({ clientIds: [CLIENT_ID], fetch: fakeFetch, now, ...appleOptions });
  const server = createServer(createApp({ store, apple, config, now, ...deps }));
  await new Promise((resolve) => server.listen(0, '127.0.0.1', resolve));
  const base = `http://127.0.0.1:${server.address().port}`;

  async function call(method, path, { body, token, headers: extra = {} } = {}) {
    const headers = { ...extra };
    if (body !== undefined) headers['content-type'] = 'application/json';
    if (token) headers.authorization = `Bearer ${token}`;
    const response = await fetch(base + path, { method, headers, body: body === undefined ? undefined : JSON.stringify(body) });
    const text = await response.text();
    let json = null;
    try { json = text ? JSON.parse(text) : null; } catch { json = null; }
    return { status: response.status, body: json, text, headers: response.headers };
  }

  function token(claims = {}, { nonce = 'nonce-de-test', kid } = {}) {
    const seconds = Math.floor(now() / 1000);
    return identityToken(privateKey, {
      iss: 'https://appleid.apple.com', aud: CLIENT_ID, sub: 'utilisateur-apple-1', iat: seconds, exp: seconds + 600,
      nonce: sha256hex(nonce), email: 'abc@privaterelay.appleid.com', ...claims,
    }, kid);
  }

  async function signIn({ claims = {}, body = {}, nonce = 'nonce-de-test' } = {}) {
    return call('POST', '/v1/auth/apple', { body: { identityToken: token(claims, { nonce }), nonce, ...body } });
  }

  return { base, store, apple, call, token, signIn, calls, clock, close: () => new Promise((resolve) => server.close(resolve)) };
}

/** Un trajet tel que l'app l'encode (dates ISO 8601). */
export function tripData({ start, minutes = 35, origin = "Place d'Italie", destination = 'Dourdan', lines = [{ code: 'C', mode: 'rer', colorHex: 'F6C813' }] }) {
  const end = new Date(Date.parse(start) + minutes * 60_000).toISOString();
  return JSON.stringify({ id: `trajet-${start}`, start, end, origin, destination, lines, source: 'guidance', isBusOnly: false });
}
