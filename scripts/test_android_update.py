"""Contrat entre l'outil de publication et le serveur Node, sans compte ni APK réel."""
from pathlib import Path
import base64
import hashlib
import http.client
import json
import subprocess
import tempfile
import unittest
from unittest.mock import patch

from android_update import CHUNK, PACKAGE, send, validate, Ed25519PrivateKey, serialization


class PublisherTests(unittest.TestCase):
    def test_signed_parts_reach_private_storage(self):
        with tempfile.TemporaryDirectory() as work:
            folder = Path(work)
            key = Ed25519PrivateKey.generate()
            public = key.public_key().public_bytes(serialization.Encoding.DER,
                                                   serialization.PublicFormat.SubjectPublicKeyInfo)
            config = dict(audience="owner", publicKey=base64.b64encode(public).decode())
            (folder / "canal.json").write_text(json.dumps(config), encoding="utf-8")
            sample = folder / "essai"
            sample.write_bytes(b"a" * CHUNK + b"fin")
            release = dict(packageName=PACKAGE, versionCode=8, versionName="2.0.0",
                           size=sample.stat().st_size, sha256=hashlib.sha256(sample.read_bytes()).hexdigest())
            mock = """
                import { setup } from './server/test/helpers.js';
                const app = await setup({ config: { androidDir: process.argv[1] }, clock: { now: Date.now() } });
                console.log(new URL(app.base).port);
                process.stdin.resume();
                process.stdin.on("end", async () => { await app.close(); process.exit(0) });
            """
            with subprocess.Popen(["node", "--disable-warning=ExperimentalWarning", "--input-type=module",
                                   "-e", mock, str(folder)], cwd=Path(__file__).resolve().parents[1],
                                  stdout=subprocess.PIPE, stdin=subprocess.PIPE) as node:
                connection = http.client.HTTPConnection("127.0.0.1", int(node.stdout.readline()), timeout=6)
                try:
                    send(sample, release, key, connection)
                    self.assertEqual(json.loads((folder / "version.json").read_text()), release)
                    self.assertEqual((folder / (release["sha256"] + ".apk")).read_bytes(), sample.read_bytes())
                    with self.assertRaises(ValueError):
                        send(sample, release, key, connection)
                finally:
                    connection.close()
                    node.stdin.close()
                    node.wait(timeout=10)

    @patch("android_update.apk_details")
    def test_rejects_another_signer_or_a_downgrade(self, details):
        for signer, code in (("autre", 5), ("test", 4), ("test", 3)):
            details.side_effect = [(signer, code, "2.0.0"), ("test", 4, "1.0.0")]
            with self.assertRaises(ValueError):
                validate(Path("nouveau.apk"), Path("ancien.apk"))


if __name__ == "__main__":
    unittest.main()
