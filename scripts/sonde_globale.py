#!/usr/bin/env python3
"""Sonde de la « requête globale » de PRIM (SIRI Estimated Timetable) : tout le réseau en une réponse.

  PRIM_API_KEY=… sonde_globale.py DOSSIER

Mesure la taille (compressée et décompressée), le temps de réponse et les en-têtes de quota, compte les
courses par ligne, relève le format des arrêts et des heures, et garde la réponse brute compressée pour
l'analyse. Essaie aussi le filtre par ligne (`LineRef`). Deux ou trois requêtes en tout ; la clé n'est
jamais écrite dans les fichiers.
"""

import collections
import gzip
import json
import os
import sys
import time
import urllib.error
import urllib.request

BASE = "https://prim.iledefrance-mobilites.fr/marketplace"
HEADERS_KEPT = ("content-type", "content-encoding", "content-length", "retry-after", "date", "cache-control")


def fetch(path, key):
    request = urllib.request.Request(f"{BASE}/{path}", headers={
        "apikey": key, "Accept": "application/json", "Accept-Encoding": "gzip"})
    started = time.time()
    try:
        with urllib.request.urlopen(request, timeout=180) as response:
            raw = response.read()
            status, headers = response.status, dict(response.headers)
    except urllib.error.HTTPError as error:
        raw, status, headers = error.read(), error.code, dict(error.headers)
    elapsed = time.time() - started
    body = gzip.decompress(raw) if headers.get("Content-Encoding", "").lower() == "gzip" else raw
    kept = {k: v for k, v in headers.items()
            if k.lower() in HEADERS_KEPT or "limit" in k.lower() or "quota" in k.lower() or "remaining" in k.lower()}
    return status, kept, raw, body, elapsed


def text(value):
    if isinstance(value, list):
        return ",".join(v.get("value", "") for v in value if isinstance(v, dict))
    if isinstance(value, dict):
        return value.get("value", "")
    return value or ""


def journeys(data):
    delivery = ((data.get("Siri") or {}).get("ServiceDelivery") or {})
    for frame_holder in delivery.get("EstimatedTimetableDelivery") or []:
        for frame in frame_holder.get("EstimatedJourneyVersionFrame") or []:
            for journey in frame.get("EstimatedVehicleJourney") or []:
                yield journey


def main(argv):
    key = os.environ.get("PRIM_API_KEY", "").strip()
    if not key or len(argv) != 2:
        print(__doc__)
        return 2
    folder = argv[1]
    os.makedirs(folder, exist_ok=True)
    summary = {}

    status, headers, raw, body, elapsed = fetch("estimated-timetable", key)
    summary["globale"] = {"statut": status, "en_tetes": headers, "octets_compresses": len(raw),
                          "octets": len(body), "secondes": round(elapsed, 1)}
    if status == 200:
        with open(os.path.join(folder, "globale.json.gz"), "wb") as handle:
            handle.write(gzip.compress(body))
        data = json.loads(body)
        per_line = collections.Counter()
        calls_fields = collections.Counter()
        refs = collections.Counter()
        samples = {}
        recorded = 0
        total_calls = 0
        for journey in journeys(data):
            line = text(journey.get("LineRef"))
            per_line[line] += 1
            if journey.get("RecordedCalls"):
                recorded += 1
            calls = (journey.get("EstimatedCalls") or {}).get("EstimatedCall") or []
            total_calls += len(calls)
            for call in calls[:3]:
                for field in call:
                    calls_fields[field] += 1
                ref = text(call.get("StopPointRef"))
                refs[":".join(ref.split(":")[:3])] += 1
            if line not in samples:
                samples[line] = journey
        summary["courses"] = sum(per_line.values())
        summary["arrets_estimes"] = total_calls
        summary["courses_avec_arrets_passes"] = recorded
        summary["lignes"] = len(per_line)
        summary["courses_par_ligne"] = dict(per_line.most_common())
        summary["champs_des_arrets"] = dict(calls_fields.most_common())
        summary["format_des_arrets"] = dict(refs.most_common())
        summary["horodatage"] = ((data.get("Siri") or {}).get("ServiceDelivery") or {}).get("ResponseTimestamp")
        with open(os.path.join(folder, "exemples.json"), "w", encoding="utf-8") as handle:
            json.dump(samples, handle, ensure_ascii=False, indent=1)

    # Filtre par ligne (RER A) : PRIM le prend-il en charge ?
    status, headers, raw, body, elapsed = fetch("estimated-timetable?LineRef=STIF:Line::C01742:", key)
    summary["filtre_ligne"] = {"statut": status, "en_tetes": headers, "octets": len(body), "secondes": round(elapsed, 1),
                               "courses": sum(1 for _ in journeys(json.loads(body))) if status == 200 else None}

    with open(os.path.join(folder, "resume.json"), "w", encoding="utf-8") as handle:
        json.dump(summary, handle, ensure_ascii=False, indent=1)
    short = {k: v for k, v in summary.items() if k not in ("courses_par_ligne",)}
    print(json.dumps(short, ensure_ascii=False, indent=1)[:4000])
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv))
