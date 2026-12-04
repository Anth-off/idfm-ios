#!/usr/bin/env python3
"""Sonde de l'info trafic PRIM : les perturbations de toutes les lignes (bus compris), telles que PRIM les publie, pour
écrire leur lecture côté serveur (structure exacte, causes, gravités, objets touchés, périodes, messages).

  PRIM_API_KEY=… sonde_trafic.py DOSSIER

Quelques requêtes en tout : « Info trafic » (requête globale), les messages SIRI General Message d'une ligne et du
réseau, et les « line_reports » de Navitia d'une ligne. Les réponses brutes sont gardées dans DOSSIER, un résumé est
affiché. La clé n'est jamais écrite dans les fichiers.
"""

import collections
import json
import os
import re
import sys
import urllib.error
import urllib.parse
import urllib.request

BASE = "https://prim.iledefrance-mobilites.fr/marketplace"


def get(path, params=None):
    url = f"{BASE}/{path}" + (f"?{urllib.parse.urlencode(params, doseq=True)}" if params else "")
    request = urllib.request.Request(url, headers={"apikey": os.environ["PRIM_API_KEY"], "Accept": "application/json"})
    try:
        with urllib.request.urlopen(request, timeout=60) as response:
            entetes = {k.lower(): v for k, v in response.headers.items() if "ratelimit" in k.lower() or k.lower() in ("content-type", "content-length")}
            return response.status, response.read(), entetes
    except urllib.error.HTTPError as error:
        return error.code, error.read()[:2000], {}


def garder(dossier, nom, statut, corps, entetes):
    with open(os.path.join(dossier, nom), "wb") as fichier:
        fichier.write(corps)
    print(f"\n=== {nom} : HTTP {statut}, {len(corps)} octets, {entetes}")
    try:
        return json.loads(corps)
    except ValueError:
        print(corps[:400])
        return None


def apercu(valeur, longueur=700):
    texte = json.dumps(valeur, ensure_ascii=False)
    return texte if len(texte) <= longueur else texte[:longueur] + "…"


def resume_info_trafic(donnees):
    if not isinstance(donnees, dict):
        return
    print("clés :", list(donnees.keys()))
    perturbations = donnees.get("disruptions") or []
    lignes = donnees.get("lines") or []
    print(f"perturbations : {len(perturbations)} ; lignes touchées : {len(lignes)} ; mise à jour : {donnees.get('lastUpdatedDate')}")
    for champ in ("cause", "severity"):
        print(f"{champ} :", dict(collections.Counter(str(p.get(champ)) for p in perturbations)))
    print("tags :", dict(collections.Counter(t for p in perturbations for t in (p.get("tags") or []))))
    print("modes des lignes :", dict(collections.Counter(str(l.get("mode")) for l in lignes)))
    print("types d'objets touchés :", dict(collections.Counter(o.get("type") for l in lignes for o in (l.get("impactedObjects") or []))))
    if perturbations:
        print("clés d'une perturbation :", list(perturbations[0].keys()))
    for p in perturbations[:4]:
        print("perturbation :", apercu(p))
    for l in lignes[:4]:
        print("ligne :", apercu(l, 900))
    # Une perturbation de bus, une de métro et une d'ascenseur, si elles existent.
    for mode in ("Bus", "Metro", "RapidTransit"):
        ligne = next((l for l in lignes if l.get("mode") == mode), None)
        if ligne:
            print(f"exemple {mode} :", apercu(ligne, 900))


def main():
    if len(sys.argv) < 2:
        sys.exit("usage : sonde_trafic.py DOSSIER")
    dossier = sys.argv[1]
    os.makedirs(dossier, exist_ok=True)

    statut, corps, entetes = get("disruptions_bulk/disruptions/v2")
    global_info = garder(dossier, "info-trafic-global.json", statut, corps, entetes)
    resume_info_trafic(global_info)
    lignes_info_trafic = (global_info or {}).get("lines") if isinstance(global_info, dict) else None
    perturbations_info_trafic = (global_info or {}).get("disruptions") if isinstance(global_info, dict) else None

    # La ligne étudiée (« C01727 » pour le RER C) : SONDE_LIGNE, sinon le métro 13.
    ligne = os.environ.get("SONDE_LIGNE") or "C01383"
    if not re.fullmatch(r"C\d{5}", ligne):
        sys.exit(f"ligne invalide : {ligne}")
    ligne_info = next((l for l in (lignes_info_trafic or []) if l.get("id") == f"line:IDFM:{ligne}"), None)
    if ligne_info:
        ids = {i for o in (ligne_info.get("impactedObjects") or []) for i in (o.get("disruptionIds") or [])}
        print(f"\n=== Info trafic de la ligne {ligne} : {len(ids)} perturbations")
        for p in perturbations_info_trafic or []:
            if p.get("id") in ids:
                print(f"- maj {p.get('lastUpdate')} · {p.get('severity')} · {p.get('cause')} · {p.get('title')}")

    # Messages SIRI (General Message) : la ligne, puis tout le réseau.
    for nom, params in ((f"general-message-{ligne}.json", {"LineRef": f"STIF:Line::{ligne}:"}), ("general-message.json", None)):
        statut, corps, entetes = get("general-message", params)
        donnees = garder(dossier, nom, statut, corps, entetes)
        if isinstance(donnees, dict):
            livraisons = (((donnees.get("Siri") or {}).get("ServiceDelivery") or {}).get("GeneralMessageDelivery") or [])
            messages = [m for l in livraisons for m in (l.get("InfoMessage") or [])]
            print(f"messages : {len(messages)}")
            for m in messages[:2]:
                print("message :", apercu(m, 900))
            if params:
                for m in messages[:15]:
                    textes = [t.get("MessageText", {}).get("value", "") for c in [m.get("Content") or {}] for t in (c.get("Message") or [])]
                    canal = (m.get("InfoChannelRef") or {}).get("value")
                    print(f"- {m.get('RecordedAtTime')} · {canal} · {' / '.join(textes)[:220]}")

    # Navitia : les perturbations de la ligne, avec leurs objets touchés.
    statut, corps, entetes = get(f"v2/navitia/lines/line:IDFM:{ligne}/line_reports", {"count": 10})
    donnees = garder(dossier, f"line-reports-{ligne}.json", statut, corps, entetes)
    if isinstance(donnees, dict):
        print("clés :", list(donnees.keys()), "; perturbations :", len(donnees.get("disruptions") or []))
        for d in (donnees.get("disruptions") or [])[:2]:
            print("perturbation navitia :", apercu(d, 900))
        for d in (donnees.get("disruptions") or [])[:10]:
            textes = [m.get("text", "")[:160] for m in (d.get("messages") or [])[:1]]
            print(f"- {d.get('updated_at')} · {d.get('status')} · {(d.get('severity') or {}).get('effect')} · {' / '.join(textes)}")


if __name__ == "__main__":
    main()
