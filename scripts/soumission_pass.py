"""Premier envoi commun du Pass et de la version iOS. Lecture seule par défaut."""

import json
import os
import re
import sys
import time

from asc import ApiError, Client, fail, find_app, load_fiche, make_token, query, summary, version_state
from pass_reseau import PLANS, delivery, listing, prepare, ref, review_photo, update

RELATIONS = ("appStoreVersion", "subscriptionGroupVersion", "subscriptionVersion")
EDITABLE = {"PREPARE_FOR_SUBMISSION", "READY_FOR_REVIEW"}
SUBMITTED = {"WAITING_FOR_REVIEW", "IN_REVIEW", "COMPLETING"}


def one(rows, label):
    if len(rows) != 1:
        raise ValueError(f"{label} absent ou ambigu.")
    return rows[0]


def check_build(client, version, number):
    fields = query({"fields[builds]": "version,processingState,expired,buildAudienceType"})
    build = client.call("GET", f"/appStoreVersions/{version}/build?{fields}").get("data") or {}
    attrs = build.get("attributes", {})
    if (attrs.get("version") != number or attrs.get("processingState") != "VALID" or attrs.get("expired") is not False
            or attrs.get("buildAudienceType") != "APP_STORE_ELIGIBLE"):
        raise ValueError("Le build sélectionné est différent, expiré, en traitement ou réservé à TestFlight.")


def app_version(client, app, marketing, number):
    filters = {"filter[platform]": "IOS", "filter[versionString]": marketing}
    version = one(listing(client, f"/apps/{app}/appStoreVersions", **filters, limit=10), "Brouillon iOS")
    attrs = version["attributes"]
    if attrs.get("platform") != "IOS" or attrs.get("versionString") != marketing:
        raise ValueError("Version iOS différente de la demande.")
    check_build(client, version["id"], number)
    return version


def check_listing(client, version):
    fiche = load_fiche()
    texts = listing(client, f"/appStoreVersions/{version}/appStoreVersionLocalizations", limit=50)
    french = one([t["attributes"] for t in texts if t["attributes"]["locale"] == "fr-FR"], "Texte français")
    for field in ("description", "whatsNew"):
        if (french.get(field) or "").strip() != fiche[field].strip():
            raise ValueError(f"Le champ {field} de la fiche française diffère de celui du dépôt.")
    detail = client.call("GET", f"/appStoreVersions/{version}/appStoreReviewDetail").get("data")
    if not detail or "Pass Réseau" not in (detail["attributes"].get("notes") or ""):
        raise ValueError("Les indications de test du Pass pour Apple manquent.")


def metadata(client, parent, identifier):
    versions = listing(client, f"/{parent}s/{identifier}/versions", limit=50)
    if not versions:
        raise ValueError("Version des métadonnées du Pass absente.")
    latest = max(versions, key=lambda x: x["attributes"]["version"])
    texts = listing(client, f"/{parent}Versions/{latest['id']}/localizations", limit=50)
    french = one([t["attributes"] for t in texts if t["attributes"]["locale"] == "fr-FR"], "Texte du Pass")
    if not french.get("name") or (parent == "subscription" and not french.get("description")):
        raise ValueError("Localisation du Pass incomplète.")
    return latest


def review_items(client, submission, expected):
    items = listing(client, f"/reviewSubmissions/{submission}/items", include=",".join(RELATIONS), limit=200)
    found = set()
    for item in items:
        matches = [(key, rel["data"].get("id")) for key, rel in item.get("relationships", {}).items()
                   if key in RELATIONS and rel.get("data")]
        link = one(matches, "Élément du dossier Apple")
        if link not in expected or link in found or item["attributes"]["state"] not in {
                "READY_FOR_REVIEW", "ACCEPTED", "APPROVED"}:
            raise ValueError("Élément inattendu ou non prêt dans le dossier. Aucune soumission.")
        found.add(link)
    return found


def current_submission(client, app):
    filters = {"filter[app]": app, "filter[platform]": "IOS"}
    submissions = listing(client, "/reviewSubmissions", **filters, limit=200)
    pending = [row for row in submissions if row["attributes"]["state"] != "COMPLETE"]
    if not pending:
        return None
    submission = one(pending, "Dossier iOS en cours")
    if submission["attributes"]["state"] not in SUBMITTED | {"READY_FOR_REVIEW"}:
        raise ValueError("Un autre dossier iOS requiert une intervention. Aucun retrait automatique.")
    return submission


def ensure_release(client, version):
    attrs = version["attributes"]
    if attrs.get("releaseType") != "AFTER_APPROVAL" or attrs.get("earliestReleaseDate"):
        update(client, "appStoreVersions", version["id"], releaseType="AFTER_APPROVAL", earliestReleaseDate=None)


