"""Contrôles de l'archive sur des données de démonstration."""

import plistlib
import shutil
import tempfile
import unittest
from pathlib import Path

from verifier_archive import check


class ArchiveTests(unittest.TestCase):
    def setUp(self):
        folder = tempfile.TemporaryDirectory()
        self.addCleanup(folder.cleanup)
        self.app = Path(folder.name)
        self.widget = self.app / "PlugIns" / "Test.appex"
        self.widget.mkdir(parents=True)
        self.base = dict(CFBundleIdentifier="test", CFBundleShortVersionString="1.0", CFBundleVersion="1")
        widget = dict(self.base, CFBundleIdentifier="test.widgets")
        (self.widget / "Info.plist").write_bytes(plistlib.dumps(widget, fmt=plistlib.FMT_BINARY))
        shutil.copy(Path(__file__).resolve().parents[1] / "Ligne" / "PrivacyInfo.xcprivacy", self.app)

    def verify(self, **changes):
        app = dict(self.base, LigneProxyHost="example.invalid", LigneAccountHost="example.invalid",
                   LigneProxyToken="exemple", MBXAccessToken="pk.exemple")
        app.update(changes)
        (self.app / "Info.plist").write_bytes(plistlib.dumps(app))
        check(self.app, "1.0", "1")

    def test_valid(self):
        self.verify()

    def test_rejects_bad_configurations(self):
        for key in ("LigneAdminToken", "LignePrimKey", "MBXAccessToken", "CFBundleVersion", "CFBundleShortVersionString"):
            with self.subTest(key=key), self.assertRaises(ValueError):
                self.verify(**{key: "invalide"})
        with self.assertRaises(ValueError):
            self.verify(LigneProxyHost="")
        with self.assertRaises(ValueError):
            self.verify(LigneProxyToken="$(NON_DEFINI)")

    def test_manifest_required(self):
        (self.app / "PrivacyInfo.xcprivacy").write_bytes(plistlib.dumps(dict(NSPrivacyAccessedAPITypes=[])))
        with self.assertRaises(ValueError):
            self.verify()


if __name__ == "__main__":
    unittest.main()
