import { test } from "node:test";
import assert from "node:assert/strict";
import { handle } from "../src/index.js";
import { sanitize } from "../src/share.js";

function memoryKV() {
  const store = new Map();
  return {
    store,
    async get(key) { return store.has(key) ? store.get(key).value : null; },
    async put(key, value, options) { store.set(key, { value, options }); },
    async delete(key) { store.delete(key); },
  };
}

const snapshot = {
  status: "active",
  origin: "Oberkampf",
  destination: "La Défense <script>alert(1)</script>",
  departure: "2026-11-28T08:38:00Z",
  arrival: "2026-11-28T09:12:00Z",
  arrivalText: "9:12",
  phase: "riding",
  caption: "Descendez à",
  headline: "Havre-Caumartin",
  bigValue: "4",
  bigUnit: "arrêts",
  line: { code: "9", color: "D2D200", textColor: "000000", round: true },
  position: { lat: 48.871, lon: 2.335, estimated: true },
  progress: 0.42,
  legs: [{ kind: "transit", line: { code: "9", color: "D2D200", textColor: "000000", round: true }, from: "Oberkampf", to: "Havre-Caumartin", departure: "2026-11-28T08:38:00Z", arrival: "2026-11-28T08:56:00Z", path: [[48.864, 2.369], [48.873, 2.328]] }],
};

function request(method, path, { body, headers = {} } = {}) {
  return new Request(`https://relais.example${path}`, {
    method,
    headers: { "content-type": "application/json", ...headers },
    body: body === undefined ? undefined : JSON.stringify(body),
  });
}

async function create(env) {
  const res = await handle(request("POST", "/share", { body: snapshot, headers: { "x-ligne-token": "app" } }), env, null, {});
  assert.equal(res.status, 201);
  return res.json();
}

test("création, lecture, page, mise à jour et arrêt d'un trajet partagé", async () => {
  const env = { PRIM_API_KEY: "k", APP_TOKEN: "app", SHARES: memoryKV() };
  const { id, editKey, url } = await create(env);
  assert.match(id, /^[A-Za-z0-9_-]{20,}$/);
  assert.equal(url, `https://relais.example/s/${id}`);
  assert.equal(env.SHARES.store.get(`share:${id}`).options.expirationTtl, 24 * 3600);
  assert.ok(!env.SHARES.store.get(`share:${id}`).value.includes(editKey), "la clé d'édition n'est jamais stockée en clair");

  const data = await (await handle(request("GET", `/share/${id}.json`), env, null, {})).json();
  assert.equal(data.snapshot.headline, "Havre-Caumartin");
  assert.equal(data.snapshot.legs[0].path.length, 2);

  const page = await handle(request("GET", `/s/${id}`), env, null, {});
  assert.equal(page.status, 200);
  assert.equal(page.headers.get("x-robots-tag"), "noindex, nofollow");
  const html = await page.text();
  assert.ok(html.includes("En route vers La Défense &lt;script&gt;"), "titre échappé");
  assert.ok(!html.includes("<script>alert(1)</script>"), "aucune injection HTML");
  assert.ok(html.includes("\\u003cscript\\u003ealert(1)"), "JSON intégré échappé");

  const bad = await handle(request("PUT", `/share/${id}`, { body: snapshot, headers: { "x-share-key": "faux" } }), env, null, {});
  assert.equal(bad.status, 403);

  const update = { ...snapshot, legs: undefined, status: "arrived", headline: "La Défense" };
  const ok = await handle(request("PUT", `/share/${id}`, { body: update, headers: { "x-share-key": editKey } }), env, null, {});
  assert.equal(ok.status, 200);
  const after = await (await handle(request("GET", `/share/${id}.json`), env, null, {})).json();
  assert.equal(after.snapshot.status, "arrived");
  assert.equal(after.snapshot.legs.length, 1, "le tracé est conservé quand l'app ne le renvoie pas");
  assert.equal(env.SHARES.store.get(`share:${id}`).options.expirationTtl, 6 * 3600);

  const del = await handle(request("DELETE", `/share/${id}`, { headers: { "x-share-key": editKey } }), env, null, {});
  assert.equal(del.status, 204);
  const gone = await handle(request("GET", `/s/${id}`), env, null, {});
  assert.equal(gone.status, 404);
  assert.ok((await gone.text()).includes("plus partagé"));
});

