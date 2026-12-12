import { test } from "node:test";
import assert from "node:assert/strict";
import { createHash } from "node:crypto";
import worker, { Pont, OUTILS } from "../src/index.js";

// Stockage d'objet durable en mémoire (get/put/delete/list, comme Cloudflare).
class Stockage {
  constructor() { this.m = new Map(); }
  async get(k) { return structuredClone(this.m.get(k)); }
  async put(k, v) {
    if (typeof k === "object") for (const [a, b] of Object.entries(k)) this.m.set(a, structuredClone(b));
    else this.m.set(k, structuredClone(v));
  }
  async delete(k) { return this.m.delete(k); }
  async list({ prefix = "", start, limit = Infinity, reverse = false } = {}) {
    const cles = [...this.m.keys()].filter((k) => k.startsWith(prefix) && (start === undefined || k >= start)).sort();
    if (reverse) cles.reverse();
    return new Map(cles.slice(0, limit).map((k) => [k, structuredClone(this.m.get(k))]));
  }
}

const CODE = "code-de-test-0123456789";
const sha = (t) => createHash("sha256").update(t).digest("hex");
const nouveauPont = (code = CODE, stock = new Stockage()) => new Pont({ storage: stock }, { HASH_INSTALLATION: sha(code) });

function appel(pont, chemin, { method = "GET", corps, cle } = {}) {
  const headers = { "Content-Type": "application/json", Accept: "application/json, text/event-stream" };
  if (cle) headers.Authorization = `Bearer ${cle}`;
  return pont.fetch(new Request(`https://pont.test${chemin}`, { method, headers, body: corps === undefined ? undefined : JSON.stringify(corps) }));
}

async function installe() {
  const pont = nouveauPont();
  const r = await appel(pont, "/installer", { method: "POST", corps: { code: CODE } });
  assert.equal(r.status, 200);
  return { pont, ...(await r.json()) };
}

const rpc = async (pont, agent, method, params, id = 1) =>
  (await appel(pont, `/mcp/${agent}`, { method: "POST", corps: { jsonrpc: "2.0", id, method, params } })).json();
const outil = async (pont, agent, name, args = {}) => (await rpc(pont, agent, "tools/call", { name, arguments: args })).result;
const journal = (pont, claude, corps) => appel(pont, "/claude/journal", { method: "POST", cle: claude, corps }).then((r) => r.json());

test("installation : mauvais lien refusé, bon lien une seule fois", async () => {
  const pont = nouveauPont();
  assert.equal((await appel(pont, "/installer", { method: "POST", corps: { code: "faux" } })).status, 403);
  const r = await appel(pont, "/installer", { method: "POST", corps: { code: CODE } });
  const d = await r.json();
  assert.match(d.cle_agent, /^pa_[A-Za-z0-9_-]{40,}$/);
  assert.match(d.cle_claude, /^pc_[A-Za-z0-9_-]{40,}$/);
  assert.equal((await appel(pont, "/installer", { method: "POST", corps: { code: CODE } })).status, 409);
  assert.deepEqual(await (await appel(pont, "/sante")).json(), { ok: true, installe: true, version: "1.0.0" });
});

test("un nouveau lien réinstalle et remplace les clés", async () => {
  const stock = new Stockage();
  const premier = await (await appel(nouveauPont(CODE, stock), "/installer", { method: "POST", corps: { code: CODE } })).json();
  const pont = nouveauPont("autre-code-0123456789", stock);
  const second = await (await appel(pont, "/installer", { method: "POST", corps: { code: "autre-code-0123456789" } })).json();
  assert.notEqual(second.cle_agent, premier.cle_agent);
  assert.equal((await appel(pont, `/mcp/${premier.cle_agent}`, { method: "POST", corps: { jsonrpc: "2.0", id: 1, method: "ping" } })).status, 401);
  assert.deepEqual((await rpc(pont, second.cle_agent, "ping", {})).result, {});
});

