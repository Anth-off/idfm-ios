"""Tests de scripts/asc.py avec un faux App Store Connect (aucun appel réseau)."""

import contextlib
import io
import json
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
        self.env_file.close()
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
        self.assertNotIn(self.env()["ACCOUNT_HOST"], " ".join(lines))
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
        self.assertNotIn(self.env()["ACCOUNT_HOST"], " ".join(lines))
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
                "sharedLocation": None, "kidsAgeBand": None, "socialMediaAgeRestricted": None,
                "brandNewQuestion": None}}}),
            ("PATCH", "/ageRatingDeclarations/a1", {"data": {}}),
            ("GET", "/appStoreVersions/v1/appStoreReviewDetail", {"data": None}),
            ("POST", "/appStoreReviewDetails", {"data": {}}),
            # Prix et disponibilité déjà réglés : rien n'est modifié. Le build n'est pas choisi par la fiche.
            ("GET", "/apps/app1/appPriceSchedule", {"data": {"id": "app1"}}),
            ("GET", "/appPriceSchedules/app1/manualPrices", {"data": [{"id": "prix1"}]}),
            ("GET", "/apps/app1/appAvailabilityV2", {"data": {"id": "dispo1"}}),
        ])
        lines = asc.store_listing(client, {"LIGNE_BUNDLE_ID": "com.exemple.ligne", "ACCOUNT_HOST": "h.sslip.io"}, fiche)
        self.assertIn("- Prix : déjà choisi", lines)
        self.assertFalse([c for c in client.calls if "/build" in c[1]], "la fiche ne touche pas au build")
        calls = {(c[0], c[1].split("?")[0]): c[2] for c in client.calls}
        texts = calls[("PATCH", "/appStoreVersionLocalizations/l1")]["data"]["attributes"]
        self.assertEqual(texts, {"description": "Desc", "promotionalText": "Promo", "supportUrl": "https://h.sslip.io/support"},
                         "les mots-clés déjà à jour ne sont pas renvoyés")
        age = calls[("PATCH", "/ageRatingDeclarations/a1")]["data"]["attributes"]
        self.assertEqual(age, {"violenceRealistic": "NONE", "gambling": False, "userGeneratedContent": False,
                               "socialMediaAgeRestricted": False, "sharedLocation": True},
                         "trajet partagé avec un proche : partage de position déclaré")
        left = [line for line in lines if "à compléter" in line]
        self.assertEqual(left, ["- Classification par âge, à compléter dans App Store Connect : brandNewQuestion"],
                         "les champs facultatifs (kidsAgeBand…) ne sont pas réclamés ; une question inconnue l'est")
        categories = calls[("PATCH", "/appInfos/i1")]["data"]["relationships"]
        self.assertEqual(categories["primaryCategory"]["data"]["id"], "NAVIGATION")
        self.assertEqual(calls[("POST", "/appStoreReviewDetails")]["data"]["attributes"]["notes"], "Notes")


class ReleaseSetupTests(unittest.TestCase):
    def test_free_and_worldwide(self):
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
        self.assertEqual(lines, ["- Prix : gratuite", "- Disponibilité : 2 pays et régions (tous sauf la Chine continentale)"])

    def test_an_error_does_not_stop_the_other_steps(self):
        version = {"id": "v1", "attributes": {"versionString": "1.0"}}
        client = FakeClient([
            ("GET", "/apps/app1/appPriceSchedule", asc.ApiError(403, "interdit")),
            ("GET", "/apps/app1/appAvailabilityV2", {"data": {"id": "d1"}}),
        ])
        lines = []
        asc.release_setup(client, "app1", version, lines)
        self.assertEqual(lines, ["- Prix : à régler dans App Store Connect (403)", "- Disponibilité : déjà choisie"])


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


def built(number, state="VALID", version="1.0"):
    return {"data": [{"id": f"b{number}", "attributes": {"version": str(number), "processingState": state}}],
            "included": [{"type": "preReleaseVersions", "id": "p1", "attributes": {"version": version}}]}


