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
        asc.prepare(client, {"LIGNE_BUNDLE_ID": "com.exemple.ligne", "LIGNE_TEAM_ID": ""})
        posted = [c[2]["data"]["attributes"]["identifier"] for c in client.calls if c[0] == "POST"]
        self.assertEqual(posted, ["com.exemple.ligne", "com.exemple.ligne.widgets"])
        with open(self.env_file.name, encoding="utf-8") as handle:
            content = handle.read()
        self.assertIn("LIGNE_TEAM_ID=TEAM123456", content)
        self.assertIn("LIGNE_BUNDLE_ID=com.exemple.ligne", content)

    def test_existing_ids_are_reused(self):
        existing = {"data": [{"attributes": {"identifier": "com.exemple.ligne", "seedId": "ABCDE12345"}}]}
        widgets = {"data": [{"attributes": {"identifier": "com.exemple.ligne.widgets", "seedId": "ABCDE12345"}}]}
        client = FakeClient([
            ("GET", "/bundleIds?", existing),
            ("GET", "/bundleIds?", widgets),
            ("GET", "/apps?", {"data": [{"id": "app1"}]}),
        ])
        asc.prepare(client, {"LIGNE_BUNDLE_ID": "com.exemple.ligne", "LIGNE_TEAM_ID": ""})
        self.assertFalse([c for c in client.calls if c[0] == "POST"])

    def test_sign_in_with_apple_is_enabled_once(self):
        existing = {"data": [{"id": "BID1", "attributes": {"identifier": "com.exemple.ligne", "seedId": "T"}}]}
        widgets = {"data": [{"id": "BID2", "attributes": {"identifier": "com.exemple.ligne.widgets", "seedId": "T"}}]}
        client = FakeClient([
            ("GET", "/bundleIds?", existing),
            ("GET", "/bundleIds?", widgets),
            ("GET", "/bundleIds/BID1/bundleIdCapabilities", {"data": [{"attributes": {"capabilityType": "PUSH_NOTIFICATIONS"}}]}),
            ("POST", "/bundleIdCapabilities", {"data": {}}),
            ("GET", "/apps?", {"data": [{"id": "app1"}]}),
        ])
        asc.prepare(client, {"LIGNE_BUNDLE_ID": "com.exemple.ligne", "LIGNE_TEAM_ID": ""})
        posted = [c[2] for c in client.calls if c[0] == "POST"]
        self.assertEqual(len(posted), 1, "les notifications étaient déjà actives")
        self.assertEqual(posted[0]["data"]["attributes"]["capabilityType"], "APPLE_ID_AUTH")
        self.assertEqual(posted[0]["data"]["relationships"]["bundleId"]["data"]["id"], "BID1")

        # Déjà actif : rien n'est envoyé.
        client = FakeClient([
            ("GET", "/bundleIds?", existing),
            ("GET", "/bundleIds?", widgets),
            ("GET", "/bundleIds/BID1/bundleIdCapabilities", {"data": [{"attributes": {"capabilityType": "APPLE_ID_AUTH"}},
                                                                       {"attributes": {"capabilityType": "PUSH_NOTIFICATIONS"}}]}),
            ("GET", "/apps?", {"data": [{"id": "app1"}]}),
        ])
        asc.prepare(client, {"LIGNE_BUNDLE_ID": "com.exemple.ligne", "LIGNE_TEAM_ID": ""})
        self.assertFalse([c for c in client.calls if c[0] == "POST"])
        self.assertFalse([c for c in client.calls if "limit" in c[1] and "Capabilities" in c[1]],
                         "Apple refuse « limit » sur cette liste")

        # Liste illisible : un avertissement, pas un échec du build.
        client = FakeClient([
            ("GET", "/bundleIds?", existing),
            ("GET", "/bundleIds?", widgets),
            ("GET", "/bundleIds/BID1/bundleIdCapabilities", asc.ApiError(400, "PARAMETER_ERROR")),
            ("GET", "/apps?", {"data": [{"id": "app1"}]}),
        ])
        asc.prepare(client, {"LIGNE_BUNDLE_ID": "com.exemple.ligne", "LIGNE_TEAM_ID": ""})

    def test_missing_app_record_stops_with_instructions(self):
        existing = {"data": [{"attributes": {"identifier": "com.exemple.ligne", "seedId": "T"}}]}
        widgets = {"data": [{"attributes": {"identifier": "com.exemple.ligne.widgets", "seedId": "T"}}]}
        client = FakeClient([
            ("GET", "/bundleIds?", existing),
            ("GET", "/bundleIds?", widgets),
            ("GET", "/apps?", {"data": []}),
        ])
        with self.assertRaises(SystemExit):
            asc.prepare(client, {"LIGNE_BUNDLE_ID": "com.exemple.ligne", "LIGNE_TEAM_ID": ""})


