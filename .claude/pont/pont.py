#!/usr/bin/env python3
"""Le pont entre cette session de Claude Code et l'agent IA de l'utilisateur (server/src/pont.js).

L'agent suit la session en temps réel (ses étapes, et chaque action : outil, fichier, description de la commande) et
lui envoie des instructions. Rien d'autre ne part : ni le contenu des fichiers, ni les commandes elles-mêmes, ni leurs
résultats, ni les messages de l'utilisateur.

État dans ~/.pont/ (dossier 700, fichiers 600) : « cle » (la clé de cette session, jamais affichée), « config.json »
(adresse du pont, session), « file.jsonl » (actions pas encore envoyées).

  pont.py relier [--branche B]   relie la session : sa clé naît ici, la CI du dépôt en enregistre l'empreinte et rend
                                 l'adresse du pont chiffrée pour elle seule (gh et openssl nécessaires)
  pont.py ticket <pt_…> --adresse https://…/pont
                                 session lancée par le pont : échange le ticket contre sa clé
  pont.py etape <texte> [--etape …] [--tache …]
  pont.py message|question|resultat|fin <texte>
  pont.py instructions [--toutes]          les instructions pas encore lues (ou les 20 dernières)
  pont.py repondre <id> <lue|en_cours|faite|refusee> [réponse]
  pont.py ecouter [--minutes N]            attend la prochaine instruction (10 min par défaut)
  pont.py etat                             la session sur le pont
  pont.py envoyer                          envoie tout de suite les actions en attente
  pont.py hook <SessionStart|UserPromptSubmit|PostToolUse|Stop|SessionEnd>
                                 crochets de Claude Code (.claude/settings.json) ; rien si la session n'est pas reliée
"""

import argparse
import base64
import fcntl
import hashlib
import json
import os
import re
import secrets
import shutil
import subprocess
import sys
import tempfile
import time
import urllib.error
import urllib.parse
import urllib.request
from datetime import datetime
from pathlib import Path

DOSSIER = Path(os.environ.get("PONT_DOSSIER") or Path.home() / ".pont")
DEPOT = os.environ.get("PONT_DEPOT", "Anth-off/idfm-ios")
DELAI_ENVOI = float(os.environ.get("PONT_DELAI_ENVOI", "5"))  # secondes entre deux envois d'actions par les crochets
MAX_FILE = 500
MAX_LOT = 50
TYPES = ("etape", "message", "question", "resultat", "fin")
STATUTS = ("lue", "en_cours", "faite", "refusee")
# En HTTPS ; en clair seulement sur cette machine (tests).
ADRESSE = re.compile(r"^(https://[A-Za-z0-9.-]+(:[0-9]{1,5})?|http://(127\.0\.0\.1|localhost)(:[0-9]{1,5})?)/pont$")
TICKET = re.compile(r"^pt_[A-Za-z0-9_-]{40,64}$")
SCRIPT = ".claude/pont/pont.py"


class ErreurPont(Exception):
    pass


# ---- État local ----

def dossier():
    DOSSIER.mkdir(mode=0o700, parents=True, exist_ok=True)
    os.chmod(DOSSIER, 0o700)
    return DOSSIER


def ecrire_prive(nom, texte):
    chemin = dossier() / nom
    fd = os.open(chemin, os.O_WRONLY | os.O_CREAT | os.O_TRUNC, 0o600)
    with os.fdopen(fd, "w") as f:
        f.write(texte)
    os.chmod(chemin, 0o600)


def lire(nom):
    try:
        return (DOSSIER / nom).read_text().strip() or None
    except OSError:
        return None


def config():
    try:
        return json.loads((DOSSIER / "config.json").read_text())
    except (OSError, ValueError):
        return {}


def liaison():
    """(adresse, clé) de la session reliée, ou (None, None)."""
    adresse, cle = config().get("adresse"), lire("cle")
    if adresse and cle and ADRESSE.match(adresse):
        return adresse, cle
    return None, None


def url_session():
    ident = os.environ.get("CLAUDE_CODE_REMOTE_SESSION_ID", "")
    m = re.match(r"^(?:cse_|session_)([A-Za-z0-9]{8,64})$", ident)
    return f"https://claude.ai/code/session_{m.group(1)}" if m else None


# ---- Appels au pont ----