class BuildReadyTests(unittest.TestCase):
    """Après l'envoi : note TestFlight, build de la version App Store, envoi à Apple."""

    ENV = {"LIGNE_BUNDLE_ID": "com.exemple.ligne"}

    def setUp(self):
        os.environ.pop("GITHUB_STEP_SUMMARY", None)

    def test_waits_for_apple_then_returns_the_build_and_its_version(self):
        client = FakeClient([
            ("GET", "/builds?", {"data": []}),  # pas encore visible
            ("GET", "/builds?", built(52, state="PROCESSING")),
            ("GET", "/builds?", built(52)),
        ])
        waits = []
        build = asc.wait_build(client, "app1", "52", sleep=waits.append)
        self.assertEqual((build["id"], build["versionString"]), ("b52", "1.0"))
        self.assertEqual(waits, [30, 30])
        self.assertIn("filter%5Bversion%5D=52", client.calls[0][1])

    def test_test_build_is_only_labelled(self):
        client = FakeClient([
            ("GET", "/apps?", {"data": [{"id": "app1"}]}),
            ("GET", "/builds?", built(52)),
            ("GET", "/builds/b52/betaBuildLocalizations", {"data": []}),
            ("POST", "/betaBuildLocalizations", {"data": {}}),
        ])
        asc.build_ready(client, {**self.ENV, "APPSTORE": "false"}, "52", sleep=lambda _: None)
        note = client.calls[-1][2]["data"]
        self.assertEqual(note["attributes"]["locale"], "fr-FR")
        self.assertTrue(note["attributes"]["whatsNew"].startswith("Version de test, avec les outils de debug"))
        self.assertIn("Tester les abonnements", note["attributes"]["whatsNew"])
        self.assertFalse([c for c in client.calls if "appStoreVersions" in c[1]], "la version App Store n'est pas touchée")

    def test_app_store_build_is_chosen_for_the_version_in_preparation(self):
        client = FakeClient([
            ("GET", "/apps?", {"data": [{"id": "app1"}]}),
            ("GET", "/builds?", built(53)),
            ("GET", "/builds/b53/betaBuildLocalizations", {"data": [
                {"id": "n1", "attributes": {"locale": "fr-FR", "whatsNew": None}}]}),
            ("PATCH", "/betaBuildLocalizations/n1", {"data": {}}),
            ("GET", "/apps/app1/appStoreVersions", {"data": [
                {"id": "v1", "attributes": {"versionString": "1.0", "appStoreState": "PREPARE_FOR_SUBMISSION"}}]}),
            ("PATCH", "/appStoreVersions/v1/relationships/build", {}),
        ])
        lines = asc.build_ready(client, {**self.ENV, "APPSTORE": "true"}, "53", sleep=lambda _: None)
        calls = {(c[0], c[1]): c[2] for c in client.calls}
        self.assertTrue(calls[("PATCH", "/betaBuildLocalizations/n1")]["data"]["attributes"]["whatsNew"]
                        .startswith("Version App Store, sans les outils de debug"))
        self.assertEqual(calls[("PATCH", "/appStoreVersions/v1/relationships/build")], {"data": {"type": "builds", "id": "b53"}})
        self.assertIn("- Version 1.0 de l'App Store : build 53 choisi pour la publication", lines)
        self.assertFalse([c for c in client.calls if "reviewSubmission" in c[1]], "pas d'envoi à Apple sans « soumettre »")

    def test_a_new_version_is_created_for_the_next_number(self):
        client = FakeClient([
            ("GET", "/apps/app1/appStoreVersions", {"data": [
                {"id": "v1", "attributes": {"versionString": "1.0", "appStoreState": "READY_FOR_SALE"}}]}),
            ("POST", "/appStoreVersions", {"data": {"id": "v2", "attributes": {"versionString": "1.1", "appStoreState": "PREPARE_FOR_SUBMISSION"}}}),
            ("PATCH", "/appStoreVersions/v2/relationships/build", {}),
        ])
        lines = []
        version = asc.choose_build(client, "app1", {"id": "b60", "versionString": "1.1", "attributes": {"version": "60"}}, lines)
        self.assertEqual(version["id"], "v2")
        self.assertTrue(version["created"])
        created = next(c[2] for c in client.calls if c[0] == "POST")
        self.assertEqual(created["data"]["attributes"], {"platform": "IOS", "versionString": "1.1"})
        self.assertIn("- Version 1.1 de l'App Store : build 60 choisi pour la publication", lines)

    def test_version_already_sent_to_apple_cannot_change_its_build(self):
        client = FakeClient([
            ("GET", "/apps/app1/appStoreVersions", {"data": [
                {"id": "v1", "attributes": {"versionString": "1.0", "appStoreState": "WAITING_FOR_REVIEW"}}]}),
        ])
        with self.assertRaises(SystemExit):
            asc.choose_build(client, "app1", {"id": "b54", "versionString": "1.0", "attributes": {"version": "54"}}, [])

    def test_new_build_replaces_the_one_waiting_for_review(self):
        os.environ["FICHE_PATH"] = "/nexiste/pas.json"  # la fiche n'est pas relue dans ce test
        try:
            client = FakeClient([
                ("GET", "/apps?", {"data": [{"id": "app1"}]}),
                ("GET", "/builds?", built(55)),
                ("GET", "/builds/b55/betaBuildLocalizations", {"data": []}),
                ("POST", "/betaBuildLocalizations", {"data": {}}),
                # Le build 53 attend la vérification : l'envoi est retiré…
                ("GET", "/reviewSubmissions?", {"data": [{"id": "s53", "attributes": {"state": "WAITING_FOR_REVIEW"}}]}),
                ("PATCH", "/reviewSubmissions/s53", {"data": {}}),
                ("GET", "/apps/app1/appStoreVersions", {"data": [
                    {"id": "v1", "attributes": {"versionString": "1.0", "appStoreState": "WAITING_FOR_REVIEW"}}]}),
                ("GET", "/apps/app1/appStoreVersions", {"data": [
                    {"id": "v1", "attributes": {"versionString": "1.0", "appStoreState": "DEVELOPER_REJECTED"}}]}),
                # … la version prend le build 55…
                ("GET", "/apps/app1/appStoreVersions", {"data": [
                    {"id": "v1", "attributes": {"versionString": "1.0", "appStoreState": "DEVELOPER_REJECTED"}}]}),
                ("PATCH", "/appStoreVersions/v1/relationships/build", {}),
                # … et repart chez Apple.
                ("GET", "/reviewSubmissions?", {"data": [{"id": "s53", "attributes": {"state": "COMPLETE"}}]}),
                ("POST", "/reviewSubmissions", {"data": {"id": "s55", "attributes": {"state": "READY_FOR_REVIEW"}}}),
                ("GET", "/reviewSubmissions/s55/items", {"data": []}),
                ("POST", "/reviewSubmissionItems", {"data": {}}),
                ("PATCH", "/reviewSubmissions/s55", {"data": {}}),
            ])
            waits = []
            lines = asc.build_ready(client, {**self.ENV, "APPSTORE": "true", "SOUMETTRE": "true"}, "55", sleep=waits.append)
        finally:
            os.environ.pop("FICHE_PATH", None)
        calls = [(c[0], c[1].split("?")[0], c[2]) for c in client.calls]
        self.assertIn(("PATCH", "/reviewSubmissions/s53",
                       {"data": {"type": "reviewSubmissions", "id": "s53", "attributes": {"canceled": True}}}), calls)
        self.assertIn("- Envoi précédent retiré de la vérification, pour être remplacé par ce build", lines)
        self.assertIn("- Version 1.0 de l'App Store : build 55 choisi pour la publication", lines)
        self.assertEqual(calls[-1][2]["data"]["attributes"], {"submitted": True})
        self.assertEqual(waits, [10], "attend que la version redevienne modifiable")

    def test_without_submit_the_waiting_review_is_left_alone(self):
        client = FakeClient([
            ("GET", "/apps?", {"data": [{"id": "app1"}]}),
            ("GET", "/builds?", built(55)),
            ("GET", "/builds/b55/betaBuildLocalizations", {"data": []}),
            ("POST", "/betaBuildLocalizations", {"data": {}}),
            ("GET", "/apps/app1/appStoreVersions", {"data": [
                {"id": "v1", "attributes": {"versionString": "1.0", "appStoreState": "WAITING_FOR_REVIEW"}}]}),
        ])
        with self.assertRaises(SystemExit):
            asc.build_ready(client, {**self.ENV, "APPSTORE": "true"}, "55", sleep=lambda _: None)
        self.assertFalse([c for c in client.calls if c[0] == "PATCH"], "rien n'est retiré sans « soumettre »")

    def test_submission_creates_adds_and_sends(self):
        client = FakeClient([
            ("GET", "/reviewSubmissions?", {"data": []}),
            ("POST", "/reviewSubmissions", {"data": {"id": "s1", "attributes": {"state": "READY_FOR_REVIEW"}}}),
            ("GET", "/reviewSubmissions/s1/items", {"data": []}),
            ("POST", "/reviewSubmissionItems", {"data": {}}),
            ("PATCH", "/reviewSubmissions/s1", {"data": {}}),
        ])
        lines = []
        self.assertTrue(asc.submit_for_review(client, "app1", {"id": "v1"}, lines))
        calls = {(c[0], c[1].split("?")[0]): c[2] for c in client.calls}
        self.assertEqual(calls[("POST", "/reviewSubmissions")]["data"]["attributes"], {"platform": "IOS"})
        item = calls[("POST", "/reviewSubmissionItems")]["data"]["relationships"]
        self.assertEqual(item["appStoreVersion"]["data"]["id"], "v1")
        self.assertEqual(item["reviewSubmission"]["data"]["id"], "s1")
        self.assertEqual(calls[("PATCH", "/reviewSubmissions/s1")]["data"]["attributes"], {"submitted": True})
        self.assertTrue(lines[0].startswith("- Envoi à Apple : fait"))

    def test_already_in_review_sends_nothing(self):
        client = FakeClient([("GET", "/reviewSubmissions?", {"data": [{"id": "s0", "attributes": {"state": "IN_REVIEW"}}]})])
        lines = []
        self.assertTrue(asc.submit_for_review(client, "app1", {"id": "v1"}, lines))
        self.assertEqual(len(client.calls), 1)

    def test_refusal_lists_what_is_missing_in_french(self):
        refusal = asc.ApiError(409, json.dumps({"errors": [{
            "code": "STATE_ERROR.ENTITY_STATE_INVALID", "detail": "This resource cannot be reviewed",
            "meta": {"associatedErrors": {
                "/v1/appStoreVersions/v1": [{"code": "ENTITY_ERROR.ATTRIBUTE.REQUIRED",
                                             "detail": "You must provide a value for the attribute 'contactPhone'"}],
                "/v1/apps/app1/appDataUsages": [{"code": "STATE_ERROR",
                                                 "detail": "You must publish your app privacy details"}],
            }}}]}))
        client = FakeClient([
            ("GET", "/reviewSubmissions?", {"data": [{"id": "s1", "attributes": {"state": "READY_FOR_REVIEW"}}]}),
            ("GET", "/reviewSubmissions/s1/items", {"data": []}),
            ("POST", "/reviewSubmissionItems", refusal),
        ])
        lines = []
        self.assertFalse(asc.submit_for_review(client, "app1", {"id": "v1"}, lines))
        self.assertIn("Confidentialité de l'app", lines[0])
        self.assertIn("coordonnées pour l'examen", lines[0])
        self.assertIn("  - Apple : You must provide a value for the attribute 'contactPhone'", lines)
        self.assertFalse([c for c in client.calls if c[0] == "PATCH"], "rien n'est envoyé")


