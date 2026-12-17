"""Vérification des brouillons Apple, sans compte ni accès réseau."""

import hashlib
import json
import unittest
from pathlib import Path
from unittest.mock import patch
from urllib.parse import urlsplit

from pass_reseau import (PLANS, SCREENSHOTS, TRIAL, complete_grids, complete_metadata, prepare, price_grid,
                         read_photo, ref, review, version_status)


class Apple:
    def __init__(self):
        self.writes = []
        self.rows = {"/apps": [{"id": "app"}], "/apps/app/subscriptionGroups": []}

    def call(self, method, path, body=None):
        path = urlsplit(path).path
        if method == "GET":
            if path.endswith(("/subscriptionAvailability", "/appStoreReviewScreenshot")):
                return {"data": self.rows.get(path)}
            if path.endswith("/pricePoints"):
                return {"data": [{"id": price, "attributes": {"customerPrice": price},
                                  "relationships": {"territory": ref("territories", "FRA")}} for *_, price in PLANS]}
            return {"data": self.rows.get(path, [])}
        item = body["data"]
        self.writes.append(item)
        if method == "PATCH":
            dest = self.rows[path]
            dest["attributes"].update(item["attributes"])
            if item["type"] == SCREENSHOTS:
                dest["attributes"]["assetDeliveryState"] = {"state": "COMPLETE"}
                parent = dest["relationships"]["subscription"]["data"]["id"]
                self.rows["/subscriptions/" + parent]["attributes"]["state"] = "READY_TO_SUBMIT"
            return {"data": dest}
        assert method == "POST"
        rel = item["relationships"]
        item["id"] = str(len(self.writes))
        self.rows[path + "/" + item["id"]] = item
        if path == "/" + SCREENSHOTS:
            item["attributes"]["uploadOperations"] = [{"url": "https://example.invalid", "method": "PUT"}]
            self.rows["/subscriptions/" + rel["subscription"]["data"]["id"] + "/appStoreReviewScreenshot"] = item
            return {"data": item}
        if path == "/subscriptionAvailabilities":
            self.rows["/subscriptions/" + rel["subscription"]["data"]["id"] + "/subscriptionAvailability"] = item
            self.rows["/subscriptionAvailabilities/" + item["id"] + "/availableTerritories"] = rel["availableTerritories"]["data"]
            return {"data": item}
        if path == "/subscriptionGroups":
            dest = "/apps/app/subscriptionGroups"
        elif path == "/subscriptions":
            item["attributes"]["state"] = "MISSING_METADATA"
            dest = "/subscriptionGroups/" + rel["group"]["data"]["id"] + path
        elif path == "/subscriptionGroupLocalizations":
            dest = "/subscriptionGroups/" + rel["subscriptionGroup"]["data"]["id"] + path
        else:
            suffix = {"/subscriptionPrices": "/prices", "/subscriptionIntroductoryOffers": "/introductoryOffers",
                      "/subscriptionLocalizations": path}[path]
            dest = "/subscriptions/" + rel["subscription"]["data"]["id"] + suffix
        self.rows.setdefault(dest, []).append(item)
        return {"data": item}


class ApplePrices(Apple):
    """Reproduit la lecture française filtrée et la grille complète sur la même ressource."""
    def __init__(self):
        super().__init__()
        self.grids = {}
        self.saved = []

    def call(self, method, path, body=None):
        key = urlsplit(path).path
        if method == "GET" and key.endswith("/prices") and "filter" not in path:
            if key in self.grids:
                return {"data": self.grids[key]}
            price = self.rows[key][0]["relationships"]["subscriptionPricePoint"]
            return {"data": [{"attributes": {}, "relationships": {
                "territory": ref("territories", "FRA"), "subscriptionPricePoint": price}}]}
        if method == "PATCH" and "included" in body:
            self.saved.append(body)
            self.grids[key + "/prices"] = body["included"]
            self.rows[key]["attributes"]["state"] = "READY_TO_SUBMIT"
            return {"data": self.rows[key]}
        return super().call(method, path, body)


