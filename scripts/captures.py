#!/usr/bin/env python3
"""Captures d'écran de l'App Store, pour le workflow TestFlight.

  captures.py simulateur < runtimes.json
      Lit `xcrun simctl list runtimes available -j` et écrit « RUNTIME TYPE » : le dernier iOS
      et son plus grand iPhone (Pro Max, 6,9 pouces ; sinon Plus, 6,7 pouces).

  captures.py compact < runtimes.json
      Sélectionne un petit iPhone pour contrôler la lisibilité et les débordements.

  captures.py ranger EXPORT DOSSIER
      Range les captures exportées d'un résultat de test (`xcresulttool export attachments`) sous
      leur nom : le test les appelle « 1-accueil », « 2-itineraires »… ; xcresulttool les exporte
      sous un nom technique, avec un manifest.json qui donne le nom lisible.

  captures.py carte EXPORT DOSSIER
      Copie les photos de la carte en relief (« carte-chatelet-jour »…) sous leur nom lisible (workflow CI).
"""

import json
import os
import re
import shutil
import sys

PNG = b"\x89PNG\r\n\x1a\n"
JPEG = b"\xff\xd8\xff"


def version_key(text):
    return [int(part) if part.isdigit() else 0 for part in re.split(r"[.-]", text or "0")]


def simulator(listing, compact=False):
    """L'iOS le plus récent avec un iPhone compatible pour la fiche ou pour le contrôle visuel."""
    runtimes = [r for r in listing.get("runtimes", [])
                if r.get("isAvailable", True) and (r.get("platform") == "iOS" or r.get("name", "").startswith("iOS "))]
    for runtime in sorted(runtimes, key=lambda r: version_key(r.get("version")), reverse=True):
        if compact:
            for model in ("iPhone SE", "iPhone 13 mini", "iPhone 12 mini", "iPhone 16e", "iPhone 17e", "iPhone 16"):
                for device in runtime.get("supportedDeviceTypes", []):
                    if device.get("name", "").split(" (")[0] == model:
                        return runtime["identifier"], device["identifier"]
            continue
        for size in ("Pro Max", "Plus"):
            candidates = []
            for device in runtime.get("supportedDeviceTypes", []):
                match = re.fullmatch(rf"iPhone (\d+) {size}", device.get("name", ""))
                if match:
                    candidates.append((int(match.group(1)), device["identifier"]))
            if candidates:
                return runtime["identifier"], max(candidates)[1]
    return None


def attachments(node):
    """Toutes les pièces jointes du manifeste (quelle que soit sa forme exacte)."""
    if isinstance(node, dict):
        if "exportedFileName" in node:
            yield node
        for value in node.values():
            yield from attachments(value)
    elif isinstance(node, list):
        for value in node:
            yield from attachments(value)


def arrange(source, target):
    """Copie chaque capture nommée « 1-accueil… » en « 1-accueil.png » (ou .jpg) ; renvoie les noms."""
    os.makedirs(target, exist_ok=True)
    with open(os.path.join(source, "manifest.json"), encoding="utf-8") as handle:
        manifest = json.load(handle)
    names = []
    for item in attachments(manifest):
        match = re.match(r"(\d+-[a-z]+)", item.get("suggestedHumanReadableName") or "")
        if not match:
            continue
        path = os.path.join(source, item["exportedFileName"])
        if not os.path.isfile(path):
            continue
        with open(path, "rb") as handle:
            head = handle.read(8)
        extension = "png" if head.startswith(PNG) else ("jpg" if head.startswith(JPEG) else None)
        if extension is None:
            continue
        name = f"{match.group(1)}.{extension}"
        shutil.copy(path, os.path.join(target, name))
        names.append(name)
    return sorted(set(names))


def gather(source, target, prefix):
    """Copie les images jointes dont le nom commence par `prefix`, sous ce nom ; renvoie les noms."""
    os.makedirs(target, exist_ok=True)
    with open(os.path.join(source, "manifest.json"), encoding="utf-8") as handle:
        manifest = json.load(handle)
    names = []
    for item in attachments(manifest):
        path = os.path.join(source, item["exportedFileName"])
        if not os.path.isfile(path):
            continue
        with open(path, "rb") as handle:
            head = handle.read(8)
        extension = "png" if head.startswith(PNG) else ("jpg" if head.startswith(JPEG) else None)
        if extension is None:
            continue
        readable = item.get("suggestedHumanReadableName") or ""
        if not readable.startswith(prefix):
            continue
        # « carte-chatelet-jour_0_ABCD.png » : le nom donné par le test, sans le numéro ni l'identifiant ajoutés.
        stem = re.sub(r"_\d+_[0-9A-Fa-f-]+$", "", os.path.splitext(readable)[0])
        stem = re.sub(r"[^A-Za-z0-9-]+", "_", stem).strip("_")
        name = f"{stem}.{extension}"
        shutil.copy(path, os.path.join(target, name))
        names.append(name)
    return sorted(set(names))


def main(argv):
    if len(argv) == 2 and argv[1] in ("simulateur", "compact"):
        found = simulator(json.load(sys.stdin), compact=argv[1] == "compact")
        if not found:
            print("Aucun iPhone compatible dans les simulateurs installés.", file=sys.stderr)
            return 1
        print(*found)
        return 0
    if len(argv) == 4 and argv[1] == "carte":
        names = gather(argv[2], argv[3], "carte-")
        print(f"{len(names)} image(s) dans {argv[3]} : {', '.join(names)}")
        return 0 if names else 1
    if len(argv) == 4 and argv[1] == "ranger":
        names = arrange(argv[2], argv[3])
        print(f"{len(names)} capture(s) dans {argv[3]} : {', '.join(names)}")
        return 0 if names else 1
    print(__doc__)
    return 2


if __name__ == "__main__":
    sys.exit(main(sys.argv))