test("création refusée sans jeton d'application", async () => {
  const env = { APP_TOKEN: "app", SHARES: memoryKV() };
  const res = await handle(request("POST", "/share", { body: snapshot }), env, null, {});
  assert.equal(res.status, 401);
  assert.equal(env.SHARES.store.size, 0);
});

test("partage indisponible sans stockage KV", async () => {
  const res = await handle(request("POST", "/share", { body: snapshot, headers: { "x-ligne-token": "app" } }), { APP_TOKEN: "app" }, null, {});
  assert.equal(res.status, 503);
  const page = await handle(request("GET", "/s/abcdefghijklmnopqrstuv"), { APP_TOKEN: "app" }, null, {});
  assert.equal(page.status, 503);
});

test("les données sont nettoyées", () => {
  const clean = sanitize({ destination: "X".repeat(500), line: { code: "9", color: "zzz" }, position: { lat: 999, lon: 2 }, legs: [{ kind: "teleport", path: [[1, 2], ["a", 3]] }] });
  assert.equal(clean.destination.length, 80);
  assert.equal(clean.line.color, "8A93A3");
  assert.equal(clean.position.lat, 90);
  assert.equal(clean.legs[0].kind, "walk");
  assert.equal(clean.legs[0].path.length, 1);
  assert.equal(sanitize({ origin: "sans destination" }), null);
});

test("la route des arrivées est autorisée, les routes PRIM restent protégées", async () => {
  const calls = [];
  const fetch = async (url) => { calls.push(url); return new Response("{}", { status: 200 }); };
  const env = { PRIM_API_KEY: "k", APP_TOKEN: "app" };
  const ok = await handle(request("GET", "/v2/navitia/stop_points/stop_point:IDFM:1/lines/line:IDFM:C1/arrivals?count=3", { headers: { "x-ligne-token": "app" } }), env, null, { fetch, cache: null });
  assert.equal(ok.status, 200);
  const denied = await handle(request("GET", "/v2/navitia/places?q=x"), env, null, { fetch, cache: null });
  assert.equal(denied.status, 401);
  assert.equal(calls.length, 1);
});

test("page dans la langue de l'app qui partage ; page introuvable dans celle du navigateur", async () => {
  const env = { APP_TOKEN: "app", SHARES: memoryKV() };
  const res = await handle(request("POST", "/share", { body: { ...snapshot, destination: "La Défense", language: "de" }, headers: { "x-ligne-token": "app" } }), env, null, {});
  const { id } = await res.json();
  const html = await (await handle(request("GET", `/s/${id}`), env, null, {})).text();
  assert.ok(html.includes('<html lang="de">'));
  assert.ok(html.includes("<title>Unterwegs nach La Défense</title>"));
  assert.ok(html.includes("Voraussichtliche Ankunft"));
  assert.ok(!html.includes("En route vers"), "plus de français dans la page");
  assert.ok(html.includes('"walkTo":"Zu Fuß nach {0}"'), "les textes de la page en direct suivent");

  assert.equal(sanitize({ ...snapshot, language: "it-IT" }).language, "it");
  assert.equal(sanitize({ ...snapshot, language: "pt" }).language, "fr", "langue non traduite : le français");
  assert.equal(sanitize(snapshot).language, "fr", "app plus ancienne : le français");

  const missing = await handle(request("GET", "/s/inconnu", { headers: { "accept-language": "it-IT,it;q=0.9,en;q=0.8" } }), env, null, {});
  assert.equal(missing.status, 404);
  const text = await missing.text();
  assert.ok(text.includes("Viaggio non disponibile"));
  assert.ok(text.includes('<html lang="it">'));
  const french = await (await handle(request("GET", "/s/inconnu", { headers: { "accept-language": "pt-BR,pt;q=0.9" } }), env, null, {})).text();
  assert.ok(french.includes("Trajet indisponible"));
});
