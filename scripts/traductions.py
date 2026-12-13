#!/usr/bin/env python3
"""Contrôle des traductions de l'app (anglais, espagnol, allemand, italien).

Le français est la langue de référence : dans les Localizable.strings, la clé est le texte français ; dans les
InfoPlist.strings (autorisations iOS), le français est dans Ligne/fr.lproj. L'anglais sert de liste des textes à
traduire : chaque autre langue doit avoir les mêmes clés.

Pour chaque fichier :
- erreur si la syntaxe est mauvaise, ou si une traduction insère une valeur que le texte français ne fournit pas
  (mauvais type, mauvaise position) : l'app afficherait n'importe quoi, ou planterait ;
- avertissement pour un texte anglais pas encore traduit dans une langue (il s'affiche alors en français), ou pour une
  clé qui n'existe plus en anglais.

Pour traduire un nouveau texte : ajouter la même clé, avec sa traduction, dans Ligne/es.lproj, Ligne/de.lproj et
Ligne/it.lproj (ou LigneWidgets/…, ou Packages/LigneCore/Sources/LigneCore/Resources/…), à côté de l'anglais.

Le français fun (Ligne/fr-AQ.lproj, choisi dans Réglages › Langue) est partiel exprès : un texte absent s'y affiche en
français normal. Mêmes contrôles des valeurs insérées, pour chacune de ses variantes (séparées par « ‖ ») ; une clé
qui n'existe plus en anglais n'est qu'un avertissement.

Usage : traductions.py [<racine du dépôt>]
Code de sortie : 0 sans erreur (les avertissements n'échouent pas) ; 1 sinon.
"""
import re
import sys
from pathlib import Path

LANGUES = ["en", "es", "de", "it"]
FAMILLES = {
    # Nom : chemin du fichier pour chaque langue (l'anglais dit quels textes traduire).
    "app": "Ligne/{}.lproj/Localizable.strings",
    "autorisations": "Ligne/{}.lproj/InfoPlist.strings",
    "widgets": "LigneWidgets/{}.lproj/Localizable.strings",
    "LigneCore": "Packages/LigneCore/Sources/LigneCore/Resources/{}.lproj/Localizable.strings",
}

# Le français fun : une langue à part, partielle exprès. « ‖ » sépare des variantes (phrases dites à voix haute).
FUN = "Ligne/fr-AQ.lproj/Localizable.strings"
VARIANTES = "‖"

TOKEN = re.compile(r'\s+|/\*.*?\*/|//[^\n]*|"((?:[^"\\]|\\.)*)"|=|;', re.S)
SPEC = re.compile(r"%(?:(\d+)\$)?([-+ #0]*\d*(?:\.\d+)?)(hh|h|ll|l|q|z|t|j)?([@dDiuUxXoOfeEgGcCsSpaA%])")


def unescape(text):
    out, i = [], 0
    while i < len(text):
        c = text[i]
        if c == "\\" and i + 1 < len(text):
            n = text[i + 1]
            if n in "uU":
                out.append(chr(int(text[i + 2:i + 6], 16)))
                i += 6
                continue
            out.append({"n": "\n", "t": "\t", "r": "\r"}.get(n, n))
            i += 2
        else:
            out.append(c)
            i += 1
    return "".join(out)


def parse(path):
    """[(clé, valeur)] dans l'ordre du fichier ; ValueError si la syntaxe est mauvaise."""
    text = Path(path).read_text(encoding="utf-8")
    pos, entries, state, key = 0, [], 0, None
    while pos < len(text):
        m = TOKEN.match(text, pos)
        if not m:
            raise ValueError(f"syntaxe inattendue : {text[pos:pos + 60]!r}")
        tok = m.group(0)
        pos = m.end()
        if tok.isspace() or tok.startswith("/*") or tok.startswith("//"):
            continue
        if state == 0 and tok.startswith('"'):
            key, state = unescape(m.group(1)), 1
        elif state == 1 and tok == "=":
            state = 2
        elif state == 2 and tok.startswith('"'):
            value, state = unescape(m.group(1)), 3
        elif state == 3 and tok == ";":
            entries.append((key, value))
            state = 0
        else:
            raise ValueError(f"{tok!r} inattendu près de {text[max(0, pos - 60):pos]!r}")
    if state != 0:
        raise ValueError("dernière entrée non terminée")
    return entries


def specs(text):
    """Les valeurs insérées : {position: type}. Les %@ sans position sont numérotés dans l'ordre."""
    found, n = {}, 0
    for m in SPEC.finditer(text):
        if m.group(4) == "%":
            continue
        n += 1
        found[int(m.group(1)) if m.group(1) else n] = (m.group(3) or "") + m.group(4)
    return found


