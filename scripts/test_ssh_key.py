"""Tests de scripts/ssh_key.py : collages abîmés réparés, erreurs courantes expliquées."""

import os
import sys
import unittest

sys.path.insert(0, os.path.dirname(__file__))
import ssh_key  # noqa: E402

BODY = "b3BlbnNzaC1rZXktdjEAAAAABG5vbmUAAAAEbm9uZQAAAAAAAAABAAAAMwAAAAtzc2gtZWQyNTUxOQAAACBhYmNkZWZnaGlqa2xtbm9wcXJzdHV2d3h5ejAxMjM0NQ=="
GOOD = ("-----BEGIN OPENSSH PRIVATE KEY-----\n" + "\n".join(BODY[i:i + 70] for i in range(0, len(BODY), 70))
        + "\n-----END OPENSSH PRIVATE KEY-----\n")


class NormalizeTests(unittest.TestCase):
    def test_well_formed_key_is_kept(self):
        self.assertEqual(ssh_key.normalize(GOOD), (GOOD, None))

    def test_damaged_pastes_are_repaired(self):
        one_line = GOOD.replace("\n", " ")
        windows = GOOD.replace("\n", "\r\n")
        no_final_newline = GOOD.strip()
        escaped = GOOD.replace("\n", "\\n")
        indented = "\n".join("   " + line for line in GOOD.splitlines())
        for pasted in (one_line, windows, no_final_newline, escaped, indented):
            self.assertEqual(ssh_key.normalize(pasted), (GOOD, None), repr(pasted[:60]))

    def test_public_key_is_explained(self):
        key, error = ssh_key.normalize("ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIExemple mon-reseau-idf")
        self.assertIsNone(key)
        self.assertIn("PUBLIQUE", error)

    def test_other_mistakes_are_explained(self):
        self.assertIn("vide", ssh_key.normalize("  ")[1])
        self.assertIn("PuTTY", ssh_key.normalize("PuTTY-User-Key-File-3: ssh-ed25519")[1])
        self.assertIn("incomplète", ssh_key.normalize("-----BEGIN OPENSSH PRIVATE KEY-----\nabc")[1])
        self.assertIn("ne ressemble pas", ssh_key.normalize("bonjour")[1])


if __name__ == "__main__":
    unittest.main()
