#!/usr/bin/env python3
"""Lire et analyser les enregistrements de trajets de la version de test (voir Ligne/Guidance/RideRecording.swift).

Un enregistrement est un dossier de tranches (0000.z, 0001.z… compressées en DEFLATE brut, ou 0000.txt pas encore
compressée). Chaque ligne commence par son type et le temps t (secondes depuis le début) :
  h {json}  en-tête           m  capteurs à 50 Hz    o  gravité et attitude   p  baromètre
  g  position (iOS)           c  cap                 s  podomètre             a  activité (iOS)
  l {json}  repère du voyageur (vérité terrain)      e {json}  ce que croit l'app
  j  journal du guidage       u  état de l'app       b  batterie

Usage :
  python3 scripts/enregistrements.py lire DOSSIER [RAPPORT.md]
      Résumé et mesure des erreurs de l'app (retard à détecter l'arrêt à quai et le départ, erreur de position à
      quai, prochain arrêt affiché) pour chaque enregistrement trouvé sous DOSSIER.
  python3 scripts/enregistrements.py extrait DOSSIER_ENREGISTREMENT SORTIE.txt
      Extrait anonyme, pour les tests du dépôt public : seulement la partie du trajet sur la ligne (de la montée à la
      descente), le temps repart de zéro, sans date ni heure, sans journal ni note.

Récupérer les enregistrements du serveur (le dépôt est public : ils ne sortent que chiffrés) :
  openssl genpkey -algorithm RSA -pkeyopt rsa_keygen_bits:4096 -out cle-privee.pem   # gardée hors du dépôt
  openssl pkey -in cle-privee.pem -pubout | base64 -w0                              # → entrée « cle » de la CI
  CI (lancement manuel) avec « enregistrements » coché et cette clé : artefact « enregistrements-chiffres », 3 jours.
  openssl pkeyutl -decrypt -inkey cle-privee.pem -pkeyopt rsa_padding_mode:oaep -pkeyopt rsa_oaep_md:sha256 -in
      secret.bin.enc -out secret.bin   (une seule commande)
  openssl enc -d -aes-256-cbc -pbkdf2 -iter 200000 -in enregistrements.tgz.enc -pass file:secret.bin | tar -xz
  → enregistrements/<compte>/<enregistrement>/0000.z…, avec RAPPORT.md (cette analyse) et analyse.log.
"""

import json
import math
import re
import statistics
import sys
import zlib
from pathlib import Path

PART = re.compile(r"^(\d{4})\.(z|txt)$")


# MARK: - Lecture


def find_recordings(root):
    """Les dossiers d'enregistrement sous `root` (lui-même compris) : ceux qui contiennent des tranches."""
    root = Path(root)
    found = []
    for folder in [root, *sorted(p for p in root.rglob("*") if p.is_dir())]:
        if any(PART.match(child.name) for child in folder.iterdir() if child.is_file()):
            found.append(folder)
    return found


def read_text(folder):
    """Le texte d'un enregistrement, tranches mises bout à bout dans l'ordre."""
    parts = {}
    for child in Path(folder).iterdir():
        match = PART.match(child.name)
        if not match or not child.is_file():
            continue
        number, kind = int(match.group(1)), match.group(2)
        data = child.read_bytes()
        if kind == "z":
            try:
                data = zlib.decompress(data, -15)
            except zlib.error:
                # Ancienne tranche avec un en-tête zlib : on essaie aussi.
                data = zlib.decompress(data)
        # Une tranche compressée prime sur son texte (compression interrompue).
        if number not in parts or kind == "z":
            parts[number] = data.decode("utf-8", errors="replace")
    return "".join(parts[number] for number in sorted(parts))


def _floats(fields):
    values = []
    for field in fields:
        try:
            values.append(float(field))
        except ValueError:
            values.append(None)
    return values


