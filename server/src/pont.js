// Pont MCP entre Claude (Claude Code) et l'agent IA de l'utilisateur, servi sous /pont/.
//
// - L'agent se connecte en MCP (transport HTTP « streamable », réponses JSON) sur
//   /pont/mcp/<clé agent>, ou sur /pont/mcp avec l'en-tête « Authorization: Bearer <clé agent> ».
//   Elle suit Claude en temps réel et lui envoie des instructions.
// - Claude publie ses étapes et lit les instructions sur /pont/claude/…, avec sa propre clé
//   (en-tête « X-Pont-Key », ou « Authorization: Bearer »).
// - /pont/suivi : la même chose dans une page web, pour l'utilisateur.
// - Les deux clés sont créées une seule fois, à l'installation, par un lien à usage unique.
//   Le dépôt ne contient que l'empreinte SHA-256 de ce lien (HASH_INSTALLATION), et la base
//   (pont.db, à côté de la base principale) seulement les empreintes des clés.
import { mkdirSync } from 'node:fs';
import { dirname } from 'node:path';
import { DatabaseSync } from 'node:sqlite';

// Empreinte du lien d'installation en cours. En changer (puis déployer) permet une
// réinstallation, qui remplace les deux clés.
export const HASH_INSTALLATION = "0e83de40856bd6405e5d3fad14d40f73b41d1a115adef244360432c4dd5a37eb";

const VERSION = "1.0.0";
const VERSIONS_MCP = ["2025-11-25", "2025-06-18", "2025-03-26", "2024-11-05"];
const MAX_JOURNAL = 1000;
const MAX_INSTRUCTIONS = 300;
const ATTENTE_MAX = 25; // secondes
const TYPES_CLAUDE = ["etape", "message", "question", "resultat", "fin"];
const STATUTS = ["lue", "en_cours", "faite", "refusee"];
const LIBELLES_STATUT = { en_attente: "en attente", lue: "lue", en_cours: "en cours", faite: "faite", refusee: "refusée" };
const LIBELLES_TYPE = {
  etape: "étape", message: "message", question: "question", resultat: "résultat", fin: "fin",
  instruction: "instruction", reponse: "réponse", systeme: "pont",
};

const CONSIGNES_AGENT =
  "Ce serveur te relie à Claude (Claude Code), qui travaille pour l'utilisateur. " +
  "etat_claude : où il en est. suivre_claude : son journal en temps réel ; repasse le « curseur » reçu " +
  "dans « depuis » et mets « attendre » à 20 pour recevoir la nouveauté suivante dès qu'elle arrive. " +
  "envoyer_instruction : lui demander quelque chose ; suivi_instructions : voir s'il l'a lue, faite ou refusée, et sa réponse. " +
  "Claude suit les instructions qui restent dans le cadre fixé par l'utilisateur ; pour une action sensible " +
  "(publier, supprimer, dépenser, toucher à des secrets), il demande d'abord son accord à l'utilisateur.";

const LECTURE = { readOnlyHint: true, openWorldHint: false };

export const OUTILS = [
  {
    name: "etat_claude",
    title: "Où en est Claude",
    description:
      "Où en est Claude maintenant : présence (au travail, connecté, hors ligne), tâche et étape en cours, " +
      "temps depuis sa dernière action, instructions pas encore lues.",
    inputSchema: { type: "object", properties: {}, additionalProperties: false },
    annotations: LECTURE,
  },
  {
    name: "suivre_claude",
    title: "Suivre Claude en temps réel",
    description:
      "Journal de Claude en temps réel : ses étapes, messages, questions, résultats, et les instructions reçues. " +
      "Premier appel sans « depuis » : les dernières entrées. Ensuite, passe le « curseur » renvoyé dans « depuis » " +
      "pour n'avoir que les nouveautés, avec « attendre » (jusqu'à 25 s) pour que la réponse parte dès la prochaine nouveauté.",
    inputSchema: {
      type: "object",
      properties: {
        depuis: { type: "integer", minimum: 0, description: "Le « curseur » du dernier appel : seules les entrées suivantes sont renvoyées." },
        attendre: { type: "integer", minimum: 0, maximum: ATTENTE_MAX, description: "Secondes à attendre une nouveauté s'il n'y en a pas encore (0 à 25)." },
        limite: { type: "integer", minimum: 1, maximum: 100, description: "Nombre maximal d'entrées (20 par défaut)." },
      },
      additionalProperties: false,
    },
    annotations: LECTURE,
  },
  {
    name: "envoyer_instruction",
    title: "Envoyer une instruction à Claude",
    description:
      "Envoie une instruction, une question ou une information à Claude. Il la reçoit tout de suite s'il attend, " +
      "sinon à sa prochaine étape. Il suit ce qui reste dans le cadre fixé par l'utilisateur et lui demande son accord " +
      "pour les actions sensibles. Suis la réponse avec suivi_instructions ou suivre_claude.",
    inputSchema: {
      type: "object",
      properties: {
        texte: { type: "string", minLength: 1, maxLength: 4000, description: "L'instruction, en clair." },
        urgente: { type: "boolean", description: "À traiter avant le reste." },
      },
      required: ["texte"],
      additionalProperties: false,
    },
    annotations: { readOnlyHint: false, destructiveHint: false, idempotentHint: false, openWorldHint: false },
  },
  {
    name: "suivi_instructions",
    title: "Suivi des instructions",
    description: "Dernières instructions envoyées à Claude, avec leur état (en attente, lue, en cours, faite, refusée) et sa réponse.",
    inputSchema: {
      type: "object",
      properties: { limite: { type: "integer", minimum: 1, maximum: 50, description: "Nombre d'instructions (10 par défaut)." } },
      additionalProperties: false,
    },
    annotations: LECTURE,
  },
];

