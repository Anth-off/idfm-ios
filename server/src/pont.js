// Pont MCP entre Claude (Claude Code) et l'agent IA de l'utilisateur, servi sous /pont/.
//
// - L'agent se connecte en MCP (transport HTTP « streamable », réponses JSON) sur
//   /pont/mcp/<clé agent>, ou sur /pont/mcp avec l'en-tête « Authorization: Bearer <clé agent> ».
//   Elle suit chaque session de Claude (S1, S2…) en temps réel et leur envoie des instructions.
// - Chaque session de Claude a sa clé (en-tête « X-Pont-Key », ou « Authorization: Bearer ») et publie
//   sur /pont/claude/… ses étapes, et ses actions (outil, fichier, description de la commande) que les
//   crochets de Claude Code envoient seuls (.claude/pont/pont.py dans le dépôt).
// - Une session se relie par la CI du dépôt (empreinte de sa clé, ci.yml « pont_claude »), ou par un
//   ticket à usage unique quand c'est le pont qui l'a lancée.
// - Permanent : si une instruction arrive alors qu'aucune session n'est joignable, le pont lance une
//   nouvelle session de Claude (déclencheur API d'une tâche Claude Code : ROUTINE_URL et ROUTINE_TOKEN).
// - /pont/suivi : la même chose dans une page web, pour l'utilisateur.
// - La clé de l'agent naît une seule fois, à l'installation, par un lien à usage unique. Le dépôt ne
//   contient que l'empreinte SHA-256 de ce lien (HASH_INSTALLATION), et la base (pont.db, à côté de la
//   base principale) seulement les empreintes des clés et des tickets.
import { mkdirSync } from 'node:fs';
import { dirname } from 'node:path';
import { DatabaseSync } from 'node:sqlite';

// Empreinte du lien d'installation en cours. En changer (puis déployer) permet une
// réinstallation, qui remplace la clé de l'agent.
export const HASH_INSTALLATION = "0e83de40856bd6405e5d3fad14d40f73b41d1a115adef244360432c4dd5a37eb";

const VERSION = "2.0.0";
const VERSIONS_MCP = ["2025-11-25", "2025-06-18", "2025-03-26", "2024-11-05"];
const MAX_JOURNAL = 5000;
const MAX_INSTRUCTIONS = 300;
const MAX_SESSIONS = 50;
const MAX_LANCEMENTS = 50;
const MAX_TEXTE_ACTION = 300;
const MAX_ACTIONS_PAR_ENVOI = 50;
const ATTENTE_MAX = 25; // secondes
const TRAVAIL_MS = 5 * 60_000; // une session qui a agi depuis moins longtemps est « au travail »
const ECOUTE_MS = 90_000; // une session vue depuis moins longtemps est « à l'écoute »
const JOIGNABLE_MS = 120_000; // au-delà, une instruction sans session joignable en fait lancer une
const DEMARRAGE_MS = 10 * 60_000; // temps laissé à une session lancée pour se relier
const TICKET_MS = 30 * 60_000;
const ROUTINE = /^https:\/\/api\.anthropic\.com\/v1\/claude_code\/routines\/trig_[A-Za-z0-9]{8,64}\/fire$/;
const URL_SESSION = /^https:\/\/claude\.ai\/code\/session_[A-Za-z0-9]{8,64}$/;
const TYPES_CLAUDE = ["etape", "message", "question", "resultat", "fin", "action"];
const ETATS_SESSION = ["travail", "attente", "terminee"];
const STATUTS = ["lue", "en_cours", "faite", "refusee"];
const LIBELLES_STATUT = { en_attente: "en attente", lue: "lue", en_cours: "en cours", faite: "faite", refusee: "refusée" };
const LIBELLES_TYPE = {
  etape: "étape", message: "message", question: "question", resultat: "résultat", fin: "fin", action: "action",
  instruction: "instruction", reponse: "réponse", systeme: "pont",
};
const NON_CONFIGURE =
  "Le lancement automatique d'une session de Claude n'est pas encore configuré (jeton du déclencheur API de la tâche " +
  "« Pont » à mettre dans le secret GitHub PONT_ROUTINE_TOKEN, puis déploiement du serveur).";

const CONSIGNES_AGENT =
  "Ce serveur te relie à Claude (Claude Code), qui travaille pour l'utilisateur, à travers toutes ses sessions (S1, S2…). " +
  "etat_claude : les sessions ouvertes et où chacune en est. suivre_claude : le journal en temps réel (étapes, messages, " +
  "questions, résultats, et chaque action : outil utilisé, fichier, description de la commande) ; repasse le « curseur » reçu " +
  "dans « depuis » avec « attendre » à 20 pour recevoir la suite dès qu'elle arrive, et mets « actions » à false pour ne " +
  "garder que les étapes. envoyer_instruction : lui demander quelque chose ; si aucune session n'est joignable, le pont en " +
  "lance une nouvelle, qui lit l'instruction en démarrant. lancer_claude : lancer exprès une nouvelle session pour une tâche à part. " +
  "suivi_instructions : voir si l'instruction est lue, en cours, faite ou refusée, et la réponse. " +
  "Claude suit les instructions qui restent dans le cadre fixé par l'utilisateur ; pour une action sensible " +
  "(publier, supprimer, dépenser, toucher à des secrets), il demande d'abord son accord à l'utilisateur.";

const LECTURE = { readOnlyHint: true, openWorldHint: false };
const SESSION = { type: "string", pattern: "^[Ss]?[0-9]{1,9}$", description: "Une session précise (« S3 »), telle qu'etat_claude les liste." };

