#!/usr/bin/env python3
"""Inscrit un testeur interne TestFlight via l'API App Store Connect.

Crée au besoin un groupe interne « Équipe Ligne » qui reçoit automatiquement
tous les builds, puis y ajoute l'adresse e-mail donnée. L'adresse doit être
celle d'un utilisateur de l'équipe App Store Connect (le titulaire du compte l'est).

Variables d'environnement attendues :
  ASC_KEY_PATH, ASC_KEY_ID, ASC_ISSUER_ID, LIGNE_BUNDLE_ID, TESTER_EMAIL
"""

import json
import os
import sys
import time
import urllib.error
import urllib.parse
import urllib.request

import jwt  # PyJWT

API = "https://api.appstoreconnect.apple.com/v1"
GROUP_NAME = "Équipe Ligne"


class ApiError(Exception):
    def __init__(self, status, body):
        super().__init__(f"HTTP {status}: {body}")
        self.status = status
        self.body = body


def make_token(key_path, key_id, issuer_id):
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


def find_app(client, bundle_id):
    query = urllib.parse.urlencode({"filter[bundleId]": bundle_id, "limit": 1})
    apps = client.call("GET", f"/apps?{query}")["data"]
    if not apps:
        sys.exit(
            f"::error::Aucune app avec l'identifiant {bundle_id} dans App Store Connect. "
            "Créez-la d'abord (Apps › + › Nouvelle app)."
        )
    return apps[0]["id"]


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


def add_tester(client, group_id, email):
    try:
        client.call("POST", "/betaTesters", {
            "data": {
                "type": "betaTesters",
                "attributes": {"email": email},
                "relationships": {"betaGroups": {"data": [{"type": "betaGroups", "id": group_id}]}},
            }
        })
        print("Testeur ajouté au groupe interne.")
        return
    except ApiError as error:
        if error.status != 409:
            raise
    # Le testeur existe déjà : on le rattache au groupe.
    query = urllib.parse.urlencode({"filter[email]": email, "limit": 1})
    testers = client.call("GET", f"/betaTesters?{query}")["data"]
    if not testers:
        raise ApiError(409, "testeur introuvable après un conflit")
    try:
        client.call("POST", f"/betaGroups/{group_id}/relationships/betaTesters", {
            "data": [{"type": "betaTesters", "id": testers[0]["id"]}]
        })
        print("Testeur existant rattaché au groupe interne.")
    except ApiError as error:
        if error.status == 409:
            print("Testeur déjà présent dans le groupe.")
        else:
            raise


def main():
    env = {name: os.environ.get(name, "").strip() for name in
           ("ASC_KEY_PATH", "ASC_KEY_ID", "ASC_ISSUER_ID", "LIGNE_BUNDLE_ID", "TESTER_EMAIL")}
    missing = [name for name, value in env.items() if not value]
    if missing:
        sys.exit(f"::error::Variables manquantes : {', '.join(missing)}")

    client = Client(make_token(env["ASC_KEY_PATH"], env["ASC_KEY_ID"], env["ASC_ISSUER_ID"]))
    try:
        app_id = find_app(client, env["LIGNE_BUNDLE_ID"])
        group_id = find_or_create_group(client, app_id)
        add_tester(client, group_id, env["TESTER_EMAIL"])
    except ApiError as error:
        sys.exit(f"::error::App Store Connect a refusé la demande ({error.status}) : {error.body[:500]}")


if __name__ == "__main__":
    main()
