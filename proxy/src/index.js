// Relais PRIM pour l'app Mon Réseau IDF.
//
// L'app n'embarque jamais la clé PRIM : elle appelle ce Worker, qui ajoute
// la clé côté serveur et ne laisse passer que les routes Navitia utilisées
// par l'app. Les réponses peu changeantes (lieux, état des lignes) sont
// mises en cache pour économiser le quota PRIM (1 000 requêtes/jour par défaut).

import { handleShare } from "./share.js";

export const UPSTREAM = "https://prim.iledefrance-mobilites.fr/marketplace";

// Routes autorisées, avec la durée de cache en secondes (0 = pas de cache) et celle de la copie de
// secours (`stale`) : si PRIM refuse (quota atteint) ou ne répond pas, le relais renvoie la dernière
// réponse connue plutôt qu'une erreur. Les passages gardent leurs heures : l'app s'en sert comme des
// horaires prévus, et repasse d'elle-même aux horaires théoriques quand ils sont trop anciens.
const SEGMENT = "[A-Za-z0-9:_.\\-]+";
export const ROUTES = [
  { pattern: new RegExp("^/v2/navitia/places$"), ttl: 3600, stale: 7 * 86400 },
  { pattern: new RegExp("^/v2/navitia/journeys$"), ttl: 0 },
  {
    pattern: new RegExp(`^/v2/navitia/stop_points/${SEGMENT}/lines/${SEGMENT}/(departures|arrivals)$`),
    ttl: 20,
    stale: 900,
  },
  { pattern: new RegExp(`^/v2/navitia/stop_areas/${SEGMENT}/departures$`), ttl: 20, stale: 900 },
  {
    pattern: new RegExp(`^/v2/navitia/physical_modes/physical_mode:[A-Za-z]+/lines$`),
    ttl: 300,
    stale: 6 * 3600,
  },
  // Prochains passages SIRI (métro, tram et navettes en temps réel ; voie et mission des trains).
  { pattern: new RegExp("^/stop-monitoring$"), ttl: 20, stale: 900 },
];

const MAX_QUERY_LENGTH = 1024;

function json(status, body, extraHeaders = {}) {
  return new Response(JSON.stringify(body), {
    status,
    headers: { "content-type": "application/json; charset=utf-8", ...extraHeaders },
  });
}

export function matchRoute(pathname) {
  if (pathname.split("/").some((segment) => segment === "." || segment === "..")) return null;
  return ROUTES.find((route) => route.pattern.test(pathname)) ?? null;
}

// « Prochains passages » d'une grande gare RER : 100 à 400 Ko pour toutes les lignes et les deux sens.
// L'app demande sa ligne (`LineRef`) : PRIM est interrogé pour la gare entière (une seule réponse en cache,
// partagée par toutes les lignes) et le relais ne renvoie que les passages de cette ligne, quelques Ko.
async function onlyLine(response, lineRef) {
  if (!lineRef || !response || !response.ok) return response;
  let data;
  try {
    data = await response.json();
  } catch {
    return json(502, { error: "upstream_invalid", message: "Réponse de PRIM illisible." });
  }
  for (const delivery of data?.Siri?.ServiceDelivery?.StopMonitoringDelivery ?? []) {
    if (Array.isArray(delivery?.MonitoredStopVisit)) {
      delivery.MonitoredStopVisit = delivery.MonitoredStopVisit
        .filter((visit) => visit?.MonitoredVehicleJourney?.LineRef?.value === lineRef);
    }
  }
  const headers = new Headers(response.headers);
  headers.delete("content-length");
  return new Response(JSON.stringify(data), { status: response.status, headers });
}

// Compare deux chaînes en temps constant pour ne pas révéler le jeton.
function safeEqual(a, b) {
  if (typeof a !== "string" || typeof b !== "string" || a.length !== b.length) return false;
  let diff = 0;
  for (let i = 0; i < a.length; i++) diff |= a.charCodeAt(i) ^ b.charCodeAt(i);
  return diff === 0;
}

