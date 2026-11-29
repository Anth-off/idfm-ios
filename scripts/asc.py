#!/usr/bin/env python3
"""Automatise App Store Connect pour l'envoi TestFlight de Ligne.

  asc.py prepare      Déclare les identifiants de l'app et du widget s'ils n'existent pas,
                      retrouve le Team ID, vérifie que la fiche de l'app existe.
                      Écrit LIGNE_TEAM_ID et LIGNE_BUNDLE_ID dans $GITHUB_ENV.
  asc.py add-tester   Crée le groupe interne « Équipe Ligne » (reçoit tous les builds)
                      et y ajoute TESTER_EMAIL, ou à défaut le titulaire du compte.
  asc.py status       Affiche l'état des derniers builds et des testeurs du groupe.
  asc.py invite       Comme add-tester, puis renvoie l'invitation TestFlight par e-mail.
  asc.py app-info     Met à jour la fiche de l'app : nom (APP_NAME) et politique de confidentialité
                      (https://ACCOUNT_HOST/confidentialite), dans chaque langue de la fiche.

Variables : ASC_KEY_PATH, ASC_KEY_ID, ASC_ISSUER_ID, LIGNE_BUNDLE_ID,
            LIGNE_TEAM_ID (facultatif), TESTER_EMAIL (facultatif), APP_NAME et ACCOUNT_HOST (app-info).
"""

import json
import os
import sys
import time
import urllib.error
import urllib.parse
import urllib.request

API = "https://api.appstoreconnect.apple.com/v1"
GROUP_NAME = "Équipe Ligne"


class ApiError(Exception):
    def __init__(self, status, body):
        super().__init__(f"HTTP {status}: {body}")
        self.status = status
        self.body = body


def fail(message):
    print(f"::error::{message}")
    summary = os.environ.get("GITHUB_STEP_SUMMARY")
    if summary:
        with open(summary, "a", encoding="utf-8") as handle:
            handle.write(f"### Action requise\n\n{message}\n")
    sys.exit(1)


def make_token(key_path, key_id, issuer_id):
    import jwt  # PyJWT, installé par le workflow

    with open(key_path, "r", encoding="utf-8") as handle:
        private_key = handle.read()
    now = int(time.time())
    payload = {"iss": issuer_id, "iat": now, "exp": now + 15 * 60, "aud": "appstoreconnect-v1"}
    return jwt.encode(payload, private_key, algorithm="ES256", headers={"kid": key_id, "typ": "JWT"})


class Client:
    def __init__(self, token):
        self.token = token

    def call(self, method, path, body=None):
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
    """Renvoie le préfixe d'équipe (seedId) et la référence de l'identifiant, en le déclarant au besoin."""
    found = client.call("GET", f"/bundleIds?{query({'filter[identifier]': identifier, 'limit': 5})}")["data"]
    for item in found:
        if item["attributes"].get("identifier") == identifier:
            return item["attributes"].get("seedId"), item.get("id")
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
                "Ajoutez une variable GitHub LIGNE_BUNDLE_ID avec un autre identifiant (ex. com.votrenom.ligne)."
            )
        raise
    print(f"Identifiant {identifier} déclaré chez Apple.")
    return created["data"]["attributes"].get("seedId"), created["data"].get("id")


CAPABILITIES = [
    ("APPLE_ID_AUTH", "« Se connecter avec Apple »",
     [{"key": "APPLE_ID_AUTH_APP_CONSENT", "options": [{"key": "PRIMARY_APP_CONSENT"}]}]),
    ("PUSH_NOTIFICATIONS", "les notifications", None),
]