export const OUTILS = [
  {
    name: "etat_claude",
    title: "Où en est Claude",
    description:
      "Où en est Claude maintenant : présence (au travail, connecté, hors ligne), tâche et étape en cours, temps depuis sa " +
      "dernière action, instructions pas encore lues, et chaque session ouverte (S1, S2…) avec sa présence et son étape.",
    inputSchema: { type: "object", properties: {}, additionalProperties: false },
    annotations: LECTURE,
  },
  {
    name: "suivre_claude",
    title: "Suivre Claude en temps réel",
    description:
      "Journal de Claude en temps réel : ses étapes, messages, questions, résultats, ses actions (outil, fichier, commande) " +
      "et les instructions reçues. Premier appel sans « depuis » : les dernières entrées. Ensuite, passe le « curseur » renvoyé " +
      "dans « depuis » pour n'avoir que les nouveautés, avec « attendre » (jusqu'à 25 s) pour que la réponse parte dès la " +
      "prochaine nouveauté.",
    inputSchema: {
      type: "object",
      properties: {
        depuis: { type: "integer", minimum: 0, description: "Le « curseur » du dernier appel : seules les entrées suivantes sont renvoyées." },
        attendre: { type: "integer", minimum: 0, maximum: ATTENTE_MAX, description: "Secondes à attendre une nouveauté s'il n'y en a pas encore (0 à 25)." },
        limite: { type: "integer", minimum: 1, maximum: 100, description: "Nombre maximal d'entrées (20 par défaut)." },
        actions: { type: "boolean", description: "false : sans les actions une à une (outils, fichiers), seulement les étapes et les échanges. true par défaut." },
        session: SESSION,
      },
      additionalProperties: false,
    },
    annotations: LECTURE,
  },
  {
    name: "envoyer_instruction",
    title: "Envoyer une instruction à Claude",
    description:
      "Envoie une instruction, une question ou une information à Claude. Une session au travail la reçoit à sa prochaine " +
      "action, une session à l'écoute tout de suite ; si aucune n'est joignable, le pont lance une nouvelle session qui la lit " +
      "en démarrant. Sans « session », la première session joignable la prend. Claude suit ce qui reste dans le cadre fixé par " +
      "l'utilisateur et lui demande son accord pour les actions sensibles. Suis la réponse avec suivi_instructions ou suivre_claude.",
    inputSchema: {
      type: "object",
      properties: {
        texte: { type: "string", minLength: 1, maxLength: 4000, description: "L'instruction, en clair." },
        urgente: { type: "boolean", description: "À traiter avant le reste." },
        session: SESSION,
      },
      required: ["texte"],
      additionalProperties: false,
    },
    annotations: { readOnlyHint: false, destructiveHint: false, idempotentHint: false, openWorldHint: false },
  },
  {
    name: "suivi_instructions",
    title: "Suivi des instructions",
    description:
      "Dernières instructions envoyées à Claude, avec leur état (en attente, lue, en cours, faite, refusée), la session qui " +
      "les a prises et sa réponse.",
    inputSchema: {
      type: "object",
      properties: { limite: { type: "integer", minimum: 1, maximum: 50, description: "Nombre d'instructions (10 par défaut)." } },
      additionalProperties: false,
    },
    annotations: LECTURE,
  },
  {
    name: "lancer_claude",
    title: "Lancer une nouvelle session de Claude",
    description:
      "Lance une nouvelle session de Claude (dans le cloud, sur le dépôt de l'utilisateur) pour une tâche : elle lit cette " +
      "instruction en démarrant (1 à 2 minutes), publie ses étapes et répond. Pour une tâche à part, même si une autre session " +
      "travaille déjà. Nombre de lancements limité par heure et par jour.",
    inputSchema: {
      type: "object",
      properties: {
        texte: { type: "string", minLength: 1, maxLength: 4000, description: "La tâche, en clair." },
        urgente: { type: "boolean", description: "À traiter avant le reste." },
      },
      required: ["texte"],
      additionalProperties: false,
    },
    annotations: { readOnlyHint: false, destructiveHint: false, idempotentHint: false, openWorldHint: true },
  },
];

// Garde tout : clés (empreintes), sessions, journal, instructions, lancements. « storage » : get, put, delete,
// list (voir stockagePont) ; « base » : le préfixe des adresses (« /pont » sur le serveur) ; « fetch » : pour
// appeler le déclencheur API (remplacé dans les tests).
export class Pont {
  constructor({ storage }, env = {}, { base = "", fetch: envoyer = (url, options) => fetch(url, options) } = {}) {
    this.stock = storage;
    this.env = env;
    this.base = base.replace(/\/+$/, "");
    this.http = envoyer;
    this.attentes = [];
    this.file = Promise.resolve();
  }

  async fetch(request) {
    try {
      // Sans ADRESSE configurée, l'adresse publique est celle de la première requête en https.
      if (!this.adresseVue && request.url.startsWith("https://")) this.adresseVue = new URL(request.url).origin + this.base;
      if (request.method === "OPTIONS") return avecEntetes(new Response(null, { status: 204 }));
      return avecEntetes(await this.aiguiller(request));
    } catch {
      return avecEntetes(json({ erreur: "Erreur interne du pont." }, 500));
    }
  }