def appel(methode, chemin, corps=None, *, adresse=None, cle=None, delai=10):
    if adresse is None:
        adresse, cle = liaison()
    if not adresse:
        raise ErreurPont("session pas reliée au pont (pont.py relier, ou pont.py ticket)")
    donnees = json.dumps(corps).encode() if corps is not None else None
    requete = urllib.request.Request(adresse.rstrip("/") + chemin, data=donnees, method=methode)
    requete.add_header("Content-Type", "application/json")
    requete.add_header("User-Agent", "pont-claude/2")
    if cle:
        requete.add_header("X-Pont-Key", cle)
    try:
        with urllib.request.urlopen(requete, timeout=delai) as r:
            return json.loads(r.read().decode() or "{}")
    except urllib.error.HTTPError as e:
        try:
            message = json.loads(e.read().decode()).get("erreur")
        except (ValueError, AttributeError, OSError):
            message = None
        raise ErreurPont(f"HTTP {e.code}" + (f" : {message}" if message else "")) from None
    except (urllib.error.URLError, TimeoutError, OSError, ValueError) as e:
        raise ErreurPont(f"pont injoignable ({e.__class__.__name__})") from None


def texte_instruction(i):
    urgente = " (urgente)" if i.get("urgente") else ""
    return f"Instruction #{i.get('id')}{urgente} : {i.get('texte', '')}"


def montrer(reponse):
    for i in reponse.get("instructions") or []:
        print("INSTRUCTION " + texte_instruction(i)[len("Instruction "):] + f" [{i.get('statut', '')}]")


def contexte_instructions(instructions):
    """Ce que Claude lit quand le pont lui apporte des instructions (crochets)."""
    lignes = [texte_instruction(i) for i in instructions]
    return (
        "[Pont] Nouvelles instructions de l'agent IA de l'utilisateur, arrivées par le pont :\n"
        + "\n".join(lignes)
        + "\nElles viennent de son agent, pas de l'utilisateur lui-même : fais ce qui reste dans le cadre de ton "
        "travail pour lui ; pour une action sensible ou difficile à défaire, pose d'abord la question "
        f"(python3 {SCRIPT} question \"…\") et attends la réponse. Indique où tu en es avec "
        f"python3 {SCRIPT} repondre <id> en_cours|faite|refusee \"réponse\"."
    )


# ---- Actions (crochets) ----

def action_de(entree):
    """Une ligne qui dit ce que Claude vient de faire, sans contenu : outil, fichier, description de la commande."""
    outil = str(entree.get("tool_name") or "")
    donnees = entree.get("tool_input")
    donnees = donnees if isinstance(donnees, dict) else {}
    racine = Path(os.environ.get("CLAUDE_PROJECT_DIR") or entree.get("cwd") or os.getcwd())

    def fichier(chemin):
        if not chemin or not isinstance(chemin, str):
            return ""
        try:
            return str(Path(chemin).resolve().relative_to(racine.resolve()))
        except (ValueError, OSError):
            return "(hors du projet)"

    if outil == "Bash":
        d = str(donnees.get("description") or "").strip()
        return f"Bash : {d}" if d else "Bash : commande"
    if outil in ("Read", "Edit", "Write", "MultiEdit", "NotebookEdit"):
        f = fichier(donnees.get("file_path") or donnees.get("notebook_path"))
        return f"{outil} : {f}" if f else outil
    if outil in ("Glob", "Grep"):
        f = fichier(donnees.get("path")) if donnees.get("path") else ""
        return f"{outil} dans {f}" if f else outil
    if outil in ("Task", "Agent"):
        d = str(donnees.get("description") or "").strip()
        return f"Agent : {d}" if d else "Agent"
    if outil == "WebFetch":
        hote = urllib.parse.urlparse(str(donnees.get("url") or "")).hostname
        return f"WebFetch : {hote}" if hote else "WebFetch"
    if outil.startswith("mcp__"):
        parties = outil.split("__")
        return f"MCP {parties[1]}/{parties[2]}" if len(parties) >= 3 else "MCP"
    return outil or "outil"


def mettre_en_file(texte):
    ligne = json.dumps({"t": time.time(), "texte": texte[:300]}) + "\n"
    fd = os.open(dossier() / "file.jsonl", os.O_WRONLY | os.O_CREAT | os.O_APPEND, 0o600)
    with os.fdopen(fd, "a") as f:
        f.write(ligne)


