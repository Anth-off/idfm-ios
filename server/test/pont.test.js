import { test } from "node:test";
import assert from "node:assert/strict";
import { createHash } from "node:crypto";
import { OUTILS, Pont, cheminSansCle, stockagePont } from "../src/pont.js";
import { setup } from "./helpers.js";

const CODE = "code-de-test-0123456789";
const JETON = "jeton-admin-de-test-0123456789";
const sha = (t) => createHash("sha256").update(t).digest("hex");
const nouveauPont = (code = CODE, stock = stockagePont(":memory:"), jeton = JETON) =>
  new Pont({ storage: stock }, { HASH_INSTALLATION: sha(code), JETON_ADMIN: jeton }, { base: "/pont" });

function appel(pont, chemin, { method = "GET", corps, cle } = {}) {
  const headers = { "Content-Type": "application/json", Accept: "application/json, text/event-stream" };
  if (cle) headers.Authorization = `Bearer ${cle}`;
  return pont.fetch(new Request(`https://pont.test/pont${chemin}`, { method, headers, body: corps === undefined ? undefined : JSON.stringify(corps) }));
}

// Le pont installé, et une session de Claude reliée comme le fait la CI (empreinte de sa clé, jeton d'administration).
async function installe() {
  const pont = nouveauPont();
  const r = await appel(pont, "/installer", { method: "POST", corps: { code: CODE } });
  assert.equal(r.status, 200);
  const cle_claude = "pc_cle_de_la_session_de_test_0123456789";
  assert.equal((await appel(pont, "/admin/cle-claude", { method: "POST", cle: JETON, corps: { empreinte: sha(cle_claude) } })).status, 200);
  return { pont, ...(await r.json()), cle_claude };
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
  assert.equal(d.cle_claude, undefined, "plus de clé de secours pour Claude : les sessions se relient par la CI");
  assert.equal((await appel(pont, "/installer", { method: "POST", corps: { code: CODE } })).status, 409);
  assert.deepEqual(await (await appel(pont, "/sante")).json(), { ok: true, installe: true, version: "2.0.0" });
});

test("un nouveau lien réinstalle et remplace les clés", async () => {
  const stock = stockagePont(":memory:");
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
  assert.deepEqual(liste.result.tools.map((o) => o.name), ["etat_claude", "suivre_claude", "envoyer_instruction", "suivi_instructions", "lancer_claude"]);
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
  assert.deepEqual(debut.structuredContent.entrees.map((e) => e.texte), ["Pont installé.", "Nouvelle session de Claude reliée au pont (S1)."]);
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
  assert.match(suivi.content[0].text, /faite \(urgente\) \(prise par S1\) — Commence par le métro\n {3}↳ Claude : Fait, tests verts\./);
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
  const suivi = await (await appel(pont, "/suivi")).text();
  assert.match(suivi, /Claude en direct/);
  assert.match(suivi, /Dans une nouvelle session/);
  assert.match(suivi, /Actions une à une/);
  assert.equal(accueil.headers.get("access-control-allow-origin"), "*");
  assert.equal((await appel(pont, "/inconnu")).status, 404);
  const options = await appel(pont, "/mcp", { method: "OPTIONS" });
  assert.equal(options.status, 204);
  assert.match(options.headers.get("access-control-allow-headers"), /Mcp-Session-Id/);
});

test("la clé de Claude passe aussi par l'en-tête X-Pont-Key", async () => {
  const { pont, cle_claude } = await installe();
  const r = await pont.fetch(new Request("https://pont.test/pont/claude/journal", {
    method: "POST", headers: { "Content-Type": "application/json", "X-Pont-Key": cle_claude }, body: JSON.stringify({ texte: "Bonjour" }),
  }));
  assert.equal(r.status, 200);
  assert.equal((await r.json()).id, 3, "après « Pont installé. » et la liaison de la session");
});

