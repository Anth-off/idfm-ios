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


def brief(body):
    """Le motif d'un refus d'App Store Connect, sur une ligne (code et détail de chaque erreur)."""
    try:
        errors = json.loads(body).get("errors") or []
    except (ValueError, AttributeError):
        return " ".join(str(body).split())[:1500]
    return " | ".join(f"{e.get('code', '?')} : {e.get('detail') or e.get('title') or ''}" for e in errors)[:1500] or str(body)[:1500]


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
    def __init__(self, token, renew=None, clock=time.time):
        self.token = token
        # Les clés de session ne durent que 15 minutes : au-delà de 10, on en prend une nouvelle (attente d'un build).
        self.renew = renew
        self.clock = clock
        self.issued = clock()

    def call(self, method, path, body=None):
        if self.renew and self.clock() - self.issued > 10 * 60:
            self.token = self.renew()
            self.issued = self.clock()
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
            print(f"Invitation non renvoyée à {mask(tester['attributes'].get('email') or '')} ({error.status}) : {brief(error.body)}")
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
                    f"nom « {name} »" if key == "name" else "politique de confidentialité mise à jour" for key in changes))
            except ApiError as error:
                if "name" in changes and error.status == 409:
                    print(f"::warning::Le nom « {name} » est refusé par Apple (sans doute déjà pris par une autre app). "
                          "Choisissez-en un autre avec la variable GitHub LIGNE_APP_NAME (ex. « Mon Réseau IDF – Trajets »).")
                    changes.pop("name")
                    if changes:
                        client.call("PATCH", f"/appInfoLocalizations/{localization['id']}", {
                            "data": {"type": "appInfoLocalizations", "id": localization["id"], "attributes": changes}
                        })
                        lines.append(f"- {locale} : politique de confidentialité mise à jour (nom refusé)")
                    else:
                        lines.append(f"- {locale} : nom refusé")
                else:
                    print(f"::warning::Fiche {locale} non mise à jour ({error.status}) : {brief(error.body)}")
                    lines.append(f"- {locale} : non mise à jour ({error.status})")
    summary(["### Fiche App Store", *lines])
    return lines


# --- store-listing -------------------------------------------------------------

EDITABLE_VERSION_STATES = {"PREPARE_FOR_SUBMISSION", "DEVELOPER_REJECTED", "REJECTED", "METADATA_REJECTED", "INVALID_BINARY"}
AGE_RATING_NONE = [
    "alcoholTobaccoOrDrugUseOrReferences", "contests", "gamblingSimulated", "horrorOrFearThemes", "matureOrSuggestiveThemes",
    "medicalOrTreatmentInformation", "profanityOrCrudeHumor", "sexualContentGraphicAndNudity", "sexualContentOrNudity",
    "violenceCartoonOrFantasy", "violenceRealistic", "violenceRealisticProlongedGraphicOrSadistic", "gunsOrOtherWeapons",
]
# Réseaux sociaux, rencontres : non. Contenu créé par les utilisateurs : non plus, les signalements sont des
# choix prédéfinis, sans texte libre (expliqué dans les notes pour l'examen).
AGE_RATING_FALSE = ["gambling", "unrestrictedWebAccess", "lootBox", "messagingAndChat", "advertising", "parentalControls",
                    "ageAssurance", "healthOrWellnessTopics", "socialMedia", "userGeneratedContent", "datingAndRelationships",
                    "socialMediaAgeRestricted"]
# Oui : « l'app permet de partager sa position réelle avec d'autres personnes » (Apple) : le trajet partagé en direct
# avec un proche.
AGE_RATING_TRUE = ["sharedLocation"]
# Facultatifs, vides d'habitude : catégorie Enfants, classement des jeux en Corée, page qui explique la classification.
AGE_RATING_OPTIONAL = {"kidsAgeBand", "gracRatingClassificationNumber", "developerAgeRatingInfoUrl"}


def patch(client, kind, resource_id, attributes, lines, label):
    try:
        client.call("PATCH", f"/{kind}/{resource_id}", {"data": {"type": kind, "id": resource_id, "attributes": attributes}})
        lines.append(f"- {label} : à jour")
        return True
    except ApiError as error:
        print(f"::warning::{label} non mis à jour ({error.status}) : {brief(error.body)}")
        lines.append(f"- {label} : refusé ({error.status})")
        return False