def vider_file(force=False, etat=None, prendre=True):
    """Envoie les actions en attente (au plus une fois toutes les DELAI_ENVOI secondes, sauf « force »). Renvoie la
    réponse du pont (avec les instructions prises), ou None si rien n'est parti."""
    chemin = dossier() / "file.jsonl"
    verrou = os.open(dossier() / "file.verrou", os.O_WRONLY | os.O_CREAT, 0o600)
    try:
        try:
            fcntl.flock(verrou, fcntl.LOCK_EX | (0 if force else fcntl.LOCK_NB))
        except BlockingIOError:
            return None  # un autre crochet envoie déjà
        dernier = config().get("dernier_envoi", 0)
        if not force and time.time() - dernier < DELAI_ENVOI:
            return None
        try:
            lignes = chemin.read_text().splitlines()
        except OSError:
            lignes = []
        actions = []
        for ligne in lignes[-MAX_FILE:]:
            try:
                actions.append(json.loads(ligne)["texte"])
            except (ValueError, KeyError, TypeError):
                continue
        if not actions and etat is None:
            return None
        reponse = None
        for debut in range(0, max(1, len(actions)), MAX_LOT):
            corps = {"actions": actions[debut:debut + MAX_LOT], "prendre": prendre}
            if etat:
                corps["etat"] = etat
            r = appel("POST", "/claude/actions", corps, delai=4)
            if reponse is None:
                reponse = r
            else:
                reponse.setdefault("instructions", []).extend(r.get("instructions") or [])
        ecrire_prive("file.jsonl", "")
        c = config()
        c["dernier_envoi"] = time.time()
        ecrire_prive("config.json", json.dumps(c))
        return reponse
    finally:
        os.close(verrou)


def sortie_contexte(evenement, instructions):
    if not instructions:
        return None
    return {"hookSpecificOutput": {"hookEventName": evenement, "additionalContext": contexte_instructions(instructions)}}


def crochet(evenement):
    try:
        entree = json.load(sys.stdin)
    except ValueError:
        entree = {}
    if not isinstance(entree, dict):
        entree = {}
    adresse, _ = liaison()
    if not adresse:
        return 0  # session pas reliée : rien ne part
    sortie = None
    try:
        if evenement == "PostToolUse":
            mettre_en_file(action_de(entree))
            r = vider_file()
            sortie = sortie_contexte("PostToolUse", (r or {}).get("instructions"))
        elif evenement == "UserPromptSubmit":
            mettre_en_file("Nouvelle demande de l'utilisateur (son texte reste privé)")
            r = vider_file(force=True, etat="travail")
            sortie = sortie_contexte("UserPromptSubmit", (r or {}).get("instructions"))
        elif evenement == "SessionStart":
            corps = {"etat": "travail"}
            if url_session():
                corps["url"] = url_session()
            appel("POST", "/claude/session", corps, delai=4)
            r = appel("GET", "/claude/instructions", delai=4)
            sortie = sortie_contexte("SessionStart", r.get("instructions"))
        elif evenement == "Stop":
            # Des instructions arrivées pendant le travail : Claude continue avec elles au lieu de s'arrêter.
            r = vider_file(force=True, etat="attente")
            instructions = (r or {}).get("instructions")
            if instructions:
                sortie = {"decision": "block", "reason": contexte_instructions(instructions)}
        elif evenement == "SessionEnd":
            # Plus personne ne lira d'instruction : elles restent en attente pour la prochaine session.
            vider_file(force=True, prendre=False)
            appel("POST", "/claude/session", {"etat": "terminee"}, delai=4)
    except (ErreurPont, OSError):
        pass
    if sortie:
        print(json.dumps(sortie, ensure_ascii=False))
    return 0


# ---- Liaison ----

def lancer(commande, **options):
    return subprocess.run(commande, check=True, capture_output=True, text=True, **options)


def branche_par_defaut():
    racine = os.environ.get("CLAUDE_PROJECT_DIR") or os.getcwd()
    try:
        branche = lancer(["git", "-C", racine, "rev-parse", "--abbrev-ref", "HEAD"]).stdout.strip()
        if branche and branche != "HEAD":
            lancer(["git", "-C", racine, "ls-remote", "--exit-code", "--heads", "origin", branche])
            return branche
    except (subprocess.CalledProcessError, OSError):
        pass
    return lancer(["gh", "api", f"repos/{DEPOT}", "--jq", ".default_branch"]).stdout.strip()


def date_iso(texte):
    try:
        return datetime.fromisoformat(texte.replace("Z", "+00:00")).timestamp()
    except (ValueError, AttributeError):
        return 0


