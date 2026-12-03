#!/usr/bin/env python3
"""Automatise App Store Connect pour l'envoi TestFlight de Témoin.

  asc.py prepare      Déclare les identifiants de l'app et de l'extension s'ils n'existent pas,
                      retrouve le Team ID et vérifie que la fiche de l'app existe ; si elle manque,
                      affiche la marche à suivre et attend sa création (APP_WAIT_MINUTES, 0 par défaut).
                      Écrit APP_TEAM_ID et APP_BUNDLE_ID dans $GITHUB_ENV et team_id dans $GITHUB_OUTPUT.
  asc.py add-tester   Crée le groupe interne « Équipe Témoin » (reçoit tous les builds)
                      et y ajoute TESTER_EMAIL, ou à défaut le titulaire du compte.
  asc.py status       Affiche l'état des derniers builds et des testeurs du groupe.
  asc.py invite       Comme add-tester, puis renvoie l'invitation TestFlight par e-mail.
  asc.py wait         Attend qu'Apple ait traité le build BUILD_VERSION (BUILD_WAIT_MINUTES, 40 par défaut)
                      et dit s'il est prêt à tester ; échoue si Apple l'a refusé, avec son motif quand
                      l'API le donne.

Variables : ASC_KEY_PATH, ASC_KEY_ID, ASC_ISSUER_ID, APP_BUNDLE_ID,
            APP_TEAM_ID, TESTER_EMAIL, APP_WAIT_MINUTES, BUILD_VERSION, BUILD_WAIT_MINUTES (facultatives).
"""

import json
import os
import sys
import time
import urllib.error
import urllib.parse
import urllib.request

API = "https://api.appstoreconnect.apple.com/v1"
APP_NAME = "Témoin de poche"
# Nom des identifiants chez Apple : lettres et chiffres sans accents.
BUNDLE_NAME = "Temoin"
GROUP_NAME = "Équipe Témoin"
EXTENSION_SUFFIX = ".widgets"


class ApiError(Exception):
    def __init__(self, status, body):
        super().__init__(f"HTTP {status}: {body}")
        self.status = status
        self.body = body


def write_summary(text):
    path = os.environ.get("GITHUB_STEP_SUMMARY")
    if path:
        with open(path, "a", encoding="utf-8") as handle:
            handle.write(text + "\n")


def fail(message):
    print(f"::error::{message}")
    write_summary(f"### Action requise\n\n{message}")
    sys.exit(1)


def make_token(key_path, key_id, issuer_id):
    import jwt  # PyJWT, installé par le workflow

    with open(key_path, "r", encoding="utf-8") as handle:
        private_key = handle.read()
    now = int(time.time())
    payload = {"iss": issuer_id, "iat": now, "exp": now + 15 * 60, "aud": "appstoreconnect-v1"}
    return jwt.encode(payload, private_key, algorithm="ES256", headers={"kid": key_id, "typ": "JWT"})


class Client:
    """Appels à l'API ; le jeton (valable 15 min) est renouvelé toutes les 10 min."""

    def __init__(self, token_factory):
        self.token_factory = token_factory
        self.token = None
        self.issued = 0

    def call(self, method, path, body=None):
        if self.token is None or time.time() - self.issued > 600:
            self.token = self.token_factory()
            self.issued = time.time()
        url = path if path.startswith("http") else f"{API}{path}"
        data = json.dumps(body).encode("utf-8") if body is not None else None
        request = urllib.request.Request(url, data=data, method=method)
        request.add_header("Authorization", f"Bearer {self.token}")
        request.add_header("Content-Type", "application/json")
        try:
            with urllib.request.urlopen(request, timeout=30) as response:
                raw = response.read()
                return json.loads(raw) if raw else {}
        except urllib.error.HTTPError as error:
            raise ApiError(error.code, error.read().decode("utf-8", "replace")) from None


def query(params):
    return urllib.parse.urlencode(params)


# --- prepare -----------------------------------------------------------------

