#!/usr/bin/env python3
"""Remet en forme la clé API App Store Connect collée dans un secret GitHub.

Accepte le fichier .p8 complet, le même fichier sans retours à la ligne,
le seul bloc base64 sans les lignes BEGIN/END, ou le fichier encodé en base64.
Écrit une clé PEM valide dans le fichier donné, sans jamais afficher la clé.

Usage : ASC_KEY_P8=... normalize_p8.py chemin/AuthKey.p8
"""

import base64
import binascii
import os
import re
import sys

HEADER = "-----BEGIN PRIVATE KEY-----"
FOOTER = "-----END PRIVATE KEY-----"
B64 = re.compile(r"^[A-Za-z0-9+/=]+$")


def pem_from_body(body):
    body = re.sub(r"\s+", "", body)
    lines = [body[i:i + 64] for i in range(0, len(body), 64)]
    return "\n".join([HEADER, *lines, FOOTER]) + "\n"


def normalize(raw):
    text = raw.replace("\r", "").strip().strip('"').strip("'").strip()
    text = text.replace("\\n", "\n")

    # 1. Fichier .p8 complet, avec ou sans retours à la ligne.
    match = re.search(r"-----BEGIN (?:EC )?PRIVATE KEY-----(.*?)-----END (?:EC )?PRIVATE KEY-----", text, re.S)
    if match:
        return pem_from_body(match.group(1))

    compact = re.sub(r"\s+", "", text)
    if not compact or not B64.match(compact):
        return None

    # 2. Fichier entier encodé en base64.
    try:
        decoded = base64.b64decode(compact + "=" * (-len(compact) % 4)).decode("utf-8")
        if "PRIVATE KEY" in decoded:
            return normalize(decoded)
    except (binascii.Error, UnicodeDecodeError, ValueError):
        pass

    # 3. Seul le bloc base64 de la clé, sans BEGIN/END.
    return pem_from_body(compact)


def describe(raw):
    """Indices sur le contenu, sans révéler la clé."""
    text = raw.strip()
    return (
        f"{len(text)} caractères, {text.count(chr(10)) + 1 if text else 0} ligne(s), "
        f"contient BEGIN : {'oui' if 'BEGIN' in text else 'non'}, "
        f"contient des espaces : {'oui' if ' ' in text else 'non'}"
    )


def is_valid(pem):
    from cryptography.hazmat.primitives.serialization import load_pem_private_key

    try:
        load_pem_private_key(pem.encode("ascii"), password=None)
        return True
    except Exception:
        return False


def main():
    if len(sys.argv) != 2:
        sys.exit("usage : normalize_p8.py fichier_de_sortie")
    raw = os.environ.get("ASC_KEY_P8", "")
    if not raw and os.environ.get("ASC_KEY_P8_BASE64"):
        raw = os.environ["ASC_KEY_P8_BASE64"]
    pem = normalize(raw) if raw else None
    if not pem or not is_valid(pem):
        print(
            "::error::Le secret ASC_KEY_P8 n'est pas une clé .p8 valide "
            f"({describe(raw)}). Ouvrez le fichier AuthKey_XXXX.p8 téléchargé dans App Store Connect "
            "avec un éditeur de texte et collez tout son contenu (environ 250 caractères sur 6 lignes) "
            "dans le secret ASC_KEY_P8. Vérifiez aussi que ASC_KEY_ID n'y a pas été collé par erreur."
        )
        sys.exit(1)
    with open(sys.argv[1], "w", encoding="ascii") as handle:
        handle.write(pem)
    os.chmod(sys.argv[1], 0o600)
    print("Clé API App Store Connect valide.")


if __name__ == "__main__":
    main()