class SubmitVersionTests(unittest.TestCase):
    def setUp(self):
        os.environ.pop("GITHUB_STEP_SUMMARY", None)

    def test_sends_the_version_with_its_chosen_build(self):
        client = FakeClient([
            ("GET", "/apps?", {"data": [{"id": "app1"}]}),
            ("GET", "/apps/app1/appStoreVersions", {"data": [
                {"id": "v1", "attributes": {"versionString": "1.0", "appStoreState": "PREPARE_FOR_SUBMISSION"}}]}),
            ("GET", "/appStoreVersions/v1/build", {"data": {"id": "b53", "attributes": {"version": "53"}}}),
            ("GET", "/reviewSubmissions?", {"data": []}),
            ("POST", "/reviewSubmissions", {"data": {"id": "s1", "attributes": {"state": "READY_FOR_REVIEW"}}}),
            ("GET", "/reviewSubmissions/s1/items", {"data": []}),
            ("POST", "/reviewSubmissionItems", {"data": {}}),
            ("PATCH", "/reviewSubmissions/s1", {"data": {}}),
        ])
        asc.submit_version(client, {"LIGNE_BUNDLE_ID": "com.exemple.ligne"})
        self.assertEqual(client.calls[-1][2]["data"]["attributes"], {"submitted": True})

    def test_without_a_chosen_build_nothing_is_sent(self):
        client = FakeClient([
            ("GET", "/apps?", {"data": [{"id": "app1"}]}),
            ("GET", "/apps/app1/appStoreVersions", {"data": [
                {"id": "v1", "attributes": {"versionString": "1.0", "appStoreState": "PREPARE_FOR_SUBMISSION"}}]}),
            ("GET", "/appStoreVersions/v1/build", {"data": None}),
        ])
        with self.assertRaises(SystemExit):
            asc.submit_version(client, {"LIGNE_BUNDLE_ID": "com.exemple.ligne"})
        self.assertFalse([c for c in client.calls if "reviewSubmission" in c[1]])