def ensure_bundle_id(client, identifier, name):
    """Renvoie le préfixe d'équipe (seedId) de l'identifiant, en le déclarant au besoin."""
    found = client.call("GET", f"/bundleIds?{query({'filter[identifier]': identifier, 'limit': 5})}")["data"]
    for item in found:
        if item["attributes"].get("identifier") == identifier:
            return item["attributes"].get("seedId")
    try:
        created = client.call("POST", "/bundleIds", {
            "data": {
                "type": "bundleIds",
                "attributes": {"identifier": identifier, "name": name, "platform": "IOS"},
            }
        })
    except ApiError as error:
        if error.status == 409:
            fail(
                f"L'identifiant {identifier} est déjà pris par un autre développeur. "
                "Ajoutez une variable GitHub APP_BUNDLE_ID avec un autre identifiant (ex. com.votrenom.temoin)."
            )
        raise
    print(f"Identifiant {identifier} déclaré chez Apple.")
    return created["data"]["attributes"].get("seedId")


def find_app(client, bundle_id):
    apps = client.call("GET", f"/apps?{query({'filter[bundleId]': bundle_id, 'limit': 1})}")["data"]
    return apps[0]["id"] if apps else None


def missing_app_message(bundle_id):
    return (
        "La fiche de l'app n'existe pas encore dans App Store Connect. "
        "Ouvrez appstoreconnect.apple.com › Apps › « + » › Nouvelle app : plateforme iOS, "
        f"nom « {APP_NAME} » (ou un autre s'il est déjà pris, ex. « Témoin – preuves audio »), langue Français, "
        f"identifiant de lot « {bundle_id} » (il apparaît dans la liste), SKU au choix (ex. temoin), "
        "accès complet."
    )


def wait_for_app(client, bundle_id, minutes, sleep=time.sleep):
    app_id = find_app(client, bundle_id)
    if app_id or minutes <= 0:
        return app_id
    message = missing_app_message(bundle_id)
    print(f"::warning::{message} Le workflow attend sa création ({minutes} min au plus).")
    write_summary(f"### En attente de la fiche de l'app\n\n{message}\n\nLe workflow reprend tout seul dès qu'elle existe.")
    deadline = time.time() + minutes * 60
    while time.time() < deadline:
        sleep(30)
        try:
            app_id = find_app(client, bundle_id)
        except ApiError as error:
            if error.status not in (429,) and error.status < 500:
                raise
            print(f"App Store Connect indisponible ({error.status}), nouvel essai dans 30 s.")
            continue
        except (urllib.error.URLError, TimeoutError, OSError) as error:
            print(f"Réseau indisponible ({error}), nouvel essai dans 30 s.")
            continue
        if app_id:
            print("Fiche de l'app trouvée, on continue.")
            return app_id
    return None


def prepare(client, env, sleep=time.sleep):
    bundle_id = env["APP_BUNDLE_ID"]
    seed = ensure_bundle_id(client, bundle_id, BUNDLE_NAME)
    ensure_bundle_id(client, f"{bundle_id}{EXTENSION_SUFFIX}", f"{BUNDLE_NAME} Widgets")
    team_id = env.get("APP_TEAM_ID") or seed
    if not team_id:
        fail("Team ID introuvable. Ajoutez une variable GitHub APP_TEAM_ID (developer.apple.com › Membership).")

    try:
        minutes = int(env.get("APP_WAIT_MINUTES") or "0")
    except ValueError:
        minutes = 0
    if not wait_for_app(client, bundle_id, minutes, sleep=sleep):
        fail(missing_app_message(bundle_id) + " Puis relancez ce workflow.")

    github_env = os.environ.get("GITHUB_ENV")
    if github_env:
        with open(github_env, "a", encoding="utf-8") as handle:
            handle.write(f"APP_TEAM_ID={team_id}\nAPP_BUNDLE_ID={bundle_id}\n")
    github_output = os.environ.get("GITHUB_OUTPUT")
    if github_output:
        with open(github_output, "a", encoding="utf-8") as handle:
            handle.write(f"team_id={team_id}\n")
    print(f"Prêt : équipe {team_id}, app {bundle_id}.")


# --- add-tester --------------------------------------------------------------

def find_or_create_group(client, app_id):
    groups = client.call("GET", f"/apps/{app_id}/betaGroups?limit=200")["data"]
    for group in groups:
        attributes = group["attributes"]
        if attributes.get("name") == GROUP_NAME and attributes.get("isInternalGroup"):
            return group["id"]
    created = client.call("POST", "/betaGroups", {
        "data": {
            "type": "betaGroups",
            "attributes": {"name": GROUP_NAME, "isInternalGroup": True, "hasAccessToAllBuilds": True},
            "relationships": {"app": {"data": {"type": "apps", "id": app_id}}},
        }
    })
    print(f"Groupe interne « {GROUP_NAME} » créé.")
    return created["data"]["id"]


