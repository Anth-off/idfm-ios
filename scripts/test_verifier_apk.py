import tempfile
import unittest
import zipfile
from pathlib import Path

from verifier_apk import verify


class ApkTests(unittest.TestCase):
    def setUp(self):
        directory = tempfile.TemporaryDirectory()
        self.addCleanup(directory.cleanup)
        self.path = Path(directory.name) / "test.apk"
        self.assets = {key: key.lower() for key in ("LIGNE_ACCOUNT_HOST", "LIGNE_PROXY_HOST",
                                                     "LIGNE_PROXY_TOKEN", "LIGNE_MAPBOX_TOKEN")}
        with zipfile.ZipFile(self.path, "w") as archive:
            archive.writestr("classes2.dex", " ".join(self.assets.values()))
            for abi in ("arm64-v8a", "armeabi-v7a", "x86_64"):
                archive.writestr(f"lib/{abi}/test.so", "")

    def test_complete(self):
        verify(self.path, self.assets)

    def test_demo_refused(self):
        with self.assertRaises(ValueError):
            verify(self.path, {})

    def test_private_file_refused(self):
        with zipfile.ZipFile(self.path, "a") as archive:
            archive.writestr("assets/private.p8", "")
        with self.assertRaises(ValueError):
            verify(self.path, self.assets)


if __name__ == "__main__":
    unittest.main()