class TesterTests(unittest.TestCase):
    def test_adds_account_holder_to_new_internal_group(self):
        client = FakeClient([
            ("GET", "/apps?", {"data": [{"id": "app1"}]}),
            ("GET", "/apps/app1/betaGroups", {"data": []}),
            ("POST", "/betaGroups", {"data": {"id": "grp1"}}),
            ("GET", "/users?", {"data": [{"attributes": {"username": "titulaire@example.com", "firstName": "A", "lastName": "B"}}]}),
            ("POST", "/betaTesters", {"data": {"id": "t1"}}),
        ])
        asc.add_testers(client, {"LIGNE_BUNDLE_ID": "com.exemple.ligne", "TESTER_EMAIL": ""})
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
        asc.add_testers(client, {"LIGNE_BUNDLE_ID": "com.exemple.ligne", "TESTER_EMAIL": "moi@example.com"})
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
        asc.invite(client, {"LIGNE_BUNDLE_ID": "com.exemple.ligne", "TESTER_EMAIL": ""})
        invitation = client.calls[-1]
        self.assertEqual(invitation[1], "/betaTesterInvitations")
        self.assertEqual(invitation[2]["data"]["relationships"]["betaTester"]["data"]["id"], "t1")
        self.assertEqual(asc.mask("titulaire@example.com"), "t***@example.com")



class AppInfoTests(unittest.TestCase):
    def setUp(self):
        os.environ.pop("GITHUB_STEP_SUMMARY", None)

    def env(self):
        return {"LIGNE_BUNDLE_ID": "com.exemple.ligne", "APP_NAME": "Mon Réseau IDF", "ACCOUNT_HOST": "1-2-3-4.sslip.io"}

    def test_name_and_privacy_url_are_set_in_each_language(self):
        client = FakeClient([
            ("GET", "/apps?", {"data": [{"id": "app1"}]}),
            ("GET", "/apps/app1/appInfos", {"data": [
                {"id": "live", "attributes": {"state": "READY_FOR_DISTRIBUTION"}},
                {"id": "info1", "attributes": {"state": "PREPARE_FOR_SUBMISSION"}},
            ]}),
            ("GET", "/appInfos/info1/appInfoLocalizations", {"data": [
                {"id": "fr", "attributes": {"locale": "fr-FR", "name": "Ligne IDF", "privacyPolicyUrl": None}},
                {"id": "en", "attributes": {"locale": "en-US", "name": "Mon Réseau IDF",
                                            "privacyPolicyUrl": "https://1-2-3-4.sslip.io/confidentialite"}},
            ]}),
            ("PATCH", "/appInfoLocalizations/fr", {"data": {}}),
        ])
        lines = asc.app_info(client, self.env())
        patch = [c for c in client.calls if c[0] == "PATCH"]
        self.assertEqual(len(patch), 1, "la langue déjà à jour n'est pas touchée")
        self.assertEqual(patch[0][2]["data"]["attributes"], {
            "name": "Mon Réseau IDF", "privacyPolicyUrl": "https://1-2-3-4.sslip.io/confidentialite"})
        self.assertFalse([c for c in client.calls if "/appInfos/live/" in c[1]], "fiche en ligne : figée")
        self.assertEqual(len(lines), 2)

    def test_name_taken_keeps_privacy_url(self):
        client = FakeClient([
            ("GET", "/apps?", {"data": [{"id": "app1"}]}),
            ("GET", "/apps/app1/appInfos", {"data": [{"id": "info1", "attributes": {"state": "PREPARE_FOR_SUBMISSION"}}]}),
            ("GET", "/appInfos/info1/appInfoLocalizations", {"data": [
                {"id": "fr", "attributes": {"locale": "fr-FR", "name": "Ligne IDF", "privacyPolicyUrl": None}}]}),
            ("PATCH", "/appInfoLocalizations/fr", asc.ApiError(409, "ENTITY_ERROR.ATTRIBUTE.INVALID.DUPLICATE")),
            ("PATCH", "/appInfoLocalizations/fr", {"data": {}}),
        ])
        lines = asc.app_info(client, self.env())
        last = [c for c in client.calls if c[0] == "PATCH"][-1]
        self.assertEqual(last[2]["data"]["attributes"], {"privacyPolicyUrl": "https://1-2-3-4.sslip.io/confidentialite"})
        self.assertIn("nom refusé", lines[0])