def testers_to_add(client, env):
    """L'adresse demandée, sinon le ou les titulaires du compte."""
    if env.get("TESTER_EMAIL"):
        return [{"email": env["TESTER_EMAIL"]}]
    users = client.call("GET", f"/users?{query({'filter[roles]': 'ACCOUNT_HOLDER', 'limit': 10})}")["data"]
    people = []
    for user in users:
        attributes = user["attributes"]
        if attributes.get("username"):
            person = {"email": attributes["username"]}
            if attributes.get("firstName"):
                person["firstName"] = attributes["firstName"]
            if attributes.get("lastName"):
                person["lastName"] = attributes["lastName"]
            people.append(person)
    if not people:
        fail("Aucun titulaire de compte trouvé. Ajoutez une variable GitHub TESTER_EMAIL avec votre adresse App Store Connect.")
    return people


def add_tester(client, group_id, person):
    try:
        client.call("POST", "/betaTesters", {
            "data": {
                "type": "betaTesters",
                "attributes": person,
                "relationships": {"betaGroups": {"data": [{"type": "betaGroups", "id": group_id}]}},
            }
        })
        print("Testeur ajouté au groupe interne.")
        return
    except ApiError as error:
        if error.status != 409:
            raise
    # Déjà testeur ailleurs : on le rattache au groupe.
    found = client.call("GET", f"/betaTesters?{query({'filter[email]': person['email'], 'limit': 1})}")["data"]
    if not found:
        raise ApiError(409, "testeur introuvable après un conflit")
    try:
        client.call("POST", f"/betaGroups/{group_id}/relationships/betaTesters", {
            "data": [{"type": "betaTesters", "id": found[0]["id"]}]
        })
        print("Testeur existant rattaché au groupe interne.")
    except ApiError as error:
        if error.status != 409:
            raise
        print("Testeur déjà présent dans le groupe.")


def add_testers(client, env):
    app_id = find_app(client, env["APP_BUNDLE_ID"])
    if not app_id:
        fail(f"Aucune app {env['APP_BUNDLE_ID']} dans App Store Connect.")
    group_id = find_or_create_group(client, app_id)
    for person in testers_to_add(client, env):
        add_tester(client, group_id, person)


# --- status / invite ---------------------------------------------------------

def mask(email):
    """a***@exemple.com : assez pour se reconnaître, sans exposer l'adresse dans les journaux."""
    name, _, domain = email.partition("@")
    return f"{name[:1]}***@{domain}" if domain else "***"


def summary(lines):
    for line in lines:
        print(line)
    write_summary("\n".join(lines))


def build_lines(client, app_id):
    params = query({"filter[app]": app_id, "sort": "-uploadedDate", "limit": 3})
    builds = client.call("GET", f"/builds?{params}")["data"]
    if not builds:
        return ["- Aucun build reçu par Apple pour l'instant."]
    lines = []
    for build in builds:
        attributes = build["attributes"]
        beta = {}
        try:
            beta = client.call("GET", f"/builds/{build['id']}/buildBetaDetail")["data"]["attributes"]
        except ApiError:
            pass
        lines.append(
            f"- Build {attributes.get('version')} envoyé le {str(attributes.get('uploadedDate', ''))[:16].replace('T', ' ')} : "
            f"traitement {attributes.get('processingState')}, test interne {beta.get('internalBuildState', '?')}"
            + (" (expiré)" if attributes.get("expired") else "")
        )
    return lines


def tester_lines(client, group_id):
    testers = client.call("GET", f"/betaGroups/{group_id}/betaTesters?limit=50")["data"]
    if not testers:
        return ["- Aucun testeur dans le groupe."]
    lines = []
    for tester in testers:
        attributes = tester["attributes"]
        state = attributes.get("state") or attributes.get("inviteType") or "?"
        lines.append(f"- {mask(attributes.get('email') or '')} : {state}")
    return lines


def status(client, env):
    app_id = find_app(client, env["APP_BUNDLE_ID"])
    if not app_id:
        fail(f"Aucune app {env['APP_BUNDLE_ID']} dans App Store Connect.")
    group_id = find_or_create_group(client, app_id)
    summary(["### Builds", *build_lines(client, app_id), "", f"### Testeurs du groupe « {GROUP_NAME} »", *tester_lines(client, group_id)])
    return app_id, group_id


