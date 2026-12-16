"""Vérifie l'archive App Store avant signature, sans afficher les valeurs de configuration."""

import plistlib
import re
import sys
from pathlib import Path


def read_plist(path):
    with path.open("rb") as stream:
        return plistlib.load(stream)


def check(app, version, build):
    info = read_plist(app / "Info.plist")
    extensions = list((app / "PlugIns").glob("*.appex"))
    if len(extensions) != 1:
        raise ValueError("Extension des activités en direct absente ou en double.")
    widget = read_plist(extensions[0] / "Info.plist")
    if widget.get("CFBundleIdentifier") != info["CFBundleIdentifier"] + ".widgets":
        raise ValueError("Identifiant de l'extension incohérent.")
    for bundle in (info, widget):
        if bundle.get("CFBundleShortVersionString") != version or bundle.get("CFBundleVersion") != build:
            raise ValueError("Numéro de version ou de build incohérent.")
    if info.get("LigneAdminToken") or info.get("LignePrimKey"):
        raise ValueError("Une clé réservée au serveur est présente dans l'app.")
    for key in ("LigneProxyHost", "LigneAccountHost", "LigneProxyToken"):
        if not info.get(key) or "$(" in info[key]:
            raise ValueError("Les services de production ne sont pas configurés.")
    if info.get("MBXAccessToken") and not info["MBXAccessToken"].startswith("pk."):
        raise ValueError("Le jeton de carte n'est pas un jeton public.")
    manifest = read_plist(app / "PrivacyInfo.xcprivacy")
    declared = {entry["NSPrivacyAccessedAPIType"]: set(entry["NSPrivacyAccessedAPITypeReasons"])
                for entry in manifest["NSPrivacyAccessedAPITypes"]}
    required = {"UserDefaults": {"CA92.1"}, "SystemBootTime": {"8FFB.1"}, "FileTimestamp": {"C617.1"}}
    for category, reasons in required.items():
        if not reasons <= declared.get("NSPrivacyAccessedAPICategory" + category, set()):
            raise ValueError("Manifeste de confidentialité incomplet.")


if __name__ == "__main__":
    project = (Path(__file__).resolve().parents[1] / "project.yml").read_text(encoding="utf-8")
    marketing = re.search(r'^\s*MARKETING_VERSION:\s*"([\d.]+)"', project, re.MULTILINE)
    if not marketing:
        sys.exit("Version absente du projet.")
    try:
        check(Path(sys.argv[1]), marketing[1], sys.argv[2])
    except (OSError, KeyError, plistlib.InvalidFileException):
        sys.exit("Fichier requis absent ou illisible dans l'archive.")
    except ValueError as error:
        sys.exit(str(error))
    print("Archive vérifiée pour la version", marketing[1], "et le build", sys.argv[2])
