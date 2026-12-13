"""Tests de scripts/traductions.py (contrôle des traductions de l'app)."""

import os
import sys
import tempfile
import unittest
from pathlib import Path

sys.path.insert(0, os.path.dirname(__file__))
import traductions  # noqa: E402

ROOT = Path(__file__).resolve().parent.parent


def write(root, relative, text):
    path = Path(root) / relative
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_text(text, encoding="utf-8")


def tree(root, files):
    """Un dépôt minimal : les quatre fichiers anglais et le français des autorisations, plus `files`."""
    base = {
        "Ligne/en.lproj/Localizable.strings": '"Montez à %@" = "Board at %@";\n',
        "Ligne/fr.lproj/InfoPlist.strings": '"NSMotionUsageDescription" = "Compte vos pas.";\n',
        "Ligne/en.lproj/InfoPlist.strings": '"NSMotionUsageDescription" = "Counts your steps.";\n',
        "LigneWidgets/en.lproj/Localizable.strings": '"Arrivée %@" = "Arrival %@";\n',
        "Packages/LigneCore/Sources/LigneCore/Resources/en.lproj/Localizable.strings": '"Descendez à" = "Get off at";\n',
    }
    base.update(files)
    for relative, text in base.items():
        write(root, relative, text)


class ParseTests(unittest.TestCase):
    def test_reads_entries_comments_and_escapes(self):
        with tempfile.TemporaryDirectory() as d:
            write(d, "a.strings", '/* En-tête. */\n"Dites \\"oui\\"" = "Di \\"sí\\"\\n";\n// note\n"%@ %%" = "%@ %%";\n')
            self.assertEqual(traductions.parse(Path(d) / "a.strings"), [('Dites "oui"', 'Di "sí"\n'), ("%@ %%", "%@ %%")])

    def test_rejects_a_missing_semicolon(self):
        with tempfile.TemporaryDirectory() as d:
            write(d, "a.strings", '"a" = "b"\n"c" = "d";\n')
            with self.assertRaises(ValueError):
                traductions.parse(Path(d) / "a.strings")


class ValuesTests(unittest.TestCase):
    def test_same_values_or_reordered_by_position(self):
        self.assertEqual(traductions.check_values("Montez à %@ · %@", "Sube en %@ · %@"), [])
        self.assertEqual(traductions.check_values("%@ direction %@", "%2$@ Richtung %1$@"), [])

    def test_a_translation_may_leave_out_a_value(self):
        # « s » du pluriel français : l'allemand reformule sans lui.
        self.assertEqual(traductions.check_values("%lld place%@ libre%@", "Freie Plätze: %lld"), [])
        self.assertEqual(traductions.check_values("%1$lld trajet%2$@ enregistré%3$@%4$@.", "Fahrten: %1$lld%4$@."), [])

    def test_wrong_type_or_unknown_value_is_an_error(self):
        self.assertEqual(traductions.check_values("Dans %lld min", "In %@ Min."), ["valeur n° 1 : %@ au lieu de %lld"])
        self.assertEqual(traductions.check_values("Arrêt %@", "Halt %@ %@"), ["valeur n° 2 absente du français"])
        # Sans position, une valeur sautée décale les suivantes.
        self.assertEqual(traductions.check_values("%@ dans %lld min, %@", "%@, %@"), ["valeur n° 2 : %@ au lieu de %lld"])


class VerifierTests(unittest.TestCase):
    def test_complete_translations_pass(self):
        with tempfile.TemporaryDirectory() as d:
            tree(d, {"Ligne/de.lproj/Localizable.strings": '"Montez à %@" = "Einsteigen in %@";\n'})
            erreurs, avertissements = traductions.verifier(d)
            self.assertEqual(erreurs, [])
            # Les autres langues et fichiers absents : seulement des avertissements.
            self.assertTrue(all("fichier absent" in message for _, message in avertissements))

    def test_missing_text_is_a_warning_and_bad_value_an_error(self):
        with tempfile.TemporaryDirectory() as d:
            tree(d, {
                "Ligne/en.lproj/Localizable.strings": '"Montez à %@" = "Board at %@";\n"Dans %lld min" = "In %lld min";\n',
                "Ligne/es.lproj/Localizable.strings": '"Montez à %@" = "Sube en %lld";\n',
                "Ligne/es.lproj/InfoPlist.strings": '"NSMotionUsageDescription" = "Cuenta tus pasos.";\n"Inconnu" = "x";\n',
            })
            erreurs, avertissements = traductions.verifier(d)
            self.assertIn(("Ligne/es.lproj/Localizable.strings", "'Montez à %@' : valeur n° 1 : %lld au lieu de %@"), erreurs)
            self.assertIn(("Ligne/es.lproj/InfoPlist.strings", "'Inconnu' absent de Ligne/fr.lproj/InfoPlist.strings"), erreurs)
            self.assertTrue(any(f == "Ligne/es.lproj/Localizable.strings" and "1 texte(s) à traduire" in m and "Dans %lld min" in m
                                for f, m in avertissements))

    def test_duplicate_key_is_an_error(self):
        with tempfile.TemporaryDirectory() as d:
            tree(d, {"LigneWidgets/it.lproj/Localizable.strings": '"Arrivée %@" = "Arrivo %@";\n"Arrivée %@" = "Arrivo %@";\n'})
            erreurs, _ = traductions.verifier(d)
            self.assertIn(("LigneWidgets/it.lproj/Localizable.strings", "clé en double : 'Arrivée %@'"), erreurs)

    def test_the_app_translations_have_no_error(self):
        erreurs, avertissements = traductions.verifier(ROOT)
        self.assertEqual(erreurs, [])
        for langue in ["es", "de", "it"]:
            self.assertTrue((ROOT / f"Ligne/{langue}.lproj/Localizable.strings").exists())


class FunTests(unittest.TestCase):
    """Le français fun : partiel sans avertissement, valeurs contrôlées dans chaque variante."""

    def test_partial_fun_french_passes(self):
        with tempfile.TemporaryDirectory() as d:
            tree(d, {
                "Ligne/en.lproj/Localizable.strings": '"Montez à %@" = "Board at %@";\n"Dans %lld min" = "In %lld min";\n',
                traductions.FUN: '"Montez à %@" = "Grimpe à %@‖Monte à %@, champion";\n',
            })
            erreurs, avertissements = traductions.verifier(d)
            self.assertEqual(erreurs, [])
            self.assertFalse([m for f, m in avertissements if f == traductions.FUN])

    def test_bad_variant_is_an_error_and_unknown_key_a_warning(self):
        with tempfile.TemporaryDirectory() as d:
            tree(d, {traductions.FUN: '"Montez à %@" = "Grimpe à %@‖Monte à %lld‖";\n"Ancien %@" = "Vieux %@";\n'})
            erreurs, avertissements = traductions.verifier(d)
            self.assertIn((traductions.FUN, "'Montez à %@' : valeur n° 1 : %lld au lieu de %@"), erreurs)
            self.assertIn((traductions.FUN, "'Montez à %@' : variante vide"), erreurs)
            self.assertTrue(any(f == traductions.FUN and "absente(s) de l'anglais" in m for f, m in avertissements))

    def test_the_real_fun_french_file_is_clean(self):
        erreurs, _ = traductions.verifier(ROOT)
        self.assertFalse([e for e in erreurs if e[0] == traductions.FUN])


if __name__ == "__main__":
    unittest.main()