def launch(client, bundle, target, *, submit=False):
    if not re.fullmatch(r"[0-9]+\.[0-9]+\.[0-9]+-[1-9][0-9]*", target):
        raise ValueError("Indiquer la version iOS et le build au format X.Y.Z-N.")
    marketing, number = target.split("-")
    app = find_app(client, bundle)
    if not app:
        raise ValueError("App introuvable.")
    version = app_version(client, app, marketing, number)
    attrs = version["attributes"]
    print(f"Version iOS {marketing} · build {number} · {version_state(version)} · {attrs.get('releaseType')}")
    check_listing(client, version["id"])
    group, products = prepare(client, bundle)  # vérifie notamment les pays de vente, tarifs et essais
    group_version = metadata(client, "subscriptionGroup", group)
    group_state = group_version["attributes"]["state"]
    print("Groupe Pass Réseau ·", group_state)
    expected = [("appStoreVersion", version["id"]), ("subscriptionGroupVersion", group_version["id"])]
    ready = version_state(version) in EDITABLE and group_state in EDITABLE
    for code, title, _, amount in PLANS:
        product = products[code]
        plan = metadata(client, "subscription", product["id"])
        state = product["attributes"]["state"]
        local_state = plan["attributes"]["state"]
        photo = delivery(review_photo(client, product["id"]))
        print(f"- {title} · {amount.replace('.', ',')} € · essai de 7 jours · {state} · {local_state} · capture {photo}")
        ready &= state == "READY_TO_SUBMIT" and local_state in EDITABLE and photo == "COMPLETE"
        expected.append(("subscriptionVersion", plan["id"]))
    if len(set(expected)) != 4:
        raise ValueError("Les deux offres ne sont pas distinctes.")
    submission = current_submission(client, app)
    found = review_items(client, submission["id"], expected) if submission else set()
    status = submission["attributes"]["state"] if submission else "absent"
    print(f"Dossier Apple · {status} · {len(found)}/4 éléments")
    if status in SUBMITTED:
        if found != set(expected) or attrs.get("releaseType") != "AFTER_APPROVAL" or attrs.get("earliestReleaseDate"):
            raise ValueError("Le dossier en examen ne correspond pas à la demande.")
        summary([f"- Version {marketing} ({number}) · {status} · 4/4 éléments · publication automatique"])
        return
    if not ready:
        raise ValueError("La version, le groupe ou les deux formules ne sont pas prêts ensemble.")
    if not submit:
        return

    ensure_release(client, version)
    if not submission:
        data = {"type": "reviewSubmissions", "attributes": {"platform": "IOS"},
                "relationships": {"app": ref("apps", app)}}
        submission = client.call("POST", "/reviewSubmissions", {"data": data})["data"]
    identifier = submission["id"]
    for key, resource in expected:
        if (key, resource) in found:
            continue
        print("Ajout au dossier ·", key, flush=True)
        relationships = {"reviewSubmission": ref("reviewSubmissions", identifier), key: ref(key + "s", resource)}
        client.call("POST", "/reviewSubmissionItems", {"data": {
            "type": "reviewSubmissionItems", "relationships": relationships}})

    # Refuser tout envoi partiel, tout autre build ou toute pièce ajoutée entre les deux contrôles.
    if review_items(client, identifier, expected) != set(expected):
        raise ValueError("Le dossier relu ne contient pas exactement les quatre éléments attendus.")
    latest = app_version(client, app, marketing, number)
    if (latest["id"] != version["id"] or version_state(latest) not in EDITABLE
            or latest["attributes"].get("releaseType") != "AFTER_APPROVAL"
            or latest["attributes"].get("earliestReleaseDate")):
        raise ValueError("Version ou publication automatique non confirmée. Dossier laissé en brouillon.")
    print("Dossier Apple · 4/4 éléments · AFTER_APPROVAL · envoi", flush=True)
    update(client, "reviewSubmissions", identifier, submitted=True)
    for attempt in range(12):
        state = client.call("GET", f"/reviewSubmissions/{identifier}")["data"]["attributes"]["state"]
        if state in SUBMITTED or state == "COMPLETE":
            summary([f"- Version {marketing} ({number}) · {state} · 4/4 éléments · publication automatique"])
            return
        if attempt < 11:
            time.sleep(5)
    raise ValueError("Apple n’a pas encore confirmé la soumission. Relire le statut avant toute autre action.")


def report_error(error):
    # Les réponses peuvent contenir des adresses et identifiants. Ne conserver que les catégories et champs.
    try:
        problems = json.loads(error.body).get("errors", [])
    except (ValueError, AttributeError):
        problems = []
    for issue in problems[:6]:
        code = issue.get("code") or ""
        pointer = (issue.get("source") or {}).get("pointer") or ""
        if re.fullmatch("[A-Z_.]+", code):
            print("Motif Apple", code, pointer if re.fullmatch("[/a-zA-Z]+", pointer) else "")
    public_fields = ("agreement", "contract", "paid apps", "trader", "privacy", "support url", "copyright",
                     "localization", "screenshot", "review detail", "release type", "required", "in-app purchase",
                     "contact", "subscription group", "subscription version", "app version", "availability",
                     "build", "metadata", "tax", "export compliance", "price", "item", "age rating")
    for term in public_fields:
        if term in error.body.lower():
            print("Motif Apple", term)
    fail(f"App Store Connect a refusé la demande ({error.status}).")


if __name__ == "__main__":
    env = os.environ
    if sys.argv[1:] not in ([], ["--soumettre"]):
        fail("Option de soumission non reconnue.")
    token = make_token(env["ASC_KEY_PATH"], env["ASC_KEY_ID"], env["ASC_ISSUER_ID"])
    try:
        launch(Client(token), env["LIGNE_BUNDLE_ID"], env.get("VERSION_PASS", ""),
               submit=sys.argv[1:] == ["--soumettre"])
    except ApiError as error:
        report_error(error)
    except ValueError as error:
        fail(str(error))
