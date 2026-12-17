"""Vérification des brouillons Apple, sans compte ni accès réseau."""

import unittest
from unittest.mock import patch
from urllib.parse import urlsplit

from pass_reseau import PLANS, TRIAL, prepare, ref


class Apple:
    def __init__(self):
        self.writes = []
        self.rows = {"/apps": [{"id": "app"}], "/apps/app/subscriptionGroups": []}

    def call(self, method, path, body=None):
        path = urlsplit(path).path
        if method == "GET":
            if path.endswith("/subscriptionAvailability"):
                return {"data": self.rows.get(path)}
            if path.endswith("/pricePoints"):
                return {"data": [{"id": price, "attributes": {"customerPrice": price},
                                  "relationships": {"territory": ref("territories", "FRA")}} for *_, price in PLANS]}
            return {"data": self.rows.get(path, [])}
        assert method == "POST"
        item = body["data"]
        rel = item["relationships"]
        self.writes.append(item)
        item["id"] = str(len(self.writes))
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


if __name__ == "__main__":
    unittest.main()