def check_values(source, translation):
    """Ce qui cloche dans les valeurs insérées d'une traduction (liste vide si tout va bien)."""
    allowed = specs(source)
    problems = []
    for position, kind in sorted(specs(translation).items()):
        if position not in allowed:
            problems.append(f"valeur n° {position} absente du français")
        elif allowed[position] != kind:
            problems.append(f"valeur n° {position} : %{kind} au lieu de %{allowed[position]}")
    return problems


def verifier(racine):
    """(erreurs, avertissements) : listes de (fichier, message)."""
    racine = Path(racine)
    erreurs, avertissements = [], []
    for famille, motif in FAMILLES.items():
        anglais_path = racine / motif.format("en")
        if not anglais_path.exists():
            erreurs.append((motif.format("en"), "fichier anglais introuvable"))
            continue
        francais = {}
        if famille == "autorisations":
            try:
                francais = dict(parse(racine / motif.format("fr")))
            except (OSError, ValueError) as error:
                erreurs.append((motif.format("fr"), str(error)))
                continue
        try:
            reference = [k for k, _ in parse(anglais_path)]
        except ValueError as error:
            erreurs.append((motif.format("en"), str(error)))
            continue
        for langue in LANGUES:
            fichier = motif.format(langue)
            path = racine / fichier
            if not path.exists():
                avertissements.append((fichier, "fichier absent : textes en français"))
                continue
            try:
                entries = parse(path)
            except ValueError as error:
                erreurs.append((fichier, str(error)))
                continue
            keys = [k for k, _ in entries]
            for key in sorted(set(k for k in keys if keys.count(k) > 1)):
                erreurs.append((fichier, f"clé en double : {key!r}"))
            for key, value in entries:
                if famille == "autorisations" and key not in francais:
                    erreurs.append((fichier, f"{key!r} absent de {motif.format('fr')}"))
                    continue
                source = francais[key] if famille == "autorisations" else key
                for problem in check_values(source, value):
                    erreurs.append((fichier, f"{key!r} : {problem}"))
            if langue == "en":
                continue
            present = set(keys)
            manquants = [k for k in reference if k not in present]
            if manquants:
                liste = " ; ".join(repr(k) for k in manquants[:10]) + (" ; …" if len(manquants) > 10 else "")
                avertissements.append((fichier, f"{len(manquants)} texte(s) à traduire (affichés en français) : {liste}"))
            en_trop = [k for k in keys if k not in set(reference)]
            if en_trop:
                liste = " ; ".join(repr(k) for k in en_trop[:10]) + (" ; …" if len(en_trop) > 10 else "")
                avertissements.append((fichier, f"{len(en_trop)} clé(s) absente(s) de l'anglais : {liste}"))
    verifier_fun(racine, erreurs, avertissements)
    return erreurs, avertissements


def verifier_fun(racine, erreurs, avertissements):
    """Le français fun : syntaxe, clés en double, valeurs insérées de chaque variante ; clés inconnues de l'anglais."""
    path = racine / FUN
    if not path.exists():
        return
    try:
        entries = parse(path)
        reference = {k for k, _ in parse(racine / FAMILLES["app"].format("en"))}
    except (OSError, ValueError) as error:
        erreurs.append((FUN, str(error)))
        return
    keys = [k for k, _ in entries]
    for key in sorted(set(k for k in keys if keys.count(k) > 1)):
        erreurs.append((FUN, f"clé en double : {key!r}"))
    for key, value in entries:
        for variante in value.split(VARIANTES):
            if not variante.strip():
                erreurs.append((FUN, f"{key!r} : variante vide"))
            for problem in check_values(key, variante):
                erreurs.append((FUN, f"{key!r} : {problem}"))
    en_trop = [k for k in keys if k not in reference]
    if en_trop:
        liste = " ; ".join(repr(k) for k in en_trop[:10]) + (" ; …" if len(en_trop) > 10 else "")
        avertissements.append((FUN, f"{len(en_trop)} clé(s) absente(s) de l'anglais : {liste}"))


def main(argv):
    racine = argv[1] if len(argv) > 1 else Path(__file__).resolve().parent.parent
    erreurs, avertissements = verifier(racine)
    for fichier, message in avertissements:
        print(f"::warning file={fichier}::{message}")
    for fichier, message in erreurs:
        print(f"::error file={fichier}::{message}")
    print(f"Traductions : {len(erreurs)} erreur(s), {len(avertissements)} avertissement(s).")
    return 1 if erreurs else 0


if __name__ == "__main__":
    sys.exit(main(sys.argv))