def invite(client, env):
    add_testers(client, env)
    app_id, group_id = status(client, env)
    testers = client.call("GET", f"/betaGroups/{group_id}/betaTesters?limit=50")["data"]
    sent = 0
    for tester in testers:
        try:
            client.call("POST", "/betaTesterInvitations", {
                "data": {
                    "type": "betaTesterInvitations",
                    "relationships": {
                        "app": {"data": {"type": "apps", "id": app_id}},
                        "betaTester": {"data": {"type": "betaTesters", "id": tester["id"]}},
                    },
                }
            })
            sent += 1
            print(f"Invitation renvoyée à {mask(tester['attributes'].get('email') or '')}.")
        except ApiError as error:
            print(f"Invitation non renvoyée à {mask(tester['attributes'].get('email') or '')} ({error.status}) : {error.body[:300]}")
    summary(["", f"Invitations TestFlight renvoyées : {sent}"])


# --- wait --------------------------------------------------------------------

# Test interne possible : build prêt, ou déjà distribué au groupe.
READY_STATES = ("READY_FOR_BETA_TESTING", "IN_BETA_TESTING")
# Un build envoyé apparaît en quelques minutes ; s'il manque encore après ce délai, Apple l'a refusé
# à la réception (motif par e-mail « Action needed » au titulaire du compte).
NOT_VISIBLE_SECONDS = 15 * 60


def find_build(client, app_id, version):
    params = query({"filter[app]": app_id, "filter[version]": version, "sort": "-uploadedDate", "limit": 1})
    builds = client.call("GET", f"/builds?{params}")["data"]
    return builds[0] if builds else None


def internal_state(client, build_id):
    return client.call("GET", f"/builds/{build_id}/buildBetaDetail")["data"]["attributes"].get("internalBuildState")


def upload_problems(client, app_id, version):
    """Motifs de refus de l'envoi de ce build : liste de (code, texte), [] si aucun, None si l'API ne les donne pas."""
    uploads = None
    for params in ({"filter[cfBundleVersion]": version, "limit": 20}, {"limit": 50}):
        try:
            uploads = client.call("GET", f"/apps/{app_id}/buildUploads?{query(params)}")["data"]
            break
        except ApiError as error:
            if error.status == 400:
                continue
            if error.status in (403, 404):
                return None
            raise
    if uploads is None:
        return None
    problems = []
    for upload in uploads:
        attributes = upload.get("attributes") or {}
        if attributes.get("cfBundleVersion") != version:
            continue
        detail = attributes.get("state")
        if not isinstance(detail, dict):
            detail = {"state": detail}
        if detail.get("state") != "FAILED":
            continue
        for error in detail.get("errors") or [{}]:
            problems.append((error.get("code") or "?", error.get("description") or error.get("message") or "envoi refusé"))
    return problems


def invite_waiting_testers(client, app_id, group_id):
    """Un build est prêt : les testeurs du groupe pas encore invités reçoivent l'e-mail TestFlight."""
    testers = client.call("GET", f"/betaGroups/{group_id}/betaTesters?limit=50")["data"]
    for tester in testers:
        attributes = tester["attributes"]
        if attributes.get("state") != "NOT_INVITED":
            continue
        email = mask(attributes.get("email") or "")
        try:
            client.call("POST", "/betaTesterInvitations", {
                "data": {
                    "type": "betaTesterInvitations",
                    "relationships": {
                        "app": {"data": {"type": "apps", "id": app_id}},
                        "betaTester": {"data": {"type": "betaTesters", "id": tester["id"]}},
                    },
                }
            })
            print(f"Invitation TestFlight envoyée à {email}.")
        except ApiError as error:
            print(f"Invitation non envoyée à {email} ({error.status}) : {error.body[:300]}")