def ensure_sign_in_with_apple(client, bundle_resource_id):
    """Active sur l'identifiant de l'app les capacités qu'exigent ses droits (Apple, notifications)."""
    try:
        capabilities = client.call("GET", f"/bundleIds/{bundle_resource_id}/bundleIdCapabilities")["data"]
    except ApiError as error:
        print(f"::warning::Capacités de l'identifiant illisibles ({error.status}) : non vérifiées.")
        return
    present = {c["attributes"].get("capabilityType") for c in capabilities}
    for capability, label, settings in CAPABILITIES:
        if capability in present:
            print(f"{label.capitalize()} : déjà actif sur l'identifiant de l'app.")
            continue
        attributes = {"capabilityType": capability}
        if settings:
            attributes["settings"] = settings
        try:
            client.call("POST", "/bundleIdCapabilities", {
                "data": {
                    "type": "bundleIdCapabilities",
                    "attributes": attributes,
                    "relationships": {"bundleId": {"data": {"type": "bundleIds", "id": bundle_resource_id}}},
                }
            })
            print(f"{label.capitalize()} : activé sur l'identifiant de l'app.")
        except ApiError as error:
            if error.status != 409:
                print(f"::warning::Impossible d'activer {label} ({error.status}) : "
                      "activez-le sur developer.apple.com › Identifiers › l'app › Capabilities.")


def find_app(client, bundle_id):
    apps = client.call("GET", f"/apps?{query({'filter[bundleId]': bundle_id, 'limit': 1})}")["data"]
    return apps[0]["id"] if apps else None


def prepare(client, env):
    bundle_id = env["LIGNE_BUNDLE_ID"]
    seed, app_resource = ensure_bundle_id(client, bundle_id, "Mon Réseau IDF")
    ensure_bundle_id(client, f"{bundle_id}.widgets", "Mon Réseau IDF Widgets")
    if app_resource:
        ensure_sign_in_with_apple(client, app_resource)
    team_id = env.get("LIGNE_TEAM_ID") or seed
    if not team_id:
        fail("Team ID introuvable. Ajoutez une variable GitHub LIGNE_TEAM_ID (developer.apple.com › Membership).")

    if not find_app(client, bundle_id):
        fail(
            "La fiche de l'app n'existe pas encore dans App Store Connect. "
            "Ouvrez appstoreconnect.apple.com › Apps › « + » › Nouvelle app : plateforme iOS, "
            f"nom de votre choix (ex. « Ligne IDF »), langue Français, identifiant de lot « {bundle_id} » "
            "(il apparaît dans la liste), SKU au choix (ex. ligne). Puis relancez ce workflow."
        )

    github_env = os.environ.get("GITHUB_ENV")
    if github_env:
        with open(github_env, "a", encoding="utf-8") as handle:
            handle.write(f"LIGNE_TEAM_ID={team_id}\nLIGNE_BUNDLE_ID={bundle_id}\n")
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
    app_id = find_app(client, env["LIGNE_BUNDLE_ID"])
    if not app_id:
        fail(f"Aucune app {env['LIGNE_BUNDLE_ID']} dans App Store Connect.")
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
    path = os.environ.get("GITHUB_STEP_SUMMARY")
    if path:
        with open(path, "a", encoding="utf-8") as handle:
            handle.write("\n".join(lines) + "\n")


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
    app_id = find_app(client, env["LIGNE_BUNDLE_ID"])
    if not app_id:
        fail(f"Aucune app {env['LIGNE_BUNDLE_ID']} dans App Store Connect.")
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


# --- app-info ----------------------------------------------------------------

# Fiches figées (app en ligne, en cours d'examen…) : Apple refuse de les modifier.
FROZEN_STATES = {"READY_FOR_SALE", "READY_FOR_DISTRIBUTION", "REPLACED_WITH_NEW_INFO", "IN_REVIEW",
                 "WAITING_FOR_REVIEW", "PENDING_RELEASE", "PENDING_DEVELOPER_RELEASE", "PROCESSING_FOR_APP_STORE",
                 "ACCEPTED"}