def store_listing(client, env, fiche):
    """Fiche de la version en préparation : textes, catégories, droits, âge, notes pour l'examen."""
    app_id = find_app(client, env["LIGNE_BUNDLE_ID"])
    if not app_id:
        return []
    lines = []
    host = env.get("ACCOUNT_HOST")
    support = f"https://{host}/support" if host else None

    patch(client, "apps", app_id, {"contentRightsDeclaration": fiche["contentRights"]}, lines, "Droits sur les contenus")

    versions = client.call("GET", f"/apps/{app_id}/appStoreVersions?{query({'filter[platform]': 'IOS', 'limit': 10})}")["data"]
    editable = [v for v in versions
                if (v["attributes"].get("appStoreState") or v["attributes"].get("appVersionState")) in EDITABLE_VERSION_STATES]
    if not editable:
        print("::notice::Aucune version en préparation dans App Store Connect : textes de la fiche non mis à jour.")
        return lines
    version = editable[0]
    if version["attributes"].get("copyright") != fiche["copyright"]:
        patch(client, "appStoreVersions", version["id"], {"copyright": fiche["copyright"]}, lines, "Copyright")

    # « Nouveautés » : seulement pour une mise à jour (Apple les refuse pour la première version).
    update = fiche.get("whatsNew") and any(version_state(v) in FROZEN_STATES for v in versions if v["id"] != version["id"])
    for localization in client.call("GET", f"/appStoreVersions/{version['id']}/appStoreVersionLocalizations")["data"]:
        current = localization["attributes"]
        wanted = {"description": fiche["description"], "keywords": fiche["keywords"], "promotionalText": fiche["promotionalText"]}
        if update:
            wanted["whatsNew"] = fiche["whatsNew"]
        if support:
            wanted["supportUrl"] = support
        changes = {key: value for key, value in wanted.items() if current.get(key) != value}
        if changes:
            patch(client, "appStoreVersionLocalizations", localization["id"], changes, lines,
                  f"Textes ({current.get('locale', '?')})")

    for info in client.call("GET", f"/apps/{app_id}/appInfos")["data"]:
        if (info["attributes"].get("state") or info["attributes"].get("appStoreState")) in FROZEN_STATES:
            continue
        try:
            client.call("PATCH", f"/appInfos/{info['id']}", {"data": {"type": "appInfos", "id": info["id"], "relationships": {
                "primaryCategory": {"data": {"type": "appCategories", "id": fiche["primaryCategory"]}},
                "secondaryCategory": {"data": {"type": "appCategories", "id": fiche["secondaryCategory"]}},
            }}})
            lines.append("- Catégories : Navigation, Voyages")
        except ApiError as error:
            print(f"::warning::Catégories non mises à jour ({error.status}) : {brief(error.body)}")
        for localization in client.call("GET", f"/appInfos/{info['id']}/appInfoLocalizations")["data"]:
            if localization["attributes"].get("subtitle") != fiche["subtitle"]:
                patch(client, "appInfoLocalizations", localization["id"], {"subtitle": fiche["subtitle"]}, lines, "Sous-titre")
        try:
            declaration = client.call("GET", f"/appInfos/{info['id']}/ageRatingDeclaration")["data"]
        except ApiError:
            declaration = None
        if declaration:
            current = declaration.get("attributes") or {}
            answers = {key: "NONE" for key in AGE_RATING_NONE if key in current and current[key] is None}
            answers.update({key: False for key in AGE_RATING_FALSE if key in current and current[key] is None})
            answers.update({key: True for key in AGE_RATING_TRUE if key in current and current[key] is None})
            if answers:
                patch(client, "ageRatingDeclarations", declaration["id"], answers, lines, "Classification par âge")
            left = [key for key, value in current.items()
                    if value is None and key not in answers and key not in AGE_RATING_OPTIONAL]
            if left:
                lines.append(f"- Classification par âge, à compléter dans App Store Connect : {', '.join(left)}")
        break

    notes = {"notes": fiche["reviewNotes"], "demoAccountRequired": False}
    for key, variable in (("contactEmail", "REVIEW_CONTACT_EMAIL"), ("contactPhone", "REVIEW_CONTACT_PHONE"),
                          ("contactFirstName", "REVIEW_CONTACT_FIRST_NAME"), ("contactLastName", "REVIEW_CONTACT_LAST_NAME")):
        if env.get(variable):
            notes[key] = env[variable]
    try:
        detail = client.call("GET", f"/appStoreVersions/{version['id']}/appStoreReviewDetail").get("data")
    except ApiError:
        detail = None
    if detail:
        patch(client, "appStoreReviewDetails", detail["id"], notes, lines, "Notes pour l'examen")
    else:
        try:
            client.call("POST", "/appStoreReviewDetails", {"data": {"type": "appStoreReviewDetails", "attributes": notes,
                        "relationships": {"appStoreVersion": {"data": {"type": "appStoreVersions", "id": version["id"]}}}}})
            lines.append("- Notes pour l'examen : créées")
        except ApiError as error:
            print(f"::warning::Notes pour l'examen non créées ({error.status}) : {brief(error.body)}")
    release_setup(client, app_id, version, lines)
    summary(["### Fiche de la version", *lines])
    return lines


# --- prix, disponibilité, build ----------------------------------------------------

API_V2 = API.rsplit("/v1", 1)[0] + "/v2"
BASE_TERRITORY = "FRA"
# Chine continentale : Apple y exige un numéro de licence ICP ; sans lui, la soumission serait bloquée.
EXCLUDED_TERRITORIES = {"CHN"}


def missing(client, path):
    """Vrai si la ressource n'existe pas encore (404 ou réponse vide)."""
    try:
        return not client.call("GET", path).get("data")
    except ApiError as error:
        if error.status == 404:
            return True
        raise


def free_price(client, app_id, lines):
    """Gratuite, si aucun prix n'a encore été choisi (modifiable ensuite dans « Prix et disponibilité »)."""
    try:
        schedule = client.call("GET", f"/apps/{app_id}/appPriceSchedule").get("data")
    except ApiError as error:
        if error.status != 404:
            raise
        schedule = None
    if schedule and not missing(client, f"/appPriceSchedules/{schedule['id']}/manualPrices"):
        lines.append("- Prix : déjà choisi")
        return False
    points = client.call("GET", f"/apps/{app_id}/appPricePoints?{query({'filter[territory]': BASE_TERRITORY, 'limit': 200})}")["data"]
    free = next((p for p in points if float(p["attributes"].get("customerPrice") or "nan") == 0), None)
    if free is None:
        print("::warning::Palier gratuit introuvable : prix à choisir dans App Store Connect.")
        lines.append("- Prix : à choisir dans App Store Connect")
        return False
    client.call("POST", "/appPriceSchedules", {
        "data": {"type": "appPriceSchedules", "relationships": {
            "app": {"data": {"type": "apps", "id": app_id}},
            "baseTerritory": {"data": {"type": "territories", "id": BASE_TERRITORY}},
            "manualPrices": {"data": [{"type": "appPrices", "id": "${gratuit}"}]},
        }},
        "included": [{"type": "appPrices", "id": "${gratuit}", "attributes": {"startDate": None},
                      "relationships": {"appPricePoint": {"data": {"type": "appPricePoints", "id": free["id"]}}}}],
    })
    lines.append("- Prix : gratuite")
    return True