export async function handle(request, env, ctx, deps = {}) {
  const fetchImpl = deps.fetch ?? fetch;
  const cache = deps.cache ?? (typeof caches !== "undefined" ? caches.default : null);

  if (request.method === "OPTIONS") return new Response(null, { status: 204 });

  const url = new URL(request.url);

  if (url.pathname === "/health") return json(200, { ok: true, share: Boolean(env.SHARES) });

  // Partage de trajet (page publique, création et mises à jour par l'app).
  const shared = await handleShare(request, url, env);
  if (shared) return shared;

  if (request.method !== "GET") {
    return json(405, { error: "method_not_allowed", message: "Seules les requêtes GET sont acceptées." });
  }

  if (env.APP_TOKEN) {
    const token = request.headers.get("x-ligne-token");
    if (!safeEqual(token, env.APP_TOKEN)) {
      return json(401, { error: "unauthorized", message: "Jeton d'application manquant ou invalide." });
    }
  }

  const route = matchRoute(url.pathname);
  if (!route) return json(404, { error: "not_found", message: "Route non prise en charge par le relais." });
  if (url.search.length > MAX_QUERY_LENGTH) {
    return json(414, { error: "query_too_long", message: "Paramètres de requête trop longs." });
  }

  if (!env.PRIM_API_KEY) {
    return json(500, { error: "missing_key", message: "PRIM_API_KEY n'est pas configurée sur le relais." });
  }

  // Prochains passages : la ligne demandée n'est pas envoyée à PRIM (voir `onlyLine`), et les paramètres sont
  // écrits toujours de la même façon pour que toutes les lignes d'une gare partagent la même réponse en cache.
  let lineRef = null;
  let search = url.search;
  if (url.pathname === "/stop-monitoring") {
    const params = new URLSearchParams(url.search);
    lineRef = params.get("LineRef");
    params.delete("LineRef");
    const rest = params.toString();
    search = rest ? `?${rest}` : "";
  }
  const upstreamURL = `${UPSTREAM}${url.pathname}${search}`;
  const cacheKey = new Request(upstreamURL, { method: "GET" });
  const staleKey = route.stale && cache
    ? new Request(`${upstreamURL}${search ? "&" : "?"}ligne-secours=1`, { method: "GET" })
    : null;
  // La dernière réponse connue (seulement la ligne demandée), sinon l'erreur.
  const orStale = async (error) => {
    const copy = staleKey ? await cache.match(staleKey) : undefined;
    if (!copy) return error;
    const stale = new Response(copy.body, copy);
    stale.headers.set("x-ligne-cache", "stale");
    stale.headers.set("cache-control", "no-store");
    return onlyLine(stale, lineRef);
  };

  if (route.ttl > 0 && cache) {
    const cached = await cache.match(cacheKey);
    if (cached) {
      const hit = new Response(cached.body, cached);
      hit.headers.set("x-ligne-cache", "hit");
      return onlyLine(hit, lineRef);
    }
  }

  let upstream;
  try {
    upstream = await fetchImpl(upstreamURL, {
      method: "GET",
      // En français : sans préférence, PRIM peut répondre en anglais (le fetch de Node annonce « accept-language: * »).
      headers: { apikey: env.PRIM_API_KEY, accept: "application/json", "accept-language": "fr" },
    });
  } catch (error) {
    return orStale(json(502, { error: "upstream_unreachable", message: "PRIM ne répond pas pour le moment." }));
  }

  if (upstream.status === 401 || upstream.status === 403) {
    return json(502, {
      error: "upstream_auth",
      message: "PRIM refuse la clé du relais. Vérifiez PRIM_API_KEY.",
    });
  }
  if (upstream.status === 429) {
    return orStale(json(429, { error: "quota", message: "Quota PRIM atteint. Réessayez plus tard." }, { "retry-after": "60" }));
  }
  if (upstream.status >= 500 && staleKey) {
    const stale = await orStale(null);
    if (stale) return stale;
  }

  const response = new Response(upstream.body, {
    status: upstream.status,
    headers: {
      "content-type": upstream.headers.get("content-type") ?? "application/json; charset=utf-8",
      "cache-control": route.ttl > 0 ? `public, max-age=${route.ttl}` : "no-store",
      "x-ligne-cache": "miss",
    },
  });

  if (route.ttl > 0 && cache && upstream.ok) {
    const puts = [cache.put(cacheKey, response.clone())];
    if (staleKey) {
      const backup = response.clone();
      puts.push(cache.put(staleKey, new Response(backup.body, {
        status: backup.status,
        headers: { "content-type": backup.headers.get("content-type"), "cache-control": `public, max-age=${route.stale}` },
      })));
    }
    const put = Promise.all(puts);
    if (ctx && typeof ctx.waitUntil === "function") ctx.waitUntil(put);
    else await put;
  }

  return onlyLine(response, lineRef);
}

export default {
  fetch(request, env, ctx) {
    return handle(request, env, ctx);
  },
};
