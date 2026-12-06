"""Tests de scripts/audit_localisation.py (verdict du contrôle de localisation au simulateur)."""

import os
import sys
import tempfile
import unittest

sys.path.insert(0, os.path.dirname(__file__))
import audit_localisation as audit  # noqa: E402

APP = "Ligne.LocationService"
PUCK = "MapboxMaps.AppleLocationProvider"
COMMON = "MBXCLDeviceLocationProvider"


def line(clock, owner, action, detail="gestionnaire a1", background=False):
    context = "arrière-plan" if background else "premier plan"
    return f"{clock} | {context} | {owner} | {action} | {detail}"


def note(clock, text, background=False, authorization="pendant l'utilisation"):
    return line(clock, "app", "note", f"{text} (autorisation : {authorization})", background)


# Un lancement sain : l'app demande sa position une fois, la carte suit la position tant qu'elle est à l'écran,
# s'arrête quand on change d'onglet, et rien ne reste actif en arrière-plan.
HEALTHY = [
    note("10:00:00.000", "début du contrôle", authorization="pas encore demandée"),
    line("10:00:00.010", APP, "allowsBackgroundLocationUpdates = non", "gestionnaire app"),
    line("10:00:00.011", APP, "stopUpdatingLocation", "gestionnaire app"),
    line("10:00:02.000", APP, "requestWhenInUseAuthorization", "gestionnaire app"),
    line("10:00:04.000", APP, "requestLocation", "gestionnaire app"),
    note("10:00:09.000", "onglet carte"),
    line("10:00:09.500", PUCK, "startUpdatingLocation (en arrière-plan permis : non)", "gestionnaire puck"),
    note("10:00:34.000", "onglet trajet"),
    line("10:00:34.200", PUCK, "stopUpdatingLocation", "gestionnaire puck"),
    note("10:00:49.000", "onglet carte"),
    line("10:00:49.300", PUCK, "startUpdatingLocation (en arrière-plan permis : non)", "gestionnaire puck"),
    note("10:01:01.000", "app en arrière-plan", background=True),
    line("10:01:01.100", PUCK, "stopUpdatingLocation", "gestionnaire puck", background=True),
    note("10:01:31.000", "app au premier plan"),
]


class VerdictTests(unittest.TestCase):
    def verdict(self, lines):
        return audit.check(audit.parse("\n".join(lines)))

    def test_healthy_launch_passes(self):
        problems, inconclusive = self.verdict(HEALTHY)
        self.assertEqual(problems, [])
        self.assertEqual(inconclusive, [])

    def test_mapbox_issue_2460_is_caught(self):
        """Ce que décrit le ticket Mapbox : son propre gestionnaire, arrière-plan et changements importants."""
        lines = HEALTHY[:6] + [
            line("10:00:10.000", COMMON, "allowsBackgroundLocationUpdates = oui", "gestionnaire common"),
            line("10:00:10.001", COMMON, "startUpdatingLocation (en arrière-plan permis : oui)", "gestionnaire common"),
            line("10:00:10.002", COMMON, "startMonitoringSignificantLocationChanges", "gestionnaire common"),
        ] + HEALTHY[6:]
        problems, _ = self.verdict(lines)
        text = "\n".join(problems)
        self.assertIn("autorise le suivi de la position en arrière-plan", text)
        self.assertIn("changements de position importants", text)
        self.assertIn("suit la position en arrière-plan", text)
        self.assertIn("après avoir quitté l'onglet Carte", text, "toujours actif sur l'onglet Trajet")
        self.assertTrue(all(COMMON in p for p in problems))

    def test_library_tracking_after_leaving_the_map(self):
        lines = [l for l in HEALTHY if not (PUCK in l and "stopUpdatingLocation" in l and "10:00:34" in l)]
        problems, _ = self.verdict(lines)
        self.assertEqual(len(problems), 1)
        self.assertIn("15 s après avoir quitté l'onglet Carte", problems[0])

    def test_library_starting_outside_the_map_tab(self):
        lines = HEALTHY[:9] + [line("10:00:36.000", COMMON, "startUpdatingLocation (en arrière-plan permis : non)", "gestionnaire c"),
                               line("10:00:45.000", COMMON, "stopUpdatingLocation", "gestionnaire c")] + HEALTHY[9:]
        problems, _ = self.verdict(lines)
        self.assertEqual(len(problems), 1)
        self.assertIn("hors de l'onglet Carte (onglet trajet)", problems[0])

    def test_guard_blocked_calls_start_nothing(self):
        """Le garde-fou refuse le suivi de MapboxCommon et met la carte en pause hors de l'onglet : rien à reprocher."""
        lines = HEALTHY[:6] + [
            line("10:00:09.400", COMMON, "bloqué : startUpdatingLocation", "gestionnaire common"),
            line("10:00:09.401", COMMON, "bloqué : startUpdatingLocation", "gestionnaire common"),
            line("10:00:09.402", COMMON, "bloqué : allowsBackgroundLocationUpdates = oui", "gestionnaire common"),
        ] + HEALTHY[6:8] + [
            line("10:00:40.000", PUCK, "bloqué : startUpdatingLocation (onglet Carte pas à l'écran, en attente)", "gestionnaire puck"),
        ] + HEALTHY[8:]
        events = audit.parse("\n".join(lines))
        problems, inconclusive = audit.check(events)
        self.assertEqual((problems, inconclusive), ([], []))
        summary = audit.report(events, problems, inconclusive)
        self.assertIn("Refusé par le garde-fou de l'app : MBXCLDeviceLocationProvider (startUpdatingLocation) ×2", summary)

    def test_heading_outside_the_map_tab(self):
        lines = HEALTHY[:9] + [line("10:00:36.000", PUCK, "startUpdatingHeading", "gestionnaire puck")] + HEALTHY[9:]
        problems, _ = self.verdict(lines)
        self.assertEqual(len(problems), 1)
        self.assertIn("cap (boussole) hors de l'onglet Carte", problems[0])

    def test_app_one_shot_location_on_home_is_allowed(self):
        """« Ma position » pour partir d'où l'on est : une demande ponctuelle de l'app, hors carte, est permise."""
        problems, _ = self.verdict(HEALTHY + [line("10:01:35.000", APP, "requestLocation", "gestionnaire app")])
        self.assertEqual(problems, [])

    def test_inconclusive_without_permission_or_map(self):
        _, inconclusive = self.verdict([note("10:00:00.000", "début du contrôle", authorization="pas encore demandée"),
                                        note("10:00:09.000", "onglet carte", authorization="refusée")])
        self.assertTrue(any("jamais été autorisée" in reason for reason in inconclusive))
        _, inconclusive = self.verdict([note("10:00:00.000", "début du contrôle")])
        self.assertTrue(any("pas été ouvert" in reason for reason in inconclusive))
        _, inconclusive = self.verdict([])
        self.assertEqual(inconclusive, ["relevé vide"])

    def test_main_writes_summary_and_exit_code(self):
        with tempfile.TemporaryDirectory() as folder:
            log = os.path.join(folder, "audit-localisation.txt")
            summary = os.path.join(folder, "resume.md")
            with open(log, "w", encoding="utf-8") as handle:
                handle.write("\n".join(HEALTHY) + "\n")
            self.assertEqual(audit.main(["audit", log, summary]), 0)
            with open(summary, encoding="utf-8") as handle:
                self.assertIn("✅", handle.read())
            self.assertEqual(audit.main(["audit", os.path.join(folder, "absent.txt")]), 1)


if __name__ == "__main__":
    unittest.main()