class StoreListingTests(unittest.TestCase):
    def setUp(self):
        os.environ.pop("GITHUB_STEP_SUMMARY", None)

    def test_listing_texts_categories_age_and_notes(self):
        fiche = {"contentRights": "USES_THIRD_PARTY_CONTENT", "copyright": "2026 N0thyTV", "description": "Desc",
                 "keywords": "metro,rer", "promotionalText": "Promo", "subtitle": "Guidage", "primaryCategory": "NAVIGATION",
                 "secondaryCategory": "TRAVEL", "reviewNotes": "Notes"}
        client = FakeClient([
            ("GET", "/apps?", {"data": [{"id": "app1"}]}),
            ("PATCH", "/apps/app1", {"data": {}}),
            ("GET", "/apps/app1/appStoreVersions", {"data": [
                {"id": "v0", "attributes": {"appStoreState": "READY_FOR_SALE"}},
                {"id": "v1", "attributes": {"appStoreState": "PREPARE_FOR_SUBMISSION", "copyright": None}},
            ]}),
            ("PATCH", "/appStoreVersions/v1", {"data": {}}),
            ("GET", "/appStoreVersions/v1/appStoreVersionLocalizations", {"data": [
                {"id": "l1", "attributes": {"locale": "fr-FR", "description": None, "keywords": "metro,rer"}}]}),
            ("PATCH", "/appStoreVersionLocalizations/l1", {"data": {}}),
            ("GET", "/apps/app1/appInfos", {"data": [{"id": "i1", "attributes": {"state": "PREPARE_FOR_SUBMISSION"}}]}),
            ("PATCH", "/appInfos/i1", {"data": {}}),
            ("GET", "/appInfos/i1/appInfoLocalizations", {"data": [{"id": "il1", "attributes": {"subtitle": None}}]}),
            ("PATCH", "/appInfoLocalizations/il1", {"data": {}}),
            ("GET", "/appInfos/i1/ageRatingDeclaration", {"data": {"id": "a1", "attributes": {
                "violenceRealistic": None, "gambling": None, "userGeneratedContent": None, "contests": "NONE",
                "sharedLocation": None}}}),
            ("PATCH", "/ageRatingDeclarations/a1", {"data": {}}),
            ("GET", "/appStoreVersions/v1/appStoreReviewDetail", {"data": None}),
            ("POST", "/appStoreReviewDetails", {"data": {}}),
            # Prix, disponibilité et build déjà réglés : rien n'est modifié.
            ("GET", "/apps/app1/appPriceSchedule", {"data": {"id": "app1"}}),
            ("GET", "/appPriceSchedules/app1/manualPrices", {"data": [{"id": "prix1"}]}),
            ("GET", "/apps/app1/appAvailabilityV2", {"data": {"id": "dispo1"}}),
            ("GET", "/builds?", {"data": [{"id": "b34", "attributes": {"version": "34"}}]}),
            ("GET", "/appStoreVersions/v1/build", {"data": {"id": "b34"}}),
        ])
        lines = asc.store_listing(client, {"LIGNE_BUNDLE_ID": "com.exemple.ligne", "ACCOUNT_HOST": "h.sslip.io"}, fiche)
        self.assertIn("- Prix : déjà choisi", lines)
        self.assertIn("- Build : 34 (le plus récent)", lines)
        calls = {(c[0], c[1].split("?")[0]): c[2] for c in client.calls}
        texts = calls[("PATCH", "/appStoreVersionLocalizations/l1")]["data"]["attributes"]
        self.assertEqual(texts, {"description": "Desc", "promotionalText": "Promo", "supportUrl": "https://h.sslip.io/support"},
                         "les mots-clés déjà à jour ne sont pas renvoyés")
        age = calls[("PATCH", "/ageRatingDeclarations/a1")]["data"]["attributes"]
        self.assertEqual(age, {"violenceRealistic": "NONE", "gambling": False, "userGeneratedContent": False})
        self.assertTrue(any("sharedLocation" in line for line in lines), "partage de position : laissé au développeur")
        categories = calls[("PATCH", "/appInfos/i1")]["data"]["relationships"]
        self.assertEqual(categories["primaryCategory"]["data"]["id"], "NAVIGATION")
        self.assertEqual(calls[("POST", "/appStoreReviewDetails")]["data"]["attributes"]["notes"], "Notes")