def parse(text):
    """Les lignes d'un enregistrement, rangées par type."""
    recording = {"header": {}, "m": [], "o": [], "p": [], "g": [], "c": [], "s": [], "a": [], "l": [], "e": [],
                 "j": [], "u": [], "b": [], "bad": 0}
    for line in text.splitlines():
        if not line.strip():
            continue
        kind, _, rest = line.partition(" ")
        if kind == "h":
            try:
                recording["header"] = json.loads(rest)
            except json.JSONDecodeError:
                recording["bad"] += 1
            continue
        time_text, _, payload = rest.partition(" ")
        try:
            t = float(time_text)
        except ValueError:
            recording["bad"] += 1
            continue
        if kind in ("l", "e"):
            try:
                recording[kind].append((t, json.loads(payload)))
            except json.JSONDecodeError:
                recording["bad"] += 1
        elif kind in ("j", "u"):
            recording[kind].append((t, payload))
        elif kind == "a":
            fields = payload.split()
            recording["a"].append((t, fields[0] if fields else "-", int(fields[1]) if len(fields) > 1 and fields[1].isdigit() else -1))
        elif kind == "b":
            recording["b"].append((t, payload.split()))
        elif kind in recording:
            recording[kind].append((t, _floats(payload.split())))
        else:
            recording["bad"] += 1
    return recording


# MARK: - Outils


def distance(a, b):
    """Distance en mètres entre deux points (lat, lon)."""
    lat1, lon1, lat2, lon2 = map(math.radians, (a[0], a[1], b[0], b[1]))
    h = math.sin((lat2 - lat1) / 2) ** 2 + math.cos(lat1) * math.cos(lat2) * math.sin((lon2 - lon1) / 2) ** 2
    return 2 * 6371000 * math.asin(math.sqrt(h))


def duration(recording):
    times = [items[-1][0] for key, items in recording.items() if key not in ("header", "bad") and items]
    return max(times) if times else 0.0


def gaps(samples, threshold):
    """Les trous de plus de `threshold` secondes entre deux mesures : (début, durée)."""
    found = []
    for (t1, _), (t2, _) in zip(samples, samples[1:]):
        if t2 - t1 > threshold:
            found.append((t1, t2 - t1))
    return found


def stops_by_id(header):
    stops = {}
    for leg in header.get("trajet", []):
        for stop in leg.get("arrets", []):
            stops.setdefault(stop.get("id"), stop)
    return stops


def next_stop_id(header, station_id):
    """La gare après `station_id` dans la section qui la contient."""
    for leg in header.get("trajet", []):
        ids = [stop.get("id") for stop in leg.get("arrets", [])]
        if station_id in ids:
            index = ids.index(station_id)
            return ids[index + 1] if index + 1 < len(ids) else None
    return None


def truth_timeline(recording):
    """La vérité terrain après chaque repère : (t, état, dernière gare)."""
    timeline = []
    for t, label in recording["l"]:
        station = label.get("gareVerite") or (label.get("gare") or {}).get("id")
        if station is None and timeline:
            station = timeline[-1][2]
        timeline.append((t, label.get("verite"), station))
    return timeline


def truth_at(timeline, t):
    current = None
    for entry in timeline:
        if entry[0] <= t:
            current = entry
        else:
            break
    return current


def fmt(value, digits=0, unit=""):
    if value is None:
        return "–"
    return f"{value:.{digits}f}{unit}"


# MARK: - Mesures


def summarize(recording):
    header = recording["header"]
    total = duration(recording)
    motion = recording["m"]
    rate = (len(motion) / (motion[-1][0] - motion[0][0])) if len(motion) > 1 and motion[-1][0] > motion[0][0] else 0
    magnetometer = sum(1 for _, values in motion if len(values) >= 9)
    fixes = recording["g"]
    precise = [values for _, values in fixes if values[2] is not None and 0 <= values[2] <= 50]
    with_speed = [values for _, values in fixes if values[3] is not None and values[3] >= 0]
    return {
        "duree": total,
        "mesures": len(motion),
        "frequence": rate,
        "magnetometre": magnetometer,
        "trous": gaps(motion, 1.0),
        "positions": len(fixes),
        "precises": len(precise),
        "avecVitesse": len(with_speed),
        "pressions": len(recording["p"]),
        "pas": len(recording["s"]),
        "activites": len(recording["a"]),
        "reperes": len(recording["l"]),
        "etats": len(recording["e"]),
        "journal": len(recording["j"]),
        "lignesIllisibles": recording["bad"],
        "batterie": [(t, fields) for t, fields in recording["b"]],
        "app": [(t, text) for t, text in recording["u"]],
        "ligne": ", ".join(
            leg.get("ligne", {}).get("nom", "") + " dir. " + leg.get("ligne", {}).get("direction", "")
            for leg in header.get("trajet", []) if leg.get("ligne")
        ),
    }