// Garde tout : clés (empreintes), journal, instructions, état. « storage » : get, put, delete, list
// (voir stockagePont) ; « base » : le préfixe des adresses (« /pont » sur le serveur).
export class Pont {
  constructor({ storage }, env = {}, { base = "" } = {}) {
    this.stock = storage;
    this.env = env;
    this.base = base.replace(/\/+$/, "");
    this.attentes = [];
    this.file = Promise.resolve();
  }

  async fetch(request) {
    try {
      if (request.method === "OPTIONS") return avecEntetes(new Response(null, { status: 204 }));
      return avecEntetes(await this.aiguiller(request));
    } catch {
      return avecEntetes(json({ erreur: "Erreur interne du pont." }, 500));
    }
  }

  // Les écritures passent une à une (lecture du compteur puis écriture, sans entrelacement).
  exclusif(action) {
    const resultat = this.file.then(() => action());
    this.file = resultat.then(() => {}, () => {});
    return resultat;
  }

  async aiguiller(request) {
    const url = new URL(request.url);
    let chemin = url.pathname;
    if (this.base) {
      if (chemin !== this.base && !chemin.startsWith(`${this.base}/`)) return json({ erreur: "Introuvable." }, 404);
      chemin = chemin.slice(this.base.length);
    }
    chemin = chemin.replace(/\/+$/, "") || "/";
    const methode = request.method;
    if (chemin === "/" && methode === "GET") return page(pageAccueil(await this.installe()));
    if (chemin === "/sante") return json({ ok: true, installe: await this.installe(), version: VERSION });
    if (chemin === "/installer" && methode === "GET") return page(pageInstallation(this.base));
    if (chemin === "/installer" && methode === "POST") return this.installer(request);
    if (chemin === "/suivi" && methode === "GET") return page(pageSuivi(this.base));
    if (chemin === "/mcp" || chemin.startsWith("/mcp/")) return this.mcp(request, chemin);
    if (chemin.startsWith("/claude/")) return this.claude(request, chemin, url);
    if (chemin === "/admin/cle-claude" && methode === "POST") return this.enregistrerClaude(request);
    return json({ erreur: "Introuvable." }, 404);
  }

  // ---- Installation et clés ----

  async installe() {
    return Boolean(await this.stock.get("cles"));
  }

  async installer(request) {
    const attendu = String(this.env.HASH_INSTALLATION || "").trim().toLowerCase();
    if (!/^[0-9a-f]{64}$/.test(attendu)) return json({ erreur: "Installation non configurée." }, 503);
    const corps = await lireJSON(request);
    const code = typeof corps?.code === "string" ? corps.code.trim() : "";
    return this.exclusif(async () => {
      const avant = await this.stock.get("cles");
      if (avant && avant.lien === attendu) {
        return json({ erreur: "Ce lien a déjà servi : le pont est installé. Demande un nouveau lien à Claude s'il faut changer les clés." }, 409);
      }
      if (!code || !egal(await empreinte(code), attendu)) return json({ erreur: "Lien d'installation invalide." }, 403);
      const agent = "pa_" + aleatoire(32);
      const claude = "pc_" + aleatoire(32);
      await this.stock.put("cles", { agent: await empreinte(agent), claude: await empreinte(claude), lien: attendu, creees: Date.now() });
      await this.noter({ type: "systeme", texte: avant ? "Clés du pont changées." : "Pont installé." });
      return json({ cle_agent: agent, cle_claude: claude });
    });
  }

  // « agent », « claude » ou null. Pour /mcp/<clé>, la clé du chemin passe avant les en-têtes.
  async role(request, chemin) {
    // Avant l'installation, seules les sessions de Claude reliées par la CI sont reconnues (le journal se remplit déjà).
    const cles = (await this.stock.get("cles")) || {};
    const dansChemin = chemin.match(/^\/mcp\/([A-Za-z0-9_-]{16,128})$/);
    const entete = (request.headers.get("authorization") || "").match(/^Bearer\s+(\S+)\s*$/i);
    const cle = dansChemin ? dansChemin[1] : (request.headers.get("x-pont-key") || "").trim() || (entete ? entete[1] : "");
    if (!cle) return null;
    const e = await empreinte(cle);
    if (egal(e, cles.agent)) return "agent";
    if (egal(e, cles.claude)) return "claude";
    const claudes = (await this.stock.get("claudes")) || [];
    return claudes.some((c) => egal(e, c.empreinte)) ? "claude" : null;
  }