test("MCP : initialisation, outils, clé obligatoire", async () => {
  const { pont, cle_agent, cle_claude } = await installe();
  const init = await rpc(pont, cle_agent, "initialize", { protocolVersion: "2025-06-18", capabilities: {}, clientInfo: { name: "t", version: "1" } });
  assert.equal(init.result.protocolVersion, "2025-06-18");
  assert.ok(init.result.capabilities.tools);
  assert.equal(init.result.serverInfo.name, "pont-claude");
  assert.equal((await rpc(pont, cle_agent, "initialize", { protocolVersion: "2099-01-01" })).result.protocolVersion, "2025-11-25");
  const liste = await rpc(pont, cle_agent, "tools/list", {});
  assert.deepEqual(liste.result.tools.map((o) => o.name), ["etat_claude", "suivre_claude", "envoyer_instruction", "suivi_instructions"]);
  for (const o of OUTILS) assert.equal(o.inputSchema.type, "object");
  // Clé absente, fausse, ou clé de Claude : refusé.
  assert.equal((await appel(pont, "/mcp", { method: "POST", corps: { jsonrpc: "2.0", id: 1, method: "ping" } })).status, 401);
  assert.equal((await appel(pont, "/mcp/pa_fausse_cle_0123456789", { method: "POST", corps: { jsonrpc: "2.0", id: 1, method: "ping" } })).status, 401);
  assert.equal((await appel(pont, "/mcp", { method: "POST", cle: cle_claude, corps: { jsonrpc: "2.0", id: 1, method: "ping" } })).status, 401);
  // La clé de l'agent en en-tête marche aussi.
  const r = await appel(pont, "/mcp", { method: "POST", cle: cle_agent, corps: { jsonrpc: "2.0", id: 7, method: "ping" } });
  assert.deepEqual(await r.json(), { jsonrpc: "2.0", id: 7, result: {} });
  // Méthode et outil inconnus.
  assert.equal((await rpc(pont, cle_agent, "inconnue", {})).error.code, -32601);
  assert.equal((await rpc(pont, cle_agent, "tools/call", { name: "rien" })).error.code, -32602);
});

test("MCP : notifications sans réponse, GET refusé, lot de requêtes", async () => {
  const { pont, cle_agent } = await installe();
  const notif = await appel(pont, `/mcp/${cle_agent}`, { method: "POST", corps: { jsonrpc: "2.0", method: "notifications/initialized" } });
  assert.equal(notif.status, 202);
  assert.equal(await notif.text(), "");
  assert.equal((await appel(pont, `/mcp/${cle_agent}`)).status, 405);
  const lot = await appel(pont, `/mcp/${cle_agent}`, {
    method: "POST",
    corps: [{ jsonrpc: "2.0", id: 1, method: "ping" }, { jsonrpc: "2.0", method: "notifications/initialized" }, { jsonrpc: "2.0", id: 2, method: "tools/list" }],
  });
  const reponses = await lot.json();
  assert.deepEqual(reponses.map((r) => r.id), [1, 2]);
});

test("Claude publie, l'agent suit avec le curseur", async () => {
  const { pont, cle_agent, cle_claude } = await installe();
  const debut = await outil(pont, cle_agent, "suivre_claude");
  assert.equal(debut.structuredContent.entrees.length, 1); // « Pont installé. »
  const curseur = debut.structuredContent.curseur;
  await journal(pont, cle_claude, { texte: "Je corrige le bus", tache: "Bus", etape: "Correction" });
  await journal(pont, cle_claude, { texte: "Tests : 281 sur 281", type: "resultat" });
  const suite = await outil(pont, cle_agent, "suivre_claude", { depuis: curseur });
  assert.deepEqual(suite.structuredContent.entrees.map((e) => e.texte), ["Je corrige le bus", "Tests : 281 sur 281"]);
  assert.equal(suite.structuredContent.etat.presence, "au travail");
  assert.equal(suite.structuredContent.etat.tache, "Bus");
  assert.match(suite.content[0].text, /\[résultat\] Tests : 281 sur 281/);
  const rien = await outil(pont, cle_agent, "suivre_claude", { depuis: suite.structuredContent.curseur });
  assert.equal(rien.structuredContent.entrees.length, 0);
  assert.equal(rien.structuredContent.curseur, suite.structuredContent.curseur);
  const etat = await outil(pont, cle_agent, "etat_claude");
  assert.match(etat.content[0].text, /^Claude : au travail · tâche : Bus · étape : Correction/);
});

test("suivre_claude attend la nouveauté suivante", async () => {
  const { pont, cle_agent, cle_claude } = await installe();
  const { curseur } = (await outil(pont, cle_agent, "suivre_claude")).structuredContent;
  const debut = Date.now();
  const attente = outil(pont, cle_agent, "suivre_claude", { depuis: curseur, attendre: 5 });
  setTimeout(() => journal(pont, cle_claude, { texte: "Nouvelle étape" }), 100);
  const r = await attente;
  assert.equal(r.structuredContent.entrees[0].texte, "Nouvelle étape");
  assert.ok(Date.now() - debut < 3000);
});

