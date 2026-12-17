"""Prépare uniquement les brouillons français du Pass. Aucun envoi en vérification ni ouverture à la vente."""

import hashlib
import json
import os
import re
import struct
import sys
import time
from decimal import Decimal
from pathlib import Path

from asc import ApiError, Client, fail, find_app, make_token, query, summary, upload

GROUP = "Pass Réseau"
PLANS = (
    ("monthly", "Mensuel", "ONE_MONTH", "2.99"),
    ("annual", "Annuel", "ONE_YEAR", "19.99"),
)
TRIAL = dict(duration="ONE_WEEK", numberOfPeriods=1, offerMode="FREE_TRIAL")
DRAFTS = ("MISSING_METADATA", "READY_TO_SUBMIT")
DESCRIPTION = "Bilans détaillés, comparaisons et couleurs au choix."
SCREENSHOTS = "subscriptionAppStoreReviewScreenshots"
FOLDER = Path(__file__).resolve().parents[1] / "store" / "pass-reseau"


def ref(kind, identifier):
    return {"data": {"type": kind, "id": identifier}}


def create(client, kind, attributes, **relationships):
    print("Ajout en brouillon", kind, flush=True)
    data = {"type": kind, "relationships": relationships}
    if attributes:
        data["attributes"] = attributes
    return client.call("POST", "/" + kind, {"data": data})["data"]


def listing(client, path, **params):
    response = client.call("GET", path + "?" + query(params))
    if response.get("links", {}).get("next"):
        raise ValueError("Liste incomplète chez Apple, aucune décision sur cette liste.")
    return response["data"]


def french_text(client, parent, identifier):
    kind = parent + "Localizations"
    path = f"/{parent}s/{identifier}/{kind}"
    existing = listing(client, path, limit=50)
    return next((x for x in existing if x["attributes"]["locale"] == "fr-FR"), None)


def localized(client, parent, identifier, **fields):
    french = french_text(client, parent, identifier)
    if french:
        if any(french["attributes"].get(k) != v for k, v in fields.items()):
            raise ValueError("Texte français différent, laissé en place.")
    else:
        create(client, parent + "Localizations", dict(locale="fr-FR", **fields),
               **{parent: ref(parent + "s", identifier)})


def territory(client, product, write):
    """Les deux brouillons concernent uniquement la France, sans extension aux futurs pays."""
    identifier = product["id"]
    try:
        entry = client.call("GET", f"/subscriptions/{identifier}/subscriptionAvailability").get("data")
    except ApiError as error:
        if error.status != 404:
            raise
        entry = None
    if not entry:
        if not write:
            raise ValueError("Le pays du brouillon manque chez Apple.")
        create(client, "subscriptionAvailabilities", {"availableInNewTerritories": False},
               subscription=ref("subscriptions", identifier),
               availableTerritories={"data": [ref("territories", "FRA")["data"]]})
        return
    countries = listing(client, f"/subscriptionAvailabilities/{entry['id']}/availableTerritories", limit=200)
    if [t["id"] for t in countries] != ["FRA"] or entry["attributes"]["availableInNewTerritories"]:
        raise ValueError("Zone différente du brouillon français, laissée en place.")


def configure(client, product, amount, write):
    identifier = product["id"]
    path = "/subscriptions/" + identifier
    france = {"filter[territory]": "FRA"}
    points = listing(client, path + "/pricePoints", **france, include="territory", limit=8000)
    choices = [p for p in points if p["relationships"]["territory"]["data"]["id"] == "FRA"
               and Decimal(p["attributes"]["customerPrice"]) == Decimal(amount)]
    if not choices:
        raise ValueError("Tarif français exact indisponible, aucun tarif de remplacement.")
    price = choices[0]["id"]
    prices = listing(client, path + "/prices", **france, include="subscriptionPricePoint", limit=200)
    trials = listing(client, path + "/introductoryOffers", **france, limit=200)
    if prices and (len(prices) != 1 or
                   prices[0]["relationships"]["subscriptionPricePoint"]["data"]["id"] != price):
        raise ValueError("Un autre prix existe déjà, laissé en place.")
    if trials and (len(trials) != 1 or trials[0]["attributes"].get("endDate") or
                   any(trials[0]["attributes"].get(k) != v for k, v in TRIAL.items())):
        raise ValueError("Une autre offre existe déjà, laissée en place.")
    relations = dict(subscription=ref("subscriptions", identifier), territory=ref("territories", "FRA"))
    if write and not prices:
        # Le palier désigne déjà son pays.
        create(client, "subscriptionPrices", {}, subscription=relations["subscription"],
               subscriptionPricePoint=ref("subscriptionPricePoints", price))
    if write and not trials:
        create(client, "subscriptionIntroductoryOffers", TRIAL, **relations)
    if not write and (not prices or not trials):
        raise ValueError("Le prix ou l’essai français manque encore chez Apple.")