test("écritures simultanées : aucun numéro en double", async () => {
  const { pont, cle_agent, cle_claude } = await installe();
  await Promise.all(Array.from({ length: 20 }, (_, i) => (i % 2
    ? journal(pont, cle_claude, { texte: `Étape ${i}` })
    : outil(pont, cle_agent, "envoyer_instruction", { texte: `Instruction ${i}` }))));
  const { entrees } = (await outil(pont, cle_agent, "suivre_claude", { limite: 100 })).structuredContent;
  assert.equal(entrees.length, 22, "installation, liaison de la session, puis les 20 écritures");
  assert.equal(new Set(entrees.map((e) => e.id)).size, 22);
  assert.equal((await outil(pont, cle_agent, "suivi_instructions", { limite: 50 })).structuredContent.instructions.length, 10);
});

test("hors de /pont : introuvable ; journal du serveur sans la clé", async () => {
  const pont = nouveauPont();
  const r = await pont.fetch(new Request("https://pont.test/pontage"));
  assert.equal(r.status, 404);
  assert.equal(cheminSansCle("/pont/mcp/pa_secret123"), "/pont/mcp/…");
});

test("serveur complet : le pont répond sous /pont, la clé n'apparaît pas au journal", async () => {
  const lignes = [];
  const pont = nouveauPont();
  const { call, close } = await setup({ deps: { pont, log: (l) => lignes.push(l) } });
  try {
    const sante = await call("GET", "/pont/sante");
    assert.equal(sante.status, 200);
    assert.equal(sante.body.installe, false);
    const install = await call("POST", "/pont/installer", { body: { code: CODE } });
    assert.equal(install.status, 200);
    const agent = install.body.cle_agent;
    const init = await call("POST", `/pont/mcp/${agent}`, { body: { jsonrpc: "2.0", id: 1, method: "initialize", params: { protocolVersion: "2025-06-18" } } });
    assert.equal(init.body.result.serverInfo.name, "pont-claude");
    await call("POST", "/pont/mcp/pa_mauvaise_cle_0123456789", { body: { jsonrpc: "2.0", id: 1, method: "ping" } });
    assert.ok(lignes.some((l) => l.startsWith("POST /pont/mcp/… 401")));
    assert.ok(lignes.every((l) => !l.includes(agent) && !l.includes("pa_mauvaise")));
  } finally {
    await close();
  }
});

test("une session de Claude se relie avec l'empreinte de sa clé, envoyée par la CI", async () => {
  const stock = stockagePont(":memory:");
  const jeton = "jeton-admin-de-test-0123456789";
  const pont = new Pont({ storage: stock }, { HASH_INSTALLATION: sha(CODE), JETON_ADMIN: jeton }, { base: "/pont" });
  const { cle_agent } = await (await appel(pont, "/installer", { method: "POST", corps: { code: CODE } })).json();
  const cleSession = "pc_cle_creee_par_la_session_0123456789";
  // Jeton absent ou faux, empreinte invalide : refusé.
  assert.equal((await appel(pont, "/admin/cle-claude", { method: "POST", corps: { empreinte: sha(cleSession) } })).status, 401);
  assert.equal((await appel(pont, "/admin/cle-claude", { method: "POST", cle: "faux", corps: { empreinte: sha(cleSession) } })).status, 401);
  assert.equal((await appel(pont, "/admin/cle-claude", { method: "POST", cle: jeton, corps: { empreinte: "abc" } })).status, 400);
  assert.equal((await appel(pont, "/claude/journal", { method: "POST", cle: cleSession, corps: { texte: "trop tôt" } })).status, 401);
  // Bon jeton : la clé de la session marche, celle de l'agent reste valable.
  assert.equal((await appel(pont, "/admin/cle-claude", { method: "POST", cle: jeton, corps: { empreinte: sha(cleSession) } })).status, 200);
  assert.equal((await appel(pont, "/claude/journal", { method: "POST", cle: cleSession, corps: { texte: "Je suis là" } })).status, 200);
  const fil = (await outil(pont, cle_agent, "suivre_claude")).structuredContent.entrees.map((e) => e.texte);
  assert.deepEqual(fil.slice(-2), ["Nouvelle session de Claude reliée au pont (S1).", "Je suis là"]);
  // La clé de Claude ne sert pas d'adresse MCP.
  assert.equal((await appel(pont, "/mcp", { method: "POST", cle: cleSession, corps: { jsonrpc: "2.0", id: 1, method: "ping" } })).status, 401);
  // Sans jeton configuré : enregistrement fermé.
  assert.equal((await appel(nouveauPont(CODE, stockagePont(":memory:"), null), "/admin/cle-claude", { method: "POST", cle: jeton, corps: { empreinte: sha(cleSession) } })).status, 503);
});

