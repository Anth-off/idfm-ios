"""Publier un APK privé depuis le poste de signature. Aucune adresse dans les journaux."""
import argparse
import base64
import hashlib
import http.client
import json
import os
from pathlib import Path
import re
import shutil
import subprocess
import sys
import time

from cryptography.hazmat.primitives import serialization
from cryptography.hazmat.primitives.asymmetric.ed25519 import Ed25519PrivateKey

CHUNK = 4 * 1024 * 1024
PACKAGE = "com.anthoff.ligne"


def encode(value):
    return base64.urlsafe_b64encode(value).decode("ascii").rstrip("=")


def publisher(key_file, create=False):
    # La clé de publication est indépendante de la signature APK, et protégée par le compte Windows.
    import win32crypt
    if key_file.is_relative_to(Path(__file__).resolve().parents[1]):
        raise ValueError("Dossier privé requis")
    if create and not key_file.exists():
        private = Ed25519PrivateKey.generate()
        raw = private.private_bytes(serialization.Encoding.Raw, serialization.PrivateFormat.Raw, serialization.NoEncryption())
        with key_file.open("xb") as file:
            file.write(win32crypt.CryptProtectData(raw, None, None, None, None, 1))
    value = win32crypt.CryptUnprotectData(key_file.read_bytes(), None, None, None, 1)[1]
    return Ed25519PrivateKey.from_private_bytes(value)


def command(name, *args):
    program = shutil.which(name)
    if not program:
        raise ValueError("Android SDK Build Tools requis")
    return subprocess.run([program, *args], stdout=subprocess.PIPE, stderr=subprocess.PIPE, check=True).stdout


def apk_details(apk):
    cert = command("apksigner", "verify", "--print-certs", str(apk))
    signers = re.findall(rb"Signer #\d+ certificate SHA-256 digest: ([0-9a-f]{64})", cert)
    badging = command("aapt", "dump", "badging", str(apk))
    match = re.search(rb"package: name='([^']+)' versionCode='(\d+)' versionName='([0-9.]+)'", badging)
    if not match or match[1].decode() != PACKAGE or len(signers) != 1 or b"application-debuggable" in badging:
        raise ValueError("Paquet incorrect")
    return signers[0], int(match[2]), match[3].decode()


def validate(apk, previous):
    signer, version, name = apk_details(apk)
    last_signer, last_version, _ = apk_details(previous)
    if signer != last_signer or version <= last_version:
        raise ValueError("Version ou certificat incorrect")
    manifest = command("aapt", "dump", "xmltree", str(apk), "AndroidManifest.xml")
    if not all(token in manifest for token in (b"REQUEST_INSTALL_PACKAGES", b"updates.UpdateJob",
                                               b"updates.InstallResult")) or b"UpdateLabActivity" in manifest:
        raise ValueError("Canal privé requis")
    size = apk.stat().st_size
    if not 0 < size <= 200 * 1024 * 1024:
        raise ValueError("Taille incorrecte")
    with apk.open("rb") as file:
        digest = hashlib.file_digest(file, "sha256").hexdigest()
    return dict(packageName=PACKAGE, versionName=name, versionCode=version, size=size, sha256=digest)


def send(apk, release, key, connection):
    offset = 0
    with apk.open("rb") as file:
        while part := file.read(CHUNK):
            metadata = dict(release, offset=offset, partHash=hashlib.sha256(part).hexdigest(),
                            expires=int(time.time() * 1000) + 10 * 60_000)
            packet = encode(json.dumps(metadata, separators=(",", ":")).encode())
            headers = {"X-Android-Update": packet,
                       "X-Android-Signature": encode(key.sign(packet.encode())),
                       "Content-Type": "application/octet-stream"}
            connection.request("PUT", "/v1/android/publication", body=part, headers=headers)
            response = connection.getresponse()
            offset += len(part)
            last = offset == release["size"]
            if response.status != (201 if last else 202):
                raise ValueError("Publication refusée")
            if json.loads(response.read(4096)) != (release if last else {"received": offset}):
                raise ValueError("Accusé de réception incorrect")
    if offset != release["size"]:
        raise ValueError("Fichier incomplet")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--key", required=True, type=Path, help="Fichier DPAPI hors du dépôt")
    actions = parser.add_subparsers(dest="action", required=True)
    init = actions.add_parser("prepare")
    init.add_argument("audience", choices=["owner", "paired"])
    init.add_argument("output", type=Path, help="Fichier public du canal, hors du dépôt")
    for action in ("verify", "publish"):
        target = actions.add_parser(action)
        target.add_argument("apk", type=Path)
        target.add_argument("previous", type=Path)
    args = parser.parse_args()
    if args.action == "prepare":
        if args.output.resolve().is_relative_to(Path(__file__).resolve().parents[1]):
            raise ValueError("Dossier extérieur requis")
        key = publisher(args.key.resolve(), create=True)
        public = key.public_key().public_bytes(serialization.Encoding.DER, serialization.PublicFormat.SubjectPublicKeyInfo)
        with args.output.open("x", encoding="utf-8") as file:
            json.dump(dict(publicKey=base64.b64encode(public).decode(), audience=args.audience), file)
        print("Configuration publique prête.")
        return
    release = validate(args.apk, args.previous)
    if args.action == "publish":
        host = os.environ.get("LIGNE_ACCOUNT_HOST", "")
        if not re.fullmatch(r"[a-zA-Z0-9.-]+", host):
            raise ValueError("Hôte manquant")
        connection = http.client.HTTPSConnection(host, timeout=90)
        try:
            send(args.apk, release, publisher(args.key.resolve()), connection)
        finally:
            connection.close()
        print("Version privée enregistrée et empreinte confirmée.")
    else:
        print("Paquet vérifié, aucun envoi.")


if __name__ == "__main__":
    try:
        main()
    except Exception as error:
        print("Opération interrompue.", type(error).__name__, file=sys.stderr)
        sys.exit(1)