class ReleaseSetupTests(unittest.TestCase):
    def test_free_worldwide_and_newest_build(self):
        version = {"id": "v1", "attributes": {"versionString": "1.0"}}
        client = FakeClient([
            ("GET", "/apps/app1/appPriceSchedule", asc.ApiError(404, "{}")),
            ("GET", "/apps/app1/appPricePoints", {"data": [
                {"id": "pp-0", "attributes": {"customerPrice": "0.0"}},
                {"id": "pp-1", "attributes": {"customerPrice": "0.29"}}]}),
            ("POST", "/appPriceSchedules", {"data": {}}),
            ("GET", "/apps/app1/appAvailabilityV2", asc.ApiError(404, "{}")),
            ("GET", "/territories?", {"data": [{"id": "FRA"}, {"id": "CHN"}, {"id": "USA"}]}),
            ("POST", "https://api.appstoreconnect.apple.com/v2/appAvailabilities", {"data": {}}),
            ("GET", "/builds?", {"data": [{"id": "b35", "attributes": {"version": "35"}}]}),
            ("GET", "/appStoreVersions/v1/build", {"data": {"id": "b34"}}),
            ("PATCH", "/appStoreVersions/v1/relationships/build", {}),
        ])
        lines = []
        asc.release_setup(client, "app1", version, lines)
        posts = {c[1]: c[2] for c in client.calls if c[0] in ("POST", "PATCH")}
        price = posts["/appPriceSchedules"]
        self.assertEqual(price["data"]["relationships"]["baseTerritory"]["data"]["id"], "FRA")
        self.assertEqual(price["included"][0]["relationships"]["appPricePoint"]["data"]["id"], "pp-0", "le palier gratuit")
        places = posts["https://api.appstoreconnect.apple.com/v2/appAvailabilities"]
        included = {i["relationships"]["territory"]["data"]["id"]: i["attributes"]["available"] for i in places["included"]}
        self.assertEqual(included, {"FRA": True, "CHN": False, "USA": True}, "chaque pays, la Chine marquée non disponible")
        self.assertTrue(places["data"]["attributes"]["availableInNewTerritories"])
        self.assertEqual(len(places["data"]["relationships"]["territoryAvailabilities"]["data"]), 3)
        self.assertEqual(posts["/appStoreVersions/v1/relationships/build"], {"data": {"type": "builds", "id": "b35"}})
        builds_query = next(c[1] for c in client.calls if c[1].startswith("/builds?"))
        self.assertIn("preReleaseVersion.version%5D=1.0", builds_query)
        self.assertEqual(lines, ["- Prix : gratuite", "- Disponibilité : 2 pays et régions (tous sauf la Chine continentale)",
                                 "- Build : 35 choisi pour l'examen"])

    def test_an_error_does_not_stop_the_other_steps(self):
        version = {"id": "v1", "attributes": {"versionString": "1.0"}}
        client = FakeClient([
            ("GET", "/apps/app1/appPriceSchedule", asc.ApiError(403, "interdit")),
            ("GET", "/apps/app1/appAvailabilityV2", {"data": {"id": "d1"}}),
            ("GET", "/builds?", {"data": []}),
        ])
        lines = []
        asc.release_setup(client, "app1", version, lines)
        self.assertEqual(lines[0], "- Prix : à régler dans App Store Connect (403)")
        self.assertEqual(lines[1], "- Disponibilité : déjà choisie")
        self.assertIn("aucun build valide", lines[2])


