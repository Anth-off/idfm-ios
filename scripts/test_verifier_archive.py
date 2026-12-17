"""Contrôles de l'archive sur des données de démonstration."""

import json
import plistlib
import shutil
import struct
import tempfile
import unittest
from pathlib import Path

from verifier_archive import DIAGNOSTICS, ICONS, check, check_tools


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
                   CFBundleIcons={"CFBundleAlternateIcons": {name: {} for name in ICONS}},
                   LigneProxyToken="exemple", MBXAccessToken="pk.exemple")
        app.update(changes)
        (self.app / "Info.plist").write_bytes(plistlib.dumps(app))
        check(self.app, "1.0", "1")

    def test_valid(self):
        self.verify()

    def test_external_icons(self):
        with self.assertRaises(ValueError):
            self.verify(CFBundleIcons={})
        root = Path(__file__).resolve().parents[1] / "Ligne" / "Assets.xcassets"
        self.assertEqual(len(ICONS), 30)
        for suffix, width in [(".appiconset", 1024), ("Preview.imageset", 180)]:
            data = set()
            for name in ICONS:
                folder = root / (name + suffix)
                item, = json.loads((folder / "Contents.json").read_text(encoding="utf-8"))["images"]
                png = (folder / item["filename"]).read_bytes()
                self.assertEqual(png[:8], b"\x89PNG\r\n\x1a\n")
                self.assertEqual(struct.unpack(">IIBB", png[16:26]), (width, width, 8, 2))
                data.add(png)
            self.assertEqual(len(data), 30)

    def test_tools_are_required_together_and_never_in_the_store(self):
        self.assertIn(b"diagnostics.pass.offers", DIAGNOSTICS)
        self.assertIn(b"pass.preview.start", DIAGNOSTICS)
        check_tools(b"app", False)
        check_tools(b" ".join(DIAGNOSTICS), True)
        for marker in DIAGNOSTICS:
            with self.assertRaises(ValueError):
                check_tools(marker, False)
            with self.assertRaises(ValueError):
                check_tools(b" ".join(m for m in DIAGNOSTICS if m != marker), True)
        with self.assertRaises(ValueError):
            check_tools(b"pass.preview.start", False)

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

    def test_never_ship_the_simulator_catalogue(self):
        (self.app / "Test.storekit").touch()
        with self.assertRaises(ValueError):
            self.verify()


if __name__ == "__main__":
    unittest.main()