def prepare(client, bundle, write=False):
    app = find_app(client, bundle)
    if not app:
        raise ValueError("App introuvable.")
    groups = listing(client, f"/apps/{app}/subscriptionGroups", limit=200)
    matches = [g for g in groups if g["attributes"]["referenceName"] == GROUP]
    if len(matches) > 1:
        raise ValueError("Plusieurs groupes portent le même nom.")
    if not matches:
        if not write:
            raise ValueError("Groupe absent.")
        matches = [create(client, "subscriptionGroups", dict(referenceName=GROUP), app=ref("apps", app))]
    group = matches[0]["id"]
    existing = listing(client, f"/subscriptionGroups/{group}/subscriptions", limit=200)
    ids = {bundle + ".pass." + code: period for code, _, period, _ in PLANS}
    products = {}
    for product in existing:
        attrs = product["attributes"]
        key = attrs["productId"]
        if key not in ids or attrs.get("subscriptionPeriod") != ids[key] or attrs.get("groupLevel") != 1:
            raise ValueError("Produit ou niveau inattendu dans le groupe.")
        if write and attrs["state"] not in DRAFTS:
            raise ValueError("Ce produit n’est plus un brouillon.")
        products[key] = product
    if write:
        localized(client, "subscriptionGroup", group, name=GROUP)
    for code, title, period, amount in PLANS:
        key = bundle + ".pass." + code
        name = GROUP + " " + title
        print(f"Contrôle du forfait {title.lower()}", flush=True)
        if key not in products:
            if not write:
                raise ValueError("Produit absent.")
            products[key] = create(client, "subscriptions", dict(name=name, productId=key,
                                  subscriptionPeriod=period, groupLevel=1), group=ref("subscriptionGroups", group))
        product = products[key]
        if write:
            localized(client, "subscription", product["id"], name=name, description=DESCRIPTION)
    for code, title, _, amount in PLANS:
        product = products[bundle + ".pass." + code]
        print(f"Contrôle du tarif {title.lower()}", flush=True)
        territory(client, product, write)
        configure(client, product, amount, write)
    return group, {code: products[bundle + ".pass." + code] for code, *_ in PLANS}


def review_photo(client, identifier):
    try:
        return client.call("GET", f"/subscriptions/{identifier}/appStoreReviewScreenshot").get("data")
    except ApiError as error:
        if error.status != 404:
            raise
        return None


def delivery(photo):
    if not photo:
        return "absente"
    return (photo["attributes"].get("assetDeliveryState") or {}).get("state", "inconnu")


def update(client, kind, identifier, **attributes):
    data = {"type": kind, "id": identifier, "attributes": attributes}
    client.call("PATCH", f"/{kind}/{identifier}", {"data": data})


def review_note(title):
    return (
        f"Dans Réglages, ouvrez Pass Réseau et sélectionnez « {title} ». "
        "Aucun compte dans l’app n’est requis pour souscrire. "
        "Les deux formules donnent accès aux bilans sur 7, 30 et 90 jours, aux comparaisons "
        "avec la période précédente, aux 30 icônes et au français fun. "
        "L’essai gratuit de 7 jours est réservé aux comptes Apple éligibles."
    )


def read_photo(title):
    path = FOLDER / (title.lower() + ".png")
    if not path.is_file():
        raise ValueError(f"Capture manquante pour le forfait {title}.")
    data = path.read_bytes()
    if (not data.startswith(b"\x89PNG\r\n\x1a\n\x00\x00\x00\rIHDR") or len(data) < 33
            or struct.unpack(">II", data[16:24]) not in ((1320, 2868), (1290, 2796))
            or not data.endswith(b"IEND\xaeB\x60\x82")):
        raise ValueError(f"Capture iPhone invalide pour le forfait {title}.")
    return data


def attach_photo(client, identifier, name, data, photo):
    if not photo:
        photo = create(client, SCREENSHOTS, dict(fileName=name, fileSize=len(data)),
                       subscription=ref("subscriptions", identifier))
    operations = photo["attributes"].get("uploadOperations")
    if not operations:
        raise ValueError("Apple n’a pas fourni les instructions d’envoi de la capture.")
    for operation in operations:
        if not operation["url"].startswith("https://"):
            raise ValueError("Adresse d’envoi invalide.")
        try:
            upload(operation, data)
        except Exception:
            # Ne jamais afficher l’URL signée d’une opération, même en cas d’erreur réseau.
            raise ValueError("Le transfert de la capture vers Apple a échoué.") from None
    update(client, SCREENSHOTS, photo["id"], uploaded=True, sourceFileChecksum=hashlib.md5(data).hexdigest())


