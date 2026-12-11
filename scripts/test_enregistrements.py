"""Tests de scripts/enregistrements.py : lecture des tranches compressées, mesure des erreurs de l'app face aux repères
du voyageur, extrait anonyme (sans date, heure, journal ni trajet à pied)."""

import json
import os
import sys
import tempfile
import unittest
import zlib
from pathlib import Path

sys.path.insert(0, os.path.dirname(__file__))
import enregistrements  # noqa: E402

STOPS = [
    {"id": "A", "nom": "Gare A", "lat": 48.8500, "lon": 2.3000, "arrivee": 0, "depart": 0},
    {"id": "B", "nom": "Gare B", "lat": 48.8600, "lon": 2.3200, "arrivee": 60, "depart": 90},
    {"id": "C", "nom": "Gare C", "lat": 48.8700, "lon": 2.3400, "arrivee": 150, "depart": 150},
]
HEADER = {
    "v": 1, "id": "11111111-2222-3333-4444-555555555555", "debut": "2026-12-08T08:12:00.000+01:00",
    "debutEpoch": 1796800320.0, "fuseau": "Europe/Paris", "app": "1.3.1 (93)", "appareil": "iPhone17,1", "ios": "26.1",
    "setup": {"voiture": "tete", "place": "portes", "telephone": "main", "posture": "debout", "note": "chez moi à 8 h"},
    "trajet": [{"id": "leg-1", "type": "transit", "depart": 0, "arrivee": 150, "course": "vj:123",
                "ligne": {"code": "A", "mode": "rer", "nom": "RER A", "direction": "Marne-la-Vallée"},
                "arrets": STOPS, "trace": [[48.85, 2.30], [48.87, 2.34]]}],
}


def label(t, i, kind, truth, station=None, current=None, **extra):
    payload = {"i": i, "k": kind, "verite": truth}
    if station:
        payload["gare"] = {"id": station, "nom": f"Gare {station}"}
    if current or station:
        payload["gareVerite"] = current or station
    payload.update(extra)
    return f"l {t:.3f} {json.dumps(payload)}"


def state(t, docked=None, sensors="moving", position=(48.855, 2.31), next_stop="B"):
    payload = {"phase": "riding", "quai": f"docked-{docked}" if docked else "moving", "capteurs": sensors,
               "pos": list(position), "prochain": next_stop}
    return f"e {t:.3f} {json.dumps(payload)}"


