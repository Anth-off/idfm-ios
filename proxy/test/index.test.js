import { test } from "node:test";
import assert from "node:assert/strict";
import { handle, matchRoute, UPSTREAM } from "../src/index.js";

const env = { PRIM_API_KEY: "test-key", APP_TOKEN: "app-token" };

function memoryCache() {
  const store = new Map();
  return {
    store,
    async match(req) {
      const hit = store.get(req.url);
      return hit ? hit.clone() : undefined;
    },
    async put(req, res) {
      store.set(req.url, res);
    },
  };
}

function recorder(body = { ok: true }, status = 200) {
  const calls = [];
  const fetch = async (url, init) => {
    calls.push({ url, init });
    return new Response(JSON.stringify(body), { status, headers: { "content-type": "application/json" } });
  };
  return { calls, fetch };
}

function get(path, headers = { "x-ligne-token": "app-token" }) {
  return new Request(`https://relais.example${path}`, { headers });
}

test("autorise uniquement les routes utilisées par l'app", () => {
  assert.ok(matchRoute("/v2/navitia/places"));
  assert.ok(matchRoute("/v2/navitia/journeys"));
  assert.ok(matchRoute("/v2/navitia/stop_points/stop_point:IDFM:463054/lines/line:IDFM:C01379/departures"));
  assert.ok(matchRoute("/v2/navitia/stop_areas/stop_area:IDFM:71803/departures"));
  assert.ok(matchRoute("/v2/navitia/physical_modes/physical_mode:Metro/lines"));
  assert.ok(matchRoute("/stop-monitoring"));
  assert.equal(matchRoute("/v2/navitia/coverage"), null);
  assert.equal(matchRoute("/v2/navitia/stop_areas/../../secret/departures"), null);
  assert.equal(matchRoute("/v2/navitia/stop_areas/../departures"), null);
});

test("ajoute la clé PRIM et transmet la requête", async () => {
  const { calls, fetch } = recorder({ journeys: [] });
  const res = await handle(get("/v2/navitia/journeys?from=a&to=b"), env, null, { fetch, cache: memoryCache() });
  assert.equal(res.status, 200);
  assert.equal(calls.length, 1);
  assert.equal(calls[0].url, `${UPSTREAM}/v2/navitia/journeys?from=a&to=b`);
  assert.equal(calls[0].init.headers.apikey, "test-key");
  assert.equal(res.headers.get("cache-control"), "no-store");
  assert.deepEqual(await res.json(), { journeys: [] });
});

test("refuse un jeton d'application invalide", async () => {
  const { calls, fetch } = recorder();
  const res = await handle(get("/v2/navitia/places?q=x", { "x-ligne-token": "faux" }), env, null, { fetch });
  assert.equal(res.status, 401);
  assert.equal(calls.length, 0);
});

test("accepte toutes les requêtes quand aucun jeton n'est configuré", async () => {
  const { fetch } = recorder();
  const res = await handle(get("/v2/navitia/places?q=x", {}), { PRIM_API_KEY: "k" }, null, { fetch, cache: memoryCache() });
  assert.equal(res.status, 200);
});

test("refuse les routes inconnues et les méthodes autres que GET", async () => {
  const { calls, fetch } = recorder();
  const notFound = await handle(get("/v2/navitia/coverage/idfm"), env, null, { fetch });
  assert.equal(notFound.status, 404);
  const post = new Request("https://relais.example/v2/navitia/journeys", {
    method: "POST",
    headers: { "x-ligne-token": "app-token" },
    body: "{}",
  });
  assert.equal((await handle(post, env, null, { fetch })).status, 405);
  assert.equal(calls.length, 0);
});

test("met en cache l'état des lignes", async () => {
  const cache = memoryCache();
  const { calls, fetch } = recorder({ lines: [] });
  const path = "/v2/navitia/physical_modes/physical_mode:Metro/lines?depth=0";
  const first = await handle(get(path), env, null, { fetch, cache });
  assert.equal(first.headers.get("x-ligne-cache"), "miss");
  const second = await handle(get(path), env, null, { fetch, cache });
  assert.equal(second.headers.get("x-ligne-cache"), "hit");
  assert.deepEqual(await second.json(), { lines: [] });
  assert.equal(calls.length, 1);
});

test("traduit un refus de clé PRIM en erreur claire", async () => {
  const { fetch } = recorder({ message: "Invalid key" }, 401);
  const res = await handle(get("/v2/navitia/places?q=x"), env, null, { fetch, cache: memoryCache() });
  assert.equal(res.status, 502);
  assert.equal((await res.json()).error, "upstream_auth");
});

test("signale une clé manquante sur le relais", async () => {
  const res = await handle(get("/v2/navitia/places?q=x"), { APP_TOKEN: "app-token" }, null, { fetch: recorder().fetch });
  assert.equal(res.status, 500);
});