def app_info(client, env):
    """Nom de l'app et adresse de sa politique de confidentialité, dans chaque langue de la fiche."""
    app_id = find_app(client, env["LIGNE_BUNDLE_ID"])
    if not app_id:
        print(f"::warning::Aucune app {env['LIGNE_BUNDLE_ID']} dans App Store Connect : fiche non mise à jour.")
        return []
    name = env.get("APP_NAME") or "Mon Réseau IDF"
    host = env.get("ACCOUNT_HOST")
    privacy = f"https://{host}/confidentialite" if host else None
    lines = []
    infos = client.call("GET", f"/apps/{app_id}/appInfos")["data"]
    editable = [i for i in infos
                if (i["attributes"].get("state") or i["attributes"].get("appStoreState")) not in FROZEN_STATES]
    if not editable:
        print("::notice::La fiche de l'app n'est pas modifiable en ce moment (app en examen ou en ligne).")
        return []
    for info in editable:
        localizations = client.call("GET", f"/appInfos/{info['id']}/appInfoLocalizations")["data"]
        for localization in localizations:
            current = localization["attributes"]
            locale = current.get("locale", "?")
            changes = {}
            if current.get("name") != name:
                changes["name"] = name
            if privacy and current.get("privacyPolicyUrl") != privacy:
                changes["privacyPolicyUrl"] = privacy
            if not changes:
                lines.append(f"- {locale} : déjà à jour")
                continue
            try:
                client.call("PATCH", f"/appInfoLocalizations/{localization['id']}", {
                    "data": {"type": "appInfoLocalizations", "id": localization["id"], "attributes": changes}
                })
                lines.append(f"- {locale} : " + ", ".join(
                    f"nom « {name} »" if key == "name" else f"confidentialité {privacy}" for key in changes))
            except ApiError as error:
                if "name" in changes and error.status == 409:
                    print(f"::warning::Le nom « {name} » est refusé par Apple (sans doute déjà pris par une autre app). "
                          "Choisissez-en un autre avec la variable GitHub LIGNE_APP_NAME (ex. « Mon Réseau IDF – Trajets »).")
                    changes.pop("name")
                    if changes:
                        client.call("PATCH", f"/appInfoLocalizations/{localization['id']}", {
                            "data": {"type": "appInfoLocalizations", "id": localization["id"], "attributes": changes}
                        })
                        lines.append(f"- {locale} : confidentialité {privacy} (nom refusé)")
                    else:
                        lines.append(f"- {locale} : nom refusé")
                else:
                    print(f"::warning::Fiche {locale} non mise à jour ({error.status}) : {error.body[:300]}")
                    lines.append(f"- {locale} : non mise à jour ({error.status})")
    summary(["### Fiche App Store", *lines])
    return lines


def main(argv):
    if len(argv) != 2 or argv[1] not in ("prepare", "add-tester", "status", "invite", "app-info"):
        sys.exit("usage : asc.py prepare | add-tester | status | invite | app-info")
    env = {name: os.environ.get(name, "").strip() for name in
           ("ASC_KEY_PATH", "ASC_KEY_ID", "ASC_ISSUER_ID", "LIGNE_BUNDLE_ID", "LIGNE_TEAM_ID", "TESTER_EMAIL",
            "APP_NAME", "ACCOUNT_HOST")}
    missing = [n for n in ("ASC_KEY_PATH", "ASC_KEY_ID", "ASC_ISSUER_ID", "LIGNE_BUNDLE_ID") if not env[n]]
    if missing:
        fail(f"Variables manquantes : {', '.join(missing)}")

    client = Client(make_token(env["ASC_KEY_PATH"], env["ASC_KEY_ID"], env["ASC_ISSUER_ID"]))
    try:
        if argv[1] == "prepare":
            prepare(client, env)
        elif argv[1] == "add-tester":
            add_testers(client, env)
        elif argv[1] == "status":
            status(client, env)
        elif argv[1] == "app-info":
            app_info(client, env)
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