  // L'adresse publique du pont, donnée aux sessions qu'il lance.
  get adresse() {
    return String(this.env.ADRESSE || this.adresseVue || "").replace(/\/+$/, "");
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
      // Seule la clé de l'agent naît ici : chaque session de Claude relie la sienne (CI ou ticket).
      const agent = "pa_" + aleatoire(32);
      await this.stock.put("cles", { agent: await empreinte(agent), lien: attendu, creees: Date.now() });
      await this.noter({ type: "systeme", texte: avant ? "Clés du pont changées." : "Pont installé." });
      return json({ cle_agent: agent });
    });
  }

  // { role: "agent" }, { role: "claude", session } ou null. Pour /mcp/<clé>, la clé du chemin passe avant les en-têtes.
  async identifier(request, chemin) {
    // Avant l'installation, seules les sessions de Claude reliées sont reconnues (le journal se remplit déjà).
    const cles = (await this.stock.get("cles")) || {};
    const dansChemin = chemin.match(/^\/mcp\/([A-Za-z0-9_-]{16,128})$/);
    const entete = (request.headers.get("authorization") || "").match(/^Bearer\s+(\S+)\s*$/i);
    const cle = dansChemin ? dansChemin[1] : (request.headers.get("x-pont-key") || "").trim() || (entete ? entete[1] : "");
    if (!cle) return null;
    const e = await empreinte(cle);
    if (egal(e, cles.agent)) return { role: "agent" };
    // L'ancienne clé de secours de Claude (cles.claude, d'avant la liaison par la CI) ne vaut plus rien.
    const claudes = (await this.stock.get("claudes")) || [];
    const trouvee = claudes.find((c) => egal(e, c.empreinte));
    if (!trouvee) return null;
    if (trouvee.session && (await this.stock.get(cleSession(trouvee.session)))) return { role: "claude", session: trouvee.session };
    const session = await this.exclusif(() => this.sessionDeCle(e));
    return session ? { role: "claude", session } : null;
  }

  // La session d'une clé ; une clé reliée avant les sessions (ou dont la fiche a été effacée) en reçoit une.
  async sessionDeCle(e) {
    const claudes = (await this.stock.get("claudes")) || [];
    const c = claudes.find((x) => x.empreinte === e);
    if (!c) return null;
    if (c.session && (await this.stock.get(cleSession(c.session)))) return c.session;
    const s = await this.nouvelleSession({ origine: "interactive", nom: "Session de Claude", etat: "attente" });
    c.session = s.id;
    await this.stock.put("claudes", claudes);
    return s.id;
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
      const claudes = (await this.stock.get("claudes")) || [];
      let c = claudes.find((x) => x.empreinte === valeur);
      if (!c) {
        const s = await this.nouvelleSession({ origine: "interactive", nom: nettoyer(corps.nom, 60) || "Session de Claude", etat: "attente" });
        c = { empreinte: valeur, ajoutee: Date.now(), session: s.id };
        claudes.push(c);
        await this.stock.put("claudes", claudes.slice(-MAX_SESSIONS));
        await this.noter({ type: "systeme", texte: `Nouvelle session de Claude reliée au pont (S${s.id}).`, session: s.id });
      }
      return json({ ok: true, session: `S${c.session}` });
    });
  }

  // Une session lancée par le pont échange le ticket reçu au lancement contre sa clé (une seule fois).
  async echangerTicket(request) {
    const corps = (await lireJSON(request)) || {};
    const ticket = typeof corps.ticket === "string" ? corps.ticket.trim() : "";
    if (!/^pt_[A-Za-z0-9_-]{40,64}$/.test(ticket)) return json({ erreur: "Ticket invalide." }, 400);
    const e = await empreinte(ticket);
    return this.exclusif(async () => {
      const lancements = (await this.stock.get("lancements")) || [];
      const l = lancements.find((x) => egal(x.ticket, e));
      if (!l) return json({ erreur: "Ticket inconnu." }, 403);
      if (l.utilise) return json({ erreur: "Ce ticket a déjà servi." }, 409);
      const maintenant = Date.now();
      if (maintenant > l.expire) return json({ erreur: "Ticket expiré." }, 410);
      l.utilise = maintenant;
      let s = await this.stock.get(cleSession(l.session));
      if (!s) s = await this.nouvelleSession({ origine: "routine", nom: "Session lancée par le pont", etat: "travail" });
      Object.assign(s, { etat: "travail", vu: maintenant, reliee: maintenant });
      const nom = nettoyer(corps.nom, 60);
      if (nom) s.nom = nom;
      const cleClaude = "pc_" + aleatoire(32);
      const claudes = (await this.stock.get("claudes")) || [];
      claudes.push({ empreinte: await empreinte(cleClaude), ajoutee: maintenant, session: s.id });
      await this.stock.put({ lancements, claudes: claudes.slice(-MAX_SESSIONS), [cleSession(s.id)]: s });
      await this.noter({ type: "systeme", texte: `Session S${s.id} reliée au pont : elle démarre.`, session: s.id });
      return json({ cle: cleClaude, session: `S${s.id}` });
    });
  }

  // ---- MCP (côté agent) ----

  async mcp(request, chemin) {
    // Pas de flux SSE : le transport « streamable » permet de ne répondre qu'en JSON.
    if (request.method !== "POST") return new Response(null, { status: 405, headers: { Allow: "POST" } });
    if ((await this.identifier(request, chemin))?.role !== "agent") {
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
    const erreur = (texte) => ({ content: [{ type: "text", text: texte }], isError: true });
    let session;
    if (a.session !== undefined && a.session !== null && a.session !== "" && nom !== "lancer_claude") {
      session = numeroSession(a.session);
      if (!session || !(await this.stock.get(cleSession(session)))) return erreur(`Session inconnue : ${a.session}. etat_claude liste les sessions.`);
    }
    if (nom === "etat_claude") {
      const e = await this.etat();
      return reponse(phraseEtat(e), e);
    }
    if (nom === "suivre_claude") {
      const garder = a.actions === false || session
        ? (x) => (a.actions !== false || x.type !== "action") && (!session || x.session === session)
        : null;
      const r = await this.suivre(entier(a.depuis, 0, Number.MAX_SAFE_INTEGER), entier(a.attendre, 0, ATTENTE_MAX) ?? 0, entier(a.limite, 1, 100) ?? 20, garder);
      const lignes = r.entrees.map(ligneJournal);
      const corps = lignes.length ? lignes.join("\n") : `Rien de nouveau depuis #${r.curseur}.`;
      return reponse(`${corps}\n\n${phraseEtat(r.etat)}\nCurseur : ${r.curseur}`, r);
    }
    if (nom === "envoyer_instruction") {
      const texte = nettoyer(a.texte, 4000);
      if (!texte) return erreur("Le texte de l'instruction est vide.");
      const i = await this.exclusif(() => this.ajouterInstruction(texte, a.urgente === true, session));
      let suite;
      let lancement;
      if (session) {
        const p = presenceSession(await this.stock.get(cleSession(session)), Date.now());
        suite = p === "hors ligne" || p === "terminée"
          ? `La session S${session} est ${p} : l'instruction l'attendra. Pour qu'une autre session la prenne, renvoie-la sans « session ».`
          : `La session S${session} la lira à sa prochaine action, ou tout de suite si elle est à l'écoute.`;
      } else {
        const joignable = await this.joignabilite();
        if (joignable === "connecte") suite = "Claude est connecté : il la lira à sa prochaine action, ou tout de suite s'il est à l'écoute.";
        else if (joignable === "demarrage") suite = phraseLancement({ statut: "deja" });
        else {
          lancement = await this.lancer(`instruction #${i.id} en attente, aucune session connectée`, { siPersonne: true });
          suite = phraseLancement(lancement);
        }
      }
      const donnees = { instruction: publiqueInstruction(i), etat: await this.etat() };
      if (lancement) donnees.lancement = publiqueLancement(lancement);
      return reponse(`Instruction #${i.id} envoyée. ${suite}`, donnees);
    }
    if (nom === "lancer_claude") {
      const texte = nettoyer(a.texte, 4000);
      if (!texte) return erreur("Le texte de la tâche est vide.");
      let i;
      const r = await this.lancer("nouvelle tâche demandée par l'agent", {
        avantEnvoi: async (s) => {
          i = await this.exclusif(() => this.ajouterInstruction(texte, a.urgente === true, s));
        },
      });
      if (r.statut === "non_configure") return erreur(NON_CONFIGURE);
      if (r.statut === "limite") return erreur(`Limite de lancements atteinte (${r.limite}) : réessaie plus tard, ou envoie l'instruction à une session déjà ouverte.`);
      if (r.statut === "echec") {
        // L'instruction ne reste pas réservée à une session qui ne viendra pas : la prochaine la prendra.
        await this.exclusif(async () => {
          const x = await this.stock.get(cle("i", i.id));
          if (x?.statut === "en_attente") {
            delete x.session;
            await this.stock.put(cle("i", x.id), x);
          }
        });
        return erreur(`Le lancement a échoué (${r.erreur}). L'instruction #${i.id} attendra la prochaine session de Claude.`);
      }
      return reponse(
        `Session S${r.session} lancée : elle lira l'instruction #${i.id} en démarrant (1 à 2 min).` +
          (r.url ? ` Session : ${r.url}.` : "") + ` Suis-la avec suivre_claude (session « S${r.session} »).`,
        { lancement: publiqueLancement(r), instruction: publiqueInstruction(i) },
      );
    }
    const liste = await this.dernieresInstructions(entier(a.limite, 1, 50) ?? 10);
    return reponse(liste.length ? liste.map(ligneInstruction).join("\n") : "Aucune instruction envoyée pour l'instant.", { instructions: liste });
  }

  // ---- Côté Claude ----

  async claude(request, chemin, url) {
    if (chemin === "/claude/ticket" && request.method === "POST") return this.echangerTicket(request);
    const qui = await this.identifier(request, chemin);
    if (qui?.role !== "claude") return json({ erreur: "Clé de Claude absente ou invalide." }, 401);
    const { session } = qui;
    const S = `S${session}`;
    if (chemin === "/claude/journal" && request.method === "POST") {
      const c = (await lireJSON(request)) || {};
      const type = TYPES_CLAUDE.includes(c.type) ? c.type : "etape";
      const texte = nettoyer(c.texte, type === "action" ? MAX_TEXTE_ACTION : 4000);
      if (!texte) return json({ erreur: "Texte vide." }, 400);
      return this.exclusif(async () => {
        const entree = await this.noter({ type, texte, tache: nettoyer(c.tache, 200), etape: nettoyer(c.etape, 200), session }, true);
        await this.majSession(session, { etat: ETATS_SESSION.includes(c.etat) ? c.etat : type === "fin" ? "attente" : "travail" });
        return json({ id: entree.id, session: S, instructions: await this.prendreInstructions(session) });
      });
    }
    // Les actions envoyées par les crochets de Claude Code, par lots. « prendre: false » : sans prendre les
    // instructions (fin de session, quand plus personne ne pourrait les lire).
    if (chemin === "/claude/actions" && request.method === "POST") {
      const c = (await lireJSON(request)) || {};
      const liste = (Array.isArray(c.actions) ? c.actions : []).slice(0, MAX_ACTIONS_PAR_ENVOI)
        .map((x) => nettoyer(typeof x === "string" ? x : x?.texte, MAX_TEXTE_ACTION))
        .filter(Boolean);
      return this.exclusif(async () => {
        await this.noterLot(liste.map((texte) => ({ type: "action", texte })), session, true);
        const etat = ETATS_SESSION.includes(c.etat) && c.etat !== "terminee" ? c.etat : liste.length ? "travail" : undefined;
        await this.majSession(session, { etat });
        return json({ notees: liste.length, session: S, instructions: c.prendre === false ? [] : await this.prendreInstructions(session) });
      });
    }
    if (chemin === "/claude/session" && request.method === "POST") {
      const c = (await lireJSON(request)) || {};
      const adresse = typeof c.url === "string" && URL_SESSION.test(c.url) ? c.url : undefined;
      const etat = ETATS_SESSION.includes(c.etat) ? c.etat : undefined;
      return this.exclusif(async () => {
        const avant = await this.stock.get(cleSession(session));
        const s = await this.majSession(session, {
          nom: nettoyer(c.nom, 60) || undefined, url: adresse, etat,
          tache: nettoyer(c.tache, 200) || undefined, etape: nettoyer(c.etape, 200) || undefined,
        });
        if (adresse) {
          // La même session de Claude reliée une seconde fois (conteneur redémarré) : l'ancienne fiche est close.
          for (const autre of await this.sessions()) {
            if (autre.id !== session && autre.url === adresse && autre.etat !== "terminee") {
              Object.assign(autre, { etat: "terminee", remplacee_par: session });
              await this.stock.put(cleSession(autre.id), autre);
            }
          }
        }
        if (etat === "terminee" && avant?.etat !== "terminee") await this.noter({ type: "systeme", texte: `Session ${S} terminée.`, session });
        return json({ session: s ? publiqueSession(s, Date.now()) : null });
      });
    }
    if (chemin === "/claude/instructions" && request.method === "GET") {
      if (url.searchParams.has("toutes")) {
        await this.exclusif(() => this.majSession(session));
        return json({ session: S, instructions: await this.dernieresInstructions(20) });
      }
      const attendre = entier(url.searchParams.get("attendre"), 0, ATTENTE_MAX) ?? 0;
      const prendre = () => this.exclusif(async () => {
        await this.majSession(session);
        return this.prendreInstructions(session);
      });
      const liste = await this.lireOuAttendre("instruction", attendre * 1000, prendre, (l) => !l.length);
      return json({ session: S, instructions: liste });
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
        if (!i.prise_par) i.prise_par = session;
        if (texte) i.reponse = texte;
        await this.stock.put(cle("i", i.id), i);
        await this.noter({ type: "reponse", texte: `Instruction #${i.id} ${LIBELLES_STATUT[i.statut]}${texte ? " : " + texte : "."}`, session }, true);
        await this.majSession(session, { etat: "travail" });
        return json({ instruction: publiqueInstruction(i) });
      });
    }
    return json({ erreur: "Introuvable." }, 404);
  }

  // ---- Sessions ----

  async nouvelleSession(champs) {
    const c = await this.compteurs();
    const id = ++c.sessions;
    const s = { id, t: Date.now(), ...champs };
    await this.stock.put({ compteurs: c, [cleSession(id)]: s });
    if (id > MAX_SESSIONS) await this.stock.delete(cleSession(id - MAX_SESSIONS));
    return s;
  }

  // Note que la session vient de se manifester, avec les changements donnés (les valeurs vides ne changent rien).
  async majSession(id, changements = {}) {
    const k = cleSession(id);
    const s = await this.stock.get(k);
    if (!s) return null;
    const maintenant = Date.now();
    s.vu = maintenant;
    for (const [nom, valeur] of Object.entries(changements)) if (valeur !== undefined && valeur !== "") s[nom] = valeur;
    const e = (await this.stock.get("etat")) || {};
    e.derniere_connexion = maintenant;
    await this.stock.put({ [k]: s, etat: e });
    return s;
  }

  async sessions() {
    return [...(await this.stock.list({ prefix: "s:", reverse: true, limit: MAX_SESSIONS })).values()];
  }

  // « connecte » : une session vue depuis peu prendra l'instruction ; « demarrage » : une session lancée par le
  // pont va se relier et la prendra ; null : personne, il faut en lancer une.
  async joignabilite() {
    const maintenant = Date.now();
    let demarrage = false;
    for (const s of await this.sessions()) {
      const p = presenceSession(s, maintenant);
      if (p === "démarrage") demarrage = true;
      else if (p !== "terminée" && s.vu && maintenant - s.vu < JOIGNABLE_MS) return "connecte";
    }
    return demarrage ? "demarrage" : null;
  }

  async joignable() {
    return Boolean(await this.joignabilite());
  }

  // ---- Lancement d'une session (déclencheur API d'une tâche Claude Code) ----

  configurationLancement() {
    const url = String(this.env.ROUTINE_URL || "");
    const jeton = String(this.env.ROUTINE_TOKEN || "").trim();
    return ROUTINE.test(url) && jeton && this.adresse.startsWith("https://") ? { url, jeton } : null;
  }

  limitesLancement() {
    return { heure: entier(this.env.LANCEMENTS_HEURE, 0, 30) ?? 6, jour: entier(this.env.LANCEMENTS_JOUR, 0, 100) ?? 30 };
  }

  // Lance une nouvelle session : elle reçoit un ticket à usage unique (dans le texte du déclenchement) qu'elle
  // échange contre sa clé. « avantEnvoi(session) » peut lui réserver une instruction avant le déclenchement.
  // « siPersonne » : rien si une session est devenue joignable entre-temps (deux instructions presque en même temps).
  // Renvoie { statut: "lancee" | "echec" | "limite" | "deja" | "non_configure", session, url, erreur, limite }.
  async lancer(raison, { avantEnvoi, siPersonne = false } = {}) {
    const config = this.configurationLancement();
    if (!config) return { statut: "non_configure" };
    const prep = await this.exclusif(async () => {
      if (siPersonne && (await this.joignable())) return { statut: "deja" };
      const maintenant = Date.now();
      const lancements = (await this.stock.get("lancements")) || [];
      const { heure, jour } = this.limitesLancement();
      if (lancements.filter((l) => maintenant - l.t < 3_600_000).length >= heure) return { statut: "limite", limite: `${heure} par heure` };
      if (lancements.filter((l) => maintenant - l.t < 86_400_000).length >= jour) return { statut: "limite", limite: `${jour} par jour` };
      const ticket = "pt_" + aleatoire(32);
      const s = await this.nouvelleSession({
        origine: "routine", nom: "Session lancée par le pont", etat: "demarrage", demarrage_jusqua: maintenant + DEMARRAGE_MS, raison,
      });
      lancements.push({ t: maintenant, session: s.id, ticket: await empreinte(ticket), expire: maintenant + TICKET_MS, statut: "envoi", raison });
      await this.stock.put("lancements", lancements.slice(-MAX_LANCEMENTS));
      return { statut: "pret", session: s.id, ticket };
    });
    if (prep.statut !== "pret") return prep;
    if (avantEnvoi) await avantEnvoi(prep.session);
    // Rien d'autre que le ticket et l'adresse : la session lit ensuite ses instructions sur le pont.
    const texte = [`Ticket du pont : ${prep.ticket}`, `Adresse du pont : ${this.adresse}`, `Session : S${prep.session}`, `Raison : ${raison}`].join("\n");
    let resultat;
    try {
      const r = await this.http(config.url, {
        method: "POST",
        headers: {
          Authorization: `Bearer ${config.jeton}`,
          "anthropic-version": "2023-06-01",
          "anthropic-beta": "experimental-cc-routine-2026-04-01",
          "Content-Type": "application/json",
        },
        body: JSON.stringify({ text: texte }),
        signal: AbortSignal.timeout(15_000),
      });
      const d = await r.json().catch(() => ({}));
      if (r.ok) {
        const adresse = typeof d?.claude_code_session_url === "string" && URL_SESSION.test(d.claude_code_session_url) ? d.claude_code_session_url : null;
        resultat = { statut: "lancee", url: adresse };
      } else {
        const message = typeof d?.error?.message === "string" ? ` : ${nettoyer(d.error.message, 160)}` : "";
        resultat = { statut: "echec", erreur: `HTTP ${r.status}${message}` };
      }
    } catch (e) {
      resultat = { statut: "echec", erreur: e?.name === "TimeoutError" ? "pas de réponse" : "connexion impossible" };
    }
    await this.exclusif(async () => {
      const lancements = (await this.stock.get("lancements")) || [];
      const l = lancements.find((x) => x.session === prep.session);
      if (l) {
        l.statut = resultat.statut;
        if (resultat.erreur) l.erreur = resultat.erreur;
      }
      const maj = { lancements };
      const s = await this.stock.get(cleSession(prep.session));
      if (s) {
        if (resultat.url) s.url = resultat.url;
        if (resultat.statut === "echec") Object.assign(s, { etat: "terminee", etape: "lancement échoué" });
        maj[cleSession(s.id)] = s;
      }
      await this.stock.put(maj);
      await this.noter({
        type: "systeme",
        session: prep.session,
        texte: resultat.statut === "lancee"
          ? `Session S${prep.session} lancée par le pont (${raison})${resultat.url ? ` : ${resultat.url}` : ""}.`
          : `Échec du lancement d'une session de Claude (${raison}) : ${resultat.erreur}.`,
      });
    });
    return { ...resultat, session: prep.session };
  }

  // ---- Journal, instructions, état ----

  async compteurs() {
    return { journal: 0, instructions: 0, sessions: 0, ...((await this.stock.get("compteurs")) || {}) };
  }

  async noter({ type, texte, tache, etape, session }, deClaude = false) {
    return (await this.noterLot([{ type, texte, tache, etape }], session, deClaude))[0];
  }

  async noterLot(liste, session, deClaude = false) {
    if (!liste.length) return [];
    const c = await this.compteurs();
    const t = Date.now();
    const maj = {};
    const entrees = liste.map(({ type, texte, tache, etape }) => {
      const entree = { id: ++c.journal, t, type, texte };
      if (tache) entree.tache = tache;
      if (etape) entree.etape = etape;
      if (session) entree.session = session;
      maj[cle("j", entree.id)] = entree;
      return entree;
    });
    maj.compteurs = c;
    if (deClaude) {
      const e = (await this.stock.get("etat")) || {};
      const s = session ? await this.stock.get(cleSession(session)) : null;
      e.derniere_action = t;
      e.derniere_connexion = t;
      if (s) Object.assign(s, { action: t, vu: t });
      for (const x of entrees) {
        const etape = x.type === "fin" ? "terminé" : x.etape;
        if (x.tache) e.tache = x.tache;
        if (etape) e.etape = etape;
        if (s && x.tache) s.tache = x.tache;
        if (s && etape) s.etape = etape;
      }
      maj.etat = e;
      if (s) maj[cleSession(s.id)] = s;
    }
    await this.stock.put(maj);
    const anciennes = entrees.filter((x) => x.id > MAX_JOURNAL).map((x) => cle("j", x.id - MAX_JOURNAL));
    if (anciennes.length) await this.stock.delete(anciennes);
    this.reveiller("journal");
    return entrees;
  }

  // Les entrées après « depuis » (ou les dernières), gardées par « garder » s'il est donné. Le curseur avance
  // aussi sur les entrées écartées, pour ne pas les relire.
  async lireJournal(depuis, limite, garder) {
    const pas = garder ? 200 : limite;
    const gardees = [];
    if (depuis === undefined) {
      let fin;
      let sommet;
      for (let tour = 0; tour < 25 && gardees.length < limite; tour++) {
        const lot = [...(await this.stock.list({ prefix: "j:", reverse: true, limit: pas, end: fin })).values()];
        if (!lot.length) break;
        sommet ??= lot[0].id;
        for (const e of lot) {
          if (garder && !garder(e)) continue;
          gardees.push(e);
          if (gardees.length >= limite) break;
        }
        if (!garder || lot.length < pas) break;
        fin = cle("j", lot[lot.length - 1].id);
      }
      return { entrees: gardees.reverse(), curseur: sommet ?? (await this.compteurs()).journal };
    }
    let curseur = depuis;
    for (let tour = 0; tour < 25; tour++) {
      const lot = [...(await this.stock.list({ prefix: "j:", start: cle("j", curseur + 1), limit: pas })).values()];
      for (const e of lot) {
        curseur = e.id;
        if (garder && !garder(e)) continue;
        gardees.push(e);
        if (gardees.length >= limite) return { entrees: gardees, curseur };
      }
      if (lot.length < pas) break;
    }
    return { entrees: gardees, curseur };
  }

  async suivre(depuis, attendre, limite, garder) {
    const { journal } = await this.compteurs();
    if (depuis !== undefined && depuis > journal) depuis = undefined; // journal remis à zéro
    let position = depuis;
    const r = await this.lireOuAttendre("journal", depuis === undefined ? 0 : attendre * 1000, async () => {
      const x = await this.lireJournal(position, limite, garder);
      position = x.curseur;
      return x;
    }, (x) => !x.entrees.length);
    return { entrees: r.entrees.map(publiqueEntree), curseur: r.curseur, etat: await this.etat() };
  }

  async ajouterInstruction(texte, urgente, session) {
    const c = await this.compteurs();
    const id = ++c.instructions;
    const i = { id, t: Date.now(), texte, urgente, statut: "en_attente" };
    if (session) i.session = session;
    await this.stock.put({ compteurs: c, [cle("i", id)]: i });
    if (id > MAX_INSTRUCTIONS) await this.stock.delete(cle("i", id - MAX_INSTRUCTIONS));
    await this.noter({ type: "instruction", texte: `Instruction #${id}${urgente ? " (urgente)" : ""}${session ? ` pour S${session}` : ""} : ${texte}`, session });
    this.reveiller("instruction");
    return i;
  }

  async instructions(limite = 50) {
    return [...(await this.stock.list({ prefix: "i:", reverse: true, limit: limite })).values()];
  }

  async dernieresInstructions(limite) {
    return (await this.instructions(limite)).map(publiqueInstruction);
  }

  // Instructions pas encore lues pour cette session (ou pour n'importe laquelle), les urgentes d'abord ;
  // elles passent à « lue ».
  async prendreInstructions(session) {
    const enAttente = (await this.instructions())
      .filter((i) => i.statut === "en_attente" && (!i.session || i.session === session))
      .sort((a, b) => Number(Boolean(b.urgente)) - Number(Boolean(a.urgente)) || a.id - b.id);
    if (!enAttente.length) return [];
    const t = Date.now();
    const maj = {};
    for (const i of enAttente) {
      i.statut = "lue";
      i.t_lue = t;
      if (session) i.prise_par = session;
      maj[cle("i", i.id)] = i;
    }
    await this.stock.put(maj);
    return enAttente.map(publiqueInstruction);
  }

  async etat() {
    const e = (await this.stock.get("etat")) || {};
    const maintenant = Date.now();
    const enAttente = (await this.instructions()).filter((i) => i.statut === "en_attente").length;
    const sessions = await this.sessions();
    const presences = sessions.map((s) => presenceSession(s, maintenant));
    const presence = presences.includes("au travail") ? "au travail"
      : presences.includes("à l'écoute") ? "connecté"
      : presences.includes("démarrage") ? "démarrage"
      : "hors ligne";
    const visibles = sessions
      .map((s) => ({ s, recent: Math.max(s.vu || 0, s.action || 0, s.t || 0) }))
      .filter(({ s, recent }) => maintenant - recent < (s.etat === "terminee" ? 2 : 24) * 3_600_000)
      .sort((a, b) => b.recent - a.recent)
      .slice(0, 8)
      .map(({ s }) => publiqueSession(s, maintenant));
    return {
      presence,
      tache: e.tache ?? null,
      etape: e.etape ?? null,
      derniere_action: e.derniere_action ? new Date(e.derniere_action).toISOString() : null,
      derniere_action_il_y_a_s: e.derniere_action ? Math.round((maintenant - e.derniere_action) / 1000) : null,
      instructions_en_attente: enAttente,
      dernier_id: (await this.compteurs()).journal,
      sessions: visibles,
      lancement_automatique: Boolean(this.configurationLancement()),
    };
  }

  // ---- Attente d'une nouveauté (longue interrogation) ----

  attendre(type, ms) {
    let a;
    const promesse = new Promise((resolve) => {
      a = { type, resolve };
      a.minuterie = setTimeout(() => {
        this.attentes = this.attentes.filter((x) => x !== a);
        resolve();
      }, Math.max(0, ms));
      this.attentes.push(a);
    });
    promesse.annuler = () => {
      clearTimeout(a.minuterie);
      this.attentes = this.attentes.filter((x) => x !== a);
      a.resolve();
    };
    return promesse;
  }

  reveiller(type) {
    const reveilles = this.attentes.filter((a) => a.type === type);
    this.attentes = this.attentes.filter((a) => a.type !== type);
    for (const a of reveilles) {
      clearTimeout(a.minuterie);
      a.resolve();
    }
  }

  // Lit, puis tant que la lecture est vide, attend une nouveauté de ce type et relit, jusqu'à « ms ».
  // L'attente commence avant la lecture : une nouveauté arrivée entre les deux n'est pas manquée.
  async lireOuAttendre(type, ms, lire, vide) {
    const fin = Date.now() + ms;
    for (;;) {
      const reste = fin - Date.now();
      const attente = reste > 0 ? this.attendre(type, reste) : null;
      const r = await lire();
      if (!attente || !vide(r)) {
        attente?.annuler();
        return r;
      }
      await attente;
    }
  }
}