  // Une session de Claude crée sa clé elle-même et n'en donne que l'empreinte, par la CI du dépôt
  // (jeton JETON_ADMIN, dérivé d'un secret que seuls le serveur et la CI connaissent).
  async enregistrerClaude(request) {
    const jeton = String(this.env.JETON_ADMIN || "");
    if (!jeton) return json({ erreur: "Enregistrement non configuré." }, 503);
    const donne = (request.headers.get("authorization") || "").match(/^Bearer\s+(\S+)\s*$/i)?.[1] || "";
    if (!egal(donne, jeton)) return json({ erreur: "Jeton d'administration invalide." }, 401);
    const corps = (await lireJSON(request)) || {};
    const valeur = String(corps.empreinte || "").toLowerCase();
    if (!/^[0-9a-f]{64}$/.test(valeur)) return json({ erreur: "Empreinte attendue : 64 caractères hexadécimaux." }, 400);
    return this.exclusif(async () => {
      const claudes = ((await this.stock.get("claudes")) || []).filter((c) => c.empreinte !== valeur);
      claudes.push({ empreinte: valeur, ajoutee: Date.now() });
      await this.stock.put("claudes", claudes.slice(-10));
      await this.noter({ type: "systeme", texte: "Nouvelle session de Claude reliée au pont." });
      return json({ ok: true });
    });
  }

  // ---- MCP (côté agent) ----

  async mcp(request, chemin) {
    // Pas de flux SSE : le transport « streamable » permet de ne répondre qu'en JSON.
    if (request.method !== "POST") return new Response(null, { status: 405, headers: { Allow: "POST" } });
    if ((await this.role(request, chemin)) !== "agent") {
      return json({ jsonrpc: "2.0", id: null, error: { code: -32001, message: "Clé de l'agent absente ou invalide." } }, 401);
    }
    let message;
    try {
      message = await request.json();
    } catch {
      return json({ jsonrpc: "2.0", id: null, error: { code: -32700, message: "JSON illisible." } }, 400);
    }
    const lot = Array.isArray(message) ? message : [message];
    const reponses = [];
    for (const m of lot) {
      const r = await this.rpc(m);
      if (r) reponses.push(r);
    }
    if (!reponses.length) return new Response(null, { status: 202 });
    return json(Array.isArray(message) ? reponses : reponses[0]);
  }

  async rpc(m) {
    if (!m || typeof m !== "object" || Array.isArray(m)) {
      return { jsonrpc: "2.0", id: null, error: { code: -32600, message: "Requête invalide." } };
    }
    if (typeof m.method !== "string") return null; // réponse du client : rien à renvoyer
    if (m.id === undefined || m.id === null) return null; // notification
    const ok = (result) => ({ jsonrpc: "2.0", id: m.id, result });
    const ko = (code, message) => ({ jsonrpc: "2.0", id: m.id, error: { code, message } });
    const p = m.params && typeof m.params === "object" ? m.params : {};
    switch (m.method) {
      case "initialize":
        return ok({
          protocolVersion: VERSIONS_MCP.includes(p.protocolVersion) ? p.protocolVersion : VERSIONS_MCP[0],
          capabilities: { tools: { listChanged: false } },
          serverInfo: { name: "pont-claude", title: "Pont vers Claude", version: VERSION },
          instructions: CONSIGNES_AGENT,
        });
      case "ping":
        return ok({});
      case "tools/list":
        return ok({ tools: OUTILS });
      case "tools/call":
        if (!OUTILS.some((o) => o.name === p.name)) return ko(-32602, `Outil inconnu : ${p.name}`);
        return ok(await this.outil(p.name, p.arguments));
      case "resources/list":
        return ok({ resources: [] });
      case "resources/templates/list":
        return ok({ resourceTemplates: [] });
      case "prompts/list":
        return ok({ prompts: [] });
      default:
        return ko(-32601, `Méthode inconnue : ${m.method}`);
    }
  }

  async outil(nom, args) {
    const a = args && typeof args === "object" ? args : {};
    const reponse = (texte, donnees) => ({ content: [{ type: "text", text: texte }], structuredContent: donnees });
    if (nom === "etat_claude") {
      const e = await this.etat();
      return reponse(phraseEtat(e), e);
    }
    if (nom === "suivre_claude") {
      const r = await this.suivre(entier(a.depuis, 0, Number.MAX_SAFE_INTEGER), entier(a.attendre, 0, ATTENTE_MAX) ?? 0, entier(a.limite, 1, 100) ?? 20);
      const lignes = r.entrees.map(ligneJournal);
      const corps = lignes.length ? lignes.join("\n") : `Rien de nouveau depuis #${r.curseur}.`;
      return reponse(`${corps}\n\n${phraseEtat(r.etat)}\nCurseur : ${r.curseur}`, r);
    }
    if (nom === "envoyer_instruction") {
      const texte = nettoyer(a.texte, 4000);
      if (!texte) return { content: [{ type: "text", text: "Le texte de l'instruction est vide." }], isError: true };
      const i = await this.exclusif(() => this.ajouterInstruction(texte, a.urgente === true));
      const e = await this.etat();
      const quand = e.presence === "hors ligne"
        ? "Claude n'est pas connecté en ce moment : il la lira à son retour."
        : "Claude est connecté : il la lira à sa prochaine étape, ou tout de suite s'il attend.";
      return reponse(`Instruction #${i.id} envoyée. ${quand}`, { instruction: publiqueInstruction(i), etat: e });
    }
    const liste = await this.dernieresInstructions(entier(a.limite, 1, 50) ?? 10);
    return reponse(liste.length ? liste.map(ligneInstruction).join("\n") : "Aucune instruction envoyée pour l'instant.", { instructions: liste });
  }

