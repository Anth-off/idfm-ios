"""Tests de scripts/asc.py avec un faux App Store Connect (aucun appel réseau)."""

import os
import sys
import tempfile
import unittest

sys.path.insert(0, os.path.dirname(__file__))
import asc  # noqa: E402


class FakeClient:
    def __init__(self, responses):
        self.responses = responses  # liste de (méthode, début de chemin, réponse ou ApiError)
        self.calls = []

    def call(self, method, path, body=None):
        self.calls.append((method, path, body))
        for index, (m, prefix, result) in enumerate(self.responses):
            if m == method and path.startswith(prefix):
                self.responses.pop(index)
                if isinstance(result, asc.ApiError):
                    raise result
                return result
        raise AssertionError(f"appel inattendu : {method} {path}")


class PrepareTests(unittest.TestCase):
    def setUp(self):
        self.env_file = tempfile.NamedTemporaryFile("w+", delete=False)
        os.environ["GITHUB_ENV"] = self.env_file.name
        os.environ.pop("GITHUB_STEP_SUMMARY", None)

    def tearDown(self):
        os.unlink(self.env_file.name)
        os.environ.pop("GITHUB_ENV", None)

    def test_registers_ids_and_exports_team(self):
        client = FakeClient([
            ("GET", "/bundleIds?", {"data": []}),
            ("POST", "/bundleIds", {"data": {"attributes": {"seedId": "TEAM123456"}}}),
            ("GET", "/bundleIds?", {"data": []}),
            ("POST", "/bundleIds", {"data": {"attributes": {"seedId": "TEAM123456"}}}),
            ("GET", "/apps?", {"data": [{"id": "app1"}]}),
        ])
        asc.prepare(client, {"APP_BUNDLE_ID": "com.exemple.temoin", "APP_TEAM_ID": ""})
        posted = [c[2]["data"]["attributes"]["identifier"] for c in client.calls if c[0] == "POST"]
        self.assertEqual(posted, ["com.exemple.temoin", "com.exemple.temoin.widgets"])
        with open(self.env_file.name, encoding="utf-8") as handle:
            content = handle.read()
        self.assertIn("APP_TEAM_ID=TEAM123456", content)
        self.assertIn("APP_BUNDLE_ID=com.exemple.temoin", content)

    def test_existing_ids_are_reused(self):
        existing = {"data": [{"attributes": {"identifier": "com.exemple.temoin", "seedId": "ABCDE12345"}}]}
        widgets = {"data": [{"attributes": {"identifier": "com.exemple.temoin.widgets", "seedId": "ABCDE12345"}}]}
        client = FakeClient([
            ("GET", "/bundleIds?", existing),
            ("GET", "/bundleIds?", widgets),
            ("GET", "/apps?", {"data": [{"id": "app1"}]}),
        ])
        asc.prepare(client, {"APP_BUNDLE_ID": "com.exemple.temoin", "APP_TEAM_ID": ""})
        self.assertFalse([c for c in client.calls if c[0] == "POST"])

    def test_missing_app_record_stops_with_instructions(self):
        existing = {"data": [{"attributes": {"identifier": "com.exemple.temoin", "seedId": "T"}}]}
        widgets = {"data": [{"attributes": {"identifier": "com.exemple.temoin.widgets", "seedId": "T"}}]}
        client = FakeClient([
            ("GET", "/bundleIds?", existing),
            ("GET", "/bundleIds?", widgets),
            ("GET", "/apps?", {"data": []}),
        ])
        with self.assertRaises(SystemExit):
            asc.prepare(client, {"APP_BUNDLE_ID": "com.exemple.temoin", "APP_TEAM_ID": ""})


    def test_waits_for_app_record_then_continues(self):
        existing = {"data": [{"attributes": {"identifier": "com.exemple.temoin", "seedId": "T"}}]}
        widgets = {"data": [{"attributes": {"identifier": "com.exemple.temoin.widgets", "seedId": "T"}}]}
        client = FakeClient([
            ("GET", "/bundleIds?", existing),
            ("GET", "/bundleIds?", widgets),
            ("GET", "/apps?", {"data": []}),
            ("GET", "/apps?", {"data": []}),
            ("GET", "/apps?", {"data": [{"id": "app1"}]}),
        ])
        naps = []
        asc.prepare(client, {"APP_BUNDLE_ID": "com.exemple.temoin", "APP_TEAM_ID": "", "APP_WAIT_MINUTES": "5"}, sleep=naps.append)
        self.assertEqual(naps, [30, 30])
        with open(self.env_file.name, encoding="utf-8") as handle:
            self.assertIn("APP_TEAM_ID=T", handle.read())

    def test_waiting_survives_temporary_errors(self):
        existing = {"data": [{"attributes": {"identifier": "com.exemple.temoin", "seedId": "T"}}]}
        widgets = {"data": [{"attributes": {"identifier": "com.exemple.temoin.widgets", "seedId": "T"}}]}
        client = FakeClient([
            ("GET", "/bundleIds?", existing),
            ("GET", "/bundleIds?", widgets),
            ("GET", "/apps?", {"data": []}),
            ("GET", "/apps?", asc.ApiError(503, "maintenance")),
            ("GET", "/apps?", {"data": [{"id": "app1"}]}),
        ])
        naps = []
        asc.prepare(client, {"APP_BUNDLE_ID": "com.exemple.temoin", "APP_TEAM_ID": "", "APP_WAIT_MINUTES": "5"}, sleep=naps.append)
        self.assertEqual(naps, [30, 30])