def availability(client, app_id, lines):
    """Disponible dans tous les pays (sauf la Chine continentale), si rien n'a encore été choisi.
    Apple veut chaque pays dans la demande : ceux qu'on exclut y figurent, marqués « non disponible »."""
    if not missing(client, f"/apps/{app_id}/appAvailabilityV2"):
        lines.append("- Disponibilité : déjà choisie")
        return False
    territories = [t["id"] for t in client.call("GET", f"/territories?{query({'limit': 200})}")["data"]]
    client.call("POST", f"{API_V2}/appAvailabilities", {
        "data": {"type": "appAvailabilities", "attributes": {"availableInNewTerritories": True}, "relationships": {
            "app": {"data": {"type": "apps", "id": app_id}},
            "territoryAvailabilities": {"data": [{"type": "territoryAvailabilities", "id": f"${{{t}}}"} for t in territories]},
        }},
        "included": [{"type": "territoryAvailabilities", "id": f"${{{t}}}",
                      "attributes": {"available": t not in EXCLUDED_TERRITORIES},
                      "relationships": {"territory": {"data": {"type": "territories", "id": t}}}} for t in territories],
    })
    available = sum(1 for t in territories if t not in EXCLUDED_TERRITORIES)
    lines.append(f"- Disponibilité : {available} pays et régions (tous sauf la Chine continentale)")
    return True


def release_setup(client, app_id, version, lines):
    """Prix et disponibilité : chaque étape est indépendante, une erreur n'arrête pas l'autre. Le build n'est pas
    choisi ici : seule la version App Store (sans les outils de debug) l'est, par « build-ready »."""
    for label, step in (("Prix", lambda: free_price(client, app_id, lines)),
                        ("Disponibilité", lambda: availability(client, app_id, lines))):
        try:
            step()
        except ApiError as error:
            print(f"::warning::{label} non réglé ({error.status}) : {brief(error.body)}")
            lines.append(f"- {label} : à régler dans App Store Connect ({error.status})")


# --- build-ready : après l'envoi ---------------------------------------------------

TESTFLIGHT_NOTES = {
    True: "Version App Store, sans les outils de debug : c'est elle qui sera publiée. "
          "Pour garder les outils de diagnostic, choisissez la dernière version de test dans les builds précédents.",
    False: "Version de test, avec les outils de debug. Dans Profil, choisissez Jumeler un Android. "
           "Saisissez les huit chiffres affichés sur votre appareil Android "
           "et confirmez uniquement si les six chiffres de contrôle sont identiques sur les deux appareils. "
           "Retrouvez le journal du trajet (Réglages › Suivi sous terre), le détail du GPS "
           "et des capteurs (toucher la pastille de position pendant le guidage) et enregistreur de trajets (bouton rouge "
           "pendant le guidage, envois dans Réglages › Outils de test › Enregistrements de trajets). "
           "Réglages › Pass Réseau propose un bilan sur 7, 30 ou 90 jours. Dans Style, testez 30 icônes et le français fun. "
           "Dans Accès, retrouvez votre code de compte pour les Pass offerts. L’aperçu sans achat reste disponible sans Pass. "
           "Testez les abonnements mensuel et annuel sans débit. Si votre Pass est déjà actif, les deux formules "
           "sont dans Accès, sous Tester les abonnements. Sinon, quittez l’aperçu. Le guidage reste gratuit.",
}


def version_state(version):
    return version["attributes"].get("appStoreState") or version["attributes"].get("appVersionState")


def wait_build(client, app_id, number, sleep=time.sleep, attempts=120):
    """Le build de ce lancement (son numéro), une fois traité par Apple : souvent 5 à 30 minutes, 60 au plus."""
    params = {"filter[app]": app_id, "filter[version]": number, "include": "preReleaseVersion", "limit": 1}
    for attempt in range(attempts):
        response = client.call("GET", f"/builds?{query(params)}")
        builds = response.get("data") or []
        if builds:
            build = builds[0]
            state = build["attributes"].get("processingState")
            if state == "VALID":
                versions = [i for i in response.get("included") or [] if i.get("type") == "preReleaseVersions"]
                build["versionString"] = versions[0]["attributes"].get("version") if versions else None
                return build
            if state in ("FAILED", "INVALID"):
                fail(f"Apple a refusé le build {number} pendant son traitement ({state}) : voir l'e-mail d'Apple.")
        if attempt < attempts - 1:
            sleep(30)
    fail(f"Le build {number} n'est toujours pas traité par Apple après {attempts // 2} minutes : relancez plus tard.")


def note_build(client, build_id, text, lines):
    """« Quoi tester » dans TestFlight : dit de quelle version il s'agit (test ou App Store)."""
    try:
        existing = client.call("GET", f"/builds/{build_id}/betaBuildLocalizations")["data"]
        target = next((loc for loc in existing if loc["attributes"].get("locale") == "fr-FR"), None)
        if target is None:
            client.call("POST", "/betaBuildLocalizations", {"data": {
                "type": "betaBuildLocalizations", "attributes": {"locale": "fr-FR", "whatsNew": text},
                "relationships": {"build": {"data": {"type": "builds", "id": build_id}}}}})
        elif target["attributes"].get("whatsNew") != text:
            client.call("PATCH", f"/betaBuildLocalizations/{target['id']}", {"data": {
                "type": "betaBuildLocalizations", "id": target["id"], "attributes": {"whatsNew": text}}})
        lines.append("- Note dans TestFlight (« Quoi tester ») : écrite")
    except ApiError as error:
        print(f"::warning::Note TestFlight non écrite ({error.status}) : {brief(error.body)}")
        lines.append(f"- Note dans TestFlight : non écrite ({error.status})")