def build_lines():
    lines = ["h " + json.dumps(HEADER)]
    # À pied avant la gare : une position près de chez soi (ne doit jamais sortir dans l'extrait).
    lines.append("g 2.000 48.8400000 2.2800000 5.0 1.20 0.50 90.0 10.0 35.0 3.0")
    lines.append("j 3.000 état walking section 0 arrivée 08:14:30")
    lines.append(label(1, 0, "debut", "quai", "A"))
    lines.append(label(10, 1, "montee", "a-quai", "A"))
    lines.append(label(20, 2, "depart", "en-marche", "A"))
    lines.append(label(80, 3, "quai", "a-quai", "B"))
    lines.append(label(100, 4, "depart", "en-marche", "B"))
    lines.append(label(110, 5, "erreur", "en-marche", current="B", raison="en-retard",
                       app={"phase": "riding", "quai": "moving", "prochainNom": "Gare B", "capteurs": "moving"}))
    lines.append(label(120, 6, "arret-voie", "arret-voie", "B"))
    lines.append(label(130, 7, "repart-voie", "en-marche", "B"))
    lines.append(label(170, 8, "quai", "a-quai", "C"))
    lines.append(label(180, 9, "descente", "descendu", "C"))
    lines.append(label(185, 10, "fin", "descendu", current="C", raison="terminé par le voyageur",
                       setup={"voiture": "tete", "note": "secret"}))
    # Capteurs à 50 Hz, avec le magnétomètre.
    for k in range(0, 190 * 50):
        t = k / 50
        lines.append(f"m {t:.3f} 0.0010 -0.0020 0.0100 0.0010 0.0020 -0.0030 -20.10 15.20 -40.30")
        if k % 10 == 1:
            lines.append(f"o {t:.3f} 0.0100 -0.9900 0.0500 0.0100 -1.5000 0.2000")
    for k in range(0, 190, 2):
        lines.append(f"p {k:.3f} 1013.250 0.10")
    # Ce que croit l'app : à quai à B 3 s après le voyageur, repart 4 s après le départ, « à quai » à tort vers 55 s.
    for k in range(0, 190):
        t = float(k)
        if 83 <= t < 104:
            lines.append(state(t, docked="B", sensors="stopped", position=(48.8601, 2.3201), next_stop="C"))
        elif 104 <= t < 170:
            lines.append(state(t, sensors="stopped" if 120 <= t < 132 else "moving", next_stop="C" if t < 160 else "B"))
        elif t >= 175:
            lines.append(state(t, docked="C", sensors="stopped", position=(48.8700, 2.3400), next_stop=None))
        elif 55 <= t < 57:
            lines.append(state(t, docked="A", sensors="moving", next_stop="B"))
        elif t < 22:
            # À quai à A (montée à 10 s, départ à 20 s) : la position affichée est à la gare.
            lines.append(state(t, sensors="stopped", position=(48.8501, 2.3001), next_stop="B"))
        else:
            lines.append(state(t, sensors="moving", next_stop="B"))
    lines.append("u 50.000 arriere-plan")
    lines.append("b 60.000 60.010 0.81 batterie 0 normal")
    lines.append("g 95.000 48.8601000 2.3201000 12.0 0.10 0.50 90.0 10.0 35.0 3.0")
    lines.sort(key=lambda line: (line[0] != "h", float(line.split(" ")[1]) if line[0] != "h" else 0))
    return lines


def write_recording(folder, lines, split_at=100.0):
    """Deux tranches compressées comme l'app (DEFLATE brut), la seconde coupée à `split_at` secondes."""
    first = [line for line in lines if line[0] == "h" or float(line.split(" ")[1]) < split_at]
    second = [line for line in lines if line[0] != "h" and float(line.split(" ")[1]) >= split_at]
    for number, chunk in enumerate((first, second)):
        packer = zlib.compressobj(wbits=-15)
        data = packer.compress(("\n".join(chunk) + "\n").encode()) + packer.flush()
        (folder / f"{number:04d}.z").write_bytes(data)


