"""Contrôles du paquet de test, sans sortie de configuration dans la CI publique."""
import os
import re
import sys
import zipfile


def verify(path, settings):
    with zipfile.ZipFile(path) as apk:
        names = apk.namelist()
        dex = b"".join(apk.read(n) for n in names if re.fullmatch(r"classes\d*\.dex", n))
        if not dex or not all(settings.get(key) and settings[key].encode() in dex
                              for key in ("LIGNE_ACCOUNT_HOST", "LIGNE_PROXY_HOST", "LIGNE_PROXY_TOKEN", "LIGNE_MAPBOX_TOKEN")):
            raise ValueError("Services absents du binaire.")
        for abi in ("arm64-v8a", "armeabi-v7a", "x86_64"):
            if not any(n.startswith(f"lib/{abi}/") and n.endswith(".so") for n in names):
                raise ValueError("Architecture absente.")
        if any(n.lower().endswith((".jks", ".p8", ".pem", ".keystore", ".env")) for n in names):
            raise ValueError("Fichier de configuration sensible dans le paquet.")


if __name__ == "__main__":
    verify(sys.argv[1], os.environ)
