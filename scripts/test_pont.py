"""Le client du pont (.claude/pont/pont.py) contre le vrai pont (server/src/pont.js), servi en local par Node.

python3 scripts/test_pont.py (Node 22 ou plus).
"""

import hashlib
import json
import os
import re
import subprocess
import sys
import tempfile
import textwrap
import unittest
import urllib.request
from pathlib import Path

RACINE = Path(__file__).resolve().parent.parent
CLIENT = RACINE / ".claude" / "pont" / "pont.py"
CODE = "code-de-test-0123456789"
JETON = "jeton-admin-de-test-0123456789"
CLE = "pc_cle_de_la_session_de_test_0123456789"

SERVEUR = textwrap.dedent("""
    import { createServer } from "node:http";
    import { Pont, stockagePont } from %s;
    const lancements = [];
    const pont = new Pont({ storage: stockagePont(":memory:") }, {
      HASH_INSTALLATION: process.env.HASH, JETON_ADMIN: process.env.JETON,
      ROUTINE_URL: "https://api.anthropic.com/v1/claude_code/routines/trig_0123456789abcdef/fire",
      ROUTINE_TOKEN: "jeton-du-declencheur-de-test", ADRESSE: "https://pont.test/pont",
    }, { base: "/pont", fetch: async (url, options) => {
      lancements.push(JSON.parse(options.body).text);
      return new Response("{}", { status: 200, headers: { "Content-Type": "application/json" } });
    } });
    const serveur = createServer(async (req, res) => {
      if (req.url === "/lancements") return res.end(JSON.stringify(lancements));
      const morceaux = [];
      for await (const m of req) morceaux.push(m);
      const entetes = {};
      for (const nom of ["content-type", "authorization", "x-pont-key"]) if (req.headers[nom]) entetes[nom] = req.headers[nom];
      const r = await pont.fetch(new Request("http://127.0.0.1" + req.url, {
        method: req.method, headers: entetes, body: ["GET", "HEAD"].includes(req.method) ? undefined : Buffer.concat(morceaux),
      }));
      res.writeHead(r.status, { "Content-Type": r.headers.get("content-type") || "application/json" });
      res.end(Buffer.from(await r.arrayBuffer()));
    });
    serveur.listen(0, "127.0.0.1", () => console.log(serveur.address().port));
""") % json.dumps((RACINE / "server" / "src" / "pont.js").as_uri())


def http(methode, url, corps=None, entetes=None):
    requete = urllib.request.Request(url, data=json.dumps(corps).encode() if corps is not None else None, method=methode)
    requete.add_header("Content-Type", "application/json")
    for nom, valeur in (entetes or {}).items():
        requete.add_header(nom, valeur)
    with urllib.request.urlopen(requete, timeout=10) as r:
        return json.loads(r.read().decode() or "{}")