class FeedbackTests(unittest.TestCase):
    def test_comments_screenshots_and_crashes_are_saved_not_printed(self):
        folder = tempfile.mkdtemp()
        client = FakeClient([
            ("GET", "/apps?", {"data": [{"id": "app1"}]}),
            ("GET", "/apps/app1/betaFeedbackScreenshotSubmissions?", {"data": [{"id": "fb1234567890", "attributes": {
                "createdDate": "2026-11-30T19:00:00Z", "comment": "La carte reste grise", "email": "testeur@exemple.fr",
                "deviceModel": "iPhone17,1", "osVersion": "26.1",
                "screenshots": [{"url": "https://exemple/capture.png", "width": 1206, "height": 2622}]},
                "relationships": {"build": {"data": {"type": "builds", "id": "b53"}}}}],
                "included": [{"type": "builds", "id": "b53", "attributes": {"version": "53"}}]}),
            ("GET", "/apps/app1/betaFeedbackCrashSubmissions?", asc.ApiError(400, "tri inconnu")),
            ("GET", "/apps/app1/betaFeedbackCrashSubmissions?", {"data": [{"id": "cr1234567890", "attributes": {
                "createdDate": "2026-11-30T19:05:00Z", "comment": None}}]}),
            ("GET", "/betaFeedbackCrashSubmissions/cr1234567890/crashLog", {"data": {"attributes": {"logText": "Thread 0 crashed"}}}),
        ])
        fetched = []
        output = io.StringIO()
        with contextlib.redirect_stdout(output):
            entries = asc.feedback(client, {"LIGNE_BUNDLE_ID": "com.exemple.ligne"}, folder,
                                   fetch=lambda url: fetched.append(url) or b"PNG")
        self.assertEqual(fetched, ["https://exemple/capture.png"])
        self.assertEqual([e["build"] for e in entries], ["53", None])
        files = sorted(os.listdir(folder))
        self.assertIn("commentaires.json", files)
        self.assertIn("2026-11-30T19-00-00-fb123456-1.png", files)
        self.assertIn("2026-11-30T19-05-00-cr123456-plantage.txt", files)
        with open(os.path.join(folder, "resume.txt"), encoding="utf-8") as handle:
            self.assertIn("Commentaire : La carte reste grise", handle.read())
        printed = output.getvalue()
        self.assertIn("1 commentaire(s), 1 plantage(s)", printed)
        self.assertNotIn("testeur@exemple.fr", printed)
        self.assertNotIn("La carte reste grise", printed, "dépôt public : le journal ne montre rien de personnel")


