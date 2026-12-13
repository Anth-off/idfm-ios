// Partage de trajet : l'app publie l'état de son trajet, un proche le suit
// sur une page web publique (/s/{id}), sans app ni iPhone.
//
// Stockage : Workers KV (liaison SHARES). Chaque trajet expire tout seul
// 24 h après sa dernière mise à jour (6 h une fois arrivé ou arrêté).

import { browserLanguage, pageLanguage, renderPage, renderMissingPage } from "./page.js";

const TTL_ACTIVE = 24 * 3600;
const TTL_DONE = 6 * 3600;
const MAX_BODY = 64 * 1024;
const ID_PATTERN = /^[A-Za-z0-9_-]{16,40}$/;
const STATUSES = new Set(["active", "arrived", "stopped"]);
const KINDS = new Set(["walk", "transit", "transfer", "wait"]);

function json(status, body, extraHeaders = {}) {
  return new Response(JSON.stringify(body), {
    status,
    headers: { "content-type": "application/json; charset=utf-8", "cache-control": "no-store", ...extraHeaders },
  });
}

function html(status, body) {
  return new Response(body, {
    status,
    headers: {
      "content-type": "text/html; charset=utf-8",
      "cache-control": "no-store",
      "x-robots-tag": "noindex, nofollow",
      "referrer-policy": "no-referrer",
    },
  });
}