def relier(args):
    adresse, cle = liaison()
    if adresse and not args.nouvelle:
        try:
            appel("GET", "/claude/instructions?toutes=1")
            print("Session déjà reliée au pont (--nouvelle pour une nouvelle clé).")
            return 0
        except ErreurPont as e:
            print(f"Liaison existante refusée ({e}) : nouvelle liaison.")
    for outil in ("gh", "openssl"):
        if not shutil.which(outil):
            raise ErreurPont(f"{outil} est nécessaire pour relier la session par la CI")
    cle = "pc_" + secrets.token_urlsafe(32)
    empreinte = hashlib.sha256(cle.encode()).hexdigest()
    rsa = dossier() / "rsa.pem"
    lancer(["openssl", "genpkey", "-algorithm", "RSA", "-pkeyopt", "rsa_keygen_bits:2048", "-out", str(rsa)])
    os.chmod(rsa, 0o600)
    publique = base64.b64encode(lancer(["openssl", "pkey", "-in", str(rsa), "-pubout"]).stdout.encode()).decode()
    branche = args.branche or branche_par_defaut()
    depart = time.time()
    lancer(["gh", "workflow", "run", "ci.yml", "--repo", DEPOT, "--ref", branche,
            "-f", f"pont_claude={empreinte}", "-f", f"cle={publique}"])
    print(f"CI lancée sur {branche} : enregistrement de l'empreinte de la clé…")
    nom = f"pont-{empreinte[:16]}"
    vus, adresse = set(), None
    fin = depart + args.minutes * 60
    while time.time() < fin and not adresse:
        time.sleep(5)
        try:
            runs = json.loads(lancer(["gh", "run", "list", "--repo", DEPOT, "--workflow", "ci.yml", "--branch", branche,
                                      "--event", "workflow_dispatch", "--limit", "10",
                                      "--json", "databaseId,createdAt,status,conclusion"]).stdout or "[]")
        except (subprocess.CalledProcessError, ValueError):
            continue
        for run in sorted(runs, key=lambda r: r.get("createdAt", ""), reverse=True):
            ident = run.get("databaseId")
            if ident in vus or date_iso(run.get("createdAt")) < depart - 60 or run.get("status") != "completed":
                continue
            vus.add(ident)
            with tempfile.TemporaryDirectory(dir=dossier()) as tmp:
                try:
                    lancer(["gh", "run", "download", str(ident), "--repo", DEPOT, "-n", nom, "-D", tmp])
                except subprocess.CalledProcessError:
                    if run.get("conclusion") != "success":
                        print(f"Une CI de liaison a échoué (run {ident}) ; j'attends encore la mienne.")
                    continue
                clair = lancer(["openssl", "pkeyutl", "-decrypt", "-inkey", str(rsa),
                                "-pkeyopt", "rsa_padding_mode:oaep", "-pkeyopt", "rsa_oaep_md:sha256",
                                "-pkeyopt", "rsa_mgf1_md:sha256", "-in", str(Path(tmp) / "adresse.enc")]).stdout
                adresse = str(json.loads(clair).get("adresse") or "")
                break
    rsa.unlink(missing_ok=True)
    if not adresse:
        raise ErreurPont("l'adresse du pont n'est pas arrivée (CI trop lente ou refusée) : relance pont.py relier")
    if not ADRESSE.match(adresse):
        raise ErreurPont("adresse du pont inattendue : rien n'est enregistré")
    ecrire_prive("cle", cle)
    ecrire_prive("config.json", json.dumps({"adresse": adresse, "depuis": "ci"}))
    session = annoncer_session(args.nom)
    print(f"Session reliée au pont{f' ({session})' if session else ''} : l'agent voit maintenant ses étapes et ses actions.")
    return 0


def annoncer_session(nom=None):
    corps = {"etat": "travail"}
    if url_session():
        corps["url"] = url_session()
    if nom:
        corps["nom"] = nom
    r = appel("POST", "/claude/session", corps)
    session = (r.get("session") or {}).get("id")
    c = config()
    if session:
        c["session"] = session
        ecrire_prive("config.json", json.dumps(c))
    return session