def choose_build(client, app_id, build, lines):
    """La version de l'App Store en préparation (même numéro, ex. 1.0) prend ce build."""
    wanted = build.get("versionString")
    versions = client.call("GET", f"/apps/{app_id}/appStoreVersions?{query({'filter[platform]': 'IOS', 'limit': 10})}")["data"]
    same = [v for v in versions if not wanted or v["attributes"].get("versionString") == wanted]
    # READY_FOR_REVIEW : ajoutée à une soumission pas encore envoyée, encore modifiable.
    editable = [v for v in same if version_state(v) in EDITABLE_VERSION_STATES | {"READY_FOR_REVIEW"}]
    created = False
    if not editable:
        if any(version_state(v) in FROZEN_STATES for v in same):
            fail(f"La version {wanted} est déjà envoyée à Apple ou publiée : son build ne peut plus changer. Pour une "
                 "mise à jour, passez à la version suivante (MARKETING_VERSION dans project.yml, ex. 1.2).")
        if not wanted or same:
            fail(f"Aucune version {wanted or ''} en préparation dans App Store Connect (« + Version ou plateforme »).")
        editable = [client.call("POST", "/appStoreVersions", {"data": {
            "type": "appStoreVersions", "attributes": {"platform": "IOS", "versionString": wanted},
            "relationships": {"app": {"data": {"type": "apps", "id": app_id}}}}})["data"]]
        created = True
        lines.append(f"- Version {wanted} créée dans App Store Connect (textes et captures repris de la précédente)")
    version = editable[0]
    version["created"] = created
    client.call("PATCH", f"/appStoreVersions/{version['id']}/relationships/build",
                {"data": {"type": "builds", "id": build["id"]}})
    lines.append(f"- Version {version['attributes'].get('versionString')} de l'App Store : build "
                 f"{build['attributes'].get('version')} choisi pour la publication")
    return version


# Ce qu'Apple réclame avant l'examen (ses messages sont en anglais) : l'endroit où le régler, en français.
MISSING_HINTS = [
    ("privacy", "Confidentialité de l'app (App Store Connect › Confidentialité de l'app : remplir, puis « Publier »)"),
    ("contact", "coordonnées pour l'examen (Version 1.0 › Informations pour la vérification de l'app : prénom, nom, "
                "téléphone, e-mail)"),
    ("screenshot", "captures d'écran (relancer TestFlight avec « captures »)"),
    ("age", "classification par âge (Informations sur l'app › Classification par âge)"),
    ("price", "prix (Prix et disponibilité)"),
    ("agreement", "accords (App Store Connect › Accords, taxes et banques)"),
    ("build", "build de la version"),
]


def refusal_reasons(body):
    """Les messages d'un refus, y compris les erreurs associées (une par élément manquant)."""
    try:
        errors = json.loads(body).get("errors") or []
    except (ValueError, AttributeError):
        return [" ".join(str(body).split())[:500]]
    reasons = []
    for error in errors:
        detail = error.get("detail") or error.get("title") or error.get("code") or "?"
        associated = (error.get("meta") or {}).get("associatedErrors") or {}
        nested = [e for group in associated.values() for e in group]
        if nested:
            reasons += [e.get("detail") or e.get("title") or e.get("code") or "?" for e in nested]
        else:
            reasons.append(detail)
    return list(dict.fromkeys(reasons))


def hints(reasons):
    text = " ".join(reasons).lower()
    return [hint for key, hint in MISSING_HINTS if key in text]


def submit_for_review(client, app_id, version, lines):
    """Envoie la version à Apple pour vérification. Une soumission déjà préparée est reprise ; déjà envoyée : rien."""
    submissions = client.call("GET", f"/reviewSubmissions?{query({'filter[app]': app_id, 'filter[platform]': 'IOS', 'limit': 20})}")["data"]
    if any(s["attributes"].get("state") in ("WAITING_FOR_REVIEW", "IN_REVIEW") for s in submissions):
        lines.append("- Envoi à Apple : déjà fait (vérification en attente ou en cours)")
        return True
    draft = next((s for s in submissions if s["attributes"].get("state") == "READY_FOR_REVIEW"), None)
    try:
        if draft is None:
            draft = client.call("POST", "/reviewSubmissions", {"data": {
                "type": "reviewSubmissions", "attributes": {"platform": "IOS"},
                "relationships": {"app": {"data": {"type": "apps", "id": app_id}}}}})["data"]
        if not client.call("GET", f"/reviewSubmissions/{draft['id']}/items")["data"]:
            client.call("POST", "/reviewSubmissionItems", {"data": {"type": "reviewSubmissionItems", "relationships": {
                "reviewSubmission": {"data": {"type": "reviewSubmissions", "id": draft["id"]}},
                "appStoreVersion": {"data": {"type": "appStoreVersions", "id": version["id"]}}}}})
        client.call("PATCH", f"/reviewSubmissions/{draft['id']}", {"data": {
            "type": "reviewSubmissions", "id": draft["id"], "attributes": {"submitted": True}}})
    except ApiError as error:
        reasons = refusal_reasons(error.body)
        for reason in reasons:
            print(f"::warning::Apple : {reason}")
        missing = hints(reasons)
        lines.append("- Envoi à Apple : refusé pour l'instant. À compléter : "
                     + ("; ".join(missing) if missing else "voir les messages d'Apple ci-dessous"))
        lines += [f"  - Apple : {reason}" for reason in reasons]
        return False
    lines.append("- Envoi à Apple : fait. Réponse en général sous 24 à 48 heures, par e-mail ; "
                 "publication dès l'acceptation (sauf si « publication manuelle » est choisie dans la version)")
    return True


def load_fiche():
    path = os.environ.get("FICHE_PATH", os.path.join(os.path.dirname(__file__), "..", "store", "fiche.json"))
    if not os.path.exists(path):
        return None
    with open(path, encoding="utf-8") as handle:
        return json.load(handle)


def withdraw_from_review(client, app_id, lines, sleep=time.sleep, attempts=30):
    """Retire de la vérification l'envoi en attente, pour le remplacer par un nouveau build ; attend que la version
    redevienne modifiable. Faux s'il n'y avait rien en attente."""
    params = {"filter[app]": app_id, "filter[platform]": "IOS", "limit": 20}
    submissions = client.call("GET", f"/reviewSubmissions?{query(params)}")["data"]
    waiting = [s for s in submissions if s["attributes"].get("state") in ("WAITING_FOR_REVIEW", "IN_REVIEW")]
    if not waiting:
        return False
    for submission in waiting:
        client.call("PATCH", f"/reviewSubmissions/{submission['id']}", {"data": {
            "type": "reviewSubmissions", "id": submission["id"], "attributes": {"canceled": True}}})
    for attempt in range(attempts):
        versions = client.call("GET", f"/apps/{app_id}/appStoreVersions?{query({'filter[platform]': 'IOS', 'limit': 10})}")["data"]
        if any(version_state(v) in EDITABLE_VERSION_STATES | {"READY_FOR_REVIEW"} for v in versions):
            break
        if attempt < attempts - 1:
            sleep(10)
    lines.append("- Envoi précédent retiré de la vérification, pour être remplacé par ce build")
    return True


