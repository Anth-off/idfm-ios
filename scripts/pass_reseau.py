"""Prépare uniquement les brouillons français du Pass. Aucun envoi en vérification ni ouverture à la vente."""

import json
import os
import re
import sys
from decimal import Decimal

from asc import ApiError, Client, fail, find_app, make_token, query, summary

GROUP = "Pass Réseau"
PLANS = (
    ("monthly", "Mensuel", "ONE_MONTH", "2.99"),
    ("annual", "Annuel", "ONE_YEAR", "19.99"),
)
TRIAL = dict(duration="ONE_WEEK", numberOfPeriods=1, offerMode="FREE_TRIAL")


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


def localized(client, parent, identifier, **fields):
    kind = parent + "Localizations"
    path = f"/{parent}s/{identifier}/{kind}"
    existing = listing(client, path, limit=50)
    french = next((x for x in existing if x["attributes"]["locale"] == "fr-FR"), None)
    if french:
        if any(french["attributes"].get(k) != v for k, v in fields.items()):
            raise ValueError("Texte français différent, laissé en place.")
    else:
        create(client, kind, dict(locale="fr-FR", **fields), **{parent: ref(parent + "s", identifier)})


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
        if write and attrs["state"] not in ("MISSING_METADATA", "READY_TO_SUBMIT"):
            raise ValueError("Ce produit n’est plus un brouillon.")
        products[key] = product
    if write:
        localized(client, "subscriptionGroup", group, name=GROUP)
    lines = ["### Pass Réseau · France"]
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
            localized(client, "subscription", product["id"], name=name,
                      description="Bilans détaillés, comparaisons et couleurs au choix.")
    for code, title, _, amount in PLANS:
        product = products[bundle + ".pass." + code]
        print(f"Contrôle du tarif {title.lower()}", flush=True)
        territory(client, product, write)
        configure(client, product, amount, write)
        state = product["attributes"]["state"]
        lines.append(f"- {title} · {amount.replace('.', ',')} € · essai de 7 jours · {state}")
    if not write:
        summary(lines)


def main():
    env = os.environ
    token = make_token(env["ASC_KEY_PATH"], env["ASC_KEY_ID"], env["ASC_ISSUER_ID"])
    client = Client(token)
    try:
        if sys.argv[1:] == ["--creer"]:
            prepare(client, env["LIGNE_BUNDLE_ID"], write=True)
        elif sys.argv[1:]:
            fail("Utilisation de pass_reseau.py avec --creer ou sans argument pour la lecture.")
        prepare(client, env["LIGNE_BUNDLE_ID"])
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