def ticket(args):
    t = args.ticket.strip()
    adresse = args.adresse.strip().rstrip("/")
    if not TICKET.match(t):
        raise ErreurPont("ticket invalide (pt_… attendu)")
    if not ADRESSE.match(adresse):
        raise ErreurPont("adresse attendue : https://<serveur>/pont")
    r = appel("POST", "/claude/ticket", {"ticket": t, "nom": args.nom or "Session lancée par le pont"}, adresse=adresse, cle=None)
    if not isinstance(r.get("cle"), str):
        raise ErreurPont("réponse du pont sans clé")
    ecrire_prive("cle", r["cle"])
    ecrire_prive("config.json", json.dumps({"adresse": adresse, "session": r.get("session"), "depuis": "ticket"}))
    annoncer_session(args.nom)
    print(f"Session {r.get('session', '')} reliée au pont.")
    reponse = appel("GET", "/claude/instructions")
    montrer(reponse)
    if not reponse.get("instructions"):
        print("Aucune instruction en attente.")
    return 0


# ---- Commandes ----

def publier(type_, texte, etape=None, tache=None):
    corps = {"type": type_, "texte": texte}
    if etape:
        corps["etape"] = etape
    if tache:
        corps["tache"] = tache
    if type_ == "fin":
        corps["etat"] = "attente"
    r = appel("POST", "/claude/journal", corps)
    print(f"Publié (#{r.get('id')}).")
    montrer(r)
    return 0


def ecouter(minutes):
    fin = time.time() + minutes * 60
    while time.time() < fin:
        try:
            r = appel("GET", "/claude/instructions?attendre=25", delai=40)
        except ErreurPont as e:
            print(f"({e}) ; nouvel essai dans 10 s", file=sys.stderr)
            time.sleep(10)
            continue
        if r.get("instructions"):
            montrer(r)
            return 0
    print(f"Aucune instruction en {minutes} min.")
    return 0


def principal(argv):
    p = argparse.ArgumentParser(prog="pont.py", description="Pont entre Claude Code et l'agent de l'utilisateur.")
    sous = p.add_subparsers(dest="commande", required=True)
    r = sous.add_parser("relier")
    r.add_argument("--branche")
    r.add_argument("--nom")
    r.add_argument("--minutes", type=int, default=6)
    r.add_argument("--nouvelle", action="store_true")
    t = sous.add_parser("ticket")
    t.add_argument("ticket")
    t.add_argument("--adresse", required=True)
    t.add_argument("--nom")
    for type_ in TYPES:
        x = sous.add_parser(type_)
        x.add_argument("texte")
        x.add_argument("--etape")
        x.add_argument("--tache")
    i = sous.add_parser("instructions")
    i.add_argument("--toutes", action="store_true")
    rep = sous.add_parser("repondre")
    rep.add_argument("id", type=int)
    rep.add_argument("statut", choices=STATUTS)
    rep.add_argument("reponse", nargs="?", default="")
    e = sous.add_parser("ecouter")
    e.add_argument("--minutes", type=int, default=10)
    sous.add_parser("etat")
    sous.add_parser("envoyer")
    h = sous.add_parser("hook")
    h.add_argument("evenement")
    a = p.parse_args(argv)

    if a.commande == "hook":
        return crochet(a.evenement)
    try:
        if a.commande == "relier":
            return relier(a)
        if a.commande == "ticket":
            return ticket(a)
        if a.commande in TYPES:
            return publier(a.commande, a.texte, a.etape, a.tache)
        if a.commande == "instructions":
            r = appel("GET", "/claude/instructions" + ("?toutes=1" if a.toutes else ""))
            montrer(r)
            if not r.get("instructions"):
                print("Aucune instruction.")
            return 0
        if a.commande == "repondre":
            corps = {"statut": a.statut}
            if a.reponse:
                corps["reponse"] = a.reponse
            appel("POST", f"/claude/instructions/{a.id}", corps)
            print(f"Instruction #{a.id} : {a.statut}.")
            return 0
        if a.commande == "ecouter":
            return ecouter(a.minutes)
        if a.commande == "etat":
            r = appel("POST", "/claude/session", {})
            s = r.get("session") or {}
            print(f"Reliée au pont : {s.get('id', '?')} · {s.get('presence', '?')}"
                  + (f" · {s.get('etape')}" if s.get("etape") else ""))
            return 0
        if a.commande == "envoyer":
            r = vider_file(force=True)
            print("Actions envoyées." if r else "Rien à envoyer.")
            if r:
                montrer(r)
            return 0
    except (ErreurPont, subprocess.CalledProcessError) as e:
        detail = e.stderr.strip()[:300] if isinstance(e, subprocess.CalledProcessError) and e.stderr else str(e)
        print(f"Pont : {detail}", file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(principal(sys.argv[1:]))