test("quota PRIM atteint : la dernière réponse connue plutôt qu'une erreur", async () => {
  const cache = memoryCache();
  const path = "/stop-monitoring?MonitoringRef=STIF:StopPoint:Q:22101:";
  const ok = recorder({ Siri: { passages: 2 } });
  const first = await handle(get(path), env, null, { fetch: ok.fetch, cache });
  assert.equal(first.status, 200);
  // Le cache de 20 s a expiré ; PRIM refuse ensuite (quota).
  for (const key of [...cache.store.keys()]) if (!key.includes("ligne-secours")) cache.store.delete(key);
  const refused = recorder({ message: "quota" }, 429);
  const second = await handle(get(path), env, null, { fetch: refused.fetch, cache });
  assert.equal(second.status, 200);
  assert.equal(second.headers.get("x-ligne-cache"), "stale");
  assert.equal(second.headers.get("cache-control"), "no-store");
  assert.deepEqual(await second.json(), { Siri: { passages: 2 } });
  // PRIM injoignable ou en erreur : pareil.
  const down = async () => { throw new Error("réseau"); };
  assert.equal((await handle(get(path), env, null, { fetch: down, cache })).headers.get("x-ligne-cache"), "stale");
  const broken = recorder({ message: "erreur" }, 503);
  assert.equal((await handle(get(path), env, null, { fetch: broken.fetch, cache })).headers.get("x-ligne-cache"), "stale");
});

test("sans copie de secours, le quota atteint reste une erreur 429", async () => {
  const refused = recorder({ message: "quota" }, 429);
  const res = await handle(get("/stop-monitoring?MonitoringRef=STIF:StopPoint:Q:1:"), env, null, { fetch: refused.fetch, cache: memoryCache() });
  assert.equal(res.status, 429);
  const journeys = await handle(get("/v2/navitia/journeys?from=a&to=b"), env, null, { fetch: refused.fetch, cache: memoryCache() });
  assert.equal(journeys.status, 429, "les itinéraires ne sont jamais servis de mémoire");
});

test("la copie de secours est gardée plus longtemps que le cache", async () => {
  const cache = memoryCache();
  const { fetch } = recorder({ lines: [] });
  await handle(get("/v2/navitia/physical_modes/physical_mode:Metro/lines?depth=0"), env, null, { fetch, cache });
  const keys = [...cache.store.keys()];
  assert.equal(keys.length, 2);
  const backup = cache.store.get(keys.find((key) => key.includes("ligne-secours=1")));
  assert.equal(backup.headers.get("cache-control"), `public, max-age=${6 * 3600}`);
});

test("prochains passages : une seule requête PRIM par gare, chaque ligne ne reçoit que ses passages", async () => {
  const cache = memoryCache();
  const visit = (line, name) => ({ MonitoredVehicleJourney: { LineRef: { value: line }, VehicleJourneyName: [{ value: name }] } });
  const { calls, fetch } = recorder({ Siri: { ServiceDelivery: { StopMonitoringDelivery: [{ MonitoredStopVisit: [
    visit("STIF:Line::C01742:", "NEGE44"), visit("STIF:Line::C01728:", "ROPE12"), visit("STIF:Line::C01742:", "QIKY12"),
  ] }] } } });
  const names = async (res) => (await res.json()).Siri.ServiceDelivery.StopMonitoringDelivery[0].MonitoredStopVisit
    .map((v) => v.MonitoredVehicleJourney.VehicleJourneyName[0].value);
  const rerA = await handle(get("/stop-monitoring?MonitoringRef=STIF:StopArea:SP:470195:&LineRef=STIF:Line::C01742:"), env, null, { fetch, cache });
  assert.deepEqual(await names(rerA), ["NEGE44", "QIKY12"]);
  assert.equal(calls.length, 1);
  assert.ok(!calls[0].url.includes("LineRef"), "la ligne n'est pas envoyée à PRIM");
  const rerD = await handle(get("/stop-monitoring?MonitoringRef=STIF:StopArea:SP:470195:&LineRef=STIF:Line::C01728:"), env, null, { fetch, cache });
  assert.equal(rerD.headers.get("x-ligne-cache"), "hit", "même gare : même réponse en cache");
  assert.deepEqual(await names(rerD), ["ROPE12"]);
  const all = await handle(get("/stop-monitoring?MonitoringRef=STIF:StopArea:SP:470195:"), env, null, { fetch, cache });
  assert.equal(all.headers.get("x-ligne-cache"), "hit", "sans ligne (voies des trains) : toujours la même réponse");
  assert.equal((await names(all)).length, 3);
  assert.equal(calls.length, 1);
});