def wait_for_build(client, env, sleep=time.sleep, clock=time.time):
    """Attend la fin du traitement par Apple (souvent 5 à 30 min après l'envoi)."""
    version = env["BUILD_VERSION"]
    app_id = find_app(client, env["APP_BUNDLE_ID"])
    if not app_id:
        fail(f"Aucune app {env['APP_BUNDLE_ID']} dans App Store Connect.")
    start = clock()
    deadline = start + float(env.get("BUILD_WAIT_MINUTES") or 40) * 60
    state = beta = None
    problems = []
    uploads_readable = True
    while True:
        try:
            build = find_build(client, app_id, version)
            state = build["attributes"].get("processingState") if build else None
            beta = internal_state(client, build["id"]) if state == "VALID" else None
            if build is None and uploads_readable:
                found = upload_problems(client, app_id, version)
                uploads_readable = found is not None
                problems = found or []
        except ApiError as error:
            if error.status != 429 and error.status < 500:
                raise
            print(f"App Store Connect indisponible ({error.status}).")
        except (urllib.error.URLError, TimeoutError, OSError) as error:
            print(f"Réseau indisponible ({error}).")
        if problems or state in ("INVALID", "FAILED") or (state == "VALID" and beta not in (None, "PROCESSING")):
            break
        now = clock()
        if now >= deadline or (state is None and now - start >= NOT_VISIBLE_SECONDS):
            break
        print(f"Build {version} : {state or 'pas encore visible'}{f' / {beta}' if beta else ''}, nouvel essai dans 60 s.")
        sleep(60)

    _, group_id = status(client, env)
    if problems:
        for code, text in problems:
            print(f"::error::{code} : {text}")
        details = " ; ".join(f"{code} : {text}" for code, text in problems)
        fail(f"Apple a refusé l'envoi du build {version} : {details}")
    if state is None:
        fail(
            f"Le build {version} n'apparaît pas dans App Store Connect : Apple l'a sans doute refusé à la réception. "
            "Le motif est dans l'e-mail « Action needed » envoyé au titulaire du compte."
        )
    if state in ("INVALID", "FAILED"):
        fail(
            f"Apple a refusé le build {version} après l'envoi (état {state}). "
            "Le motif est dans l'e-mail d'App Store Connect envoyé au titulaire du compte."
        )
    if state == "VALID" and beta in READY_STATES:
        summary(["", f"Build {version} prêt à tester dans TestFlight (groupe « {GROUP_NAME} »)."])
        invite_waiting_testers(client, app_id, group_id)
    elif state == "VALID":
        print(f"::warning::Build {version} traité, mais pas encore ouvert au test interne (état {beta}).")
        summary(["", f"Build {version} traité par Apple, test interne : {beta}."])
    else:
        print(f"::warning::Apple n'a pas fini de traiter le build {version} ({state or 'pas encore visible'}) ; il arrivera dans TestFlight dès que ce sera fait.")
        summary(["", f"Build {version} toujours en traitement chez Apple ; il arrivera dans TestFlight dès que ce sera fait."])
    return state, beta


def main(argv):
    if len(argv) != 2 or argv[1] not in ("prepare", "add-tester", "status", "invite", "wait"):
        sys.exit("usage : asc.py prepare | add-tester | status | invite | wait")
    names = (
        "ASC_KEY_PATH", "ASC_KEY_ID", "ASC_ISSUER_ID", "APP_BUNDLE_ID", "APP_TEAM_ID", "TESTER_EMAIL",
        "APP_WAIT_MINUTES", "BUILD_VERSION", "BUILD_WAIT_MINUTES",
    )
    env = {name: os.environ.get(name, "").strip() for name in names}
    missing = [n for n in ("ASC_KEY_PATH", "ASC_KEY_ID", "ASC_ISSUER_ID", "APP_BUNDLE_ID") if not env[n]]
    if missing:
        fail(f"Variables manquantes : {', '.join(missing)}")

    client = Client(lambda: make_token(env["ASC_KEY_PATH"], env["ASC_KEY_ID"], env["ASC_ISSUER_ID"]))
    try:
        if argv[1] == "prepare":
            prepare(client, env)
        elif argv[1] == "add-tester":
            add_testers(client, env)
        elif argv[1] == "status":
            status(client, env)
        elif argv[1] == "wait":
            if not env["BUILD_VERSION"]:
                fail("Variable manquante : BUILD_VERSION")
            wait_for_build(client, env)
        else:
            invite(client, env)
    except ApiError as error:
        if error.status in (401, 403):
            fail(
                "App Store Connect refuse la clé API. Vérifiez ASC_KEY_ID, ASC_ISSUER_ID et ASC_KEY_P8, "
                "et que la clé a le rôle Admin."
            )
        fail(f"App Store Connect a refusé la demande ({error.status}) : {error.body[:500]}")


if __name__ == "__main__":
    main(sys.argv)