def build_ready(client, env, number, sleep=time.sleep):
    """Après l'envoi : le build traité est noté dans TestFlight ; la version App Store est choisie pour la
    publication, et envoyée à Apple pour vérification si SOUMETTRE=true."""
    app_id = find_app(client, env["LIGNE_BUNDLE_ID"])
    if not app_id:
        fail(f"Aucune app {env['LIGNE_BUNDLE_ID']} dans App Store Connect.")
    appstore = env.get("APPSTORE") == "true"
    build = wait_build(client, app_id, number, sleep=sleep)
    lines = [f"- Build {number} traité par Apple"]
    note_build(client, build["id"], TESTFLIGHT_NOTES[appstore], lines)
    if not appstore:
        summary(["### Version de test (TestFlight, avec les outils de debug)", *lines])
        return lines
    # « soumettre » avec un envoi déjà en attente chez Apple : il est remplacé (retiré, puis refait avec ce build),
    # et la fiche, figée pendant l'attente, est remise à jour.
    if env.get("SOUMETTRE") == "true" and withdraw_from_review(client, app_id, lines, sleep=sleep):
        fiche = load_fiche()
        if fiche:
            store_listing(client, env, fiche)
    version = choose_build(client, app_id, build, lines)
    # Version toute neuve : sa fiche (« Nouveautés », notes pour l'examen) est remplie tout de suite.
    if version.get("created"):
        fiche = load_fiche()
        if fiche:
            store_listing(client, env, fiche)
    if env.get("SOUMETTRE") == "true":
        if not submit_for_review(client, app_id, version, lines):
            summary(["### Version App Store", *lines])
            fail("Apple refuse l'envoi pour vérification tant qu'il manque des éléments : voir la liste ci-dessus.")
    else:
        lines.append("- Envoi à Apple : pas demandé (relancer avec « soumettre », ou « Ajouter pour vérification » "
                     "dans App Store Connect)")
    summary(["### Version App Store (sans les outils de debug)", *lines])
    return lines


def submit_version(client, env):
    """Envoi à Apple sans nouveau build : la version en préparation, avec le build App Store déjà choisi."""
    app_id = find_app(client, env["LIGNE_BUNDLE_ID"])
    if not app_id:
        fail(f"Aucune app {env['LIGNE_BUNDLE_ID']} dans App Store Connect.")
    versions = client.call("GET", f"/apps/{app_id}/appStoreVersions?{query({'filter[platform]': 'IOS', 'limit': 10})}")["data"]
    editable = [v for v in versions if version_state(v) in EDITABLE_VERSION_STATES | {"READY_FOR_REVIEW"}]
    if not editable:
        if any(version_state(v) in ("WAITING_FOR_REVIEW", "IN_REVIEW") for v in versions):
            summary(["### Envoi à Apple", "- Déjà fait : vérification en attente ou en cours"])
            return
        fail("Aucune version en préparation dans App Store Connect (« + Version ou plateforme »).")
    version = editable[0]
    try:
        build = client.call("GET", f"/appStoreVersions/{version['id']}/build").get("data")
    except ApiError as error:
        if error.status != 404:
            raise
        build = None
    if not build:
        fail("Aucun build choisi pour cette version : lancez d'abord la version App Store (« app » coché).")
    lines = [f"- Version {version['attributes'].get('versionString')}, build {build['attributes'].get('version')}"]
    if not submit_for_review(client, app_id, version, lines):
        summary(["### Envoi à Apple", *lines])
        fail("Apple refuse l'envoi pour vérification tant qu'il manque des éléments : voir la liste ci-dessus.")
    summary(["### Envoi à Apple", *lines])


# --- review-status : où en est la version App Store ------------------------------------

VERSION_STATES_FR = {
    "PREPARE_FOR_SUBMISSION": "en préparation (pas encore envoyée à Apple)",
    "READY_FOR_REVIEW": "prête, en cours d'envoi à Apple",
    "WAITING_FOR_REVIEW": "en attente de vérification chez Apple",
    "IN_REVIEW": "en cours de vérification par Apple",
    "PENDING_CONTRACT": "acceptée, en attente d'un contrat (App Store Connect › Accords)",
    "WAITING_FOR_EXPORT_COMPLIANCE": "en attente de la conformité à l'export",
    "PENDING_DEVELOPER_RELEASE": "ACCEPTÉE par Apple : en attente de ta publication (bouton « Publier cette version »)",
    "PENDING_APPLE_RELEASE": "ACCEPTÉE par Apple : publication en cours",
    "ACCEPTED": "ACCEPTÉE par Apple",
    "PROCESSING_FOR_APP_STORE": "ACCEPTÉE par Apple : mise en ligne en cours",
    "PROCESSING_FOR_DISTRIBUTION": "ACCEPTÉE par Apple : mise en ligne en cours",
    "READY_FOR_SALE": "EN LIGNE sur l'App Store",
    "READY_FOR_DISTRIBUTION": "EN LIGNE sur l'App Store",
    "REJECTED": "REFUSÉE par Apple (le motif est dans App Store Connect › Centre de résolution)",
    "METADATA_REJECTED": "fiche REFUSÉE par Apple (le motif est dans App Store Connect › Centre de résolution)",
    "INVALID_BINARY": "build refusé par Apple (invalide)",
    "DEVELOPER_REJECTED": "retirée de la vérification par le développeur",
    "DEVELOPER_REMOVED_FROM_SALE": "retirée de la vente par le développeur",
    "REMOVED_FROM_SALE": "retirée de la vente",
}
SUBMISSION_STATES_FR = {
    "READY_FOR_REVIEW": "préparé, pas encore envoyé",
    "WAITING_FOR_REVIEW": "en attente de vérification",
    "IN_REVIEW": "en cours de vérification",
    "UNRESOLVED_ISSUES": "problème signalé par Apple (Centre de résolution)",
    "CANCELING": "en cours d'annulation",
    "COMPLETING": "en cours de finalisation",
    "COMPLETE": "terminé",
}


