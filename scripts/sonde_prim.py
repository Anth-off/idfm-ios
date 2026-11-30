#!/usr/bin/env python3
"""Sonde PRIM : compare, pour de vraies gares, les passages du Calculateur (Navitia) et de
« Prochains passages » (SIRI stop-monitoring), et enregistre les réponses brutes.

  PRIM_API_KEY=… sonde_prim.py DOSSIER [gare …]

Sert à vérifier les identifiants (quais, lignes), les heures théoriques et en temps réel, les
directions et les numéros de train avant de passer le temps réel de l'app sur « Prochains passages ».
Une quarantaine de requêtes en tout. La clé n'est jamais écrite dans les fichiers.
"""

import json
import os
import re
import sys
import urllib.error
import urllib.parse
import urllib.request

BASE = "https://prim.iledefrance-mobilites.fr/marketplace"
STATIONS = ["Châtelet", "Nation", "Gare du Nord", "Gare Saint-Lazare", "Porte de Vincennes", "La Défense", "Juvisy",
            "Massy - Palaiseau", "Gare de Lyon"]
MAX_QUAYS = 8
# RER et trains : leurs quais (« monomodalStopPlace ») ne figurent pas toujours parmi les 40 premiers départs.
RAIL_MODES = ["physical_mode:RapidTransit", "physical_mode:LocalTrain"]


def get(path, params, key):
    url = f"{BASE}/{path}?{urllib.parse.urlencode(params, doseq=True)}"
    request = urllib.request.Request(url, headers={"apikey": key, "Accept": "application/json"})
    try:
        with urllib.request.urlopen(request, timeout=30) as response:
            return response.status, json.loads(response.read() or b"{}")
    except urllib.error.HTTPError as error:
        body = error.read().decode("utf-8", "replace")[:500]
        return error.code, {"erreur": body}


def number(identifier):
    match = re.search(r":(\d+)$", identifier or "")
    return match.group(1) if match else None


def siri_refs(stop_point):
    """Les références « Prochains passages » à essayer pour un quai du Calculateur."""
    n = number(stop_point)
    if not n:
        return []
    if "monomodalStopPlace" in stop_point:
        return [f"STIF:StopArea:SP:{n}:", f"STIF:StopPoint:Q:{n}:"]
    return [f"STIF:StopPoint:Q:{n}:"]


def main(argv):
    key = os.environ.get("PRIM_API_KEY", "").strip()
    if not key or len(argv) < 2:
        print(__doc__)
        return 2
    folder = argv[1]
    os.makedirs(folder, exist_ok=True)
    stations = argv[2:] or STATIONS
    summary = []
    for name in stations:
        status, places = get("v2/navitia/places", {"q": name, "type[]": "stop_area", "count": 1}, key)
        area = next((p["stop_area"] for p in places.get("places", []) if p.get("embedded_type") == "stop_area"), None)
        if not area:
            summary.append(f"{name} : zone introuvable ({status})")
            continue
        slug = re.sub(r"[^a-z0-9]+", "-", name.lower()).strip("-")
        status, departures = get(f"v2/navitia/stop_areas/{area['id']}/departures",
                                 {"count": 40, "data_freshness": "realtime", "depth": 2}, key)
        rail = {}
        for mode in RAIL_MODES:
            code, answer = get(f"v2/navitia/stop_areas/{area['id']}/{mode}/departures",
                               {"count": 30, "data_freshness": "realtime", "depth": 2}, key)
            if code == 200:
                rail[mode] = answer
        quays = {}
        for source in [*rail.values(), departures]:
            for departure in source.get("departures", []):
                stop_point = (departure.get("stop_point") or {}).get("id")
                line = ((departure.get("route") or {}).get("line") or {}).get("id")
                if stop_point and line and len(quays) < MAX_QUAYS:
                    quays.setdefault(stop_point, line)
        result = {"zone": area, "navitia_departs_zone": departures, "navitia_departs_rail": rail,
                  "siri_quais": {}, "siri_zone": {}}
        for stop_point in quays:
            for ref in siri_refs(stop_point):
                status, siri = get("stop-monitoring", {"MonitoringRef": ref}, key)
                result["siri_quais"][f"{stop_point}|{ref}"] = {"statut": status, "ref": ref, "reponse": siri}
        area_ref = f"STIF:StopArea:SP:{number(area['id'])}:"
        status, siri = get("stop-monitoring", {"MonitoringRef": area_ref}, key)
        result["siri_zone"] = {"statut": status, "ref": area_ref, "reponse": siri}
        with open(os.path.join(folder, f"{slug}.json"), "w", encoding="utf-8") as handle:
            json.dump(result, handle, ensure_ascii=False, indent=1)
        visits = sum(len(d.get("MonitoredStopVisit") or [])
                     for q in result["siri_quais"].values()
                     for d in ((q["reponse"].get("Siri") or {}).get("ServiceDelivery") or {}).get("StopMonitoringDelivery") or [])
        summary.append(f"{name} : {area['id']}, {len(departures.get('departures', []))} départs Navitia, "
                       f"{len(quays)} quais, {visits} passages SIRI, zone SIRI {result['siri_zone']['statut']}")
    with open(os.path.join(folder, "resume.txt"), "w", encoding="utf-8") as handle:
        handle.write("\n".join(summary) + "\n")
    print("\n".join(summary))
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv))
