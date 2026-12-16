"""Tests de scripts/captures.py (choix du simulateur, rangement des captures exportées)."""

import json
import os
import sys
import tempfile
import unittest

sys.path.insert(0, os.path.dirname(__file__))
import captures  # noqa: E402

PNG = b"\x89PNG\r\n\x1a\n" + b"image"
JPEG = b"\xff\xd8\xff\xe0" + b"image"


def device(name):
    return {"name": name, "identifier": "com.apple.CoreSimulator.SimDeviceType." + name.replace(" ", "-")}


class SimulatorTests(unittest.TestCase):
    def test_compact_iphone(self):
        small = device("iPhone SE (3rd generation)")
        listing = {"runtimes": [{"platform": "iOS", "identifier": "iOS",
                                 "supportedDeviceTypes": [device("iPhone 17 Pro Max"), device("iPhone 16e"), small]}]}
        self.assertEqual(captures.simulator(listing, compact=True), ("iOS", small["identifier"]))

    def test_latest_ios_and_largest_iphone(self):
        listing = {"runtimes": [
            {"platform": "iOS", "version": "18.6", "identifier": "iOS-18-6", "isAvailable": True,
             "supportedDeviceTypes": [device("iPhone 16 Pro Max")]},
            {"platform": "iOS", "version": "26.2", "identifier": "iOS-26-2", "isAvailable": True,
             "supportedDeviceTypes": [device("iPhone 16 Pro Max"), device("iPhone 17 Pro Max"), device("iPhone 17 Pro"),
                                      device("iPhone Air"), device("iPhone 16 Plus")]},
            {"platform": "watchOS", "version": "27.0", "identifier": "watchOS-27-0", "isAvailable": True,
             "supportedDeviceTypes": []},
        ]}
        self.assertEqual(captures.simulator(listing),
                         ("iOS-26-2", "com.apple.CoreSimulator.SimDeviceType.iPhone-17-Pro-Max"))

    def test_plus_when_no_pro_max(self):
        listing = {"runtimes": [{"name": "iOS 17.5", "version": "17.5", "identifier": "iOS-17-5",
                                 "supportedDeviceTypes": [device("iPhone 15"), device("iPhone 15 Plus")]}]}
        self.assertEqual(captures.simulator(listing), ("iOS-17-5", "com.apple.CoreSimulator.SimDeviceType.iPhone-15-Plus"))

    def test_nothing_suitable(self):
        listing = {"runtimes": [{"platform": "iOS", "version": "26.0", "identifier": "iOS-26-0",
                                 "supportedDeviceTypes": [device("iPhone 17"), device("iPad Pro 13-inch (M5)")]}]}
        self.assertIsNone(captures.simulator(listing))


class ArrangeTests(unittest.TestCase):
    def test_named_by_the_test_and_typed_by_content(self):
        source, target = tempfile.mkdtemp(), tempfile.mkdtemp()
        files = {"A1.png": PNG, "B2": JPEG, "C3.png": PNG, "D4.txt": b"journal"}
        for name, data in files.items():
            with open(os.path.join(source, name), "wb") as handle:
                handle.write(data)
        manifest = [{"testIdentifier": "CapturesTests/testCaptures()", "attachments": [
            {"exportedFileName": "A1.png", "suggestedHumanReadableName": "2-itineraires_0_ABCD.png"},
            {"exportedFileName": "B2", "suggestedHumanReadableName": "1-accueil_0_EF01.jpeg"},
            {"exportedFileName": "C3.png", "suggestedHumanReadableName": "Screenshot at launch.png"},
            {"exportedFileName": "D4.txt", "suggestedHumanReadableName": "3-guidage_0_9999.txt"},
            {"exportedFileName": "absent.png", "suggestedHumanReadableName": "4-trafic_0_0000.png"},
        ]}]
        with open(os.path.join(source, "manifest.json"), "w", encoding="utf-8") as handle:
            json.dump(manifest, handle)
        self.assertEqual(captures.arrange(source, target), ["1-accueil.jpg", "2-itineraires.png"])
        with open(os.path.join(target, "2-itineraires.png"), "rb") as handle:
            self.assertEqual(handle.read(), PNG)


class GatherTests(unittest.TestCase):
    def test_map_photos_keep_the_name_given_by_the_test(self):
        source, target = tempfile.mkdtemp(), tempfile.mkdtemp()
        files = {"A1.png": PNG, "B2.png": PNG, "C3.png": PNG, "D4.txt": b"journal"}
        for name, data in files.items():
            with open(os.path.join(source, name), "wb") as handle:
                handle.write(data)
        manifest = [{"testIdentifier": "CarteCapturesTests/testCarte()", "attachments": [
            {"exportedFileName": "A1.png", "suggestedHumanReadableName": "carte-chatelet-jour_0_8C1F2A3B-0D4E-4F5A-9B6C-7D8E9F0A1B2C.png"},
            {"exportedFileName": "B2.png", "suggestedHumanReadableName": "carte-gare-du-nord-fiche-suite_1_ABCD.png"},
            {"exportedFileName": "C3.png", "suggestedHumanReadableName": "Screenshot at launch.png"},
            {"exportedFileName": "D4.txt", "suggestedHumanReadableName": "carte-journal_0_9999.txt"},
        ]}]
        with open(os.path.join(source, "manifest.json"), "w", encoding="utf-8") as handle:
            json.dump(manifest, handle)
        self.assertEqual(captures.gather(source, target, "carte-"),
                         ["carte-chatelet-jour.png", "carte-gare-du-nord-fiche-suite.png"])


if __name__ == "__main__":
    unittest.main()