def version_status(client, parent, identifier):
    """Les localisations des fiches récentes sont aussi rattachées à une version de métadonnées."""
    versions = listing(client, f"/{parent}s/{identifier}/versions", limit=50)
    if not versions:
        return "aucune version"
    latest = max(versions, key=lambda version: version["attributes"]["version"])
    texts = listing(client, f"/{parent}Versions/{latest['id']}/localizations", limit=50)
    french = any(t["attributes"]["locale"] == "fr-FR" for t in texts)
    return f"{latest['attributes']['state']} · texte FR {'présent' if french else 'absent'}"


def price_grid(client, identifier):
    """Compare les paliers existants aux équivalences Apple du prix français déjà contrôlé."""
    prices = listing(client, f"/subscriptions/{identifier}/prices", limit=200, include="territory,subscriptionPricePoint")
    current = {}
    for row in prices:
        country = row["relationships"]["territory"]["data"]["id"]
        if country in current or row["attributes"].get("planType") not in (None, "UPFRONT"):
            raise ValueError("Plusieurs tarifs ou modalités pour un même pays. Grille laissée en place.")
        current[country] = row["relationships"]["subscriptionPricePoint"]["data"]["id"]
    if "FRA" not in current:
        raise ValueError("Le prix français de référence manque.")
    base = current["FRA"]
    target = {"FRA": base}
    for point in listing(client, f"/subscriptionPricePoints/{base}/equalizations", limit=8000, include="territory"):
        country = point["relationships"]["territory"]["data"]["id"]
        if country in target and target[country] != point["id"]:
            raise ValueError("Équivalences Apple contradictoires pour un pays.")
        target[country] = point["id"]
    return current, target


def save_grid(client, identifier, target):
    """Un seul enregistrement de prix par abonnement, sans relation de disponibilité."""
    links, rows = [], []
    for index, (country, point) in enumerate(sorted(target.items()), 1):
        link = ref("subscriptionPrices", "${price-%d}" % index)["data"]
        links.append(link)
        rows.append(dict(link, attributes={"planType": "UPFRONT"}, relationships={
            "subscription": ref("subscriptions", identifier),
            "territory": ref("territories", country),
            "subscriptionPricePoint": ref("subscriptionPricePoints", point),
        }))
    client.call("PATCH", f"/subscriptions/{identifier}", {
        "data": {"type": "subscriptions", "id": identifier, "relationships": {"prices": {"data": links}}},
        "included": rows,
    })


def complete_grids(client, bundle):
    _, products = prepare(client, bundle)
    tasks = []
    for code, title, _, _ in PLANS:
        product = products[code]
        if product["attributes"]["state"] not in DRAFTS:
            raise ValueError("Les deux abonnements doivent encore être en brouillon.")
        identifier = product["id"]
        current, target = price_grid(client, identifier)
        if len(target) != 175 or not current.items() <= target.items():
            raise ValueError("Grille Apple incomplète ou tarif différent. Aucun remplacement.")
        tasks.append((identifier, title, current, target))
    for identifier, title, current, target in tasks:
        if current != target:
            print(f"Ajout en brouillon · {title} · {len(target) - len(current)} équivalences Apple")
            save_grid(client, identifier, target)
    for identifier, title, _, expected in tasks:
        for attempt in range(6):
            stored, _ = price_grid(client, identifier)
            if stored == expected:
                break
            if attempt < 5:
                time.sleep(5)
        else:
            raise ValueError(f"Grille {title} non confirmée. Relancer la lecture sans nouvel envoi.")
    verify_status(client, bundle, [identifier for identifier, *_ in tasks])


def diagnose(client, group, products):
    """Distingue les prix enregistrés chez Apple des pays où la vente est autorisée."""
    print("Diagnostic du groupe ·", version_status(client, "subscriptionGroup", group))
    for code, title, _, _ in PLANS:
        identifier = products[code]["id"]
        version = version_status(client, "subscription", identifier)
        current, target = price_grid(client, identifier)
        print(f"Diagnostic {title} · {version} · {len(current)} pays avec un prix · disponibilité France uniquement")
        print(f"Diagnostic {title} · {len(target.items() - current.items())} tarifs équivalents Apple hors grille actuelle")


