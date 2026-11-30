#!/usr/bin/env python3
"""Sonde accessibilité et perturbations : ce que PRIM permet vraiment, avant de le promettre dans l'app.

  PRIM_API_KEY=… sonde_acces.py DOSSIER

- itinéraires « sans escaliers » (wheelchair=true) : acceptés, et différents des itinéraires ordinaires ?
- sorties des gares (access_points) : présentes dans les itinéraires, à quelle profondeur (depth) ?
- plan B : un itinéraire qui évite une ligne (forbidden_uris[]) est-il accepté ?
- zones d'arrêt : identifiant Navitia d'une gare et ses codes, sorties de ses quais.

L'état des ascenseurs n'est pas sondé : ce jeu de données d'IDFM est réservé, l'accès se demande sur PRIM.

Six requêtes au Calculateur (Navitia). La clé n'est jamais écrite dans les fichiers.
"""

import json
import os
import sys
import urllib.error
import urllib.parse
import urllib.request

BASE = "https://prim.iledefrance-mobilites.fr/marketplace"
CHATELET = "2.3470;48.8580"
GARE_DE_LYON = "2.3730;48.8443"
LA_DEFENSE = "2.2380;48.8920"


def fetch(url, headers):
    request = urllib.request.Request(url, headers={"Accept": "application/json", **headers})
    try:
        with urllib.request.urlopen(request, timeout=40) as response:
            raw = response.read()
            try:
                return response.status, json.loads(raw or b"{}")
            except json.JSONDecodeError:
                return response.status, {"texte": raw[:500].decode("utf-8", "replace")}
    except urllib.error.HTTPError as error:
        return error.code, {"erreur": error.read().decode("utf-8", "replace")[:500]}
    except Exception as error:  # réseau
        return 0, {"erreur": str(error)}


def navitia(path, params, key):
    return fetch(f"{BASE}/v2/navitia/{path}?{urllib.parse.urlencode(params, doseq=True)}", {"apikey": key})


def save(folder, name, status, body):
    with open(os.path.join(folder, f"{name}.json"), "w", encoding="utf-8") as out:
        json.dump({"status": status, "body": body}, out, ensure_ascii=False, indent=1)


def summary(body):
    """Les lignes de chaque itinéraire, et les sorties vues dans ses sections."""
    found = []
    for journey in body.get("journeys", []) if isinstance(body, dict) else []:
        lines = []
        exits = 0
        for section in journey.get("sections", []):
            info = section.get("display_informations") or {}
            if info.get("code"):
                lines.append(f"{info.get('commercial_mode', '')} {info['code']}")
            for end in ("from", "to"):
                point = (section.get(end) or {}).get("stop_point") or {}
                exits += len(point.get("access_points") or [])
            for via in section.get("vias") or []:
                exits += 1 if via.get("access_point") else 0
        found.append({"durée_min": round(journey.get("duration", 0) / 60), "lignes": lines, "sorties_vues": exits})
    return found


def main():
    key = os.environ.get("PRIM_API_KEY")
    if not key:
        print("PRIM_API_KEY manquante")
        return 1
    folder = sys.argv[1] if len(sys.argv) > 1 else "sonde-acces"
    os.makedirs(folder, exist_ok=True)
    report = {}

    base = {"from": CHATELET, "to": LA_DEFENSE, "count": 3, "data_freshness": "realtime"}
    for name, extra in [
        ("journeys_defaut", {}),
        ("journeys_depth3", {"depth": 3}),
        ("journeys_sans_escaliers", {"wheelchair": "true"}),
        ("journeys_sans_rer_a", {"forbidden_uris[]": ["line:IDFM:C01742"]}),
    ]:
        status, body = navitia("journeys", {**base, **extra}, key)
        save(folder, name, status, body)
        report[name] = {"status": status, "itinéraires": summary(body), "erreur": body.get("error") if isinstance(body, dict) else None}

    # La gare de Lyon : sorties du quai (profondeur 3) et codes de la zone d'arrêt.
    status, body = navitia("stop_areas/stop_area:IDFM:73626", {"depth": 3}, key)
    save(folder, "stop_area_gare_de_lyon", status, body)
    area = (body.get("stop_areas") or [{}])[0] if isinstance(body, dict) else {}
    report["stop_area"] = {"status": status, "id": area.get("id"), "nom": area.get("name"), "codes": area.get("codes")}

    status, body = navitia("coord/2.3730;48.8443/stop_points", {"depth": 3, "count": 3}, key)
    save(folder, "stop_points_gare_de_lyon", status, body)
    points = body.get("stop_points", []) if isinstance(body, dict) else []
    report["stop_points"] = [{"id": p.get("id"), "sorties": len(p.get("access_points") or []), "codes": p.get("codes")} for p in points]

    with open(os.path.join(folder, "rapport.json"), "w", encoding="utf-8") as out:
        json.dump(report, out, ensure_ascii=False, indent=1)
    print(json.dumps(report, ensure_ascii=False, indent=1))
    return 0


if __name__ == "__main__":
    sys.exit(main())