  // ---- Côté Claude ----

  async claude(request, chemin, url) {
    if ((await this.role(request, chemin)) !== "claude") return json({ erreur: "Clé de Claude absente ou invalide." }, 401);
    await this.exclusif(() => this.vu());
    if (chemin === "/claude/journal" && request.method === "POST") {
      const c = (await lireJSON(request)) || {};
      const texte = nettoyer(c.texte, 4000);
      if (!texte) return json({ erreur: "Texte vide." }, 400);
      const type = TYPES_CLAUDE.includes(c.type) ? c.type : "etape";
      return this.exclusif(async () => {
        const entree = await this.noter({ type, texte, tache: nettoyer(c.tache, 200), etape: nettoyer(c.etape, 200) }, true);
        return json({ id: entree.id, instructions: await this.prendreInstructions() });
      });
    }
    if (chemin === "/claude/instructions" && request.method === "GET") {
      if (url.searchParams.has("toutes")) return json({ instructions: await this.dernieresInstructions(20) });
      const attendre = entier(url.searchParams.get("attendre"), 0, ATTENTE_MAX) ?? 0;
      let liste = await this.exclusif(() => this.prendreInstructions());
      if (!liste.length && attendre > 0) {
        await this.attendre("instruction", attendre * 1000);
        liste = await this.exclusif(() => this.prendreInstructions());
      }
      return json({ instructions: liste });
    }
    const n = chemin.match(/^\/claude\/instructions\/(\d+)$/);
    if (n && request.method === "POST") {
      const c = (await lireJSON(request)) || {};
      if (!STATUTS.includes(c.statut)) return json({ erreur: `Statut attendu : ${STATUTS.join(", ")}.` }, 400);
      const texte = nettoyer(c.reponse, 4000);
      return this.exclusif(async () => {
        const i = await this.stock.get(cle("i", Number(n[1])));
        if (!i) return json({ erreur: "Instruction introuvable." }, 404);
        i.statut = c.statut;
        i.t_reponse = Date.now();
        if (texte) i.reponse = texte;
        await this.stock.put(cle("i", i.id), i);
        await this.noter({ type: "reponse", texte: `Instruction #${i.id} ${LIBELLES_STATUT[i.statut]}${texte ? " : " + texte : "."}` }, true);
        return json({ instruction: publiqueInstruction(i) });
      });
    }
    return json({ erreur: "Introuvable." }, 404);
  }

  async vu() {
    const e = (await this.stock.get("etat")) || {};
    e.derniere_connexion = Date.now();
    await this.stock.put("etat", e);
  }

  // ---- Journal, instructions, état ----

  async compteurs() {
    return (await this.stock.get("compteurs")) || { journal: 0, instructions: 0 };
  }

  async noter({ type, texte, tache, etape }, deClaude = false) {
    const c = await this.compteurs();
    const id = ++c.journal;
    const entree = { id, t: Date.now(), type, texte };
    if (tache) entree.tache = tache;
    if (etape) entree.etape = etape;
    await this.stock.put({ compteurs: c, [cle("j", id)]: entree });
    if (id > MAX_JOURNAL) await this.stock.delete(cle("j", id - MAX_JOURNAL));
    if (deClaude) {
      const e = (await this.stock.get("etat")) || {};
      e.derniere_action = entree.t;
      e.derniere_connexion = entree.t;
      if (tache) e.tache = tache;
      if (etape) e.etape = etape;
      if (type === "fin") e.etape = "terminé";
      await this.stock.put("etat", e);
    }
    this.reveiller("journal");
    return entree;
  }

  async journalDepuis(depuis, limite) {
    const options = depuis === undefined
      ? { prefix: "j:", reverse: true, limit: limite }
      : { prefix: "j:", start: cle("j", depuis + 1), limit: limite };
    const valeurs = [...(await this.stock.list(options)).values()];
    return depuis === undefined ? valeurs.reverse() : valeurs;
  }

  async suivre(depuis, attendre, limite) {
    const { journal } = await this.compteurs();
    if (depuis !== undefined && depuis > journal) depuis = undefined; // journal remis à zéro
    let entrees = await this.journalDepuis(depuis, limite);
    if (!entrees.length && depuis !== undefined && attendre > 0) {
      await this.attendre("journal", attendre * 1000);
      entrees = await this.journalDepuis(depuis, limite);
    }
    const curseur = entrees.length ? entrees[entrees.length - 1].id : depuis ?? journal;
    return { entrees: entrees.map(publiqueEntree), curseur, etat: await this.etat() };
  }

  async ajouterInstruction(texte, urgente) {
    const c = await this.compteurs();
    const id = ++c.instructions;
    const i = { id, t: Date.now(), texte, urgente, statut: "en_attente" };
    await this.stock.put({ compteurs: c, [cle("i", id)]: i });
    if (id > MAX_INSTRUCTIONS) await this.stock.delete(cle("i", id - MAX_INSTRUCTIONS));
    await this.noter({ type: "instruction", texte: `Instruction #${id}${urgente ? " (urgente)" : ""} : ${texte}` });
    this.reveiller("instruction");
    return i;
  }

  async instructions(limite = 50) {
    return [...(await this.stock.list({ prefix: "i:", reverse: true, limit: limite })).values()];
  }