test("instructions : envoyées par l'agent, reçues par Claude, réponse suivie", async () => {
  const { pont, cle_agent, cle_claude } = await installe();
  const envoi = await outil(pont, cle_agent, "envoyer_instruction", { texte: "Commence par le métro", urgente: true });
  assert.match(envoi.content[0].text, /^Instruction #1 envoyée\. Claude n'est pas connecté/);
  assert.equal((await outil(pont, cle_agent, "etat_claude")).structuredContent.instructions_en_attente, 1);
  // Claude la reçoit en publiant une étape, une seule fois.
  const pub = await journal(pont, cle_claude, { texte: "Étape suivante" });
  assert.deepEqual(pub.instructions.map((i) => [i.id, i.texte, i.urgente, i.statut]), [[1, "Commence par le métro", true, "lue"]]);
  assert.equal((await journal(pont, cle_claude, { texte: "Encore" })).instructions.length, 0);
  // Il répond ; l'agent voit l'état et la réponse.
  const rep = await appel(pont, "/claude/instructions/1", { method: "POST", cle: cle_claude, corps: { statut: "faite", reponse: "Fait, tests verts." } });
  assert.equal(rep.status, 200);
  const suivi = await outil(pont, cle_agent, "suivi_instructions");
  assert.equal(suivi.structuredContent.instructions[0].statut, "faite");
  assert.match(suivi.content[0].text, /faite \(urgente\) — Commence par le métro\n {3}↳ Claude : Fait, tests verts\./);
  const fil = (await outil(pont, cle_agent, "suivre_claude", { limite: 10 })).structuredContent.entrees.map((e) => e.type);
  assert.deepEqual(fil.slice(-4), ["instruction", "etape", "etape", "reponse"]);
  // Statut inconnu, instruction absente, texte vide.
  assert.equal((await appel(pont, "/claude/instructions/1", { method: "POST", cle: cle_claude, corps: { statut: "bof" } })).status, 400);
  assert.equal((await appel(pont, "/claude/instructions/9", { method: "POST", cle: cle_claude, corps: { statut: "lue" } })).status, 404);
  assert.equal((await outil(pont, cle_agent, "envoyer_instruction", { texte: "  " })).isError, true);
});

test("Claude attend une instruction et la reçoit dès qu'elle arrive", async () => {
  const { pont, cle_agent, cle_claude } = await installe();
  const attente = appel(pont, "/claude/instructions?attendre=5", { cle: cle_claude }).then((r) => r.json());
  setTimeout(() => outil(pont, cle_agent, "envoyer_instruction", { texte: "Stop, priorité au métro" }), 100);
  const { instructions } = await attente;
  assert.equal(instructions[0].texte, "Stop, priorité au métro");
  const toutes = await (await appel(pont, "/claude/instructions?toutes=1", { cle: cle_claude })).json();
  assert.equal(toutes.instructions[0].statut, "lue");
});

test("chaque clé reste à sa place", async () => {
  const { pont, cle_agent } = await installe();
  assert.equal((await appel(pont, "/claude/journal", { method: "POST", cle: cle_agent, corps: { texte: "faux" } })).status, 401);
  assert.equal((await appel(pont, "/claude/journal", { method: "POST", corps: { texte: "faux" } })).status, 401);
  const avant = nouveauPont();
  assert.equal((await appel(avant, "/mcp/pa_0123456789abcdef0123", { method: "POST", corps: { jsonrpc: "2.0", id: 1, method: "ping" } })).status, 401);
});

test("pages et en-têtes", async () => {
  const pont = nouveauPont();
  const accueil = await appel(pont, "/");
  assert.match(await accueil.text(), /Pas encore installé/);
  assert.match(accueil.headers.get("content-security-policy"), /default-src 'none'/);
  assert.match(await (await appel(pont, "/installer")).text(), /Installer le pont/);
  assert.match(await (await appel(pont, "/suivi")).text(), /Claude en direct/);
  assert.equal(accueil.headers.get("access-control-allow-origin"), "*");
  assert.equal((await appel(pont, "/inconnu")).status, 404);
  const options = await worker.fetch(new Request("https://pont.test/mcp", { method: "OPTIONS" }), {});
  assert.equal(options.status, 204);
  assert.match(options.headers.get("access-control-allow-headers"), /Mcp-Session-Id/);
});