// Stockage du pont dans une petite base SQLite à part (clé → JSON), avec l'interface d'un
// objet durable Cloudflare : get, put (une clé ou un objet de clés), delete (une clé ou une liste), list.
export function stockagePont(chemin) {
  if (chemin !== ":memory:") mkdirSync(dirname(chemin), { recursive: true });
  const db = new DatabaseSync(chemin);
  db.exec("PRAGMA journal_mode = WAL; CREATE TABLE IF NOT EXISTS pont (cle TEXT PRIMARY KEY, valeur TEXT NOT NULL) WITHOUT ROWID;");
  const lire = db.prepare("SELECT valeur FROM pont WHERE cle = ?");
  const ecrire = db.prepare("INSERT INTO pont (cle, valeur) VALUES (?, ?) ON CONFLICT(cle) DO UPDATE SET valeur = excluded.valeur");
  const effacer = db.prepare("DELETE FROM pont WHERE cle = ?");
  const plage = db.prepare("SELECT cle, valeur FROM pont WHERE cle >= ? AND cle < ? ORDER BY cle ASC LIMIT ?");
  const plageInverse = db.prepare("SELECT cle, valeur FROM pont WHERE cle >= ? AND cle < ? ORDER BY cle DESC LIMIT ?");
  const transaction = (action) => {
    db.exec("BEGIN");
    try {
      const r = action();
      db.exec("COMMIT");
      return r;
    } catch (erreur) {
      db.exec("ROLLBACK");
      throw erreur;
    }
  };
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
      transaction(() => {
        for (const [a, b] of Object.entries(k)) ecrire.run(a, JSON.stringify(b));
      });
    },
    async delete(k) {
      if (!Array.isArray(k)) return effacer.run(k).changes > 0;
      return transaction(() => k.reduce((n, x) => n + Number(effacer.run(x).changes), 0));
    },
    // « end » : borne haute exclue (utile en ordre inverse, pour continuer sous la dernière clé lue).
    async list({ prefix = "", start, end, limit = 1000, reverse = false } = {}) {
      const debut = start !== undefined && start > prefix ? start : prefix;
      const borne = `${prefix}￿`;
      const fin = end !== undefined && end < borne ? end : borne;
      const rangees = (reverse ? plageInverse : plage).all(debut, fin, Math.min(limit, 1000));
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

function cleSession(id) {
  return cle("s", id);
}

function numeroSession(v) {
  const m = String(v).trim().match(/^S?(\d{1,9})$/i);
  return m ? Number(m[1]) : null;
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

// Présence d'une session : « au travail » (a agi depuis peu), « à l'écoute » (vue depuis peu : elle prend une
// instruction tout de suite), « démarrage » (lancée par le pont, pas encore reliée), « hors ligne », « terminée ».
function presenceSession(s, maintenant) {
  if (!s || s.etat === "terminee") return "terminée";
  if (s.etat === "demarrage") return maintenant < (s.demarrage_jusqua || 0) ? "démarrage" : "hors ligne";
  if (s.etat === "travail" && s.action && maintenant - s.action < TRAVAIL_MS) return "au travail";
  if (s.vu && maintenant - s.vu < ECOUTE_MS) return "à l'écoute";
  return "hors ligne";
}

function publiqueSession(s, maintenant) {
  const r = { id: `S${s.id}`, nom: s.nom, origine: s.origine === "routine" ? "lancée par le pont" : "ouverte par l'utilisateur", presence: presenceSession(s, maintenant) };
  if (s.tache) r.tache = s.tache;
  if (s.etape) r.etape = s.etape;
  if (s.action) {
    r.derniere_action = new Date(s.action).toISOString();
    r.derniere_action_il_y_a_s = Math.round((maintenant - s.action) / 1000);
  }
  if (s.url) r.url = s.url;
  r.creee = new Date(s.t).toISOString();
  return r;
}

function publiqueEntree(e) {
  const r = { id: e.id, quand: new Date(e.t).toISOString(), heure: heureParis(e.t), type: e.type, texte: e.texte };
  if (e.session) r.session = `S${e.session}`;
  if (e.tache) r.tache = e.tache;
  if (e.etape) r.etape = e.etape;
  return r;
}

function publiqueInstruction(i) {
  const r = { id: i.id, quand: new Date(i.t).toISOString(), heure: heureParis(i.t), texte: i.texte, urgente: Boolean(i.urgente), statut: i.statut };
  if (i.session) r.session = `S${i.session}`;
  if (i.prise_par) r.prise_par = `S${i.prise_par}`;
  if (i.reponse) r.reponse = i.reponse;
  if (i.t_lue) r.lue_a = new Date(i.t_lue).toISOString();
  if (i.t_reponse) r.repondue_a = new Date(i.t_reponse).toISOString();
  return r;
}

function publiqueLancement(l) {
  const r = { statut: l.statut };
  if (l.session) r.session = `S${l.session}`;
  if (l.url) r.url = l.url;
  if (l.erreur) r.erreur = l.erreur;
  if (l.limite) r.limite = l.limite;
  return r;
}

function phraseLancement(l) {
  if (l.statut === "lancee") {
    return `Aucune session de Claude n'était connectée : le pont en lance une (S${l.session}), qui la lira en démarrant (1 à 2 min).` +
      (l.url ? ` Session : ${l.url}.` : "");
  }
  if (l.statut === "deja") return "Une session de Claude démarre déjà : elle la lira en démarrant.";
  if (l.statut === "limite") return `Claude n'est pas connecté en ce moment, et la limite de lancements est atteinte (${l.limite}) : il la lira à son retour.`;
  if (l.statut === "echec") return `Claude n'est pas connecté en ce moment, et le lancement d'une session a échoué (${l.erreur}) : il la lira à son retour.`;
  return `Claude n'est pas connecté en ce moment : il la lira à son retour. ${NON_CONFIGURE}`;
}

function phraseEtat(e) {
  let s = `Claude : ${e.presence}`;
  if (e.tache) s += ` · tâche : ${e.tache}`;
  if (e.etape) s += ` · étape : ${e.etape}`;
  if (e.derniere_action_il_y_a_s !== null) s += ` · dernière action il y a ${duree(e.derniere_action_il_y_a_s)}`;
  s += ` · instructions en attente : ${e.instructions_en_attente}`;
  if (e.sessions?.length) s += `\nSessions : ${e.sessions.map(phraseSession).join(" ; ")}`;
  return s;
}

function phraseSession(s) {
  return `${s.id} ${s.presence}${s.origine === "lancée par le pont" ? " (lancée par le pont)" : ""}` +
    (s.etape ? ` · ${s.etape}` : "") +
    (s.derniere_action_il_y_a_s !== undefined ? ` · dernière action il y a ${duree(s.derniere_action_il_y_a_s)}` : "");
}

function ligneJournal(e) {
  return `#${e.id} ${e.heure}${e.session ? ` ${e.session}` : ""} [${LIBELLES_TYPE[e.type] || e.type}]${e.etape ? ` (${e.etape})` : ""} ${e.texte}`;
}

function ligneInstruction(i) {
  return `#${i.id} ${i.heure} — ${LIBELLES_STATUT[i.statut] || i.statut}${i.urgente ? " (urgente)" : ""}` +
    `${i.session ? ` pour ${i.session}` : ""}${i.prise_par && i.prise_par !== i.session ? ` (prise par ${i.prise_par})` : ""} — ${i.texte}` +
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
.ligne { display: flex; align-items: center; gap: 8px; margin: 4px 0 10px; flex-wrap: wrap; }
ul.sessions { list-style: none; padding: 0; margin: 8px 0 0; } ul.sessions li { margin: 4px 0; overflow-wrap: anywhere; }
ol.journal { list-style: none; padding: 0; margin: 0; }
ol.journal li { background: var(--carte); border: 1px solid var(--bord); border-left: 4px solid var(--bord); border-radius: 10px; padding: 8px 12px; margin: 8px 0; white-space: pre-wrap; overflow-wrap: anywhere; }
ol.journal li.t-instruction { border-left-color: var(--accent); }
ol.journal li.t-question { border-left-color: #d29922; }
ol.journal li.t-resultat, ol.journal li.t-fin { border-left-color: #2da44e; }
ol.journal li.t-reponse { border-left-color: #8250df; }
ol.journal li.t-action { font-size: .88rem; padding: 4px 10px; margin: 4px 0; color: var(--doux); }
ol.journal.sans-actions li.t-action { display: none; }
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
  <p>Ce lien ne sert qu'une fois. Il crée la clé de ton agent.</p>
  <button id="installer">Installer le pont</button>
  <p id="erreur" class="erreur" hidden></p>
</div>
<div id="fin" hidden>
  <p class="erreur">Cette clé ne s'affichera plus : copie-la maintenant.</p>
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
    <p>Rien à faire : chaque session de Claude se relie seule au pont, et le pont en lance une quand aucune n'est là.</p>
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
<div class="carte"><div id="etat" class="doux">Connexion…</div><ul id="sessions" class="sessions"></ul></div>
<div class="carte">
  <form id="formulaire">
    <h2>Instruction pour Claude</h2>
    <textarea id="texte" maxlength="4000" placeholder="Ex. : « Commence par les tests du métro »"></textarea>
    <label class="ligne"><input type="checkbox" id="urgente"> Urgente</label>
    <label class="ligne"><input type="checkbox" id="nouvelle"> Dans une nouvelle session</label>
    <button type="submit">Envoyer à Claude</button> <span id="envoi" class="doux"></span>
  </form>
</div>
<div class="ligne"><h2 style="margin:0">Journal</h2><label class="ligne doux" style="margin:0 0 0 auto"><input type="checkbox" id="voirActions" checked> Actions une à une</label></div>
<ol id="journal" class="journal"></ol>
</main>
<script>
var BASE = ${JSON.stringify(base)};
var TYPES = { etape: "Étape", message: "Message", question: "Question", resultat: "Résultat", fin: "Fin", action: "Action", instruction: "Instruction", reponse: "Réponse", systeme: "Pont" };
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
  h.textContent = e.heure + (e.session ? " · " + e.session : "") + " · " + (TYPES[e.type] || e.type) + (e.etape ? " · " + e.etape : "");
  var p = document.createElement("div"); p.textContent = e.texte;
  if (e.type === "action") { li.textContent = h.textContent + " — " + e.texte; } else { li.append(h, p); }
  $("journal").prepend(li);
  while ($("journal").children.length > 500) $("journal").lastChild.remove();
}
function montrerEtat(e) {
  $("etat").textContent = "Claude : " + e.presence + (e.tache ? " · " + e.tache : "") + (e.etape ? " · " + e.etape : "") +
    " · instructions en attente : " + e.instructions_en_attente + (e.lancement_automatique ? "" : " · lancement automatique non configuré");
  var ul = $("sessions"); ul.textContent = "";
  (e.sessions || []).forEach(function (s) {
    var li = document.createElement("li");
    li.textContent = s.id + " · " + s.presence + (s.origine === "lancée par le pont" ? " · lancée par le pont" : "") + (s.etape ? " · " + s.etape : "");
    if (s.url) { var a = document.createElement("a"); a.href = s.url; a.textContent = " ouvrir"; a.rel = "noreferrer"; li.append(a); }
    ul.append(li);
  });
}
async function boucle() {
  for (;;) {
    try {
      var r = await outil("suivre_claude", curseur === undefined ? { limite: 80 } : { depuis: curseur, attendre: 20, limite: 100 });
      r.entrees.forEach(ajouter); curseur = r.curseur; montrerEtat(r.etat);
    } catch (e) {
      if (e.message === "cle") { $("etat").textContent = "Clé invalide : ouvre le lien de suivi affiché à l'installation."; return; }
      $("etat").textContent = "Connexion perdue, nouvel essai…";
      await new Promise(function (ok) { setTimeout(ok, 3000); });
    }
  }
}
$("voirActions").onchange = function () { $("journal").classList.toggle("sans-actions", !this.checked); };
$("formulaire").onsubmit = async function (ev) {
  ev.preventDefault();
  var t = $("texte").value.trim(); if (!t) return;
  $("envoi").textContent = "Envoi…";
  try {
    var nouvelle = $("nouvelle").checked;
    var r = await outil(nouvelle ? "lancer_claude" : "envoyer_instruction", { texte: t, urgente: $("urgente").checked });
    $("texte").value = ""; $("urgente").checked = false; $("nouvelle").checked = false;
    $("envoi").textContent = nouvelle ? "Session " + r.lancement.session + " lancée (instruction #" + r.instruction.id + ")."
      : "Envoyée (#" + r.instruction.id + ")." + (r.lancement && r.lancement.session ? " Session " + r.lancement.session + " lancée." : "");
  } catch (e) { $("envoi").textContent = "Échec : " + e.message; }
};
boucle();
</script></body></html>`;
}