def change_delay(states, t, predicate, before=60.0, after=120.0):
    """Écart (secondes) entre un repère à `t` et le moment où l'état de l'app devient vrai pour `predicate` (le
    changement le plus proche du repère) : négatif si l'app l'a vu avant le voyageur, None si elle n'a pas changé autour
    du repère (`before` secondes avant, `after` après)."""
    previous = None
    changes = []
    for ts, state in states:
        now = bool(predicate(state))
        if t - before <= ts <= t + after and now and previous is False:
            changes.append(ts - t)
        if ts > t + after:
            break
        previous = now
    return min(changes, key=abs) if changes else None


def evaluate(recording):
    """Les erreurs de l'app face aux repères du voyageur."""
    header = recording["header"]
    states = recording["e"]
    stops = stops_by_id(header)
    labels = recording["l"]
    result = {"quais": [], "departs": [], "passes": [], "erreurs": [], "positionAQuai": [],
              "prochain": {"bon": 0, "faux": 0}, "fauxQuais": 0}

    for t, label in labels:
        kind = label.get("k")
        station = (label.get("gare") or {}).get("id")
        name = (label.get("gare") or {}).get("nom", station)
        if kind == "quai" and station:
            # L'app passe « à quai à cette gare » : avec quel retard (ou quelle avance) sur le voyageur ?
            delay = change_delay(states, t, lambda state, key=f"docked-{station}": state.get("quai") == key)
            result["quais"].append({"t": t, "gare": name, "retard": delay})
        elif kind in ("depart", "repart-voie"):
            # Les capteurs passent « en marche », l'affichage quitte le quai.
            sensors = change_delay(states, t, lambda state: state.get("capteurs") == "moving", before=30, after=30)
            shown = change_delay(states, t, lambda state: not str(state.get("quai", "")).startswith("docked"),
                                 before=30, after=30)
            result["departs"].append({"t": t, "type": kind, "gare": name, "capteurs": sensors, "affichage": shown})
        elif kind == "passe" and station:
            # Le bus passe l'arrêt sans s'arrêter : l'app l'a-t-elle cru à l'arrêt (30 s autour du repère) ?
            key = f"docked-{station}"
            seen = any(abs(ts - t) <= 30 and state.get("quai") == key for ts, state in states)
            result["passes"].append({"t": t, "gare": name, "vuALArret": seen})
        elif kind == "erreur":
            result["erreurs"].append({"t": t, "raison": label.get("raison"), "app": label.get("app", {})})

    timeline = truth_timeline(recording)
    for ts, state in states:
        truth = truth_at(timeline, ts)
        if not truth:
            continue
        since = ts - truth[0]
        if truth[1] == "a-quai" and since >= 5 and truth[2] in stops and state.get("pos"):
            stop = stops[truth[2]]
            if stop.get("lat") is not None:
                result["positionAQuai"].append(distance(state["pos"], (stop["lat"], stop["lon"])))
        if truth[1] == "en-marche" and since >= 5:
            if str(state.get("quai", "")).startswith("docked"):
                result["fauxQuais"] += 1
            expected = next_stop_id(header, truth[2])
            if expected and state.get("prochain"):
                result["prochain"]["bon" if state["prochain"] == expected else "faux"] += 1
    return result


# MARK: - Rapport