def review(client, bundle, *, preflight=False, details=False):
    """Relit les deux fiches sans écriture. Prépare si demandé la liste des champs manquants."""
    group, products = prepare(client, bundle)
    group_text = french_text(client, "subscriptionGroup", group)
    if not group_text or not group_text["attributes"].get("name"):
        raise ValueError("Le nom français du groupe manque. Groupe laissé en place.")
    lines = ["### Pass Réseau · France"]
    tasks = []
    ready = True
    for code, title, _, amount in PLANS:
        product = products[code]
        identifier = product["id"]
        attrs = product["attributes"]
        state = attrs["state"]
        french = french_text(client, "subscription", identifier)
        fields = {"name": GROUP + " " + title, "description": DESCRIPTION}
        missing = {k: v for k, v in fields.items() if not french or not french["attributes"].get(k)}
        note = bool((attrs.get("reviewNote") or "").strip())
        photo = review_photo(client, identifier)
        status = delivery(photo)
        ready &= state == "READY_TO_SUBMIT" and not missing and note and status == "COMPLETE"
        lines.append(f"- {title} · {amount.replace('.', ',')} € · essai de 7 jours · {state} · "
                     f"texte FR {'incomplet' if missing else 'complet'} · note {'présente' if note else 'absente'} · "
                     f"capture {status}")
        if not preflight:
            continue
        if state not in DRAFTS:
            raise ValueError("Les deux abonnements doivent encore être en brouillon.")
        image = None
        if not photo or status == "AWAITING_UPLOAD":
            data = read_photo(title)
            name = f"pass-{title.lower()}-{hashlib.sha256(data).hexdigest()[:16]}.png"
            if photo and (photo["attributes"].get("fileName") != name or photo["attributes"].get("fileSize") != len(data)):
                raise ValueError("Une autre capture est en attente. Aucun remplacement.")
            image = (name, data, photo)
        elif status not in ("COMPLETE", "UPLOAD_COMPLETE"):
            raise ValueError("Une capture existante doit être vérifiée. Aucun remplacement.")
        tasks.append((identifier, title, french, missing, note, image))
    summary(lines)
    if details:
        diagnose(client, group, products)
    return ready, tasks


def complete_metadata(client, bundle):
    ready, tasks = review(client, bundle, preflight=True)
    if ready:
        return
    for identifier, title, french, missing, note, image in tasks:
        if missing:
            if french:
                update(client, "subscriptionLocalizations", french["id"], **missing)
            else:
                localized(client, "subscription", identifier, **missing)
        if not note:
            update(client, "subscriptions", identifier, reviewNote=review_note(title))
        if image:
            attach_photo(client, identifier, *image)
    verify_status(client, bundle, [identifier for identifier, *_ in tasks])


def verify_status(client, bundle, identifiers):
    # Attendre le traitement des fiches sans recharger tout le catalogue de prix à chaque essai.
    pending = set(identifiers)
    for _ in range(12):
        time.sleep(5)
        for identifier in pending.copy():
            status = delivery(review_photo(client, identifier))
            if status == "FAILED":
                raise ValueError("Apple a refusé une capture. Aucune suppression automatique.")
            if status == "COMPLETE":
                product = client.call("GET", f"/subscriptions/{identifier}")["data"]
                if product["attributes"]["state"] == "READY_TO_SUBMIT":
                    pending.remove(identifier)
        if not pending:
            break
    ready, _ = review(client, bundle)
    if not ready:
        raise ValueError("Apple n’a pas encore confirmé les deux fiches. Relancer la lecture sans nouvel envoi.")


def main():
    env = os.environ
    token = make_token(env["ASC_KEY_PATH"], env["ASC_KEY_ID"], env["ASC_ISSUER_ID"])
    client = Client(token)
    try:
        if sys.argv[1:] == ["--grille"]:
            complete_grids(client, env["LIGNE_BUNDLE_ID"])
            return
        if sys.argv[1:] == ["--metadonnees"]:
            complete_metadata(client, env["LIGNE_BUNDLE_ID"])
            return
        if sys.argv[1:] == ["--creer"]:
            prepare(client, env["LIGNE_BUNDLE_ID"], write=True)
        elif sys.argv[1:]:
            fail("Utiliser --creer, --metadonnees, --grille ou aucun argument pour la lecture.")
        review(client, env["LIGNE_BUNDLE_ID"], details=True)
    except ApiError as error:
        # L'API peut renvoyer des identifiants dans le détail, ne publier que le code et le champ.
        try:
            errors = json.loads(error.body).get("errors", [])
            fields = [(e.get("code", ""), e.get("source", {}).get("pointer", "")) for e in errors]
            for word in ("agreement", "contract", "available", "territory", "required", "pricing", "sale", "price point"):
                if any(word in (e.get("detail") or "").lower() for e in errors):
                    print("Motif Apple", word)
        except (ValueError, AttributeError):
            fields = []
        safe = [a + " " + b for a, b in fields if re.fullmatch(r"[A-Z_.]+", a) and re.fullmatch(r"[/A-Za-z]*", b)]
        fail(f"App Store Connect a refusé la demande ({error.status}) " + ", ".join(safe[:3]))
    except ValueError as error:
        fail(str(error))


if __name__ == "__main__":
    main()