function base64url(bytes) {
  let binary = "";
  for (const b of bytes) binary += String.fromCharCode(b);
  return btoa(binary).replace(/\+/g, "-").replace(/\//g, "_").replace(/=+$/, "");
}

export function randomToken(byteLength) {
  const bytes = new Uint8Array(byteLength);
  crypto.getRandomValues(bytes);
  return base64url(bytes);
}

async function sha256(text) {
  const digest = await crypto.subtle.digest("SHA-256", new TextEncoder().encode(text));
  return base64url(new Uint8Array(digest));
}

function safeEqual(a, b) {
  if (typeof a !== "string" || typeof b !== "string" || a.length !== b.length) return false;
  let diff = 0;
  for (let i = 0; i < a.length; i++) diff |= a.charCodeAt(i) ^ b.charCodeAt(i);
  return diff === 0;
}

// --- Nettoyage des données envoyées par l'app ---------------------------------

function str(value, max = 160) {
  return typeof value === "string" ? value.slice(0, max) : null;
}

function num(value, min = -Infinity, max = Infinity) {
  return typeof value === "number" && Number.isFinite(value) ? Math.min(max, Math.max(min, value)) : null;
}

function date(value) {
  if (typeof value !== "string") return null;
  const t = Date.parse(value);
  return Number.isNaN(t) ? null : new Date(t).toISOString();
}

function hex(value) {
  return typeof value === "string" && /^[0-9A-Fa-f]{6}$/.test(value) ? value.toUpperCase() : null;
}

function line(value) {
  if (!value || typeof value !== "object") return null;
  const code = str(value.code, 8);
  if (!code) return null;
  return {
    code,
    name: str(value.name, 40),
    color: hex(value.color) ?? "8A93A3",
    textColor: hex(value.textColor) ?? "FFFFFF",
    round: value.round === true,
  };
}

function point(value) {
  if (!Array.isArray(value) || value.length < 2) return null;
  const lat = num(value[0], -90, 90);
  const lon = num(value[1], -180, 180);
  return lat === null || lon === null ? null : [Math.round(lat * 1e5) / 1e5, Math.round(lon * 1e5) / 1e5];
}

function legs(value) {
  if (!Array.isArray(value)) return null;
  return value.slice(0, 16).map((leg) => ({
    kind: KINDS.has(leg?.kind) ? leg.kind : "walk",
    line: line(leg?.line),
    from: str(leg?.from, 80),
    to: str(leg?.to, 80),
    departure: date(leg?.departure),
    arrival: date(leg?.arrival),
    path: Array.isArray(leg?.path) ? leg.path.slice(0, 300).map(point).filter(Boolean) : [],
  }));
}

export function sanitize(input) {
  if (!input || typeof input !== "object") return null;
  const position = input.position && typeof input.position === "object"
    ? {
        lat: num(input.position.lat, -90, 90),
        lon: num(input.position.lon, -180, 180),
        estimated: input.position.estimated !== false,
      }
    : null;
  const snapshot = {
    v: 1,
    status: STATUSES.has(input.status) ? input.status : "active",
    sender: str(input.sender, 40),
    origin: str(input.origin, 80),
    destination: str(input.destination, 80),
    departure: date(input.departure),
    arrival: date(input.arrival),
    arrivalText: str(input.arrivalText, 8),
    delayMinutes: num(input.delayMinutes, -120, 600),
    phase: str(input.phase, 20),
    caption: str(input.caption, 80),
    headline: str(input.headline, 80),
    bigValue: str(input.bigValue, 6),
    bigUnit: str(input.bigUnit, 12),
    next: str(input.next, 120),
    line: line(input.line),
    progress: num(input.progress, 0, 1),
    position: position && position.lat !== null && position.lon !== null ? position : null,
    notice: str(input.notice, 160),
    demo: input.demo === true,
    // La langue de l'app de celui qui partage : celle de la page.
    language: pageLanguage(input.language),
    legs: legs(input.legs),
  };
  if (!snapshot.destination) return null;
  return snapshot;
}

async function readBody(request) {
  const text = await request.text();
  if (text.length > MAX_BODY) return { error: json(413, { error: "too_large", message: "Trajet trop volumineux." }) };
  try {
    return { value: JSON.parse(text) };
  } catch {
    return { error: json(400, { error: "bad_json", message: "Corps JSON invalide." }) };
  }
}

async function load(env, id) {
  const raw = await env.SHARES.get(`share:${id}`);
  return raw ? JSON.parse(raw) : null;
}

async function save(env, id, record) {
  const done = record.snapshot.status !== "active";
  await env.SHARES.put(`share:${id}`, JSON.stringify(record), { expirationTtl: done ? TTL_DONE : TTL_ACTIVE });
}

/** Renvoie une réponse pour les routes de partage, ou null si la requête ne les concerne pas. */
export async function handleShare(request, url, env) {
  const path = url.pathname;
  const isShare = path === "/share" || path.startsWith("/share/") || path.startsWith("/s/");
  if (!isShare) return null;

  if (!env.SHARES) {
    return path.startsWith("/s/")
      ? html(503, renderMissingPage("disabled", browserLanguage(request.headers.get("accept-language"))))
      : json(503, { error: "share_disabled", message: "Le partage n'est pas activé sur ce relais (liaison KV SHARES absente)." });
  }

  // Page publique suivie par le proche.
  const pageMatch = path.match(/^\/s\/([^/]+)$/);
  if (pageMatch) {
    if (request.method !== "GET" && request.method !== "HEAD") return json(405, { error: "method_not_allowed" });
    const id = pageMatch[1];
    const record = ID_PATTERN.test(id) ? await load(env, id) : null;
    if (!record) return html(404, renderMissingPage("gone", browserLanguage(request.headers.get("accept-language"))));
    return html(200, renderPage({ id, snapshot: record.snapshot, updatedAt: record.updatedAt }));
  }

  // Création par l'app.
  if (path === "/share") {
    if (request.method !== "POST") return json(405, { error: "method_not_allowed" });
    if (env.APP_TOKEN && !safeEqual(request.headers.get("x-ligne-token"), env.APP_TOKEN)) {
      return json(401, { error: "unauthorized", message: "Jeton d'application manquant ou invalide." });
    }
    const body = await readBody(request);
    if (body.error) return body.error;
    const snapshot = sanitize(body.value);
    if (!snapshot) return json(400, { error: "invalid", message: "Il manque au moins la destination." });
    const id = randomToken(16);
    const editKey = randomToken(24);
    const now = new Date().toISOString();
    await save(env, id, { keyHash: await sha256(editKey), snapshot, createdAt: now, updatedAt: now });
    return json(201, { id, editKey, url: `${url.origin}/s/${id}` });
  }

  const match = path.match(/^\/share\/([^/.]+)(\.json)?$/);
  if (!match || !ID_PATTERN.test(match[1])) return json(404, { error: "not_found" });
  const id = match[1];

  // Données lues par la page toutes les 15 s.
  if (match[2]) {
    if (request.method !== "GET") return json(405, { error: "method_not_allowed" });
    const record = await load(env, id);
    if (!record) return json(404, { error: "not_found", message: "Ce trajet n'est plus partagé." });
    return json(200, { snapshot: record.snapshot, updatedAt: record.updatedAt });
  }

  // Mise à jour et arrêt, réservés à l'app qui détient la clé d'édition.
  if (request.method !== "PUT" && request.method !== "DELETE") return json(405, { error: "method_not_allowed" });
  const record = await load(env, id);
  if (!record) return json(404, { error: "not_found" });
  const key = request.headers.get("x-share-key");
  if (!key || !safeEqual(await sha256(key), record.keyHash)) {
    return json(403, { error: "forbidden", message: "Clé de partage invalide." });
  }

  if (request.method === "DELETE") {
    await env.SHARES.delete(`share:${id}`);
    return new Response(null, { status: 204 });
  }

  const body = await readBody(request);
  if (body.error) return body.error;
  const snapshot = sanitize(body.value);
  if (!snapshot) return json(400, { error: "invalid", message: "Il manque au moins la destination." });
  // Le tracé ne change pas : l'app ne le renvoie pas à chaque mise à jour.
  if (!snapshot.legs) snapshot.legs = record.snapshot.legs;
  record.snapshot = snapshot;
  record.updatedAt = new Date().toISOString();
  await save(env, id, record);
  return json(200, { ok: true, updatedAt: record.updatedAt });
}