def report(folder, recording):
    header = recording["header"]
    summary = summarize(recording)
    scores = evaluate(recording)
    setup = header.get("setup", {})
    lines = [
        f"## {summary['ligne'] or 'Trajet'}",
        "",
        f"- Enregistrement `{header.get('id', Path(folder).name)}`, début {header.get('debut', '?')}, "
        f"{fmt(summary['duree'] / 60, 1)} min, appareil {header.get('appareil', '?')} (iOS {header.get('ios', '?')}), "
        f"app {header.get('app', '?')}",
        f"- Voyageur : voiture {setup.get('voiture', '?')}, place {setup.get('place', '?')}, téléphone "
        f"{setup.get('telephone', '?')}, {setup.get('posture', '?')}" + (f" — « {setup['note']} »" if setup.get("note") else ""),
        f"- Capteurs : {summary['mesures']} mesures ({fmt(summary['frequence'], 1)} Hz), magnétomètre sur "
        f"{summary['magnetometre']}, {len(summary['trous'])} trou(s) de plus d'une seconde"
        + (f" (le plus long : {fmt(max(d for _, d in summary['trous']), 1)} s)" if summary["trous"] else ""),
        f"- Positions iOS : {summary['positions']} (dont {summary['precises']} à ± 50 m et {summary['avecVitesse']} avec "
        f"une vitesse) ; baromètre {summary['pressions']} ; pas {summary['pas']} ; activité {summary['activites']}",
        f"- {summary['reperes']} repères, {summary['etats']} états de l'app, {summary['journal']} lignes de journal"
        + (f", {summary['lignesIllisibles']} lignes illisibles" if summary["lignesIllisibles"] else ""),
        "",
    ]
    if scores["quais"]:
        delays = [item["retard"] for item in scores["quais"] if item["retard"] is not None]
        lines.append("### Arrêts à quai ou à l'arrêt (repère du voyageur → l'app dit « à quai »)")
        lines.append("")
        lines.append("| t | Gare | Écart de l'app |")
        lines.append("|---|---|---|")
        for item in scores["quais"]:
            lines.append(f"| {fmt(item['t'])} s | {item['gare']} | "
                         + ("jamais détecté" if item["retard"] is None else f"{item['retard']:+.0f} s") + " |")
        if delays:
            lines.append("")
            lines.append(f"Médiane {statistics.median(delays):+.0f} s, pire {max(delays, key=abs):+.0f} s, "
                         f"{len(scores['quais']) - len(delays)} jamais détecté(s).")
        lines.append("")
    if scores["departs"]:
        lines.append("### Départs (repère → capteurs « en marche » / affichage qui quitte le quai)")
        lines.append("")
        lines.append("| t | Repère | Gare | Capteurs | Affichage |")
        lines.append("|---|---|---|---|---|")
        for item in scores["departs"]:
            lines.append(f"| {fmt(item['t'])} s | {item['type']} | {item['gare'] or '–'} | "
                         f"{'–' if item['capteurs'] is None else format(item['capteurs'], '+.0f') + ' s'} | "
                         f"{'–' if item['affichage'] is None else format(item['affichage'], '+.0f') + ' s'} |")
        lines.append("")
    if scores["passes"]:
        wrong = sum(1 for item in scores["passes"] if item["vuALArret"])
        lines.append("### Arrêts passés sans s'arrêter (bus)")
        lines.append("")
        for item in scores["passes"]:
            lines.append(f"- {fmt(item['t'])} s · {item['gare']} : "
                         + ("l'app l'a cru à l'arrêt" if item["vuALArret"] else "bien vu"))
        lines.append("")
        lines.append(f"{wrong} sur {len(scores['passes'])} cru(s) à l'arrêt à tort.")
        lines.append("")
    positions = scores["positionAQuai"]
    good, bad = scores["prochain"]["bon"], scores["prochain"]["faux"]
    lines.append("### Position et prochain arrêt")
    lines.append("")
    if positions:
        lines.append(f"- Position affichée pendant les arrêts à quai : écart médian {statistics.median(positions):.0f} m, "
                     f"90 % sous {sorted(positions)[int(len(positions) * 0.9) - 1 if len(positions) >= 10 else -1]:.0f} m "
                     f"({len(positions)} états)")
    else:
        lines.append("- Position à quai : rien à comparer")
    lines.append(f"- Prochain arrêt affiché en marche : {good} juste(s), {bad} faux"
                 + (f" ({100 * good / (good + bad):.0f} % juste)" if good + bad else ""))
    lines.append(f"- « À quai » (ou à l'arrêt) affiché alors que le véhicule roulait : {scores['fauxQuais']} état(s)")
    if scores["erreurs"]:
        lines.append("")
        lines.append("### « L'app se trompe »")
        lines.append("")
        for item in scores["erreurs"]:
            app = item["app"]
            lines.append(f"- {fmt(item['t'])} s : {item['raison']} — l'app : {app.get('phase', '?')}, "
                         f"{app.get('quai', '?')}, prochain {app.get('prochainNom', '?')}, capteurs {app.get('capteurs', '?')}")
    lines.append("")
    lines.append("### Repères")
    lines.append("")
    for t, label in recording["l"]:
        station = (label.get("gare") or {}).get("nom")
        lines.append(f"- {fmt(t)} s · {label.get('k')}" + (f" · {station}" if station else "")
                     + (f" · {label.get('raison')}" if label.get("raison") else ""))
    lines.append("")
    return "\n".join(lines)