class ScreenshotTests(unittest.TestCase):
    def setUp(self):
        os.environ.pop("GITHUB_STEP_SUMMARY", None)
        self.folder = tempfile.mkdtemp()
        for name in ("2-itineraires.png", "1-accueil.png"):
            with open(os.path.join(self.folder, name), "wb") as handle:
                handle.write(b"PNG" + name.encode())

    def test_screenshots_replace_the_set(self):
        client = FakeClient([
            ("GET", "/apps?", {"data": [{"id": "app1"}]}),
            ("GET", "/apps/app1/appStoreVersions", {"data": [{"id": "v1", "attributes": {"appStoreState": "PREPARE_FOR_SUBMISSION"}}]}),
            ("GET", "/appStoreVersions/v1/appStoreVersionLocalizations", {"data": [{"id": "l1", "attributes": {"locale": "fr-FR"}}]}),
            ("GET", "/appStoreVersionLocalizations/l1/appScreenshotSets", {"data": [
                {"id": "s1", "attributes": {"screenshotDisplayType": "APP_IPHONE_67"}}]}),
            ("GET", "/appScreenshotSets/s1/appScreenshots", {"data": [{"id": "old1"}]}),
            ("DELETE", "/appScreenshots/old1", {}),
            ("POST", "/appScreenshots", {"data": {"id": "n1", "attributes": {"uploadOperations": [
                {"method": "PUT", "url": "https://upload/1", "offset": 0, "length": 5, "requestHeaders": []}]}}}),
            ("PATCH", "/appScreenshots/n1", {"data": {}}),
            ("POST", "/appScreenshots", {"data": {"id": "n2", "attributes": {"uploadOperations": []}}}),
            ("PATCH", "/appScreenshots/n2", {"data": {}}),
            ("GET", "/appScreenshots/n1", processing("UPLOAD_COMPLETE")),
            ("GET", "/appScreenshots/n2", processing("COMPLETE")),
            ("GET", "/appScreenshots/n1", processing("COMPLETE")),
        ])
        sent, pauses = [], []
        lines = asc.screenshots(client, {"LIGNE_BUNDLE_ID": "com.exemple.ligne"}, self.folder,
                                sender=lambda operation, data: sent.append((operation["url"], data[:5])),
                                sleep=pauses.append)
        names = [c[2]["data"]["attributes"]["fileName"] for c in client.calls if c[0] == "POST"]
        self.assertEqual(names, ["1-accueil.png", "2-itineraires.png"], "dans l'ordre des noms")
        self.assertEqual(sent, [("https://upload/1", b"PNG1-")])
        checksum = [c[2] for c in client.calls if c[0] == "PATCH"][0]["data"]["attributes"]
        self.assertTrue(checksum["uploaded"])
        self.assertEqual(len(checksum["sourceFileChecksum"]), 32)
        self.assertIn("2 captures", lines[0])
        self.assertEqual(len(pauses), 1, "une pause, le temps qu'Apple traite la première")
        self.assertEqual(len(lines), 1)

    def test_refused_screenshot_fails_with_reason(self):
        client = FakeClient([
            ("GET", "/appScreenshots/n1", processing("FAILED", [{"code": "IMAGE_INCORRECT_DIMENSIONS",
                                                                  "description": "Dimensions incorrectes"}])),
            ("GET", "/appScreenshots/n2", processing("COMPLETE")),
        ])
        pending, refused = asc.wait_processed(client, {"n1": "fr-FR/1-accueil.png", "n2": "fr-FR/2-itineraires.png"},
                                              sleep=lambda _: None)
        self.assertEqual(pending, [])
        self.assertEqual(refused, ["fr-FR/1-accueil.png : Dimensions incorrectes"])

    def test_still_processing_after_waiting(self):
        client = FakeClient([("GET", "/appScreenshots/n1", processing("UPLOAD_COMPLETE")) for _ in range(3)])
        pending, refused = asc.wait_processed(client, {"n1": "fr-FR/1-accueil.png"}, sleep=lambda _: None, attempts=3)
        self.assertEqual((pending, refused), (["fr-FR/1-accueil.png"], []))


def processing(state, errors=None):
    return {"data": {"attributes": {"assetDeliveryState": {"state": state, "errors": errors or []}}}}

if __name__ == "__main__":
    unittest.main()
