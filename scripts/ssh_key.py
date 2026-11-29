#!/usr/bin/env python3
"""Range la clé privée SSH du secret HETZNER_SSH_KEY dans un fichier utilisable par ssh.

Répare les collages abîmés (clé recollée sur une ligne, espaces, fins de ligne Windows, dernière ligne
manquante) et explique les erreurs courantes (clé publique collée à la place de la privée, format PuTTY).

  ssh_key.py FICHIER     (la clé est lue dans la variable d'environnement SSH_KEY)
"""

import os
import re
import sys


def normalize(raw):
    """Renvoie (clé au format OpenSSH/PEM, None) ou (None, message d'erreur)."""
    text = raw.replace("\r", "").replace("\\n", "\n").strip()
    if not text:
        return None, "Le secret HETZNER_SSH_KEY est vide."
    if "PRIVATE KEY-----" not in text:
        if re.match(r"^(ssh-(ed25519|rsa|dss)|ecdsa-sha2-\S+|sk-\S+)\s+AAAA", text):
            return None, ("HETZNER_SSH_KEY contient la clé PUBLIQUE (celle qui commence par ssh-ed25519). "
                          "Il faut la clé privée : le fichier SANS « .pub » (mon_reseau_idf), qui commence par "
                          "-----BEGIN OPENSSH PRIVATE KEY-----.")
        if "PuTTY-User-Key-File" in text:
            return None, ("La clé est au format PuTTY (.ppk). Exportez-la au format OpenSSH "
                          "(PuTTYgen › Conversions › Export OpenSSH key), ou créez-en une avec ssh-keygen.")
        return None, "HETZNER_SSH_KEY ne ressemble pas à une clé privée SSH (-----BEGIN … PRIVATE KEY----- introuvable)."
    match = re.search(r"-----BEGIN ([A-Z0-9 ]+)-----(.*?)-----END \1-----", text, re.S)
    if not match:
        return None, "La clé privée est incomplète : la ligne -----END … PRIVATE KEY----- manque (collez tout le fichier)."
    kind, body = match.group(1), match.group(2)
    if "Proc-Type:" in body:
        # Ancien format PEM chiffré : on ne touche pas aux en-têtes.
        return match.group(0).strip() + "\n", None
    data = re.sub(r"\s+", "", body)
    if not re.fullmatch(r"[A-Za-z0-9+/=]+", data):
        return None, "La clé privée contient des caractères inattendus : recopiez le fichier tel quel."
    lines = [data[i:i + 70] for i in range(0, len(data), 70)]
    return f"-----BEGIN {kind}-----\n" + "\n".join(lines) + f"\n-----END {kind}-----\n", None


def main(argv):
    if len(argv) != 2:
        print(__doc__)
        return 2
    key, error = normalize(os.environ.get("SSH_KEY", ""))
    if error:
        print(f"::error::{error}")
        return 1
    with open(argv[1], "w", encoding="ascii") as handle:
        handle.write(key)
    os.chmod(argv[1], 0o600)
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv))