# Pourquoi une app n'est pas proposée dans un pays (contentStatuses d'Apple), et quoi faire.
CONTENT_STATUSES_FR = {
    "AVAILABLE": "disponible",
    "PROCESSING_TO_AVAILABLE": "mise en ligne en cours (quelques heures)",
    "PROCESSING_TO_NOT_AVAILABLE": "retrait en cours",
    "TRADER_STATUS_NOT_PROVIDED": "statut de commerçant (DSA, Union européenne) non déclaré : App Store Connect › Business",
    "TRADER_STATUS_VERIFICATION_FAILED": "statut de commerçant (DSA) refusé par Apple : App Store Connect › Business",
    "TRADER_STATUS_VERIFICATION_STATUS_MISSING": "statut de commerçant (DSA) pas encore vérifié par Apple",
    "MISSING_RATING": "classification par âge manquante",
    "CANNOT_SELL": "vente impossible dans ce pays",
    "ICP_NUMBER_MISSING": "licence ICP manquante (Chine)",
    "BRAZIL_REQUIRED_TAX_ID": "numéro fiscal brésilien manquant",
}


def territory_lines(client, app_id):
    """La disponibilité pays par pays, avec la raison d'Apple quand l'app n'est pas proposée ; la France d'abord."""
    try:
        availability_id = (client.call("GET", f"/apps/{app_id}/appAvailabilityV2").get("data") or {}).get("id")
    except ApiError as error:
        return [f"- Disponibilité : illisible ({error.status})"]
    if not availability_id:
        return ["- Disponibilité : aucun pays choisi (Prix et disponibilité)"]
    path = f"{API_V2}/appAvailabilities/{availability_id}/territoryAvailabilities?{query({'limit': 200, 'include': 'territory'})}"
    try:
        items = client.call("GET", path).get("data") or []
    except ApiError as error:
        return [f"- Disponibilité : illisible ({error.status}) : {brief(error.body)}"]
    groups, france = {}, None
    for item in items:
        attributes = item.get("attributes") or {}
        territory = (((item.get("relationships") or {}).get("territory") or {}).get("data") or {}).get("id", "?")
        statuses = tuple(attributes.get("contentStatuses") or (["AVAILABLE"] if attributes.get("available") else ["CANNOT_SELL"]))
        key = (bool(attributes.get("available")), statuses)
        groups.setdefault(key, []).append(territory)
        if territory == "FRA":
            france = key
    def describe(key):
        available, statuses = key
        reasons = ", ".join(CONTENT_STATUSES_FR.get(status, status) for status in statuses)
        return f"{'choisie' if available else 'non choisie'} · {reasons}"
    lines = [f"- France : {describe(france) if france else 'absente de la liste'}"]
    for key, territories in sorted(groups.items(), key=lambda pair: -len(pair[1])):
        lines.append(f"- {len(territories)} pays ({', '.join(sorted(territories)[:12])}{'…' if len(territories) > 12 else ''}) : "
                     f"{describe(key)}")
    return lines


def review_status(client, env):
    """L'état de chaque version App Store (avec son build) et des envois à Apple : rien n'est modifié, et rien de
    personnel n'est affiché (le dépôt est public)."""
    app_id = find_app(client, env["LIGNE_BUNDLE_ID"])
    if not app_id:
        fail(f"Aucune app {env['LIGNE_BUNDLE_ID']} dans App Store Connect.")
    lines = []
    versions = client.call("GET", f"/apps/{app_id}/appStoreVersions?{query({'filter[platform]': 'IOS', 'limit': 5})}")["data"]
    for version in versions:
        attributes = version["attributes"]
        state = version_state(version) or "?"
        try:
            build = (client.call("GET", f"/appStoreVersions/{version['id']}/build").get("data") or {}).get("attributes") or {}
        except ApiError:
            build = {}
        release = {"MANUAL": "publication manuelle", "AFTER_APPROVAL": "publication automatique dès l'acceptation",
                   "SCHEDULED": "publication à une date choisie"}.get(attributes.get("releaseType"), "")
        lines.append(f"- Version {attributes.get('versionString', '?')} · build {build.get('version', 'aucun')} : "
                     f"{VERSION_STATES_FR.get(state, state)}" + (f" ({release})" if release else ""))
    submissions = client.call("GET", f"/reviewSubmissions?{query({'filter[app]': app_id, 'filter[platform]': 'IOS', 'limit': 10})}")["data"]
    for submission in submissions:
        attributes = submission["attributes"]
        state = attributes.get("state") or "?"
        when = (attributes.get("submittedDate") or "")[:16].replace("T", " ")
        lines.append(f"- Envoi à Apple{f' du {when} (UTC)' if when else ''} : {SUBMISSION_STATES_FR.get(state, state)}")
    if any(version_state(v) in ("READY_FOR_SALE", "READY_FOR_DISTRIBUTION") for v in versions):
        # L'identifiant de l'app dans l'API est son identifiant Apple, celui de sa page sur l'App Store.
        lines.append(f"- Page de l'App Store : https://apps.apple.com/fr/app/id{app_id}")
        lines += territory_lines(client, app_id)
    summary(["### Version App Store", *(lines or ["- Aucune version"])])
    return lines


# --- builds : où en sont les derniers builds dans TestFlight ------------------------------

def builds_status(client, env):
    """Les derniers builds (traitement chez Apple, test interne) et ce que reçoit le groupe interne : rien n'est
    modifié, et rien de personnel n'est affiché (le dépôt est public)."""
    app_id = find_app(client, env["LIGNE_BUNDLE_ID"])
    if not app_id:
        fail(f"Aucune app {env['LIGNE_BUNDLE_ID']} dans App Store Connect.")
    lines = build_lines(client, app_id)
    for group in client.call("GET", f"/apps/{app_id}/betaGroups?limit=200")["data"]:
        attributes = group["attributes"]
        if attributes.get("isInternalGroup"):
            access = "tous les builds" if attributes.get("hasAccessToAllBuilds") else "seulement les builds choisis"
            lines.append(f"- Groupe interne « {attributes.get('name', '?')} » : {access}")
    summary(["### TestFlight", *lines])
    return lines