class RecordingTests(unittest.TestCase):
    def setUp(self):
        self.directory = tempfile.TemporaryDirectory()
        self.root = Path(self.directory.name)
        self.folder = self.root / "compte" / "11111111-2222-3333-4444-555555555555"
        self.folder.mkdir(parents=True)
        self.lines = build_lines()
        write_recording(self.folder, self.lines)

    def tearDown(self):
        self.directory.cleanup()

    def test_parts_are_found_and_read_in_order(self):
        self.assertEqual(enregistrements.find_recordings(self.root), [self.folder])
        recording = enregistrements.parse(enregistrements.read_text(self.folder))
        self.assertEqual(recording["header"]["id"], HEADER["id"])
        self.assertEqual(len(recording["m"]), 190 * 50)
        self.assertEqual(len(recording["l"]), 11)
        self.assertEqual(recording["bad"], 0)
        times = [t for t, _ in recording["m"]]
        self.assertEqual(times, sorted(times))

    def test_text_part_left_by_a_closed_app_is_read(self):
        (self.folder / "0002.txt").write_text("u 200.000 active\n", encoding="utf-8")
        recording = enregistrements.parse(enregistrements.read_text(self.folder))
        self.assertEqual(recording["u"][-1], (200.0, "active"))

    def test_summary(self):
        summary = enregistrements.summarize(enregistrements.parse(enregistrements.read_text(self.folder)))
        self.assertAlmostEqual(summary["frequence"], 50, delta=0.5)
        self.assertEqual(summary["magnetometre"], 190 * 50)
        self.assertEqual(summary["trous"], [])
        self.assertEqual(summary["positions"], 2)
        self.assertIn("RER A dir. Marne-la-Vallée", summary["ligne"])

    def test_app_errors_are_measured_against_the_labels(self):
        scores = enregistrements.evaluate(enregistrements.parse(enregistrements.read_text(self.folder)))
        quais = {item["gare"]: item["retard"] for item in scores["quais"]}
        self.assertEqual(quais["Gare B"], 3.0)
        self.assertEqual(quais["Gare C"], 5.0)
        departs = scores["departs"]
        # Départ de B à 100 s : l'app quitte le quai à 104 s.
        from_b = next(item for item in departs if item["type"] == "depart" and item["gare"] == "Gare B")
        self.assertEqual(from_b["affichage"], 4.0)
        self.assertEqual(from_b["capteurs"], 4.0)
        # Départ de A à 20 s : capteurs « en marche » à 22 s ; l'app ne l'avait jamais vue à quai.
        from_a = next(item for item in departs if item["type"] == "depart" and item["gare"] == "Gare A")
        self.assertEqual(from_a["capteurs"], 2.0)
        self.assertIsNone(from_a["affichage"])
        # Arrêt en pleine voie de 120 à 130 s : les capteurs repartent à 132 s.
        restart = next(item for item in departs if item["type"] == "repart-voie")
        self.assertEqual(restart["capteurs"], 2.0)
        self.assertEqual([item["raison"] for item in scores["erreurs"]], ["en-retard"])
        # À quai à A (15 à 20 s) et à B (85 à 100 s), 5 s après le repère : la position affichée est à ~13 m de la gare.
        self.assertTrue(scores["positionAQuai"])
        self.assertLess(max(scores["positionAQuai"]), 20)
        # Faux « à quai » à A entre 55 et 57 s, alors que la rame roulait.
        self.assertEqual(scores["fauxQuais"], 2)
        # Prochain arrêt : juste (B puis C) sauf de 160 à 170 s, où l'app affiche encore B.
        # Juste : 25 à 79 s (55 états), 105 à 109 et 115 à 119 s (le repère « erreur » à 110 s compte comme un nouveau
        # départ de la mesure), 135 à 159 s : 90 états.
        self.assertEqual(scores["prochain"]["faux"], 10)
        self.assertEqual(scores["prochain"]["bon"], 90)

    def test_bus_stop_passed_without_stopping(self):
        # Un bus passe l'arrêt B sans s'arrêter (repère « passe » à 60 s) ; l'app l'a cru à l'arrêt de 58 à 62 s.
        header = dict(HEADER, trajet=[dict(HEADER["trajet"][0], ligne={"code": "68", "mode": "bus", "nom": "Bus 68",
                                                                        "direction": "Châtillon"})])
        lines = ["h " + json.dumps(header),
                 label(10, 0, "montee", "a-quai", "A"),
                 label(20, 1, "depart", "en-marche", "A"),
                 label(60, 2, "passe", "en-marche", "B"),
                 label(120, 3, "quai", "a-quai", "C")]
        for k in range(0, 130):
            t = float(k)
            if 58 <= t < 63:
                lines.append(state(t, docked="B", next_stop="C"))
            elif t >= 123:
                lines.append(state(t, docked="C", sensors="stopped", next_stop=None))
            else:
                lines.append(state(t, next_stop="B" if t < 60 else "C"))
        lines.sort(key=lambda line: (line[0] != "h", float(line.split(" ")[1]) if line[0] != "h" else 0))
        recording = enregistrements.parse("\n".join(lines) + "\n")
        scores = enregistrements.evaluate(recording)
        self.assertEqual(scores["passes"], [{"t": 60.0, "gare": "Gare B", "vuALArret": True}])
        self.assertEqual({item["gare"]: item["retard"] for item in scores["quais"]}, {"Gare C": 3.0})
        text = enregistrements.report(self.folder, recording)
        self.assertIn("Arrêts passés sans s'arrêter", text)
        self.assertIn("1 sur 1 cru(s) à l'arrêt à tort", text)

    def test_bus_is_twelve_metres_long(self):
        # La place attendue de la voiture se compte sur la longueur du véhicule : 12 m pour un bus, pas 90 m.
        bus = dict(HEADER, trajet=[dict(HEADER["trajet"][0], ligne={"code": "68", "mode": "bus", "nom": "Bus 68",
                                                                     "direction": "Châtillon"})])
        self.assertEqual(enregistrements.track_offset(bus, "B", (48.8600, 2.3200))[2], 12.0)
        self.assertEqual(enregistrements.track_offset(HEADER, "B", (48.8600, 2.3200))[2], 225.0)

    def test_alighting_stop_counts_the_end_of_the_ride_even_too_early(self):
        # L'app finit le trajet à 160 s (son dernier état, l'enregistrement continue), le voyageur arrive à C à 170 s :
        # 10 s trop tôt, et non « jamais détecté ».
        lines = [line for line in self.lines if not (line.startswith("e ") and float(line.split(" ")[1]) > 160)]
        recording = enregistrements.parse("\n".join(lines) + "\n")
        scores = enregistrements.evaluate(recording)
        item = next(item for item in scores["quais"] if item["gare"] == "Gare C")
        self.assertEqual(item["retard"], -10.0)
        self.assertTrue(item["descente"])
        self.assertFalse(next(item for item in scores["quais"] if item["gare"] == "Gare B")["descente"])
        text = enregistrements.report(self.folder, recording)
        self.assertIn("Gare C | -10 s (arrêt de descente : fin de section)", text)

    def test_position_at_the_quay_is_judged_against_the_car(self):
        # Voiture de tête d'un RER : à quai à B, la position affichée est 90 m après le point de l'arrêt (vers C). Ce
        # n'est pas une erreur de 90 m, c'est la place de la voiture (+0,4 × 225 m).
        import math
        a, b, c = STOPS
        ux = math.radians(c["lon"] - a["lon"]) * math.cos(math.radians(b["lat"]))
        uy = math.radians(c["lat"] - a["lat"])
        norm = math.hypot(ux, uy)
        ahead = (b["lat"] + math.degrees(90 / 6371000 * uy / norm),
                 b["lon"] + math.degrees(90 / 6371000 * ux / norm / math.cos(math.radians(b["lat"]))))

        def scores_for(car):
            header = dict(HEADER, setup=dict(HEADER["setup"], voiture=car))
            lines = ["h " + json.dumps(header), label(80, 0, "quai", "a-quai", "B"), label(100, 1, "depart", "en-marche", "B")]
            lines += [state(float(t), docked="B", sensors="stopped", position=ahead, next_stop="C") for t in range(81, 100)]
            return enregistrements.evaluate(enregistrements.parse("\n".join(lines) + "\n"))

        front = scores_for("tete")
        self.assertAlmostEqual(min(front["positionAQuai"]), 90, delta=2)
        self.assertTrue(front["placeAQuai"])
        for item in front["placeAQuai"]:
            self.assertAlmostEqual(item["leLong"], 90, delta=2)
            self.assertAlmostEqual(item["attendu"], 90, delta=0.1)
            self.assertLess(item["ecart"], 3)
        rear = scores_for("queue")
        self.assertAlmostEqual(rear["placeAQuai"][0]["ecart"], 180, delta=3)
        recording = enregistrements.parse("\n".join(["h " + json.dumps(HEADER), label(80, 0, "quai", "a-quai", "B")]
                                                      + [state(float(t), docked="B", position=ahead) for t in range(81, 99)]) + "\n")
        text = enregistrements.report(self.folder, recording)
        self.assertIn("de la place attendue de la voiture", text)
        self.assertIn("+90 m du point de l'arrêt, pour +90 m attendus", text)

    def test_sensor_excerpts_are_anonymous(self):
        recording = enregistrements.parse(enregistrements.read_text(self.folder))
        excerpts = enregistrements.sensor_excerpts(recording)
        self.assertTrue(excerpts)
        text = json.dumps(excerpts, ensure_ascii=False)
        for secret in ("Gare", "2026", "08:1", "chez moi", "secret", HEADER["id"], "RER A", "Marne"):
            self.assertNotIn(secret, text)
        for excerpt in excerpts:
            self.assertEqual(set(excerpt), {"mode", "voiture", "telephone", "posture", "etat", "blocs", "pression", "gps",
                                            "pas", "verite"})
            # Vitesse GPS sans position : temps, vitesse, figée.
            self.assertTrue(all(len(fix) == 3 for fix in excerpt["gps"]))
            # Le temps de chaque extrait repart de zéro.
            self.assertLess(excerpt["blocs"][0][0], 1)
        with_gps = [fix for excerpt in excerpts for fix in excerpt["gps"]]
        self.assertIn(0.1, [fix[1] for fix in with_gps])

    def test_report_mentions_the_measures(self):
        folder = self.folder
        text = enregistrements.report(folder, enregistrements.parse(enregistrements.read_text(folder)))
        self.assertIn("Gare B | +3 s", text)
        self.assertIn("en-retard", text)

    def test_extract_keeps_only_the_ride_without_dates(self):
        recording = enregistrements.parse(enregistrements.read_text(self.folder))
        text = enregistrements.extract(recording)
        lines = text.splitlines()
        header = json.loads(lines[0][2:])
        for key in ("id", "debut", "debutEpoch", "fuseau"):
            self.assertNotIn(key, header)
        self.assertNotIn("note", header["setup"])
        self.assertNotIn("depart", header["trajet"][0]["arrets"][1])
        self.assertNotIn("course", header["trajet"][0])
        self.assertNotIn("2026", text)
        self.assertNotIn("08:14", text)
        self.assertNotIn("secret", text)
        self.assertNotIn("chez moi", text)
        # Ni journal, ni batterie, ni la position à pied (2 s, avant la montée à 10 s moins 30 s de marge : gardée ?).
        self.assertFalse(any(line.startswith(("j ", "b ")) for line in lines))
        # Le temps repart de zéro au début de la fenêtre (montée à 10 s, marge de 30 s : la fenêtre commence à 0).
        first = float(lines[1].split(" ")[1])
        self.assertGreaterEqual(first, 0)
        # Une fenêtre plus serrée laisse dehors la position à pied.
        tight = enregistrements.extract(recording, margin=5)
        walking = [line for line in tight.splitlines() if line.startswith("g ") and " 48.84 2.28 " in line]
        self.assertEqual(walking, [])
        self.assertIn(" 48.8601 2.3201 ", tight)
        self.assertTrue(tight.splitlines()[1].split(" ")[1].startswith("0."))

    def test_extract_needs_a_ride(self):
        recording = enregistrements.parse("h {}\nl 1.000 " + json.dumps({"k": "debut", "verite": "quai"}) + "\n")
        with self.assertRaises(ValueError):
            enregistrements.extract(recording)

    def test_command_line(self):
        output = self.root / "rapport.md"
        self.assertEqual(enregistrements.main(["enregistrements.py", "lire", str(self.root), str(output)]), 0)
        self.assertIn("# Enregistrements de trajets", output.read_text(encoding="utf-8"))
        extract = self.root / "extrait.txt"
        self.assertEqual(enregistrements.main(["enregistrements.py", "extrait", str(self.folder), str(extract)]), 0)
        self.assertTrue(extract.read_text(encoding="utf-8").startswith("h {"))


if __name__ == "__main__":
    unittest.main()