# MARK: - Extrait anonyme


def extract(recording, margin=30.0):
    """Seulement la partie sur la ligne (de la première montée ou du premier départ à la dernière arrivée ou descente),
    temps remis à zéro, sans date ni heure, sans journal, batterie ni note : de quoi écrire des tests dans le dépôt
    public."""
    labels = recording["l"]
    starts = [t for t, label in labels if label.get("k") in ("montee", "depart")]
    ends = [t for t, label in labels if label.get("k") in ("quai", "descente")]
    if not starts or not ends:
        raise ValueError("pas de montée ni d'arrivée dans cet enregistrement : rien à extraire")
    begin, end = max(0.0, min(starts) - margin), max(ends) + margin
    header = recording["header"]
    setup = {key: value for key, value in header.get("setup", {}).items() if key != "note"}
    legs = []
    for leg in header.get("trajet", []):
        item = {key: value for key, value in leg.items() if key not in ("depart", "arrivee", "course")}
        item["arrets"] = [{key: value for key, value in stop.items() if key not in ("arrivee", "depart")}
                          for stop in leg.get("arrets", [])]
        legs.append(item)
    clean_header = {"v": header.get("v", 1), "appareil": header.get("appareil"), "setup": setup, "trajet": legs,
                    "capteurs": header.get("capteurs", {}), "extrait": True}
    out = ["h " + json.dumps(clean_header, ensure_ascii=False, sort_keys=True, separators=(",", ":"))]

    def keep(t):
        return begin <= t <= end

    rows = []
    for kind in ("m", "o", "p", "g", "c", "s"):
        for t, values in recording[kind]:
            if keep(t):
                rows.append((t, kind, " ".join("-" if v is None else repr(v) for v in values)))
    for t, activity, confidence in recording["a"]:
        if keep(t):
            rows.append((t, "a", f"{activity} {confidence}"))
    for t, text in recording["u"]:
        if keep(t):
            rows.append((t, "u", text))
    for kind in ("l", "e"):
        for t, payload in recording[kind]:
            if keep(t):
                payload = dict(payload)
                if isinstance(payload.get("setup"), dict):
                    payload["setup"] = {key: value for key, value in payload["setup"].items() if key != "note"}
                rows.append((t, kind, json.dumps(payload, ensure_ascii=False, sort_keys=True, separators=(",", ":"))))
    rows.sort(key=lambda row: row[0])
    out += [f"{kind} {t - begin:.3f} {payload}" for t, kind, payload in rows]
    return "\n".join(out) + "\n"


def main(argv):
    if len(argv) < 3 or argv[1] not in ("lire", "extrait"):
        print(__doc__)
        return 2
    if argv[1] == "lire":
        recordings = find_recordings(argv[2])
        if not recordings:
            print("Aucun enregistrement trouvé.")
            return 1
        text = "# Enregistrements de trajets\n\n" + "\n".join(report(folder, parse(read_text(folder))) for folder in recordings)
        if len(argv) > 3:
            Path(argv[3]).write_text(text, encoding="utf-8")
            print(f"{len(recordings)} enregistrement(s) : rapport dans {argv[3]}")
        else:
            print(text)
        return 0
    if len(argv) < 4:
        print(__doc__)
        return 2
    Path(argv[3]).write_text(extract(parse(read_text(argv[2]))), encoding="utf-8")
    print(f"Extrait anonyme écrit dans {argv[3]}")
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv))