class ReviewStatusTests(unittest.TestCase):
    def setUp(self):
        os.environ.pop("GITHUB_STEP_SUMMARY", None)

    def test_states_are_told_in_french_without_changing_anything(self):
        client = FakeClient([
            ("GET", "/apps?", {"data": [{"id": "app1"}]}),
            ("GET", "/apps/app1/appStoreVersions", {"data": [{"id": "v1", "attributes": {
                "versionString": "1.0", "appStoreState": "IN_REVIEW", "releaseType": "AFTER_APPROVAL"}}]}),
            ("GET", "/appStoreVersions/v1/build", {"data": {"attributes": {"version": "55"}}}),
            ("GET", "/reviewSubmissions?", {"data": [
                {"id": "s55", "attributes": {"state": "IN_REVIEW", "submittedDate": "2026-11-30T20:05:12Z"}},
                {"id": "s53", "attributes": {"state": "COMPLETE", "submittedDate": "2026-11-30T19:00:00Z"}}]}),
        ])
        lines = asc.review_status(client, {"LIGNE_BUNDLE_ID": "com.exemple.ligne"})
        self.assertEqual(lines[0], "- Version 1.0 · build 55 : en cours de vérification par Apple "
                                   "(publication automatique dès l'acceptation)")
        self.assertEqual(lines[1], "- Envoi à Apple du 2026-11-30 20:05 (UTC) : en cours de vérification")
        self.assertFalse([c for c in client.calls if c[0] != "GET"], "lecture seule")
        self.assertFalse([line for line in lines if "apps.apple.com" in line], "pas encore en ligne : pas de lien")

    def test_live_app_gets_its_store_link(self):
        client = FakeClient([
            ("GET", "/apps?", {"data": [{"id": "6700000000"}]}),
            ("GET", "/apps/6700000000/appStoreVersions", {"data": [{"id": "v1", "attributes": {
                "versionString": "1.0", "appStoreState": "READY_FOR_SALE"}}]}),
            ("GET", "/appStoreVersions/v1/build", {"data": {"attributes": {"version": "55"}}}),
            ("GET", "/reviewSubmissions?", {"data": []}),
            ("GET", "/apps/6700000000/appAvailabilityV2", {"data": {"id": "dispo1"}}),
            ("GET", "https://api.appstoreconnect.apple.com/v2/appAvailabilities/dispo1/territoryAvailabilities", {"data": [
                {"attributes": {"available": True, "contentStatuses": ["TRADER_STATUS_NOT_PROVIDED"]},
                 "relationships": {"territory": {"data": {"id": "FRA"}}}},
                {"attributes": {"available": True, "contentStatuses": ["TRADER_STATUS_NOT_PROVIDED"]},
                 "relationships": {"territory": {"data": {"id": "DEU"}}}},
                {"attributes": {"available": True, "contentStatuses": ["AVAILABLE"]},
                 "relationships": {"territory": {"data": {"id": "USA"}}}},
            ]}),
        ])
        lines = asc.review_status(client, {"LIGNE_BUNDLE_ID": "com.exemple.ligne"})
        self.assertEqual(lines[0], "- Version 1.0 · build 55 : EN LIGNE sur l'App Store")
        self.assertIn("- Page de l'App Store : https://apps.apple.com/fr/app/id6700000000", lines)
        self.assertIn("- France : choisie · statut de commerçant (DSA, Union européenne) non déclaré : "
                      "App Store Connect › Business", lines)
        self.assertIn("- 2 pays (DEU, FRA) : choisie · statut de commerçant (DSA, Union européenne) non déclaré : "
                      "App Store Connect › Business", lines)
        self.assertIn("- 1 pays (USA) : choisie · disponible", lines)


