"""Vérifie le premier envoi du Pass sans compte Apple ni réseau."""

import copy
import unittest
from unittest.mock import patch
from urllib.parse import urlsplit

import soumission_pass as release


def row(identifier, **attrs):
    return {"id": identifier, "attributes": attrs}


class Store:
    def __init__(self):
        self.version = row("v", platform="IOS", versionString="1.4.0", appStoreState="PREPARE_FOR_SUBMISSION",
                           releaseType="MANUAL")
        self.build = row("b", version="42", processingState="VALID", buildAudienceType="APP_STORE_ELIGIBLE",
                         expired=False)
        self.products = {key: row(key, state="READY_TO_SUBMIT") for key, *_ in release.PLANS}
        self.resources = {
            "/apps/app/appStoreVersions": [self.version],
            "/appStoreVersions/v/build": self.build,
            "/appStoreVersions/v/appStoreVersionLocalizations": [row("fr", **release.load_fiche())],
            "/appStoreVersions/v/appStoreReviewDetail": row("note", notes="Essayer le Pass Réseau"),
            "/reviewSubmissions": [row("historique", state="COMPLETE")],
            "/reviewSubmissions/d/items": [],
        }
        for kind, identifier in [("subscriptionGroup", "g"), *(("subscription", key) for key in self.products)]:
            vid = identifier + "-ver"
            self.resources[f"/{kind}s/{identifier}/versions"] = [row(vid, version=1, state="PREPARE_FOR_SUBMISSION")]
            self.resources[f"/{kind}Versions/{vid}/localizations"] = [row("fr", locale="fr-FR", name="Nom",
                                                                         description="Description")]
            if kind == "subscription":
                self.resources[f"/subscriptions/{identifier}/appStoreReviewScreenshot"] = row(
                    "image", assetDeliveryState={"state": "COMPLETE"})
        self.writes = []
        self.keep_manual = False
        self.skip_last = False

    def add_draft(self):
        draft = row("d", state="READY_FOR_REVIEW")
        self.resources["/reviewSubmissions"].append(draft)
        self.resources["/reviewSubmissions/d"] = draft
        return draft

    def call(self, method, url, body=None):
        path = urlsplit(url).path
        if method == "GET":
            return {"data": copy.deepcopy(self.resources[path])}
        data = body["data"]
        self.writes.append((method, path))
        if (method, path) == ("PATCH", "/appStoreVersions/v"):
            if not self.keep_manual:
                self.version["attributes"].update(data["attributes"])
        elif (method, path) == ("POST", "/reviewSubmissions"):
            return {"data": self.add_draft()}
        elif (method, path) == ("POST", "/reviewSubmissionItems"):
            rels = data["relationships"].copy()
            assert rels.pop("reviewSubmission") == release.ref("reviewSubmissions", "d")
            items = self.resources["/reviewSubmissions/d/items"]
            if not self.skip_last or len(items) != 3:
                items.append(dict(row("item", state="READY_FOR_REVIEW"), relationships=rels))
        elif (method, path) == ("PATCH", "/reviewSubmissions/d"):
            assert data["attributes"] == {"submitted": True}
            self.resources[path]["attributes"]["state"] = "WAITING_FOR_REVIEW"
            self.version["attributes"]["appStoreState"] = "WAITING_FOR_REVIEW"
            for product in self.products.values():
                product["attributes"]["state"] = "WAITING_FOR_REVIEW"
        else:
            raise AssertionError((method, path))
        return {}


class SubmissionTests(unittest.TestCase):
    def setUp(self):
        self.store = Store()
        self.items = self.store.resources["/reviewSubmissions/d/items"]
        for name, value in (("summary", None), ("print", None), ("find_app", "app"),
                            ("prepare", ("g", self.store.products))):
            mock = patch.object(release, name, return_value=value, create=True)
            mock.start()
            self.addCleanup(mock.stop)

    def launch(self, submit=True):
        release.launch(self.store, "exemple", "1.4.0-42", submit=submit)

    def test_control_only(self):
        self.launch(submit=False)
        self.assertEqual(self.store.writes, [])

    def test_all_four_then_automatic_release_once(self):
        self.launch()
        self.assertEqual(self.store.version["attributes"]["releaseType"], "AFTER_APPROVAL")
        self.assertEqual([item["relationships"] for item in self.items], [
            {"appStoreVersion": release.ref("appStoreVersions", "v")},
            {"subscriptionGroupVersion": release.ref("subscriptionGroupVersions", "g-ver")},
            {"subscriptionVersion": release.ref("subscriptionVersions", "monthly-ver")},
            {"subscriptionVersion": release.ref("subscriptionVersions", "annual-ver")},
        ])
        self.assertEqual(self.store.writes[-1], ("PATCH", "/reviewSubmissions/d"))
        self.store.writes.clear()
        self.launch()
        self.assertEqual(self.store.writes, [])

    def test_resume_partial_draft(self):
        self.store.add_draft()
        self.items.append(dict(row("first", state="READY_FOR_REVIEW"),
                               relationships={"appStoreVersion": release.ref("appStoreVersions", "v")}))
        self.launch()
        self.assertEqual(self.store.writes.count(("POST", "/reviewSubmissionItems")), 3)
        self.assertNotIn(("POST", "/reviewSubmissions"), self.store.writes)

    def test_wrong_version_or_build(self):
        for target in ["", "1.4.0", "1.4.0-43", "1.4.1-42"]:
            with self.subTest(target=target), self.assertRaises(ValueError):
                release.launch(self.store, "exemple", target, submit=True)
        self.assertEqual(self.store.writes, [])

    def test_beta_cannot_be_submitted(self):
        self.store.build["attributes"]["buildAudienceType"] = "INTERNAL_ONLY"
        with self.assertRaises(ValueError):
            self.launch()
        self.assertEqual(self.store.writes, [])

    def test_missing_annual_screenshot(self):
        self.store.resources["/subscriptions/annual/appStoreReviewScreenshot"] = None
        with self.assertRaises(ValueError):
            self.launch()
        self.assertEqual(self.store.writes, [])

    def test_missing_monthly_metadata(self):
        self.store.products["monthly"]["attributes"]["state"] = "MISSING_METADATA"
        with self.assertRaises(ValueError):
            self.launch()
        self.assertEqual(self.store.writes, [])

    def test_other_draft_left_untouched(self):
        self.store.add_draft()
        self.items.append(dict(row("x", state="READY_FOR_REVIEW"),
                               relationships={"subscriptionVersion": release.ref("subscriptionVersions", "autre")}))
        with self.assertRaises(ValueError):
            self.launch()
        self.assertEqual(self.store.writes, [])

    def test_verify_automatic_release(self):
        self.store.keep_manual = True
        with self.assertRaises(ValueError):
            self.launch()
        self.assertNotIn(("PATCH", "/reviewSubmissions/d"), self.store.writes)

    def test_verify_all_four(self):
        self.store.skip_last = True
        with self.assertRaises(ValueError):
            self.launch()
        self.assertNotIn(("PATCH", "/reviewSubmissions/d"), self.store.writes)


if __name__ == "__main__":
    unittest.main()