test("une session de Claude reliée publie avant même l'installation", async () => {
  const jeton = "jeton-admin-de-test-0123456789";
  const pont = new Pont({ storage: stockagePont(":memory:") }, { HASH_INSTALLATION: sha(CODE), JETON_ADMIN: jeton }, { base: "/pont" });
  const cleSession = "pc_cle_creee_par_la_session_0123456789";
  await appel(pont, "/admin/cle-claude", { method: "POST", cle: jeton, corps: { empreinte: sha(cleSession) } });
  assert.equal((await appel(pont, "/claude/journal", { method: "POST", cle: cleSession, corps: { texte: "Déjà là" } })).status, 200);
  assert.equal((await appel(pont, "/mcp/pa_0123456789abcdef0123", { method: "POST", corps: { jsonrpc: "2.0", id: 1, method: "ping" } })).status, 401);
  const { cle_agent } = await (await appel(pont, "/installer", { method: "POST", corps: { code: CODE } })).json();
  const fil = (await outil(pont, cle_agent, "suivre_claude")).structuredContent.entrees.map((e) => e.texte);
  assert.ok(fil.includes("Déjà là"));
});

test("l'ancienne clé de secours de Claude, d'avant la liaison par la CI, est refusée", async () => {
  const stock = stockagePont(":memory:");
  const ancienne = "pc_ancienne_cle_de_secours_0123456789";
  await stock.put("cles", { agent: sha("pa_agent_0123456789abcdef"), claude: sha(ancienne), lien: sha(CODE), creees: 0 });
  const pont = nouveauPont(CODE, stock);
  assert.equal((await appel(pont, "/claude/journal", { method: "POST", cle: ancienne, corps: { texte: "Usurpation" } })).status, 401);
  assert.deepEqual((await rpc(pont, "pa_agent_0123456789abcdef", "ping", {})).result, {}, "la clé de l'agent reste valable");
});

// ---- Sessions, actions, lancement automatique (pont permanent) ----

// Le pont avec le lancement automatique configuré ; « appels » garde chaque déclenchement reçu par le faux fetch.
function pontAvecLancement({ statut = 200, corps, env = {} } = {}) {
  const appels = [];
  const reponse = corps ?? {
    type: "routine_fire", claude_code_session_id: "session_01ABCDEFGHJK", claude_code_session_url: "https://claude.ai/code/session_01ABCDEFGHJK",
  };
  const faux = async (url, options) => {
    appels.push({ url, options, corps: JSON.parse(options.body) });
    if (statut === "panne") throw new TypeError("fetch failed");
    return new Response(JSON.stringify(reponse), { status: statut, headers: { "Content-Type": "application/json" } });
  };
  const pont = new Pont({ storage: stockagePont(":memory:") }, {
    HASH_INSTALLATION: sha(CODE),
    JETON_ADMIN: JETON,
    ROUTINE_URL: "https://api.anthropic.com/v1/claude_code/routines/trig_0123456789abcdef/fire",
    ROUTINE_TOKEN: "jeton-du-declencheur-de-test",
    ADRESSE: "https://pont.test/pont",
    ...env,
  }, { base: "/pont", fetch: faux });
  return { pont, appels };
}

const installer = async (pont) => (await (await appel(pont, "/installer", { method: "POST", corps: { code: CODE } })).json()).cle_agent;
const ticketDe = (a) => a.corps.text.match(/Ticket du pont : (pt_\S+)/)[1];
const relier = (pont, cle) => appel(pont, "/admin/cle-claude", { method: "POST", cle: JETON, corps: { empreinte: sha(cle) } }).then((r) => r.json());
const AUTRE = "pc_cle_de_la_seconde_session_0123456789";