class BuildsStatusTests(unittest.TestCase):
    def setUp(self):
        os.environ.pop("GITHUB_STEP_SUMMARY", None)

    def test_latest_builds_and_internal_group_without_changing_anything(self):
        client = FakeClient([
            ("GET", "/apps?", {"data": [{"id": "app1"}]}),
            ("GET", "/builds?", {"data": [
                {"id": "b89", "attributes": {"version": "89", "uploadedDate": "2026-12-07T17:13:40.000-08:00",
                                             "processingState": "VALID"}},
                {"id": "b88", "attributes": {"version": "88", "uploadedDate": "2026-12-07T15:40:00.000-08:00",
                                             "processingState": "VALID"}}]}),
            ("GET", "/builds/b89/buildBetaDetail", {"data": {"attributes": {"internalBuildState": "IN_BETA_TESTING"}}}),
            ("GET", "/builds/b88/buildBetaDetail", {"data": {"attributes": {"internalBuildState": "IN_BETA_TESTING"}}}),
            ("GET", "/apps/app1/betaGroups", {"data": [
                {"id": "g1", "attributes": {"name": "Moi", "isInternalGroup": True, "hasAccessToAllBuilds": True}},
                {"id": "g2", "attributes": {"name": "Amis", "isInternalGroup": False}}]}),
        ])
        lines = asc.builds_status(client, {"LIGNE_BUNDLE_ID": "com.exemple.ligne"})
        self.assertEqual(lines[0], "- Build 89 envoyé le 2026-12-07 17:13 : traitement VALID, test interne IN_BETA_TESTING")
        self.assertEqual(lines[-1], "- Groupe interne « Moi » : tous les builds")
        self.assertEqual(len(lines), 3)
        self.assertFalse([c for c in client.calls if c[0] != "GET"], "lecture seule")


class TokenRenewalTests(unittest.TestCase):
    def test_new_session_key_after_ten_minutes(self):
        now = [0.0]
        client = asc.Client("cle-1", renew=lambda: "cle-2", clock=lambda: now[0])
        seen = []

        def fake_urlopen(request, timeout=30):
            seen.append(request.get_header("Authorization"))
            raise asc.urllib.error.HTTPError(request.full_url, 404, "absent", {}, None)

        original = asc.urllib.request.urlopen
        asc.urllib.request.urlopen = fake_urlopen
        try:
            for minutes in (0, 9, 11):
                now[0] = minutes * 60
                with self.assertRaises(asc.ApiError):
                    client.call("GET", "/apps")
        finally:
            asc.urllib.request.urlopen = original
        self.assertEqual(seen, ["Bearer cle-1", "Bearer cle-1", "Bearer cle-2"])


def processing(state, errors=None):
    return {"data": {"attributes": {"assetDeliveryState": {"state": state, "errors": errors or []}}}}

if __name__ == "__main__":
    unittest.main()
