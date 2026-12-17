"""Vérifie l'archive App Store ou TestFlight avant signature, sans afficher les valeurs de configuration."""

import plistlib
import re
import sys
from pathlib import Path


def read_plist(path):
    with path.open("rb") as stream:
        return plistlib.load(stream)


DIAGNOSTICS = (
    b"diagnostics.recording.start", b"diagnostics.sensors.detail", b"diagnostics.demo.toggle",
    b"diagnostics.stats.dashboard", b"diagnostics.recordings.list", b"diagnostics.journal.share",
    b"diagnostics.pass.offers", b"pass.preview.start",
)
ICONS = {"Pass" + motif + color
         for motif in ("Mascot", "Train", "Ticket", "Bus", "Metro")
         for color in ("Blue", "Mint", "Purple", "Coral", "Sun", "Pink")}


def check_tools(binary, testflight):
    # Identifiants d'accessibilité du code compilé, indépendants de la langue et des fichiers de traduction.
    present = [marker in binary for marker in DIAGNOSTICS]
    if testflight and not all(present):
        raise ValueError("Il manque des outils dans la version de test.")
    if not testflight and any(present):
        raise ValueError("La version App Store contient des outils de test.")


def check(app, version, build, testflight=False):
    info = read_plist(app / "Info.plist")
    if set(info.get("CFBundleIcons", {}).get("CFBundleAlternateIcons", {})) != ICONS:
        raise ValueError("Le catalogue des 30 icônes du Pass est incomplet.")
    if list(app.glob("*.storekit")):
        raise ValueError("La configuration StoreKit du simulateur est présente dans l'archive.")
    extensions = list((app / "PlugIns").glob("*.appex"))
    if len(extensions) != 1:
        raise ValueError("Extension des activités en direct absente ou en double.")
    widget = read_plist(extensions[0] / "Info.plist")
    if widget.get("CFBundleIdentifier") != info["CFBundleIdentifier"] + ".widgets":
        raise ValueError("Identifiant de l'extension incohérent.")
    for bundle in (info, widget):
        if bundle.get("CFBundleShortVersionString") != version or bundle.get("CFBundleVersion") != build:
            raise ValueError("Numéro de version ou de build incohérent.")
    if (not testflight and info.get("LigneAdminToken")) or info.get("LignePrimKey"):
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
        app = Path(sys.argv[1])
        testflight = sys.argv[3:] == ["--testflight"]
        check(app, marketing[1], sys.argv[2], testflight)
        binary = app / read_plist(app / "Info.plist")["CFBundleExecutable"]
        check_tools(binary.read_bytes(), testflight)
    except (OSError, KeyError, plistlib.InvalidFileException):
        sys.exit("Fichier requis absent ou illisible dans l'archive.")
    except ValueError as error:
        sys.exit(str(error))
    print("Archive vérifiée pour la version", marketing[1], "et le build", sys.argv[2])