test("sessions : chacune son numéro, ses actions et sa présence ; filtres du journal", async () => {
  const { pont, cle_agent, cle_claude } = await installe();
  assert.equal((await relier(pont, AUTRE)).session, "S2");
  const { curseur } = (await outil(pont, cle_agent, "suivre_claude")).structuredContent;
  // Les crochets de S1 envoient ses actions par lot : texte coupé à 300 caractères, vides écartés.
  const lot = await (await appel(pont, "/claude/actions", {
    method: "POST", cle: cle_claude, corps: { actions: ["Lit server/src/pont.js", { texte: "Commande : lancer les tests" }, "x".repeat(400), ""] },
  })).json();
  assert.deepEqual([lot.notees, lot.session], [3, "S1"]);
  await journal(pont, AUTRE, { texte: "Je regarde le métro", etape: "Lecture" });
  const tout = (await outil(pont, cle_agent, "suivre_claude", { depuis: curseur })).structuredContent.entrees;
  assert.deepEqual(tout.map((e) => [e.session, e.type]), [["S1", "action"], ["S1", "action"], ["S1", "action"], ["S2", "etape"]]);
  assert.equal(tout[2].texte.length, 300);
  const etapes = (await outil(pont, cle_agent, "suivre_claude", { depuis: curseur, actions: false })).structuredContent;
  assert.deepEqual(etapes.entrees.map((e) => e.texte), ["Je regarde le métro"]);
  assert.equal(etapes.curseur, tout[3].id);
  assert.equal((await outil(pont, cle_agent, "suivre_claude", { depuis: curseur, session: "S1" })).structuredContent.entrees.length, 3);
  // État : deux sessions au travail, chacune avec son étape.
  const etat = await outil(pont, cle_agent, "etat_claude");
  assert.deepEqual(etat.structuredContent.sessions.map((s) => [s.id, s.presence]).sort(), [["S1", "au travail"], ["S2", "au travail"]]);
  assert.match(etat.content[0].text, /\nSessions : .*S2 au travail · Lecture/);
  assert.match(etat.content[0].text, /^Claude : au travail/);
  assert.equal((await outil(pont, cle_agent, "suivre_claude", { session: "S9" })).isError, true);
  // Sans « depuis » mais avec un filtre : les dernières étapes, et le curseur au bout du journal.
  const dernieres = (await outil(pont, cle_agent, "suivre_claude", { actions: false, limite: 1 })).structuredContent;
  assert.deepEqual(dernieres.entrees.map((e) => e.texte), ["Je regarde le métro"]);
  assert.equal(dernieres.curseur, tout[3].id);
  assert.match((await outil(pont, cle_agent, "suivre_claude", { depuis: curseur, limite: 2 })).content[0].text, /^#\d+ .+ S1 \[action\] Lit server\/src\/pont\.js/);
});

test("fin de session : les dernières actions partent sans prendre les instructions", async () => {
  const { pont, cle_agent, cle_claude } = await installe();
  await outil(pont, cle_agent, "envoyer_instruction", { texte: "Relis le fichier LISEZMOI" });
  const fin = await (await appel(pont, "/claude/actions", { method: "POST", cle: cle_claude, corps: { actions: ["Bash : tests"], prendre: false } })).json();
  assert.deepEqual([fin.notees, fin.instructions], [1, []]);
  const ensuite = await (await appel(pont, "/claude/instructions", { cle: cle_claude })).json();
  assert.deepEqual(ensuite.instructions.map((i) => i.texte), ["Relis le fichier LISEZMOI"]);
});

test("instruction pour une session : seule celle-ci la reçoit ; sans session, les urgentes d'abord", async () => {
  const { pont, cle_agent, cle_claude } = await installe();
  await relier(pont, AUTRE);
  await journal(pont, AUTRE, { texte: "Présente" });
  const envoi = await outil(pont, cle_agent, "envoyer_instruction", { texte: "Pour la deuxième", session: "S2" });
  assert.match(envoi.content[0].text, /^Instruction #1 envoyée\. La session S2 la lira/);
  assert.equal((await journal(pont, cle_claude, { texte: "S1 travaille" })).instructions.length, 0);
  const recues = (await journal(pont, AUTRE, { texte: "S2 travaille" })).instructions;
  assert.deepEqual(recues.map((i) => [i.id, i.session, i.prise_par]), [[1, "S2", "S2"]]);
  await outil(pont, cle_agent, "envoyer_instruction", { texte: "Normale" });
  await outil(pont, cle_agent, "envoyer_instruction", { texte: "Urgente", urgente: true });
  assert.deepEqual((await journal(pont, cle_claude, { texte: "S1 encore" })).instructions.map((i) => i.texte), ["Urgente", "Normale"]);
  assert.match((await outil(pont, cle_agent, "suivi_instructions")).content[0].text, /lue pour S2 — Pour la deuxième/);
  assert.equal((await outil(pont, cle_agent, "envoyer_instruction", { texte: "?", session: "S7" })).isError, true);
  // Une session hors ligne : l'instruction l'attend, l'agent le sait.
  const fiche = await pont.stock.get("s:0000000002");
  await pont.stock.put("s:0000000002", { ...fiche, vu: 1, action: 1 });
  assert.match((await outil(pont, cle_agent, "envoyer_instruction", { texte: "Plus tard", session: "S2" })).content[0].text, /La session S2 est hors ligne : l'instruction l'attendra/);
});

test("permanent : sans session joignable, le pont lance une session qui échange son ticket et lit l'instruction", async () => {
  const { pont, appels } = pontAvecLancement();
  const cle_agent = await installer(pont);
  const envoi = await outil(pont, cle_agent, "envoyer_instruction", { texte: "Corrige le test du métro" });
  assert.match(envoi.content[0].text, /^Instruction #1 envoyée\. Aucune session de Claude n'était connectée : le pont en lance une \(S1\)/);
  assert.deepEqual(envoi.structuredContent.lancement, { statut: "lancee", session: "S1", url: "https://claude.ai/code/session_01ABCDEFGHJK" });
  assert.equal(appels.length, 1);
  const { url, options, corps } = appels[0];
  assert.equal(url, "https://api.anthropic.com/v1/claude_code/routines/trig_0123456789abcdef/fire");
  assert.equal(options.headers.Authorization, "Bearer jeton-du-declencheur-de-test");
  assert.equal(options.headers["anthropic-version"], "2023-06-01");
  assert.match(corps.text, /^Ticket du pont : pt_[A-Za-z0-9_-]{40,}\nAdresse du pont : https:\/\/pont\.test\/pont\nSession : S1\nRaison : instruction #1/);
  assert.doesNotMatch(corps.text, /métro/, "le texte de l'instruction ne part pas avec le déclenchement");
  // Une deuxième instruction pendant le démarrage : pas de second lancement.
  assert.match((await outil(pont, cle_agent, "envoyer_instruction", { texte: "Et le bus" })).content[0].text, /Une session de Claude démarre déjà/);
  assert.equal(appels.length, 1);
  assert.equal((await outil(pont, cle_agent, "etat_claude")).structuredContent.sessions[0].presence, "démarrage");
  // La session lancée échange son ticket, une seule fois, et lit les deux instructions.
  const ticket = ticketDe(appels[0]);
  const r = await appel(pont, "/claude/ticket", { method: "POST", corps: { ticket } });
  assert.equal(r.status, 200);
  const { cle, session } = await r.json();
  assert.equal(session, "S1");
  assert.match(cle, /^pc_[A-Za-z0-9_-]{40,}$/);
  assert.equal((await appel(pont, "/claude/ticket", { method: "POST", corps: { ticket } })).status, 409);
  const { instructions } = await (await appel(pont, "/claude/instructions", { cle })).json();
  assert.deepEqual(instructions.map((i) => i.texte), ["Corrige le test du métro", "Et le bus"]);
  const fil = (await outil(pont, cle_agent, "suivre_claude", { limite: 10 })).structuredContent.entrees.map((e) => e.texte);
  assert.ok(fil.some((t) => t.startsWith("Session S1 lancée par le pont (instruction #1") && t.includes("https://claude.ai/code/session_01ABCDEFGHJK")));
  assert.ok(fil.includes("Session S1 reliée au pont : elle démarre."));
  assert.equal((await outil(pont, cle_agent, "etat_claude")).structuredContent.sessions[0].presence, "à l'écoute");
});

test("lancement : limite par heure, refus du déclencheur, panne, pas de configuration", async () => {
  const { pont, appels } = pontAvecLancement({ env: { LANCEMENTS_HEURE: "1" } });
  const cle_agent = await installer(pont);
  assert.equal((await outil(pont, cle_agent, "lancer_claude", { texte: "Tâche A" })).structuredContent.lancement.session, "S1");
  const refus = await outil(pont, cle_agent, "lancer_claude", { texte: "Tâche B" });
  assert.equal(refus.isError, true);
  assert.match(refus.content[0].text, /Limite de lancements atteinte \(1 par heure\)/);
  assert.equal(appels.length, 1);

  // Jeton révoqué : la session est close, l'instruction reste pour la suivante, et une autre instruction relance.
  const echec = pontAvecLancement({ statut: 401, corps: { type: "error", error: { type: "authentication_error", message: "invalid token" } } });
  const agent2 = await installer(echec.pont);
  const r = await outil(echec.pont, agent2, "lancer_claude", { texte: "Tâche C" });
  assert.equal(r.isError, true);
  assert.match(r.content[0].text, /Le lancement a échoué \(HTTP 401 : invalid token\)\. L'instruction #1 attendra/);
  const instr = (await outil(echec.pont, agent2, "suivi_instructions")).structuredContent.instructions[0];
  assert.deepEqual([instr.session, instr.statut], [undefined, "en_attente"]);
  assert.ok((await outil(echec.pont, agent2, "suivre_claude")).structuredContent.entrees.some((e) => e.texte.startsWith("Échec du lancement")));
  await outil(echec.pont, agent2, "envoyer_instruction", { texte: "Encore" });
  assert.equal(echec.appels.length, 2);

  const panne = pontAvecLancement({ statut: "panne" });
  const agent3 = await installer(panne.pont);
  assert.match((await outil(panne.pont, agent3, "envoyer_instruction", { texte: "Test" })).content[0].text, /le lancement d'une session a échoué \(connexion impossible\)/);

  // Sans jeton : rien ne part, et l'agent sait pourquoi.
  const sans = pontAvecLancement({ env: { ROUTINE_TOKEN: "" } });
  const agent4 = await installer(sans.pont);
  assert.match((await outil(sans.pont, agent4, "envoyer_instruction", { texte: "Test" })).content[0].text, /n'est pas encore configuré/);
  assert.equal((await outil(sans.pont, agent4, "lancer_claude", { texte: "Test" })).isError, true);
  assert.equal(sans.appels.length, 0);
  assert.equal((await outil(sans.pont, agent4, "etat_claude")).structuredContent.lancement_automatique, false);
  // Une adresse de déclencheur qui n'est pas celle d'Anthropic : refusée aussi.
  const ailleurs = pontAvecLancement({ env: { ROUTINE_URL: "https://exemple.test/v1/claude_code/routines/trig_0123456789/fire" } });
  assert.equal(ailleurs.pont.configurationLancement(), null);
});

test("ticket : invalide, inconnu, expiré", async () => {
  const { pont, appels } = pontAvecLancement();
  const cle_agent = await installer(pont);
  assert.equal((await appel(pont, "/claude/ticket", { method: "POST", corps: { ticket: "court" } })).status, 400);
  assert.equal((await appel(pont, "/claude/ticket", { method: "POST", corps: { ticket: "pt_" + "a".repeat(43) } })).status, 403);
  await outil(pont, cle_agent, "lancer_claude", { texte: "Tâche" });
  const lancements = await pont.stock.get("lancements");
  lancements[0].expire = Date.now() - 1;
  await pont.stock.put("lancements", lancements);
  assert.equal((await appel(pont, "/claude/ticket", { method: "POST", corps: { ticket: ticketDe(appels[0]) } })).status, 410);
  assert.ok(!JSON.stringify(lancements).includes(ticketDe(appels[0])), "la base ne garde que l'empreinte du ticket");
});

test("lancer_claude : une nouvelle session même si une autre travaille, avec l'instruction réservée", async () => {
  const { pont, appels } = pontAvecLancement();
  const cle_agent = await installer(pont);
  const cleS1 = "pc_cle_de_la_session_de_test_0123456789";
  await relier(pont, cleS1);
  await journal(pont, cleS1, { texte: "Au travail" });
  const r = await outil(pont, cle_agent, "lancer_claude", { texte: "Prépare la note de version" });
  assert.match(r.content[0].text, /^Session S2 lancée : elle lira l'instruction #1 en démarrant/);
  assert.equal(appels.length, 1);
  assert.equal((await journal(pont, cleS1, { texte: "Toujours là" })).instructions.length, 0, "réservée à la nouvelle session");
  const { cle } = await (await appel(pont, "/claude/ticket", { method: "POST", corps: { ticket: ticketDe(appels[0]), nom: "Note de version" } })).json();
  const { instructions } = await (await appel(pont, "/claude/instructions", { cle })).json();
  assert.deepEqual(instructions.map((i) => [i.texte, i.session]), [["Prépare la note de version", "S2"]]);
  const s2 = (await outil(pont, cle_agent, "etat_claude")).structuredContent.sessions.find((s) => s.id === "S2");
  assert.deepEqual([s2.nom, s2.origine], ["Note de version", "lancée par le pont"]);
});

test("suivre_claude sans les actions attend la prochaine étape", async () => {
  const { pont, cle_agent, cle_claude } = await installe();
  const { curseur } = (await outil(pont, cle_agent, "suivre_claude")).structuredContent;
  const debut = Date.now();
  const attente = outil(pont, cle_agent, "suivre_claude", { depuis: curseur, attendre: 5, actions: false });
  setTimeout(() => appel(pont, "/claude/actions", { method: "POST", cle: cle_claude, corps: { actions: ["Lit un fichier"] } }), 50);
  setTimeout(() => journal(pont, cle_claude, { texte: "Étape après l'action" }), 250);
  const r = (await attente).structuredContent;
  assert.deepEqual(r.entrees.map((e) => e.texte), ["Étape après l'action"]);
  assert.ok(Date.now() - debut < 3000);
});

test("session : nom, adresse, fin ; la même session reliée deux fois ferme l'ancienne fiche", async () => {
  const { pont, cle_agent, cle_claude } = await installe();
  const url = "https://claude.ai/code/session_01ABCDEFGHJK";
  const r = await (await appel(pont, "/claude/session", { method: "POST", cle: cle_claude, corps: { nom: "Bus et métro", url, etat: "attente" } })).json();
  assert.deepEqual([r.session.id, r.session.nom, r.session.url, r.session.presence], ["S1", "Bus et métro", url, "à l'écoute"]);
  // Le conteneur redémarre : nouvelle clé, nouvelle session, même adresse.
  await relier(pont, AUTRE);
  await appel(pont, "/claude/session", { method: "POST", cle: AUTRE, corps: { url, etat: "travail" } });
  let sessions = (await outil(pont, cle_agent, "etat_claude")).structuredContent.sessions;
  assert.equal(sessions.find((s) => s.id === "S1").presence, "terminée");
  await appel(pont, "/claude/session", { method: "POST", cle: AUTRE, corps: { etat: "terminee" } });
  sessions = (await outil(pont, cle_agent, "etat_claude")).structuredContent.sessions;
  assert.equal(sessions.find((s) => s.id === "S2").presence, "terminée");
  assert.ok((await outil(pont, cle_agent, "suivre_claude")).structuredContent.entrees.some((e) => e.texte === "Session S2 terminée."));
  assert.equal((await outil(pont, cle_agent, "etat_claude")).structuredContent.presence, "hors ligne");
  // Adresse qui n'est pas celle d'une session Claude : ignorée.
  const autre = await (await appel(pont, "/claude/session", { method: "POST", cle: cle_claude, corps: { url: "https://exemple.test/x" } })).json();
  assert.equal(autre.session.url, url);
});

test("une clé reliée avant les sessions reçoit la sienne à son premier passage", async () => {
  const stock = stockagePont(":memory:");
  const ancienne = "pc_cle_reliee_avant_les_sessions_0123456789";
  await stock.put("claudes", [{ empreinte: sha(ancienne), ajoutee: 0 }]);
  const pont = nouveauPont(CODE, stock);
  assert.equal((await journal(pont, ancienne, { texte: "Toujours là" })).session, "S1");
  assert.equal((await journal(pont, ancienne, { texte: "Encore" })).session, "S1");
});