class TesterTests(unittest.TestCase):
    def test_adds_account_holder_to_new_internal_group(self):
        client = FakeClient([
            ("GET", "/apps?", {"data": [{"id": "app1"}]}),
            ("GET", "/apps/app1/betaGroups", {"data": []}),
            ("POST", "/betaGroups", {"data": {"id": "grp1"}}),
            ("GET", "/users?", {"data": [{"attributes": {"username": "titulaire@example.com", "firstName": "A", "lastName": "B"}}]}),
            ("POST", "/betaTesters", {"data": {"id": "t1"}}),
        ])
        asc.add_testers(client, {"APP_BUNDLE_ID": "com.exemple.temoin", "TESTER_EMAIL": ""})
        group_body = [c for c in client.calls if c[1] == "/betaGroups"][0][2]
        self.assertTrue(group_body["data"]["attributes"]["isInternalGroup"])
        self.assertTrue(group_body["data"]["attributes"]["hasAccessToAllBuilds"])
        tester_body = [c for c in client.calls if c[1] == "/betaTesters"][0][2]
        self.assertEqual(tester_body["data"]["attributes"]["email"], "titulaire@example.com")
        self.assertEqual(tester_body["data"]["relationships"]["betaGroups"]["data"][0]["id"], "grp1")

    def test_existing_tester_is_linked_to_group(self):
        client = FakeClient([
            ("GET", "/apps?", {"data": [{"id": "app1"}]}),
            ("GET", "/apps/app1/betaGroups", {"data": [{"id": "grp1", "attributes": {"name": asc.GROUP_NAME, "isInternalGroup": True}}]}),
            ("POST", "/betaTesters", asc.ApiError(409, "exists")),
            ("GET", "/betaTesters?", {"data": [{"id": "t9"}]}),
            ("POST", "/betaGroups/grp1/relationships/betaTesters", {}),
        ])
        asc.add_testers(client, {"APP_BUNDLE_ID": "com.exemple.temoin", "TESTER_EMAIL": "moi@example.com"})
        link = client.calls[-1]
        self.assertEqual(link[2], {"data": [{"type": "betaTesters", "id": "t9"}]})


class InviteTests(unittest.TestCase):
    def test_status_and_invitation(self):
        group = {"data": [{"id": "grp1", "attributes": {"name": asc.GROUP_NAME, "isInternalGroup": True}}]}
        testers = {"data": [{"id": "t1", "attributes": {"email": "titulaire@example.com", "state": "INVITED"}}]}
        client = FakeClient([
            # add_testers
            ("GET", "/apps?", {"data": [{"id": "app1"}]}),
            ("GET", "/apps/app1/betaGroups", group),
            ("GET", "/users?", {"data": [{"attributes": {"username": "titulaire@example.com"}}]}),
            ("POST", "/betaTesters", asc.ApiError(409, "exists")),
            ("GET", "/betaTesters?", {"data": [{"id": "t1"}]}),
            ("POST", "/betaGroups/grp1/relationships/betaTesters", asc.ApiError(409, "already")),
            # status
            ("GET", "/apps?", {"data": [{"id": "app1"}]}),
            ("GET", "/apps/app1/betaGroups", group),
            ("GET", "/builds?", {"data": [{"id": "b7", "attributes": {"version": "7", "processingState": "VALID", "uploadedDate": "2026-11-28T09:10:12Z"}}]}),
            ("GET", "/builds/b7/buildBetaDetail", {"data": {"attributes": {"internalBuildState": "IN_BETA_TESTING"}}}),
            ("GET", "/betaGroups/grp1/betaTesters", testers),
            # invite
            ("GET", "/betaGroups/grp1/betaTesters", testers),
            ("POST", "/betaTesterInvitations", {"data": {"id": "inv1"}}),
        ])
        asc.invite(client, {"APP_BUNDLE_ID": "com.exemple.temoin", "TESTER_EMAIL": ""})
        invitation = client.calls[-1]
        self.assertEqual(invitation[1], "/betaTesterInvitations")
        self.assertEqual(invitation[2]["data"]["relationships"]["betaTester"]["data"]["id"], "t1")
        self.assertEqual(asc.mask("titulaire@example.com"), "t***@example.com")


if __name__ == "__main__":
    unittest.main()