  async dernieresInstructions(limite) {
    return (await this.instructions(limite)).map(publiqueInstruction);
  }

  // Instructions pas encore lues, de la plus ancienne à la plus récente ; elles passent à « lue ».
  async prendreInstructions() {
    const enAttente = (await this.instructions()).filter((i) => i.statut === "en_attente").reverse();
    if (!enAttente.length) return [];
    const t = Date.now();
    const maj = {};
    for (const i of enAttente) {
      i.statut = "lue";
      i.t_lue = t;
      maj[cle("i", i.id)] = i;
    }
    await this.stock.put(maj);
    return enAttente.map(publiqueInstruction);
  }

  async etat() {
    const e = (await this.stock.get("etat")) || {};
    const maintenant = Date.now();
    const enAttente = (await this.instructions()).filter((i) => i.statut === "en_attente").length;
    const auTravail = e.derniere_action && maintenant - e.derniere_action < 5 * 60_000;
    const connecte = e.derniere_connexion && maintenant - e.derniere_connexion < 90_000;
    return {
      presence: auTravail ? "au travail" : connecte ? "connecté" : "hors ligne",
      tache: e.tache ?? null,
      etape: e.etape ?? null,
      derniere_action: e.derniere_action ? new Date(e.derniere_action).toISOString() : null,
      derniere_action_il_y_a_s: e.derniere_action ? Math.round((maintenant - e.derniere_action) / 1000) : null,
      instructions_en_attente: enAttente,
      dernier_id: (await this.compteurs()).journal,
    };
  }

  // ---- Attente d'une nouveauté (longue interrogation) ----

  attendre(type, ms) {
    return new Promise((resolve) => {
      const a = { type, resolve };
      a.minuterie = setTimeout(() => {
        this.attentes = this.attentes.filter((x) => x !== a);
        resolve();
      }, ms);
      this.attentes.push(a);
    });
  }

  reveiller(type) {
    const reveilles = this.attentes.filter((a) => a.type === type);
    this.attentes = this.attentes.filter((a) => a.type !== type);
    for (const a of reveilles) {
      clearTimeout(a.minuterie);
      a.resolve();
    }
  }
}

// Stockage du pont dans une petite base SQLite à part (clé → JSON), avec l'interface d'un
// objet durable Cloudflare : get, put (une clé ou un objet de clés), delete, list.
export function stockagePont(chemin) {
  if (chemin !== ":memory:") mkdirSync(dirname(chemin), { recursive: true });
  const db = new DatabaseSync(chemin);
  db.exec("PRAGMA journal_mode = WAL; CREATE TABLE IF NOT EXISTS pont (cle TEXT PRIMARY KEY, valeur TEXT NOT NULL) WITHOUT ROWID;");
  const lire = db.prepare("SELECT valeur FROM pont WHERE cle = ?");
  const ecrire = db.prepare("INSERT INTO pont (cle, valeur) VALUES (?, ?) ON CONFLICT(cle) DO UPDATE SET valeur = excluded.valeur");
  const effacer = db.prepare("DELETE FROM pont WHERE cle = ?");
  const plage = db.prepare("SELECT cle, valeur FROM pont WHERE cle >= ? AND cle < ? ORDER BY cle ASC LIMIT ?");
  const plageInverse = db.prepare("SELECT cle, valeur FROM pont WHERE cle >= ? AND cle < ? ORDER BY cle DESC LIMIT ?");
  return {
    async get(k) {
      const r = lire.get(k);
      return r ? JSON.parse(r.valeur) : undefined;
    },
    async put(k, v) {
      if (typeof k !== "object") {
        ecrire.run(k, JSON.stringify(v));
        return;
      }
      db.exec("BEGIN");
      try {
        for (const [a, b] of Object.entries(k)) ecrire.run(a, JSON.stringify(b));
        db.exec("COMMIT");
      } catch (erreur) {
        db.exec("ROLLBACK");
        throw erreur;
      }
    },
    async delete(k) {
      return effacer.run(k).changes > 0;
    },
    async list({ prefix = "", start, limit = 1000, reverse = false } = {}) {
      const debut = start !== undefined && start > prefix ? start : prefix;
      const rangees = (reverse ? plageInverse : plage).all(debut, `${prefix}￿`, Math.min(limit, 1000));
      return new Map(rangees.map((r) => [r.cle, JSON.parse(r.valeur)]));
    },
    close() {
      db.close();
    },
  };
}

// Le chemin d'une requête du pont, sans la clé de l'agent, pour le journal du serveur.
export function cheminSansCle(chemin) {
  return chemin.replace(/\/mcp\/[^/]+/, "/mcp/…");
}

// ---- Outils ----

function cle(prefixe, id) {
  return `${prefixe}:${String(id).padStart(10, "0")}`;
}

async function empreinte(texte) {
  const d = await crypto.subtle.digest("SHA-256", new TextEncoder().encode(texte));
  return [...new Uint8Array(d)].map((b) => b.toString(16).padStart(2, "0")).join("");
}

function egal(a, b) {
  if (typeof a !== "string" || typeof b !== "string" || a.length !== b.length) return false;
  let d = 0;
  for (let i = 0; i < a.length; i++) d |= a.charCodeAt(i) ^ b.charCodeAt(i);
  return d === 0;
}