# --- feedback : commentaires envoyés depuis TestFlight -------------------------------

def fetch_file(url):
    request = urllib.request.Request(url)
    with urllib.request.urlopen(request, timeout=60) as response:
        return response.read()


def image_urls(value):
    """Les adresses des captures d'un commentaire (« url », ou « templateUrl » à compléter), où qu'elles soient."""
    found = []
    if isinstance(value, dict):
        if isinstance(value.get("url"), str):
            found.append(value["url"])
        elif isinstance(value.get("templateUrl"), str):
            width, height = value.get("width") or 1290, value.get("height") or 2796
            found.append(value["templateUrl"].replace("{w}", str(width)).replace("{h}", str(height)).replace("{f}", "png"))
        else:
            for item in value.values():
                found += image_urls(item)
    elif isinstance(value, list):
        for item in value:
            found += image_urls(item)
    return found


def list_feedback(client, path):
    """Les plus récents d'abord, avec le numéro de leur build ; sans tri si l'API ne le permet pas."""
    for params in ({"limit": 50, "sort": "-createdDate", "include": "build"}, {"limit": 50}):
        try:
            response = client.call("GET", f"{path}?{query(params)}")
        except ApiError as error:
            if error.status != 400:
                raise
            continue
        builds = {b["id"]: (b.get("attributes") or {}).get("version")
                  for b in response.get("included") or [] if b.get("type") == "builds"}
        items = response.get("data") or []
        for item in items:
            link = ((item.get("relationships") or {}).get("build") or {}).get("data") or {}
            item["buildNumber"] = builds.get(link.get("id"))
        return items
    return []


def feedback(client, env, folder, fetch=fetch_file):
    """Commentaires TestFlight (texte, captures, plantages) dans un dossier. Le journal n'affiche que leur nombre :
    le dépôt est public, le workflow chiffre le dossier avant de le garder."""
    app_id = find_app(client, env["LIGNE_BUNDLE_ID"])
    if not app_id:
        fail(f"Aucune app {env['LIGNE_BUNDLE_ID']} dans App Store Connect.")
    os.makedirs(folder, exist_ok=True)
    everything, summary_lines, counts = [], [], {}
    for kind, label in (("betaFeedbackScreenshotSubmissions", "commentaire"), ("betaFeedbackCrashSubmissions", "plantage")):
        try:
            items = list_feedback(client, f"/apps/{app_id}/{kind}")
        except ApiError as error:
            print(f"::warning::{kind} : refusé ({error.status}) : {brief(error.body)}")
            continue
        counts[label] = len(items)
        for item in items:
            attributes = item.get("attributes") or {}
            entry = {"type": kind, "id": item.get("id"), "attributes": attributes, "build": item.get("buildNumber")}
            stamp = (attributes.get("createdDate") or "")[:19].replace(":", "-")
            saved = []
            for index, url in enumerate(image_urls(attributes.get("screenshots"))):
                name = f"{stamp}-{item['id'][:8]}-{index + 1}.png"
                try:
                    with open(os.path.join(folder, name), "wb") as handle:
                        handle.write(fetch(url))
                    saved.append(name)
                except Exception as error:  # noqa: BLE001 (une capture expirée n'arrête pas les autres)
                    saved.append(f"{name} : non téléchargée ({error})")
            entry["captures"] = saved
            if kind == "betaFeedbackCrashSubmissions":
                try:
                    log = client.call("GET", f"/{kind}/{item['id']}/crashLog").get("data") or {}
                    text = (log.get("attributes") or {}).get("logText") or ""
                    name = f"{stamp}-{item['id'][:8]}-plantage.txt"
                    with open(os.path.join(folder, name), "w", encoding="utf-8") as handle:
                        handle.write(text)
                    entry["journal"] = name
                except ApiError as error:
                    entry["journal"] = f"non lu ({error.status})"
            everything.append(entry)
            summary_lines += [
                f"## {label} · {attributes.get('createdDate', '?')} · build {entry['build'] or '?'}",
                f"Appareil : {attributes.get('deviceModel', '?')} · iOS {attributes.get('osVersion', '?')}",
                f"Commentaire : {attributes.get('comment') or '(aucun)'}",
                f"Captures : {', '.join(saved) or 'aucune'}",
                "",
            ]
    with open(os.path.join(folder, "commentaires.json"), "w", encoding="utf-8") as handle:
        json.dump(everything, handle, ensure_ascii=False, indent=2)
    with open(os.path.join(folder, "resume.txt"), "w", encoding="utf-8") as handle:
        handle.write("\n".join(summary_lines) or "Aucun commentaire.\n")
    print("Commentaires TestFlight : " + ", ".join(f"{n} {label}(s)" for label, n in counts.items()))
    return everything


# --- screenshots ----------------------------------------------------------------

SCREENSHOT_TYPE = "APP_IPHONE_67"  # 6,7 et 6,9 pouces (1290 × 2796, 1320 × 2868)


def upload(operation, data):
    """Une opération d'envoi donnée par App Store Connect (morceau du fichier, en-têtes)."""
    offset, length = operation.get("offset", 0), operation.get("length", len(data))
    request = urllib.request.Request(operation["url"], data=data[offset:offset + length], method=operation.get("method", "PUT"))
    for header in operation.get("requestHeaders") or []:
        request.add_header(header["name"], header["value"])
    with urllib.request.urlopen(request, timeout=120) as response:
        response.read()


def wait_processed(client, shots, sleep=time.sleep, attempts=36):
    """Attend qu'Apple ait traité les captures envoyées ; renvoie (en attente, refusées avec la raison)."""
    pending, refused = dict(shots), []
    for attempt in range(attempts):
        for shot_id, name in list(pending.items()):
            data = client.call("GET", f"/appScreenshots/{shot_id}")["data"]
            delivery = data["attributes"].get("assetDeliveryState") or {}
            if delivery.get("state") == "COMPLETE":
                del pending[shot_id]
            elif delivery.get("state") == "FAILED":
                reasons = [e.get("description") or e.get("code") or "?" for e in delivery.get("errors") or []]
                refused.append(f"{name} : {'; '.join(reasons) or 'refusée'}")
                del pending[shot_id]
        if not pending or attempt == attempts - 1:
            break
        sleep(5)
    return sorted(pending.values()), refused


