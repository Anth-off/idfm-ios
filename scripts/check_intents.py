#!/usr/bin/env python3
"""Vérifie les textes des intentions (Siri, Raccourcis, Centre de contrôle) avant l'envoi à Apple.

Apple refuse le build après l'envoi (ITMS-90626 « Invalid Siri Support ») si un titre, une description
ou une phrase de raccourci contient une de ses marques, par exemple « iPhone ».
Usage : python3 scripts/check_intents.py [dossiers…]   (par défaut Temoin, Shared et TemoinWidgets)
"""

import pathlib
import re
import sys

FORBIDDEN = ("iphone", "ipad", "ipod", "apple", "siri", "airpods", "macbook", "imac")
STRING = r'"((?:[^"\\]|\\.)*)"'
PATTERNS = [
    re.compile(r"IntentDescription\(\s*" + STRING),
    re.compile(r"static\s+(?:let|var)\s+title\s*:\s*LocalizedStringResource\s*=\s*" + STRING),
    re.compile(r"@Parameter\(\s*title:\s*" + STRING),
    re.compile(r"shortTitle:\s*" + STRING),
    re.compile(r"\.(?:displayName|description)\(\s*" + STRING),
]
PHRASES = re.compile(r"phrases:\s*\[(.*?)\]", re.DOTALL)
MARKERS = ("AppIntent", "AppShortcut", "ControlWidget", "IntentDescription", "WidgetConfiguration")


def texts(source):
    """Textes d'intentions d'un fichier Swift, avec leur ligne."""
    found = []
    for pattern in PATTERNS:
        for match in pattern.finditer(source):
            found.append((source.count("\n", 0, match.start(1)) + 1, match.group(1)))
    for block in PHRASES.finditer(source):
        for match in re.finditer(STRING, block.group(1)):
            start = block.start(1) + match.start(1)
            found.append((source.count("\n", 0, start) + 1, match.group(1)))
    return found


def problems(folders):
    issues = []
    for folder in folders:
        for path in sorted(pathlib.Path(folder).rglob("*.swift")):
            source = path.read_text(encoding="utf-8")
            if not any(marker in source for marker in MARKERS):
                continue
            for line, text in texts(source):
                words = [word for word in FORBIDDEN if word in text.lower()]
                if words:
                    issues.append(f"{path}:{line}: « {text} » contient « {words[0]} »")
    return issues


def main(argv):
    issues = problems(argv[1:] or ["Temoin", "Shared", "TemoinWidgets"])
    for issue in issues:
        print(f"::error::{issue} : Apple refuserait le build (ITMS-90626).")
    if issues:
        sys.exit(1)
    print("Textes des intentions : aucune marque Apple.")


if __name__ == "__main__":
    main(sys.argv)