class PontTest(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.tmp = tempfile.TemporaryDirectory()
        script = Path(cls.tmp.name) / "serveur.mjs"
        script.write_text(SERVEUR)
        env = dict(os.environ, HASH=hashlib.sha256(CODE.encode()).hexdigest(), JETON=JETON)
        cls.node = subprocess.Popen(["node", "--no-warnings", str(script)], stdout=subprocess.PIPE, text=True, env=env)
        port = cls.node.stdout.readline().strip()
        cls.base = f"http://127.0.0.1:{port}"
        cls.adresse = f"{cls.base}/pont"
        cls.agent = http("POST", f"{cls.adresse}/installer", {"code": CODE})["cle_agent"]
        relie = http("POST", f"{cls.adresse}/admin/cle-claude", {"empreinte": hashlib.sha256(CLE.encode()).hexdigest()},
                     {"Authorization": f"Bearer {JETON}"})
        cls.session = relie["session"]
        cls.etat = Path(cls.tmp.name) / "etat"
        cls.etat.mkdir()
        (cls.etat / "cle").write_text(CLE)
        (cls.etat / "config.json").write_text(json.dumps({"adresse": cls.adresse}))

    @classmethod
    def tearDownClass(cls):
        cls.node.terminate()
        cls.node.wait(timeout=10)
        cls.node.stdout.close()
        cls.tmp.cleanup()

    def client(self, *args, entree=None, dossier=None):
        env = dict(os.environ, PONT_DOSSIER=str(dossier or self.etat), PONT_DELAI_ENVOI="0",
                   CLAUDE_PROJECT_DIR=str(RACINE), CLAUDE_CODE_REMOTE_SESSION_ID="cse_0123456789abcdefABCD")
        return subprocess.run([sys.executable, str(CLIENT), *args], input=json.dumps(entree) if entree is not None else "",
                              capture_output=True, text=True, env=env, timeout=30)

    def outil(self, nom, arguments=None):
        r = http("POST", f"{self.adresse}/mcp/{self.agent}",
                 {"jsonrpc": "2.0", "id": 1, "method": "tools/call", "params": {"name": nom, "arguments": arguments or {}}})
        return r["result"]

    def journal(self):
        return [e["texte"] for e in self.outil("suivre_claude", {"limite": 100})["structuredContent"]["entrees"]]

    def test_1_actions_sans_contenu(self):
        r = self.client("hook", "PostToolUse", entree={
            "tool_name": "Bash", "cwd": str(RACINE),
            "tool_input": {"command": "curl -H 'X-Secret: ne-doit-pas-partir' https://exemple.test", "description": "Lance les tests"},
            "tool_response": {"stdout": "contenu-prive"},
        })
        self.assertEqual((r.returncode, r.stdout), (0, ""))
        self.client("hook", "PostToolUse", entree={"tool_name": "Read", "tool_input": {"file_path": str(RACINE / "server/src/pont.js")}})
        self.client("hook", "PostToolUse", entree={"tool_name": "Write", "tool_input": {"file_path": "/tmp/ailleurs/notes.txt", "content": "x"}})
        self.client("hook", "PostToolUse", entree={"tool_name": "mcp__memory__memory_read", "tool_input": {"path": "/repos/x"}})
        self.client("hook", "UserPromptSubmit", entree={"prompt": "message-prive-de-l-utilisateur"})
        journal = self.journal()
        self.assertIn("Bash : Lance les tests", journal)
        self.assertIn("Read : server/src/pont.js", journal)
        self.assertIn("Write : (hors du projet)", journal)
        self.assertIn("MCP memory/memory_read", journal)
        self.assertIn("Nouvelle demande de l'utilisateur (son texte reste privé)", journal)
        tout = json.dumps(journal)
        for prive in ("ne-doit-pas-partir", "contenu-prive", "message-prive", "/tmp/ailleurs", "/repos/x"):
            self.assertNotIn(prive, tout)

    def test_2_instructions_apportees_par_les_crochets(self):
        self.outil("envoyer_instruction", {"texte": "Relis le LISEZMOI du pont"})
        r = self.client("hook", "PostToolUse", entree={"tool_name": "Glob", "tool_input": {"pattern": "*.md"}})
        sortie = json.loads(r.stdout)
        contexte = sortie["hookSpecificOutput"]["additionalContext"]
        self.assertEqual(sortie["hookSpecificOutput"]["hookEventName"], "PostToolUse")
        self.assertIn("Relis le LISEZMOI du pont", contexte)
        self.assertIn("pas de l'utilisateur lui-même", contexte)
        # À l'arrêt : une instruction arrivée entre-temps fait continuer Claude.
        self.outil("envoyer_instruction", {"texte": "Puis lance les tests", "urgente": True})
        arret = json.loads(self.client("hook", "Stop", entree={"stop_hook_active": False}).stdout)
        self.assertEqual(arret["decision"], "block")
        self.assertIn("(urgente) : Puis lance les tests", arret["reason"])
        self.assertEqual(self.client("hook", "Stop", entree={"stop_hook_active": True}).stdout, "")

    def test_3_fin_de_session_garde_les_instructions(self):
        self.outil("envoyer_instruction", {"texte": "Instruction pour la suite"})
        self.assertEqual(self.client("hook", "SessionEnd", entree={"reason": "exit"}).stdout, "")
        etat = self.outil("etat_claude")["structuredContent"]
        self.assertEqual(etat["instructions_en_attente"], 1)
        r = self.client("etape", "Je reprends", "--etape", "Reprise")
        self.assertEqual(r.returncode, 0, r.stderr)
        self.assertRegex(r.stdout, r"Publié \(#\d+\)\.\nINSTRUCTION #(\d+) : Instruction pour la suite \[lue\]")
        ident = re.search(r"INSTRUCTION #(\d+)", r.stdout).group(1)
        self.assertEqual(self.client("repondre", ident, "faite", "C'est fait").returncode, 0)
        suivi = self.outil("suivi_instructions")["structuredContent"]["instructions"]
        faite = next(i for i in suivi if str(i["id"]) == ident)
        self.assertEqual((faite["statut"], faite["reponse"]), ("faite", "C'est fait"))

    def test_4_sans_liaison_rien_ne_part(self):
        with tempfile.TemporaryDirectory() as vide:
            r = self.client("hook", "PostToolUse", entree={"tool_name": "Bash", "tool_input": {}}, dossier=vide)
            self.assertEqual((r.returncode, r.stdout), (0, ""))
            self.assertFalse((Path(vide) / "file.jsonl").exists())
            r = self.client("etape", "x", dossier=vide)
            self.assertEqual(r.returncode, 1)
            self.assertIn("pas reliée", r.stderr)

    def test_5_session_lancee_par_le_pont(self):
        r = self.outil("lancer_claude", {"texte": "Une tâche à part"})
        self.assertFalse(r.get("isError"), r)
        texte = json.loads(urllib.request.urlopen(f"{self.base}/lancements", timeout=10).read().decode())[-1]
        ticket = re.search(r"Ticket du pont : (pt_\S+)", texte).group(1)
        with tempfile.TemporaryDirectory() as dossier:
            r = self.client("ticket", ticket, "--adresse", self.adresse, "--nom", "Tâche à part", dossier=dossier)
            self.assertEqual(r.returncode, 0, r.stderr)
            self.assertRegex(r.stdout, r"Session S\d+ reliée au pont\.\nINSTRUCTION #\d+ : Une tâche à part \[lue\]")
            self.assertNotIn(ticket, r.stdout + r.stderr)
            self.assertEqual(os.stat(Path(dossier) / "cle").st_mode & 0o777, 0o600)
            self.assertEqual(os.stat(dossier).st_mode & 0o777, 0o700)
            self.assertNotIn((Path(dossier) / "cle").read_text(), r.stdout + r.stderr)
            # Un ticket ne sert qu'une fois ; une adresse en clair hors de cette machine est refusée.
            self.assertEqual(self.client("ticket", ticket, "--adresse", self.adresse, dossier=dossier).returncode, 1)
            refus = self.client("ticket", ticket, "--adresse", "http://exemple.test/pont", dossier=dossier)
            self.assertIn("adresse attendue", refus.stderr)
        sessions = self.outil("etat_claude")["structuredContent"]["sessions"]
        self.assertTrue(any(s.get("url") == "https://claude.ai/code/session_0123456789abcdefABCD" for s in sessions))


if __name__ == "__main__":
    unittest.main(verbosity=2)