def screenshots(client, env, folder, sender=upload, sleep=time.sleep):
    """Remplace les captures iPhone 6,9 pouces de la version en préparation par celles du dossier."""
    import hashlib

    files = sorted(name for name in os.listdir(folder) if name.lower().endswith((".png", ".jpg", ".jpeg")))
    if not files:
        fail(f"Aucune capture dans {folder}.")
    app_id = find_app(client, env["LIGNE_BUNDLE_ID"])
    versions = client.call("GET", f"/apps/{app_id}/appStoreVersions?{query({'filter[platform]': 'IOS', 'limit': 10})}")["data"]
    editable = [v for v in versions
                if (v["attributes"].get("appStoreState") or v["attributes"].get("appVersionState")) in EDITABLE_VERSION_STATES]
    if not editable:
        fail("Aucune version en préparation dans App Store Connect : captures non envoyées.")
    lines, sent = [], {}
    for localization in client.call("GET", f"/appStoreVersions/{editable[0]['id']}/appStoreVersionLocalizations")["data"]:
        locale = localization["attributes"].get("locale", "?")
        sets = client.call("GET", f"/appStoreVersionLocalizations/{localization['id']}/appScreenshotSets")["data"]
        target = next((s for s in sets if s["attributes"].get("screenshotDisplayType") == SCREENSHOT_TYPE), None)
        if target is None:
            target = client.call("POST", "/appScreenshotSets", {"data": {
                "type": "appScreenshotSets", "attributes": {"screenshotDisplayType": SCREENSHOT_TYPE},
                "relationships": {"appStoreVersionLocalization": {"data": {"type": "appStoreVersionLocalizations", "id": localization["id"]}}},
            }})["data"]
        for old in client.call("GET", f"/appScreenshotSets/{target['id']}/appScreenshots")["data"]:
            client.call("DELETE", f"/appScreenshots/{old['id']}")
        for name in files:
            with open(os.path.join(folder, name), "rb") as handle:
                data = handle.read()
            created = client.call("POST", "/appScreenshots", {"data": {
                "type": "appScreenshots", "attributes": {"fileName": name, "fileSize": len(data)},
                "relationships": {"appScreenshotSet": {"data": {"type": "appScreenshotSets", "id": target["id"]}}},
            }})["data"]
            for operation in created["attributes"].get("uploadOperations") or []:
                sender(operation, data)
            client.call("PATCH", f"/appScreenshots/{created['id']}", {"data": {
                "type": "appScreenshots", "id": created["id"],
                "attributes": {"uploaded": True, "sourceFileChecksum": hashlib.md5(data).hexdigest()},
            }})
            sent[created["id"]] = f"{locale}/{name}"
        lines.append(f"- {locale} : {len(files)} captures ({', '.join(files)})")
    pending, refused = wait_processed(client, sent, sleep=sleep)
    if pending:
        lines.append(f"- Encore en traitement chez Apple : {', '.join(pending)}")
    lines += [f"- Refusée : {reason}" for reason in refused]
    summary(["### Captures d'écran (iPhone 6,9 pouces)", *lines])
    if refused:
        fail("App Store Connect a refusé des captures : " + " | ".join(refused))
    return lines


WITH_ARGUMENT = {"screenshots": "DOSSIER", "build-ready": "NUMÉRO_DU_BUILD", "feedback": "DOSSIER"}


def main(argv):
    commands = ("prepare", "add-tester", "status", "invite", "app-info", "screenshots", "build-ready", "submit",
                "feedback", "review-status", "builds")
    if len(argv) < 2 or argv[1] not in commands or (argv[1] in WITH_ARGUMENT) != (len(argv) == 3):
        sys.exit("usage : asc.py prepare | add-tester | status | invite | app-info | screenshots DOSSIER"
                 " | build-ready NUMÉRO_DU_BUILD | submit | feedback DOSSIER | review-status | builds")
    env = {name: os.environ.get(name, "").strip() for name in
           ("ASC_KEY_PATH", "ASC_KEY_ID", "ASC_ISSUER_ID", "LIGNE_BUNDLE_ID", "LIGNE_TEAM_ID", "TESTER_EMAIL",
            "APP_NAME", "ACCOUNT_HOST", "REVIEW_CONTACT_EMAIL", "REVIEW_CONTACT_PHONE",
            "REVIEW_CONTACT_FIRST_NAME", "REVIEW_CONTACT_LAST_NAME", "APPSTORE", "SOUMETTRE")}
    missing = [n for n in ("ASC_KEY_PATH", "ASC_KEY_ID", "ASC_ISSUER_ID", "LIGNE_BUNDLE_ID") if not env[n]]
    if missing:
        fail(f"Variables manquantes : {', '.join(missing)}")

    def token():
        return make_token(env["ASC_KEY_PATH"], env["ASC_KEY_ID"], env["ASC_ISSUER_ID"])

    client = Client(token(), renew=token)
    try:
        if argv[1] == "prepare":
            prepare(client, env)
        elif argv[1] == "add-tester":
            add_testers(client, env)
        elif argv[1] == "status":
            status(client, env)
        elif argv[1] == "screenshots":
            screenshots(client, env, argv[2])
        elif argv[1] == "build-ready":
            build_ready(client, env, argv[2])
        elif argv[1] == "submit":
            submit_version(client, env)
        elif argv[1] == "feedback":
            feedback(client, env, argv[2])
        elif argv[1] == "review-status":
            review_status(client, env)
        elif argv[1] == "builds":
            builds_status(client, env)
        elif argv[1] == "app-info":
            app_info(client, env)
            fiche = load_fiche()
            if fiche:
                store_listing(client, env, fiche)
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