class DraftTests(unittest.TestCase):
    def setUp(self):
        # Les simulations ne doivent pas apparaître dans le résumé des vrais brouillons.
        for target in ("pass_reseau.summary", "pass_reseau.print"):
            mock = patch(target, create=True)
            mock.start()
            self.addCleanup(mock.stop)
        self.apple = Apple()

    def test_read_only(self):
        with self.assertRaises(ValueError):
            prepare(self.apple, "test")
        self.assertFalse(self.apple.writes)

    def test_simulator_matches_both_drafts(self):
        config = Path(__file__).resolve().parents[1] / "Config" / "PassReseau.storekit"
        groups = json.loads(config.read_text(encoding="utf-8"))["subscriptionGroups"]
        self.assertEqual(len(groups), 1)
        products = {p["productID"]: p for p in groups[0]["subscriptions"]}
        self.assertEqual(len(products), 2)
        for code, _, period, price in PLANS:
            p = products["com.anthoff.ligne.pass." + code]
            self.assertEqual(p["groupNumber"], 1)
            self.assertEqual(p["displayPrice"], price)
            self.assertEqual(p["recurringSubscriptionPeriod"], {"ONE_MONTH": "P1M", "ONE_YEAR": "P1Y"}[period])
            intro = p["introductoryOffer"]
            self.assertEqual((intro["paymentMode"], intro["subscriptionPeriod"], intro["numberOfPeriods"]),
                             ("free", "P1W", 1))

    def test_french_drafts_only_and_repeatable(self):
        prepare(self.apple, "test", write=True)
        prepare(self.apple, "test")
        prepare(self.apple, "test", write=True)
        self.assertEqual(len(self.apple.writes), 12)
        subs = [x["attributes"] for x in self.apple.writes if x["type"] == "subscriptions"]
        self.assertEqual([x["productId"] for x in subs], ["test.pass.monthly", "test.pass.annual"])
        self.assertEqual([x["subscriptionPeriod"] for x in subs], ["ONE_MONTH", "ONE_YEAR"])
        for item in self.apple.writes:
            if item["type"] == "subscriptionLocalizations":
                self.assertLessEqual(len(item["attributes"]["description"]), 55)
            if item["type"] == "subscriptionPrices":
                self.assertNotIn("territory", item["relationships"])
            if item["type"] == "subscriptionIntroductoryOffers":
                self.assertEqual(item["relationships"]["territory"], ref("territories", "FRA"))
                self.assertEqual(item["attributes"], TRIAL)

    def test_existing_offers_preserved(self):
        for state in ("APPROVED", "IN_REVIEW", "MISSING_METADATA"):
            apple = Apple()
            prepare(apple, "test", write=True)
            next(x for x in apple.writes if x["type"] == "subscriptions")["attributes"]["state"] = state
            if state == "MISSING_METADATA":
                apple.writes[-1]["attributes"] = dict(TRIAL, numberOfPeriods=2)
            with self.assertRaises(ValueError):
                prepare(apple, "test", write=True)
            self.assertEqual(len(apple.writes), 12)

    def drafts(self):
        _, plans = prepare(self.apple, "test", write=True)
        self.apple.writes.clear()
        return ["/subscriptions/" + plan["id"] for plan in plans.values()]

    @patch("pass_reseau.time.sleep")
    @patch("pass_reseau.upload")
    @patch("pass_reseau.read_photo", side_effect=lambda title: title.encode())
    def test_metadata_only_and_repeatable(self, read, upload, sleep):
        monthly, annual = self.drafts()
        self.assertEqual(review(self.apple, "test"), (False, []))
        self.assertFalse(self.apple.writes)
        self.apple.rows[monthly]["attributes"]["reviewNote"] = "Note conservée"
        french = self.apple.rows[annual + "/subscriptionLocalizations"][0]["attributes"]
        french["name"] = "Nom conservé"
        del french["description"]
        complete_metadata(self.apple, "test")
        self.assertEqual([x["type"] for x in self.apple.writes],
                         [SCREENSHOTS, SCREENSHOTS, "subscriptionLocalizations", "subscriptions", SCREENSHOTS, SCREENSHOTS])
        self.assertEqual(self.apple.rows[monthly]["attributes"]["reviewNote"], "Note conservée")
        self.assertIn("Annuel", self.apple.rows[annual]["attributes"]["reviewNote"])
        self.assertEqual(french["name"], "Nom conservé")
        self.assertTrue(french["description"])
        self.assertEqual([c.args[1] for c in upload.call_args_list], [b"Mensuel", b"Annuel"])
        for path, title in ((monthly, b"Mensuel"), (annual, b"Annuel")):
            info = self.apple.rows[path + "/appStoreReviewScreenshot"]["attributes"]
            self.assertTrue(info["uploaded"])
            self.assertEqual(info["sourceFileChecksum"], hashlib.md5(title).hexdigest())
        self.apple.writes.clear()
        complete_metadata(self.apple, "test")
        self.assertFalse(self.apple.writes)
        self.assertEqual(upload.call_count, 2)

    @patch("pass_reseau.read_photo", return_value=b"photo")
    def test_preflight_both_before_writing(self, read):
        _, annual = self.drafts()
        attrs = self.apple.rows[annual]["attributes"]
        attrs["state"] = "IN_REVIEW"
        with self.assertRaises(ValueError):
            complete_metadata(self.apple, "test")
        attrs["state"] = "MISSING_METADATA"
        for state in ("AWAITING_UPLOAD", "FAILED"):
            self.apple.rows[annual + "/appStoreReviewScreenshot"] = {
                "attributes": {"fileName": "autre.png", "assetDeliveryState": {"state": state}}}
            with self.assertRaises(ValueError):
                complete_metadata(self.apple, "test")
        self.assertFalse(self.apple.writes)

    @patch("pass_reseau.read_photo", side_effect=[b"photo", ValueError("Capture invalide")])
    def test_second_photo_missing_no_partial_write(self, read):
        self.drafts()
        with self.assertRaises(ValueError):
            complete_metadata(self.apple, "test")
        self.assertFalse(self.apple.writes)

    @patch("pass_reseau.time.sleep")
    def test_processing_is_not_confirmation(self, sleep):
        for path in self.drafts():
            self.apple.rows[path]["attributes"]["reviewNote"] = "Déjà renseignée"
            self.apple.rows[path + "/appStoreReviewScreenshot"] = {
                "attributes": {"assetDeliveryState": {"state": "UPLOAD_COMPLETE"}}}
        with self.assertRaisesRegex(ValueError, "pas encore confirmé"):
            complete_metadata(self.apple, "test")
        self.assertFalse(self.apple.writes)

    @patch.object(Path, "is_file", return_value=True)
    @patch.object(Path, "read_bytes", return_value=b"PNG")
    def test_invalid_photo(self, data, exists):
        with self.assertRaisesRegex(ValueError, "invalide"):
            read_photo("Mensuel")

    def test_review_photos_are_distinct(self):
        digests = {hashlib.sha256(read_photo(title)).digest() for _, title, _, _ in PLANS}
        self.assertEqual(len(digests), len(PLANS))

    def test_latest_metadata_version(self):
        self.apple.rows["/subscriptions/item/versions"] = [
            {"id": "next", "attributes": {"version": 2, "state": "PREPARE_FOR_SUBMISSION"}},
            {"id": "old", "attributes": {"version": 1, "state": "APPROVED"}}]
        self.apple.rows["/subscriptionVersions/next/localizations"] = [{"attributes": {"locale": "fr-FR"}}]
        self.assertEqual(version_status(self.apple, "subscription", "item"), "PREPARE_FOR_SUBMISSION · texte FR présent")
        self.assertFalse(self.apple.writes)

    def price_drafts(self):
        self.apple = ApplePrices()
        paths = self.drafts()
        for path, (*_, price) in zip(paths, PLANS):
            self.apple.rows[path]["attributes"]["reviewNote"] = "Remplie"
            self.apple.rows[path + "/appStoreReviewScreenshot"] = {"attributes": {"assetDeliveryState": {"state": "COMPLETE"}}}
            self.apple.rows[f"/subscriptionPricePoints/{price}/equalizations"] = [
                {"id": f"{price}-{i}", "relationships": {"territory": ref("territories", f"T{i}")}}
                for i in range(174)]
        return paths

    @patch("pass_reseau.time.sleep")
    def test_equalized_prices_preserve_france_only(self, sleep):
        paths = self.price_drafts()
        complete_grids(self.apple, "test")
        complete_grids(self.apple, "test")
        self.assertEqual(len(self.apple.saved), 2)
        self.assertFalse(self.apple.writes)
        for path, payload, (*_, price) in zip(paths, self.apple.saved, PLANS):
            self.assertEqual(set(payload["data"]["relationships"]), {"prices"})
            links = payload["data"]["relationships"]["prices"]["data"]
            self.assertEqual([x["id"] for x in links], [x["id"] for x in payload["included"]])
            grid, _ = price_grid(self.apple, path.split("/")[-1])
            self.assertEqual(len(grid), 175)
            self.assertEqual(grid["FRA"], price)

    def test_incomplete_equivalents_or_existing_different_price(self):
        _, annual = self.price_drafts()
        points = self.apple.rows[f"/subscriptionPricePoints/{PLANS[1][-1]}/equalizations"]
        row = points.pop()
        with self.assertRaises(ValueError):
            complete_grids(self.apple, "test")
        points.append(row)
        current = self.apple.call("GET", annual + "/prices")["data"]
        current.append({"attributes": {}, "relationships": {
            "territory": ref("territories", "T0"), "subscriptionPricePoint": ref("subscriptionPricePoints", "autre")}})
        self.apple.grids[annual + "/prices"] = current
        with self.assertRaises(ValueError):
            complete_grids(self.apple, "test")
        self.assertFalse(self.apple.saved or self.apple.writes)

    @patch("pass_reseau.upload", side_effect=OSError("détail confidentiel"))
    @patch("pass_reseau.read_photo", return_value=b"photo")
    def test_preserve_existing_photo_and_hide_upload_error(self, read, upload):
        monthly, _ = self.drafts()
        self.apple.rows[monthly + "/appStoreReviewScreenshot"] = {"attributes": {"assetDeliveryState": {"state": "COMPLETE"}}}
        with self.assertRaises(ValueError) as caught:
            complete_metadata(self.apple, "test")
        self.assertNotIn("confidentiel", str(caught.exception))
        read.assert_called_once_with("Annuel")
        self.assertEqual([x["type"] for x in self.apple.writes], ["subscriptions", "subscriptions", SCREENSHOTS])


if __name__ == "__main__":
    unittest.main()