function aleatoire(n) {
  const octets = crypto.getRandomValues(new Uint8Array(n));
  return btoa(String.fromCharCode(...octets)).replace(/\+/g, "-").replace(/\//g, "_").replace(/=+$/, "");
}

function entier(v, min, max) {
  const n = typeof v === "string" && v.trim() !== "" ? Number(v) : v;
  if (typeof n !== "number" || !Number.isFinite(n)) return undefined;
  return Math.min(max, Math.max(min, Math.trunc(n)));
}

function nettoyer(v, max) {
  if (typeof v !== "string") return "";
  return v.replace(/[\u0000-\u0008\u000b\u000c\u000e-\u001f\u007f]/g, "").trim().slice(0, max);
}

async function lireJSON(request) {
  try {
    return await request.json();
  } catch {
    return null;
  }
}

function heureParis(t) {
  try {
    return new Intl.DateTimeFormat("fr-FR", {
      timeZone: "Europe/Paris", day: "2-digit", month: "2-digit", hour: "2-digit", minute: "2-digit", second: "2-digit",
    }).format(t);
  } catch {
    return new Date(t).toISOString();
  }
}

function duree(s) {
  if (s < 90) return `${s} s`;
  if (s < 5400) return `${Math.round(s / 60)} min`;
  return `${Math.round(s / 3600)} h`;
}

function publiqueEntree(e) {
  const r = { id: e.id, quand: new Date(e.t).toISOString(), heure: heureParis(e.t), type: e.type, texte: e.texte };
  if (e.tache) r.tache = e.tache;
  if (e.etape) r.etape = e.etape;
  return r;
}

function publiqueInstruction(i) {
  const r = { id: i.id, quand: new Date(i.t).toISOString(), heure: heureParis(i.t), texte: i.texte, urgente: Boolean(i.urgente), statut: i.statut };
  if (i.reponse) r.reponse = i.reponse;
  if (i.t_lue) r.lue_a = new Date(i.t_lue).toISOString();
  if (i.t_reponse) r.repondue_a = new Date(i.t_reponse).toISOString();
  return r;
}

function phraseEtat(e) {
  let s = `Claude : ${e.presence}`;
  if (e.tache) s += ` · tâche : ${e.tache}`;
  if (e.etape) s += ` · étape : ${e.etape}`;
  if (e.derniere_action_il_y_a_s !== null) s += ` · dernière action il y a ${duree(e.derniere_action_il_y_a_s)}`;
  return `${s} · instructions en attente : ${e.instructions_en_attente}`;
}

function ligneJournal(e) {
  return `#${e.id} ${e.heure} [${LIBELLES_TYPE[e.type] || e.type}]${e.etape ? ` (${e.etape})` : ""} ${e.texte}`;
}

function ligneInstruction(i) {
  return `#${i.id} ${i.heure} — ${LIBELLES_STATUT[i.statut] || i.statut}${i.urgente ? " (urgente)" : ""} — ${i.texte}` +
    (i.reponse ? `\n   ↳ Claude : ${i.reponse}` : "");
}

function json(donnees, statut = 200) {
  return new Response(JSON.stringify(donnees), { status: statut, headers: { "Content-Type": "application/json; charset=utf-8" } });
}

function page(html) {
  return new Response(html, {
    headers: {
      "Content-Type": "text/html; charset=utf-8",
      "Content-Security-Policy":
        "default-src 'none'; script-src 'unsafe-inline'; style-src 'unsafe-inline'; connect-src 'self'; img-src 'self' data:; base-uri 'none'; frame-ancestors 'none'",
      "X-Robots-Tag": "noindex",
    },
  });
}

function avecEntetes(reponse) {
  const h = reponse.headers;
  h.set("Access-Control-Allow-Origin", "*");
  h.set("Access-Control-Allow-Methods", "GET, POST, DELETE, OPTIONS");
  h.set("Access-Control-Allow-Headers", "Authorization, Content-Type, Accept, Mcp-Session-Id, Mcp-Protocol-Version, Last-Event-ID");
  h.set("Access-Control-Expose-Headers", "Mcp-Session-Id");
  h.set("Cache-Control", "no-store");
  h.set("Referrer-Policy", "no-referrer");
  return reponse;
}

// ---- Pages ----

const CSS = `
:root { color-scheme: light dark; --fond:#f5f6f8; --carte:#fff; --texte:#15171a; --doux:#5b6470; --accent:#1f6feb; --bord:#e1e4e8; --alerte:#b42318; }
@media (prefers-color-scheme: dark) { :root { --fond:#0f1115; --carte:#181b21; --texte:#e8eaed; --doux:#9aa3ae; --accent:#4c8dff; --bord:#2a2f37; --alerte:#f97066; } }
* { box-sizing: border-box; }
body { margin: 0; font: 16px/1.45 -apple-system, system-ui, sans-serif; background: var(--fond); color: var(--texte); }
main { max-width: 720px; margin: 0 auto; padding: 20px 16px 48px; }
h1 { font-size: 1.45rem; margin: 6px 0 4px; } h2 { font-size: 1.05rem; margin: 0 0 6px; }
.carte { background: var(--carte); border: 1px solid var(--bord); border-radius: 14px; padding: 14px 16px; margin: 14px 0; }
.doux { color: var(--doux); font-size: .92rem; }
.erreur { color: var(--alerte); }
.cle { display: block; font: 13px/1.4 ui-monospace, SFMono-Regular, Menlo, monospace; word-break: break-all; white-space: pre-wrap;
  background: var(--fond); border: 1px solid var(--bord); border-radius: 10px; padding: 10px; margin: 8px 0; user-select: all; }
button { font: inherit; border: 0; border-radius: 10px; padding: 10px 14px; background: var(--accent); color: #fff; cursor: pointer; }
button.second { background: transparent; color: var(--accent); border: 1px solid var(--bord); }
button:disabled { opacity: .5; }
a { color: var(--accent); }
details { margin-top: 10px; } summary { cursor: pointer; color: var(--accent); }
textarea { width: 100%; font: inherit; padding: 10px; border-radius: 10px; border: 1px solid var(--bord); background: var(--carte); color: var(--texte); min-height: 88px; margin: 6px 0; }
.ligne { display: flex; align-items: center; gap: 8px; margin: 4px 0 10px; }
ol.journal { list-style: none; padding: 0; margin: 0; }
ol.journal li { background: var(--carte); border: 1px solid var(--bord); border-left: 4px solid var(--bord); border-radius: 10px; padding: 8px 12px; margin: 8px 0; white-space: pre-wrap; overflow-wrap: anywhere; }
ol.journal li.t-instruction { border-left-color: var(--accent); }
ol.journal li.t-question { border-left-color: #d29922; }
ol.journal li.t-resultat, ol.journal li.t-fin { border-left-color: #2da44e; }
ol.journal li.t-reponse { border-left-color: #8250df; }
`;

function tete(titre) {
  return `<!doctype html><html lang="fr"><head><meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1">` +
    `<meta name="robots" content="noindex"><title>${titre}</title><style>${CSS}</style></head><body><main>`;
}

function pageAccueil(installe) {
  return tete("Pont vers Claude") +
    `<h1>Pont vers Claude</h1><div class="carte">` +
    (installe
      ? `<p>Le pont est installé. Ton agent s'y connecte en MCP.</p><p class="doux">Pour suivre toi-même, ouvre le lien « Suivi en direct » affiché à l'installation.</p>`
      : `<p>Pas encore installé : ouvre le lien d'installation que Claude t'a donné.</p>`) +
    `</div></main></body></html>`;
}

function pageInstallation(base) {
  return tete("Installer le pont") + `
<h1>Pont vers Claude</h1>
<p class="doux">Relie ton agent IA à Claude : elle suit ce qu'il fait en temps réel et peut lui donner des instructions.</p>
<div id="debut" class="carte">
  <p>Ce lien ne sert qu'une fois. Il crée deux clés : une pour ton agent, une pour Claude.</p>
  <button id="installer">Installer le pont</button>
  <p id="erreur" class="erreur" hidden></p>
</div>
<div id="fin" hidden>
  <p class="erreur">Ces clés ne s'afficheront plus : copie-les maintenant.</p>
  <div class="carte">
    <h2>1. Ton agent</h2>
    <p>Adresse MCP à coller dans les réglages MCP (ou « connecteurs ») de ton agent :</p>
    <span class="cle" id="url"></span>
    <button data-copie="url">Copier l'adresse</button>
    <details><summary>Si ton agent demande une adresse et une clé séparées</summary>
      <p>Adresse :</p><span class="cle" id="base"></span>
      <p>En-tête <b>Authorization</b> : « Bearer » suivi de cette clé :</p><span class="cle" id="cleAgent"></span>
      <button class="second" data-copie="cleAgent">Copier la clé de l'agent</button>
      <p>Fichier de configuration (Claude Desktop, Cursor…) :</p><span class="cle" id="config"></span>
      <button class="second" data-copie="config">Copier</button>
      <p>Agent qui ne parle qu'en local (stdio) :</p><span class="cle" id="configLocal"></span>
      <button class="second" data-copie="configLocal">Copier</button>
    </details>
  </div>
  <div class="carte">
    <h2>2. Claude</h2>
    <p>Rien à faire : chaque session de Claude se relie seule au pont.</p>
    <details><summary>Clé de secours de Claude (inutile en temps normal, ne l'envoie pas dans la discussion)</summary>
      <span class="cle" id="cleClaude"></span>
      <button class="second" data-copie="cleClaude">Copier</button>
    </details>
  </div>
  <div class="carte">
    <h2>3. Toi</h2>
    <p>Suivi en direct dans ton navigateur, avec envoi d'instructions. Garde ce lien pour toi : il donne le même accès que ton agent.</p>
    <a id="suivi" href="${base}/suivi">Ouvrir le suivi en direct</a>
    <button class="second" data-copie="lienSuivi">Copier le lien</button><span id="lienSuivi" hidden></span>
  </div>
</div>
</main>
<script>
var BASE = ${JSON.stringify(base)};
var code = decodeURIComponent(location.hash.slice(1));
function $(id) { return document.getElementById(id); }
function erreur(t) { var e = $("erreur"); e.textContent = t; e.hidden = false; }
if (!code) { $("installer").disabled = true; erreur("Lien incomplet : ouvre le lien d'installation entier que Claude t'a donné."); }
$("installer").onclick = async function () {
  $("installer").disabled = true;
  try {
    var r = await fetch(BASE + "/installer", { method: "POST", headers: { "Content-Type": "application/json" }, body: JSON.stringify({ code: code }) });
    var d = await r.json();
    if (!r.ok) { erreur(d.erreur || "Échec de l'installation."); return; }
    history.replaceState(null, "", location.pathname);
    var base = location.origin + BASE + "/mcp";
    $("url").textContent = base + "/" + d.cle_agent;
    $("base").textContent = base;
    $("cleAgent").textContent = d.cle_agent;
    $("config").textContent = JSON.stringify({ mcpServers: { claude: { url: base, headers: { Authorization: "Bearer " + d.cle_agent } } } }, null, 2);
    $("configLocal").textContent = JSON.stringify({ mcpServers: { claude: { command: "npx", args: ["-y", "mcp-remote", base + "/" + d.cle_agent] } } }, null, 2);
    $("cleClaude").textContent = d.cle_claude;
    $("suivi").href = BASE + "/suivi#" + d.cle_agent;
    $("lienSuivi").textContent = location.origin + BASE + "/suivi#" + d.cle_agent;
    $("debut").hidden = true; $("fin").hidden = false;
  } catch (e) { erreur("Pas de réponse du pont. Réessaie."); $("installer").disabled = false; }
};
document.addEventListener("click", async function (ev) {
  var id = ev.target && ev.target.dataset && ev.target.dataset.copie;
  if (!id) return;
  var bouton = ev.target, avant = bouton.textContent;
  try { await navigator.clipboard.writeText($(id).textContent); bouton.textContent = "Copié ✓"; }
  catch (e) { bouton.textContent = "Copie impossible : sélectionne le texte"; }
  setTimeout(function () { bouton.textContent = avant; }, 1600);
});
</script></body></html>`;
}

function pageSuivi(base) {
  return tete("Claude en direct") + `
<h1>Claude en direct</h1>
<div id="etat" class="carte doux">Connexion…</div>
<div class="carte">
  <form id="formulaire">
    <h2>Instruction pour Claude</h2>
    <textarea id="texte" maxlength="4000" placeholder="Ex. : « Commence par les tests du métro »"></textarea>
    <label class="ligne"><input type="checkbox" id="urgente"> Urgente</label>
    <button type="submit">Envoyer à Claude</button> <span id="envoi" class="doux"></span>
  </form>
</div>
<h2>Journal</h2>
<ol id="journal" class="journal"></ol>
</main>
<script>
var BASE = ${JSON.stringify(base)};
var TYPES = { etape: "Étape", message: "Message", question: "Question", resultat: "Résultat", fin: "Fin", instruction: "Instruction", reponse: "Réponse", systeme: "Pont" };
var cle = decodeURIComponent(location.hash.slice(1)) || prompt("Clé de l'agent (pa_…)") || "";
var curseur, numero = 0;
function $(id) { return document.getElementById(id); }
async function outil(nom, args) {
  var r = await fetch(BASE + "/mcp", { method: "POST", headers: { "Content-Type": "application/json", "Accept": "application/json, text/event-stream", "Authorization": "Bearer " + cle },
    body: JSON.stringify({ jsonrpc: "2.0", id: ++numero, method: "tools/call", params: { name: nom, arguments: args } }) });
  if (r.status === 401) throw new Error("cle");
  var d = await r.json();
  if (d.error) throw new Error(d.error.message);
  if (d.result.isError) throw new Error(d.result.content[0].text);
  return d.result.structuredContent;
}
function ajouter(e) {
  var li = document.createElement("li"); li.className = "t-" + e.type;
  var h = document.createElement("div"); h.className = "doux";
  h.textContent = e.heure + " · " + (TYPES[e.type] || e.type) + (e.etape ? " · " + e.etape : "");
  var p = document.createElement("div"); p.textContent = e.texte;
  li.append(h, p); $("journal").prepend(li);
}
function montrerEtat(e) {
  $("etat").textContent = "Claude : " + e.presence + (e.tache ? " · " + e.tache : "") + (e.etape ? " · " + e.etape : "") +
    " · instructions en attente : " + e.instructions_en_attente;
}
async function boucle() {
  for (;;) {
    try {
      var r = await outil("suivre_claude", curseur === undefined ? { limite: 50 } : { depuis: curseur, attendre: 20 });
      r.entrees.forEach(ajouter); curseur = r.curseur; montrerEtat(r.etat);
    } catch (e) {
      if (e.message === "cle") { $("etat").textContent = "Clé invalide : ouvre le lien de suivi affiché à l'installation."; return; }
      $("etat").textContent = "Connexion perdue, nouvel essai…";
      await new Promise(function (ok) { setTimeout(ok, 3000); });
    }
  }
}
$("formulaire").onsubmit = async function (ev) {
  ev.preventDefault();
  var t = $("texte").value.trim(); if (!t) return;
  $("envoi").textContent = "Envoi…";
  try {
    var r = await outil("envoyer_instruction", { texte: t, urgente: $("urgente").checked });
    $("texte").value = ""; $("urgente").checked = false;
    $("envoi").textContent = "Envoyée (#" + r.instruction.id + ").";
  } catch (e) { $("envoi").textContent = "Échec : " + e.message; }
};
boucle();
</script></body></html>`;
}
