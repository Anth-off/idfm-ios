"""Tests de scripts/asc.py avec un faux App Store Connect (aucun appel réseau)."""

import contextlib
import io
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


class WaitTests(unittest.TestCase):
    ENV = {"APP_BUNDLE_ID": "com.exemple.temoin", "BUILD_VERSION": "8.1"}

    def setUp(self):
        os.environ.pop("GITHUB_STEP_SUMMARY", None)

    @staticmethod
    def build(state):
        return {"data": [{"id": "b8", "attributes": {"version": "8.1", "processingState": state, "uploadedDate": "2026-12-03T11:10:00Z"}}]}

    @staticmethod
    def beta(state):
        return {"data": {"attributes": {"internalBuildState": state}}}

    def status_calls(self, state, beta):
        group = {"data": [{"id": "grp1", "attributes": {"name": asc.GROUP_NAME, "isInternalGroup": True}}]}
        return [
            ("GET", "/apps?", {"data": [{"id": "app1"}]}),
            ("GET", "/apps/app1/betaGroups", group),
            ("GET", "/builds?", self.build(state)),
            ("GET", "/builds/b8/buildBetaDetail", self.beta(beta)),
            ("GET", "/betaGroups/grp1/betaTesters", {"data": []}),
        ]

    def test_waits_until_build_is_ready_to_test(self):
        client = FakeClient([
            ("GET", "/apps?", {"data": [{"id": "app1"}]}),
            ("GET", "/builds?", {"data": []}),
            ("GET", "/apps/app1/buildUploads", {"data": [{"attributes": {"cfBundleVersion": "8.1", "state": {"state": "PROCESSING"}}}]}),
            ("GET", "/builds?", asc.ApiError(503, "maintenance")),
            ("GET", "/builds?", self.build("PROCESSING")),
            ("GET", "/builds?", self.build("VALID")),
            ("GET", "/builds/b8/buildBetaDetail", self.beta("PROCESSING")),
            ("GET", "/builds?", self.build("VALID")),
            ("GET", "/builds/b8/buildBetaDetail", self.beta("IN_BETA_TESTING")),
            *self.status_calls("VALID", "IN_BETA_TESTING"),
            ("GET", "/betaGroups/grp1/betaTesters", {"data": [
                {"id": "t1", "attributes": {"email": "titulaire@example.com", "state": "NOT_INVITED"}},
                {"id": "t2", "attributes": {"email": "autre@example.com", "state": "INSTALLED"}},
            ]}),
            ("POST", "/betaTesterInvitations", {"data": {"id": "inv1"}}),
        ])
        naps = []
        result = asc.wait_for_build(client, dict(self.ENV), sleep=naps.append, clock=lambda: 0)
        self.assertEqual(result, ("VALID", "IN_BETA_TESTING"))
        self.assertEqual(naps, [60] * 4)
        self.assertIn("filter%5Bversion%5D=8.1", client.calls[1][1])
        invitations = [c for c in client.calls if c[1] == "/betaTesterInvitations"]
        self.assertEqual(len(invitations), 1)
        self.assertEqual(invitations[0][2]["data"]["relationships"]["betaTester"]["data"]["id"], "t1")

    def test_refused_build_fails(self):
        client = FakeClient([
            ("GET", "/apps?", {"data": [{"id": "app1"}]}),
            ("GET", "/builds?", self.build("INVALID")),
            *self.status_calls("INVALID", "PROCESSING_EXCEPTION"),
        ])
        with self.assertRaises(SystemExit):
            asc.wait_for_build(client, dict(self.ENV), sleep=lambda _: self.fail("attente inutile"), clock=lambda: 0)

    def test_stops_waiting_after_the_deadline(self):
        times = iter([0, 0, 3000])
        client = FakeClient([
            ("GET", "/apps?", {"data": [{"id": "app1"}]}),
            ("GET", "/builds?", self.build("PROCESSING")),
            ("GET", "/builds?", self.build("PROCESSING")),
            *self.status_calls("PROCESSING", "PROCESSING"),
        ])
        naps = []
        env = dict(self.ENV, BUILD_WAIT_MINUTES="40")
        result = asc.wait_for_build(client, env, sleep=naps.append, clock=lambda: next(times))
        self.assertEqual(result, ("PROCESSING", None))
        self.assertEqual(naps, [60])

    def no_build_status(self):
        group = {"data": [{"id": "grp1", "attributes": {"name": asc.GROUP_NAME, "isInternalGroup": True}}]}
        return [
            ("GET", "/apps?", {"data": [{"id": "app1"}]}),
            ("GET", "/apps/app1/betaGroups", group),
            ("GET", "/builds?", {"data": []}),
            ("GET", "/betaGroups/grp1/betaTesters", {"data": []}),
        ]

    def test_refused_upload_reports_apple_reason(self):
        refused = {"data": [
            {"attributes": {"cfBundleVersion": "7.1", "state": {"state": "COMPLETE"}}},
            {"attributes": {"cfBundleVersion": "8.1", "state": {"state": "FAILED", "errors": [
                {"code": "ITMS-90626", "description": "Invalid Siri Support"},
            ]}}},
        ]}
        client = FakeClient([
            ("GET", "/apps?", {"data": [{"id": "app1"}]}),
            ("GET", "/builds?", {"data": []}),
            ("GET", "/apps/app1/buildUploads", asc.ApiError(400, "filtre inconnu")),
            ("GET", "/apps/app1/buildUploads", refused),
            *self.no_build_status(),
        ])
        output = io.StringIO()
        with contextlib.redirect_stdout(output), self.assertRaises(SystemExit):
            asc.wait_for_build(client, dict(self.ENV), sleep=lambda _: self.fail("attente inutile"), clock=lambda: 0)
        self.assertIn("ITMS-90626 : Invalid Siri Support", output.getvalue())

    def test_missing_build_fails_after_a_while(self):
        times = iter([0, 0, 1000])
        client = FakeClient([
            ("GET", "/apps?", {"data": [{"id": "app1"}]}),
            ("GET", "/builds?", {"data": []}),
            ("GET", "/apps/app1/buildUploads", asc.ApiError(404, "inconnu")),
            ("GET", "/builds?", {"data": []}),
            *self.no_build_status(),
        ])
        naps = []
        with contextlib.redirect_stdout(io.StringIO()), self.assertRaises(SystemExit):
            asc.wait_for_build(client, dict(self.ENV), sleep=naps.append, clock=lambda: next(times))
        self.assertEqual(naps, [60])
        self.assertEqual([c[1] for c in client.calls].count("/apps/app1/buildUploads?filter%5BcfBundleVersion%5D=8.1&limit=20"), 1)


if __name__ == "__main__":
    unittest.main()
