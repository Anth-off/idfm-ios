#!/usr/bin/env python3
"""Modèles 3D des véhicules de la carte en direct (bus, tram, métros, RER, trains, câble), en glTF binaire (.glb).

Les véhicules sont dessinés ici, en Python pur (aucune dépendance) : une carrosserie « lissée » le long du véhicule
(sections arrondies, vitres affleurantes, portes, nez des cabines), des roues ou des bogies, l'équipement de toit.

Pour chaque véhicule, trois fichiers, posés ensemble au même endroit sur la carte :
- `<nom>.glb`        : la caisse (blanc IDFM, vitres, bas de caisse, feux), de jour ;
- `<nom>-nuit.glb`   : la même, vitres éclairées de l'intérieur et feux allumés ;
- `<nom>-livree.glb` : les parties peintes à la couleur de la ligne (toit et bas de caisse), en blanc : la carte les
                       teinte (`model-color`) avec la couleur de chaque ligne.

Repère glTF : x à droite du véhicule, y vers le haut, l'avant vers −z, en mètres, l'origine au sol au milieu du
véhicule. Mapbox pose l'avant (−z) au nord quand la rotation est nulle : la rotation de la carte est donc le cap.

Usage : python3 scripts/modeles3d.py [dossier]   (par défaut Ligne/Map/Modeles)
"""

from __future__ import annotations

import json
import math
import os
import struct
import sys

# --- Matières -------------------------------------------------------------------------------------------------------

# Couleur de base (linéaire, 0–1), métal, rugosité ; émission de jour et de nuit.
MATIERES = {
    "caisse":   {"couleur": (0.86, 0.88, 0.90), "metal": 0.05, "rugosite": 0.42},
    "livree":   {"couleur": (1.0, 1.0, 1.0), "metal": 0.05, "rugosite": 0.38},
    "vitre":    {"couleur": (0.035, 0.05, 0.07), "metal": 0.4, "rugosite": 0.12,
                 "nuit": (0.86, 0.63, 0.34)},
    # Le pare-brise : la cabine est sombre la nuit, on ne voit qu'un reflet de la salle derrière.
    "parebrise": {"couleur": (0.03, 0.04, 0.055), "metal": 0.45, "rugosite": 0.08,
                  "nuit": (0.16, 0.12, 0.07)},
    "toit":     {"couleur": (0.66, 0.69, 0.72), "metal": 0.25, "rugosite": 0.55},
    "sombre":   {"couleur": (0.05, 0.055, 0.06), "metal": 0.0, "rugosite": 0.8},
    "gris":     {"couleur": (0.42, 0.45, 0.48), "metal": 0.3, "rugosite": 0.5},
    "phare":    {"couleur": (0.95, 0.95, 0.9), "metal": 0.0, "rugosite": 0.2,
                 "jour": (0.35, 0.35, 0.33), "nuit": (1.0, 0.97, 0.86)},
    "feu":      {"couleur": (0.6, 0.02, 0.02), "metal": 0.0, "rugosite": 0.3,
                 "jour": (0.25, 0.0, 0.0), "nuit": (1.0, 0.05, 0.03)},
    "girouette": {"couleur": (0.02, 0.02, 0.02), "metal": 0.0, "rugosite": 0.3,
                  "jour": (0.55, 0.32, 0.02), "nuit": (0.95, 0.55, 0.05)},
}


class Maillage:
    """Des triangles rangés par matière ; sommets partagés seulement à l'intérieur d'un même lissage."""

    def __init__(self):
        self.groupes: dict[str, dict] = {}

    def _groupe(self, matiere):
        return self.groupes.setdefault(matiere, {"positions": [], "normales": [], "indices": [], "index": {}})

    def sommet(self, matiere, position, normale, cle=None):
        g = self._groupe(matiere)
        if cle is not None and cle in g["index"]:
            return g["index"][cle]
        g["positions"].append(tuple(position))
        g["normales"].append(tuple(normale))
        i = len(g["positions"]) - 1
        if cle is not None:
            g["index"][cle] = i
        return i

    def triangle(self, matiere, a, b, c):
        self._groupe(matiere)["indices"].extend((a, b, c))

    def facette(self, matiere, points):
        """Un polygone plan convexe, ombré à plat (normale calculée, sens des points : extérieur vu de face)."""
        n = normale_polygone(points)
        ids = [self.sommet(matiere, p, n) for p in points]
        for k in range(1, len(ids) - 1):
            self.triangle(matiere, ids[0], ids[k], ids[k + 1])

    def fusionner(self, autre: "Maillage"):
        for matiere, g in autre.groupes.items():
            dest = self._groupe(matiere)
            decalage = len(dest["positions"])
            dest["positions"].extend(g["positions"])
            dest["normales"].extend(g["normales"])
            dest["indices"].extend(i + decalage for i in g["indices"])

    def triangles(self):
        return sum(len(g["indices"]) // 3 for g in self.groupes.values())


def sub(a, b):
    return (a[0] - b[0], a[1] - b[1], a[2] - b[2])


def add(a, b):
    return (a[0] + b[0], a[1] + b[1], a[2] + b[2])


def mul(a, k):
    return (a[0] * k, a[1] * k, a[2] * k)


def croix(a, b):
    return (a[1] * b[2] - a[2] * b[1], a[2] * b[0] - a[0] * b[2], a[0] * b[1] - a[1] * b[0])


def unite(v):
    n = math.sqrt(v[0] ** 2 + v[1] ** 2 + v[2] ** 2)
    return (0.0, 1.0, 0.0) if n < 1e-12 else (v[0] / n, v[1] / n, v[2] / n)


def normale_polygone(points):
    # Méthode de Newell : robuste pour des polygones presque plans.
    nx = ny = nz = 0.0
    for i, p in enumerate(points):
        q = points[(i + 1) % len(points)]
        nx += (p[1] - q[1]) * (p[2] + q[2])
        ny += (p[2] - q[2]) * (p[0] + q[0])
        nz += (p[0] - q[0]) * (p[1] + q[1])
    return unite((nx, ny, nz))


# --- Section de caisse -----------------------------------------------------------------------------------------------

class Section:
    """La section d'une caisse : un rectangle aux coins arrondis (arrondi de toit plus grand), flancs un peu rentrés
    en haut. Les points vont du milieu du plancher, par le flanc droit (+x), le toit, puis le flanc gauche.

    `niveaux` : les hauteurs où la matière change sur les flancs (bas de caisse, vitres, haut de caisse) ; elles
    deviennent des points de la section, pour que les bandes de couleur soient nettes."""

    def __init__(self, largeur, bas, haut, rayon_toit, rayon_bas=0.12, rentree=0.06, niveaux=(), pas_arrondi=4):
        self.largeur = largeur
        self.bas = bas
        self.haut = haut
        demi = largeur / 2
        points = []  # (x, y, nx, ny)
        # Plancher (du milieu vers la droite), puis arrondi bas droit.
        points.append((0.0, bas, 0.0, -1.0))
        for k in range(pas_arrondi + 1):
            a = -math.pi / 2 + (math.pi / 2) * k / pas_arrondi
            cx, cy = demi - rayon_bas, bas + rayon_bas
            points.append((cx + rayon_bas * math.cos(a), cy + rayon_bas * math.sin(a), math.cos(a), math.sin(a)))
        # Flanc droit, de bas en haut, avec la rentrée (le flanc se penche vers l'intérieur au-dessus de mi-hauteur).
        haut_flanc = haut - rayon_toit
        debut_flanc = bas + rayon_bas
        def x_flanc(y):
            t = max(0.0, (y - (bas + (haut - bas) * 0.45)) / max(1e-6, haut_flanc - (bas + (haut - bas) * 0.45)))
            return demi - rentree * t * t
        for y in sorted(set(v for v in niveaux if debut_flanc < v < haut_flanc)):
            points.append((x_flanc(y), y, 1.0, 0.0))
        # Arrondi de toit, côté droit, puis gauche.
        demi_haut = x_flanc(haut_flanc)
        cx, cy = demi_haut - rayon_toit, haut_flanc
        for k in range(pas_arrondi * 2 + 1):
            a = (math.pi / 2) * k / (pas_arrondi * 2)
            points.append((cx + rayon_toit * math.cos(a), cy + rayon_toit * math.sin(a), math.cos(a), math.sin(a)))
        points.append((0.0, haut, 0.0, 1.0))
        # Moitié gauche : symétrique (sans répéter le milieu du toit ni le milieu du plancher).
        droite = points[1:-1]
        gauche = [(-x, y, -nx, ny) for (x, y, nx, ny) in reversed(droite)]
        self.points = points + gauche  # boucle fermée : le dernier point rejoint le premier (milieu du plancher)

    def demi_largeur(self, y):
        """Demi-largeur de la section à la hauteur y : le flanc droit, du milieu du plancher au milieu du toit."""
        droite = self.points[: self.points.index((0.0, self.haut, 0.0, 1.0)) + 1]
        best = 0.0
        for a, b in zip(droite, droite[1:]):
            lo, hi = min(a[1], b[1]), max(a[1], b[1])
            if lo - 1e-9 <= y <= hi + 1e-9:
                if hi - lo < 1e-9:
                    best = max(best, a[0], b[0])
                else:
                    t = (y - a[1]) / (b[1] - a[1])
                    best = max(best, a[0] + (b[0] - a[0]) * t)
        return best


_CAISSES = 0


def caisse(maillage, section: Section, stations, matiere_face, avant=None, arriere=None):
    """Une caisse « lissée » le long de z.

    stations : liste de (z, echelle_largeur, echelle_hauteur, pente) du nez (z le plus petit) vers l'arrière ; la pente
               incline la section (z + pente × (y − bas)), pour un pare-brise couché.
    matiere_face(j, cote, z0, z1, y0, y1) : la matière d'une facette entre les points j et j+1 de la section
               (cote : +1 à droite, −1 à gauche, 0 toit ou plancher), entre z0 et z1, entre les hauteurs y0 et y1.
    avant / arriere : fonctions (x, y) → matière pour les faces d'extrémité (ou None : pas de face).
    """
    pts = section.points
    n = len(pts)
    global _CAISSES
    _CAISSES += 1
    numero = _CAISSES

    def position(i, j):
        z, ex, ey, pente = stations[i]
        x, y, _, _ = pts[j]
        yy = section.bas + (y - section.bas) * ey
        return (x * ex, yy, z + pente * (yy - section.bas))

    # Normales lissées : moyenne des facettes voisines dans la caisse.
    normales = {}
    for i in range(len(stations) - 1):
        for j in range(n):
            j2 = (j + 1) % n
            a, b, c, d = position(i, j), position(i, j2), position(i + 1, j2), position(i + 1, j)
            nf = normale_polygone([a, b, c, d])
            for cle in ((i, j), (i, j2), (i + 1, j2), (i + 1, j)):
                acc = normales.setdefault(cle, [0.0, 0.0, 0.0])
                acc[0] += nf[0]
                acc[1] += nf[1]
                acc[2] += nf[2]
    for i in range(len(stations) - 1):
        z0, z1 = stations[i][0], stations[i + 1][0]
        for j in range(n):
            j2 = (j + 1) % n
            pa, pb = pts[j], pts[j2]
            cote = 1 if pa[0] > 1e-6 and pb[0] > 1e-6 else (-1 if pa[0] < -1e-6 and pb[0] < -1e-6 else 0)
            # Les faces presque horizontales (toit, plancher) n'ont pas de côté.
            if abs(pa[1] - pb[1]) < 1e-6 and abs(pa[0]) < section.largeur * 0.45:
                cote = 0
            matiere = matiere_face(j, cote, z0, z1, min(pa[1], pb[1]), max(pa[1], pb[1]))
            if matiere is None:
                continue
            cles = [(i, j), (i, j2), (i + 1, j2), (i + 1, j)]
            ids = []
            for (si, sj) in cles:
                p = position(si, sj)
                nv = unite(tuple(normales[(si, sj)]))
                ids.append(maillage.sommet(matiere, p, nv, cle=("caisse", numero, si, sj)))
            # Sens direct vu de l'extérieur : a → b (le long de la section) → c → d (vers l'arrière).
            a, b, c, d = ids
            maillage.triangle(matiere, a, b, c)
            maillage.triangle(matiere, a, c, d)

    def extremite(i, matiere_de, vers_avant):
        z, ex, ey, pente = stations[i]
        # Bandes horizontales aux hauteurs des points de la section : le contour suit exactement la caisse.
        niveaux = sorted(set(round(section.bas + (p[1] - section.bas) * ey, 6) for p in pts))
        coupes_x = sorted(set([0.0] + [c for c in getattr(matiere_de, "coupes", ())]))
        for y0, y1 in zip(niveaux, niveaux[1:]):
            w0 = section.demi_largeur(section.bas + (y0 - section.bas) / ey) * ex
            w1 = section.demi_largeur(section.bas + (y1 - section.bas) / ey) * ex
            # Découpe en x : symétrique, aux coupes demandées (fractions de la demi-largeur).
            fr = sorted(set([-1.0, 1.0] + [c for c in coupes_x] + [-c for c in coupes_x]))
            for f0, f1 in zip(fr, fr[1:]):
                xm = (f0 + f1) / 2
                ym = (y0 + y1) / 2
                matiere = matiere_de(xm, ym)
                if matiere is None:
                    continue
                p00 = (f0 * w0, y0, z + pente * (y0 - section.bas))
                p10 = (f1 * w0, y0, z + pente * (y0 - section.bas))
                p11 = (f1 * w1, y1, z + pente * (y1 - section.bas))
                p01 = (f0 * w1, y1, z + pente * (y1 - section.bas))
                quad = [p00, p10, p11, p01] if not vers_avant else [p00, p01, p11, p10]
                if abs(p11[0] - p01[0]) < 1e-7 and abs(p00[0] - p10[0]) < 1e-7:
                    continue
                maillage.facette(matiere, quad)

    if avant is not None:
        extremite(0, avant, vers_avant=True)
    if arriere is not None:
        extremite(len(stations) - 1, arriere, vers_avant=False)


class Extremite:
    """Matières d'une face d'extrémité : une fonction (x en fraction de demi-largeur, y en m) → matière, et les
    coupes en x (fractions) où la matière change."""

    def __init__(self, fonction, coupes=()):
        self.fonction = fonction
        self.coupes = coupes

    def __call__(self, x, y):
        return self.fonction(x, y)


# --- Pièces simples --------------------------------------------------------------------------------------------------

def boite(maillage, matiere, x0, x1, y0, y1, z0, z1, chanfrein=0.0):
    """Une boîte (chanfreinée sur les arêtes verticales et du haut si `chanfrein` > 0), ombrée à plat."""
    c = min(chanfrein, (x1 - x0) / 3, (y1 - y0) / 3, (z1 - z0) / 3)
    if c <= 0:
        faces = [
            [(x0, y0, z1), (x1, y0, z1), (x1, y1, z1), (x0, y1, z1)],  # +z
            [(x1, y0, z0), (x0, y0, z0), (x0, y1, z0), (x1, y1, z0)],  # −z
            [(x1, y0, z1), (x1, y0, z0), (x1, y1, z0), (x1, y1, z1)],  # +x
            [(x0, y0, z0), (x0, y0, z1), (x0, y1, z1), (x0, y1, z0)],  # −x
            [(x0, y1, z1), (x1, y1, z1), (x1, y1, z0), (x0, y1, z0)],  # +y
            [(x0, y0, z0), (x1, y0, z0), (x1, y0, z1), (x0, y0, z1)],  # −y
        ]
        for f in faces:
            maillage.facette(matiere, f)
        return
    # Boîte chanfreinée : un octogone en plan (x, z), extrudé, dont le haut est rentré de c.
    plan = [(x0 + c, z0), (x1 - c, z0), (x1, z0 + c), (x1, z1 - c), (x1 - c, z1), (x0 + c, z1), (x0, z1 - c), (x0, z0 + c)]
    haut = [(x0 + 2 * c, z0 + c), (x1 - 2 * c, z0 + c), (x1 - c, z0 + 2 * c), (x1 - c, z1 - 2 * c),
            (x1 - 2 * c, z1 - c), (x0 + 2 * c, z1 - c), (x0 + c, z1 - 2 * c), (x0 + c, z0 + 2 * c)]
    ym = y1 - c
    for k in range(8):
        a, b = plan[k], plan[(k + 1) % 8]
        maillage.facette(matiere, [(b[0], y0, b[1]), (a[0], y0, a[1]), (a[0], ym, a[1]), (b[0], ym, b[1])])
        ha, hb = haut[k], haut[(k + 1) % 8]
        maillage.facette(matiere, [(b[0], ym, b[1]), (a[0], ym, a[1]), (ha[0], y1, ha[1]), (hb[0], y1, hb[1])])
    maillage.facette(matiere, [(p[0], y1, p[1]) for p in reversed(haut)])
    maillage.facette(matiere, [(p[0], y0, p[1]) for p in plan])


def disque_oriente(maillage, matiere, points, exterieur):
    """Un polygone dont la normale doit pointer vers `exterieur` (vecteur)."""
    n = normale_polygone(points)
    if n[0] * exterieur[0] + n[1] * exterieur[1] + n[2] * exterieur[2] < 0:
        points = list(reversed(points))
    maillage.facette(matiere, points)


def roue_orientee(maillage, x_centre, z_centre, rayon, epaisseur, cote, segments=14):
    """Une roue d'axe x ; `cote` = +1 à droite (face extérieure vers +x), −1 à gauche."""
    xi = x_centre - cote * epaisseur / 2
    xe = x_centre + cote * epaisseur / 2
    cercle = [(z_centre + rayon * math.cos(2 * math.pi * k / segments), rayon + rayon * math.sin(2 * math.pi * k / segments))
              for k in range(segments)]
    for k in range(segments):
        (za, ya), (zb, yb) = cercle[k], cercle[(k + 1) % segments]
        quad = [(xi, ya, za), (xe, ya, za), (xe, yb, zb), (xi, yb, zb)]
        centre = (x_centre, rayon, z_centre)
        milieu = (x_centre, (ya + yb) / 2, (za + zb) / 2)
        disque_oriente(maillage, "sombre", quad, sub(milieu, centre))
    disque_oriente(maillage, "sombre", [(xe, y, z) for (z, y) in cercle], (cote, 0, 0))
    jante = [(xe + cote * 0.01, rayon + (y - rayon) * 0.6, z_centre + (z - z_centre) * 0.6) for (z, y) in cercle]
    disque_oriente(maillage, "gris", jante, (cote, 0, 0))


# --- Motifs des flancs -----------------------------------------------------------------------------------------------

def motif(longueur_utile, z_debut, fenetre, montant, portes=(), largeur_porte=1.3):
    """Les intervalles en z de la bande des vitres : [(z0, z1, 'vitre' | 'montant' | 'porte')], de z_debut sur
    longueur_utile, fenêtres de `fenetre` m séparées de montants de `montant` m ; `portes` : positions (m depuis z_debut)
    des portes, qui remplacent les fenêtres."""
    intervalles = []
    z = z_debut
    fin = z_debut + longueur_utile
    portes = sorted(portes)
    while z < fin - 1e-6:
        porte = next((p for p in portes if z_debut + p - 1e-6 <= z < z_debut + p + largeur_porte - 1e-6), None)
        prochaine_porte = next((z_debut + p for p in portes if z_debut + p > z + 1e-6), None)
        if porte is not None:
            z1 = min(fin, z_debut + porte + largeur_porte)
            intervalles.append((z, z1, "porte"))
            z = z1
            if z < fin - 1e-6:
                z1 = min(fin, z + montant)
                intervalles.append((z, z1, "montant"))
                z = z1
            continue
        z1 = min(fin, z + fenetre)
        if prochaine_porte is not None and z1 > prochaine_porte - montant:
            z1 = prochaine_porte - montant
            if z1 - z < 0.4:
                intervalles.append((z, prochaine_porte, "montant"))
                z = prochaine_porte
                continue
        intervalles.append((z, z1, "vitre"))
        z = z1
        if z < fin - 1e-6:
            z_montant = min(fin, z + montant)
            if prochaine_porte is not None and abs(z_montant - prochaine_porte) < montant:
                z_montant = prochaine_porte
            intervalles.append((z, z_montant, "montant"))
            z = z_montant
    return intervalles


def type_a(intervalles, z):
    for (a, b, t) in intervalles:
        if a - 1e-6 <= z <= b + 1e-6:
            return t
    return "montant"


def stations_depuis(intervalles, z_avant, z_arriere, nez=(), queue=()):
    """Les stations de la caisse : le nez, chaque frontière de fenêtre ou de porte, la queue. Les stations du nez et
    de la queue sont des (z, ex, ey, pente) ; les autres sont droites."""
    zs = sorted(set([round(a, 5) for (a, _, _) in intervalles] + [round(b, 5) for (_, b, _) in intervalles]))
    zmin = nez[-1][0] if nez else z_avant
    zmax = queue[0][0] if queue else z_arriere
    milieu = [(z, 1.0, 1.0, 0.0) for z in zs if zmin + 1e-4 < z < zmax - 1e-4]
    return list(nez) + milieu + list(queue)


# --- Véhicules -------------------------------------------------------------------------------------------------------

def bus():
    """Un bus standard de 12 m (plancher bas, trois portes à droite, toit à batteries)."""
    m = Maillage()
    L, W = 12.0, 2.55
    bas, haut = 0.34, 3.0
    v0, v1 = 1.02, 2.5   # bande des vitres
    s = Section(W, bas, haut, rayon_toit=0.32, rayon_bas=0.1, rentree=0.05, niveaux=(0.62, v0, v1))
    zf, zr = -L / 2, L / 2
    portes = (0.25, 4.9, 9.2)
    intervalles = motif(L - 0.5, zf + 0.25, fenetre=1.55, montant=0.14, portes=portes, largeur_porte=1.25)
    gauche = motif(L - 0.9, zf + 0.6, fenetre=1.6, montant=0.14)
    nez = [(zf, 0.985, 0.985, -0.03), (zf + 0.12, 1.0, 1.0, 0.0)]
    queue = [(zr - 0.1, 1.0, 1.0, 0.0), (zr, 0.985, 0.99, 0.0)]
    stations = stations_depuis(intervalles + gauche, zf, zr, nez, queue)

    def flanc(j, cote, z0, z1, y0, y1):
        zm = (z0 + z1) / 2
        ym = (y0 + y1) / 2
        if cote == 0:
            return "livree" if ym > 2 else "sombre"
        if ym < 0.62:
            return "sombre"
        t = type_a(intervalles if cote > 0 else gauche, zm)
        if cote > 0 and t == "porte" and ym < v1:
            return "vitre"
        if v0 <= ym <= v1:
            return "vitre" if t in ("vitre", "porte") else "caisse"
        if ym < v0:
            return "livree"
        return "caisse"

    def face_avant(x, y):
        ax = abs(x)
        if y < 0.62:
            return "sombre"
        if y < 0.9:
            return "phare" if ax > 0.68 else "livree"
        if y < 2.62:
            return "parebrise" if ax < 0.9 else "caisse"
        if y < 2.86:
            return "girouette" if ax < 0.7 else "caisse"
        return "caisse"

    def face_arriere(x, y):
        ax = abs(x)
        if y < 0.62:
            return "sombre"
        if 0.75 < y < 1.25 and ax > 0.72:
            return "feu"
        if 1.7 < y < 2.55 and ax < 0.8:
            return "vitre"
        if y < v0:
            return "livree"
        return "caisse"

    caisse(m, s, stations, flanc,
           avant=Extremite(face_avant, coupes=(0.68, 0.7, 0.9)),
           arriere=Extremite(face_arriere, coupes=(0.72, 0.8)))
    # Roues (dans les passages de roue : seul le bas dépasse).
    for z in (zf + 2.6, zr - 3.0):
        for cote in (1, -1):
            roue_orientee(m, cote * (W / 2 - 0.16), z, 0.48, 0.3, cote)
    # Toit : batteries et climatisation.
    boite(m, "toit", -0.72, 0.72, haut - 0.02, haut + 0.28, zf + 4.6, zf + 8.6, chanfrein=0.1)
    boite(m, "toit", -0.6, 0.6, haut - 0.02, haut + 0.24, zf + 1.4, zf + 2.6, chanfrein=0.08)
    return m, L


def tram(modules=5):
    """Un tramway à `modules` caisses articulées (≈ 33 m pour 5), nez arrondi et pare-brise couché."""
    m = Maillage()
    W, bas, haut = 2.4, 0.3, 3.3
    v0, v1 = 1.0, 2.55
    longueurs = [7.2] + [5.8] * (modules - 2) + [7.2]
    jeu = 0.28
    L = sum(longueurs) + jeu * (modules - 1)
    z = -L / 2
    s = Section(W, bas, haut, rayon_toit=0.38, rayon_bas=0.12, rentree=0.07, niveaux=(0.6, v0, v1))
    for k, lk in enumerate(longueurs):
        zf, zr = z, z + lk
        cabine_avant = k == 0
        cabine_arriere = k == len(longueurs) - 1
        debut = zf + (1.6 if cabine_avant else 0.2)
        fin = zr - (1.6 if cabine_arriere else 0.2)
        portes = (0.9,) if (lk > 6 or modules == 1) else (1.9,)
        intervalles = motif(fin - debut, debut, fenetre=1.25, montant=0.16, portes=portes, largeur_porte=1.3)
        nez = [(zf, 0.86, 0.94, 0.42), (zf + 0.5, 0.95, 0.985, 0.25), (zf + 1.2, 1.0, 1.0, 0.0)] if cabine_avant \
            else [(zf, 1.0, 1.0, 0.0)]
        queue = [(zr - 1.2, 1.0, 1.0, 0.0), (zr - 0.5, 0.95, 0.985, -0.25), (zr, 0.86, 0.94, -0.42)] if cabine_arriere \
            else [(zr, 1.0, 1.0, 0.0)]
        stations = stations_depuis(intervalles, zf, zr, nez, queue)

        def flanc(j, cote, z0, z1, y0, y1, intervalles=intervalles, zf=zf, zr=zr, ca=cabine_avant, cr=cabine_arriere):
            zm = (z0 + z1) / 2
            ym = (y0 + y1) / 2
            if cote == 0:
                return "livree" if ym > 2 else "sombre"
            if ym < 0.6:
                return "sombre"
            if (ca and zm < zf + 1.2) or (cr and zm > zr - 1.2):
                # Le nez : vitres de la cabine en haut, couleur de la ligne en bas.
                return "vitre" if v0 + 0.2 <= ym <= v1 + 0.15 else ("livree" if ym < v0 + 0.2 else "caisse")
            t = type_a(intervalles, zm)
            if t == "porte" and ym < v1:
                return "vitre"
            if v0 <= ym <= v1:
                return "vitre" if t in ("vitre", "porte") else "caisse"
            return "livree" if ym < v0 else "caisse"

        def face_cabine(x, y):
            ax = abs(x)
            if y < 0.6:
                return "sombre"
            if y < 1.0:
                return "phare" if ax > 0.62 and 0.7 < y else "livree"
            if y < 2.75:
                return "vitre" if ax < 0.86 else "caisse"
            if y < 2.98:
                return "girouette" if ax < 0.6 else "caisse"
            return "caisse"

        face_jeu = Extremite(lambda x, y: "sombre")
        caisse(m, s, stations, flanc,
               avant=Extremite(face_cabine, coupes=(0.6, 0.62, 0.86)) if cabine_avant else face_jeu,
               arriere=Extremite(face_cabine, coupes=(0.6, 0.62, 0.86)) if cabine_arriere else face_jeu)
        # Équipement de toit (un module sur deux) et soufflet entre les caisses.
        if k % 2 == 0:
            milieu = (zf + zr) / 2
            boite(m, "toit", -0.6, 0.6, haut - 0.02, haut + 0.26, milieu - 1.5, milieu + 1.5, chanfrein=0.08)
        if k < len(longueurs) - 1:
            boite(m, "sombre", -W / 2 + 0.12, W / 2 - 0.12, bas + 0.2, haut - 0.15, zr - 0.02, zr + jeu + 0.02)
        z = zr + jeu
    pantographe(m, -L / 2 + 7.2 + jeu + 2.9, haut + 0.3)
    return m, L


def pantographe(m, z, y):
    """Un pantographe replié : deux bras en losange et l'archet."""
    boite(m, "sombre", -0.35, 0.35, y, y + 0.08, z - 0.6, z + 0.6)
    boite(m, "sombre", -0.06, 0.06, y + 0.08, y + 0.5, z - 0.05, z + 0.05)
    boite(m, "gris", -0.8, 0.8, y + 0.5, y + 0.56, z - 0.08, z + 0.08)


def rame(cars, longueur_voiture, W, haut, etages=1, nez_pente=0.35, jeu=0.6, fenetre=1.1, montant=0.25,
         portes=(1.6, 8.0), largeur_porte=1.6, pantographes=()):
    """Une rame de métro, de RER ou de train : `cars` voitures, deux cabines, une ou deux rangées de vitres."""
    m = Maillage()
    bas = 0.95
    if etages == 1:
        v_bandes = [(1.95, 3.05)]
        niveaux = (1.3, 1.95, 3.05)
    else:
        v_bandes = [(1.25, 2.05), (2.85, 3.7)]
        niveaux = (1.25, 2.05, 2.85, 3.7)
    s = Section(W, bas, haut, rayon_toit=0.45 if etages == 1 else 0.55, rayon_bas=0.1, rentree=0.08, niveaux=niveaux)
    L = cars * longueur_voiture + (cars - 1) * jeu
    z = -L / 2
    for k in range(cars):
        zf, zr = z, z + longueur_voiture
        ca, cr = k == 0, k == cars - 1
        debut = zf + (2.6 if ca else 0.6)
        fin = zr - (2.6 if cr else 0.6)
        ps = tuple(p for p in portes if p + largeur_porte < fin - debut)
        if longueur_voiture > 20:
            ps = tuple(sorted(set(ps + (longueur_voiture - 2 * 0.6 - largeur_porte - 1.6,))))
        intervalles = motif(fin - debut, debut, fenetre=fenetre, montant=montant, portes=ps, largeur_porte=largeur_porte)
        nez = [(zf, 0.88, 0.9, nez_pente), (zf + 0.8, 0.97, 0.98, nez_pente * 0.45), (zf + 2.0, 1.0, 1.0, 0.0)] if ca \
            else [(zf, 1.0, 1.0, 0.0)]
        queue = [(zr - 2.0, 1.0, 1.0, 0.0), (zr - 0.8, 0.97, 0.98, -nez_pente * 0.45), (zr, 0.88, 0.9, -nez_pente)] if cr \
            else [(zr, 1.0, 1.0, 0.0)]
        stations = stations_depuis(intervalles, zf, zr, nez, queue)

        def flanc(j, cote, z0, z1, y0, y1, intervalles=intervalles, zf=zf, zr=zr, ca=ca, cr=cr):
            zm = (z0 + z1) / 2
            ym = (y0 + y1) / 2
            if cote == 0:
                return "livree" if ym > 2 else "sombre"
            if ym < 1.3 and etages == 1:
                return "livree" if ym > bas + 0.05 else "sombre"
            dans_nez = (ca and zm < zf + 2.0) or (cr and zm > zr - 2.0)
            if dans_nez:
                haut_vitre = v_bandes[-1]
                return "vitre" if haut_vitre[0] <= ym <= haut_vitre[1] else ("livree" if ym < haut_vitre[0] else "caisse")
            t = type_a(intervalles, zm)
            for (a, b) in v_bandes:
                if a <= ym <= b:
                    if t == "porte":
                        return "vitre"
                    return "vitre" if t == "vitre" else "caisse"
            if t == "porte" and ym < v_bandes[-1][1]:
                return "caisse" if etages == 1 else "livree"
            if etages == 2:
                return "livree" if ym < v_bandes[0][0] or (v_bandes[0][1] < ym < v_bandes[1][0]) else "caisse"
            return "livree" if ym < v_bandes[0][0] else "caisse"

        def face_cabine(x, y):
            ax = abs(x)
            vb = v_bandes[-1]
            if y < 1.3:
                return "phare" if ax > 0.6 and y > 1.05 else "livree"
            if vb[0] - 0.35 <= y <= vb[1] + 0.05:
                return "parebrise" if ax < 0.85 else "caisse"
            if vb[1] + 0.05 < y < vb[1] + 0.3:
                return "girouette" if ax < 0.55 else "caisse"
            return "livree" if y < vb[0] - 0.35 else "caisse"

        jeu_face = Extremite(lambda x, y: "sombre")
        caisse(m, s, stations, flanc,
               avant=Extremite(face_cabine, coupes=(0.55, 0.6, 0.85)) if ca else jeu_face,
               arriere=Extremite(face_cabine, coupes=(0.55, 0.6, 0.85)) if cr else jeu_face)
        # Bogies, bas de caisse et intercirculation.
        for zb in (zf + 2.4, zr - 2.4):
            boite(m, "sombre", -W / 2 + 0.25, W / 2 - 0.25, 0.1, bas + 0.02, zb - 1.3, zb + 1.3)
        boite(m, "sombre", -W / 2 + 0.3, W / 2 - 0.3, 0.45, bas + 0.02, zf + 3.8, zr - 3.8)
        if k < cars - 1:
            boite(m, "sombre", -W / 2 + 0.25, W / 2 - 0.25, bas + 0.1, haut - 0.25, zr - 0.02, zr + jeu + 0.02)
        if k in pantographes:
            pantographe(m, (zf + zr) / 2, haut)
        else:
            milieu = (zf + zr) / 2
            boite(m, "toit", -0.55, 0.55, haut - 0.02, haut + 0.16, milieu - 1.8, milieu + 1.8, chanfrein=0.06)
        z = zr + jeu
    return m, L


def cabine():
    """Une cabine du téléphérique (Câble 1), suspendue à 20 m."""
    m = Maillage()
    alt = 20.0
    s = Section(2.1, alt, alt + 2.3, rayon_toit=0.5, rayon_bas=0.4, rentree=0.1, niveaux=(alt + 0.8, alt + 1.9))
    stations = [(-1.1, 0.9, 1.0, 0.0), (-0.9, 1.0, 1.0, 0.0), (0.9, 1.0, 1.0, 0.0), (1.1, 0.9, 1.0, 0.0)]

    def flanc(j, cote, z0, z1, y0, y1):
        ym = (y0 + y1) / 2
        return "vitre" if alt + 0.8 < ym < alt + 1.9 else "livree"

    face = Extremite(lambda x, y: "vitre" if alt + 0.8 < y < alt + 1.9 and abs(x) < 0.8 else "livree", coupes=(0.8,))
    caisse(m, s, stations, flanc, avant=face, arriere=face)
    boite(m, "gris", -0.08, 0.08, alt + 2.3, alt + 4.0, -0.08, 0.08)
    boite(m, "sombre", -0.3, 0.3, alt + 4.0, alt + 4.4, -0.5, 0.5, chanfrein=0.05)
    return m, 2.2


VEHICULES = {
    "bus": bus,
    "tram": lambda: tram(5),
    # Métros : 3 voitures (3bis, 7bis), 5 (la plupart), 6 (1, 4), 8 (14).
    "metro3": lambda: rame(3, 15.1, 2.45, 3.48, nez_pente=0.3, jeu=0.5, fenetre=1.15, montant=0.22, portes=(1.3, 6.4),
                           largeur_porte=1.5),
    "metro5": lambda: rame(5, 15.1, 2.45, 3.48, nez_pente=0.3, jeu=0.5, fenetre=1.15, montant=0.22, portes=(1.3, 6.4),
                           largeur_porte=1.5),
    "metro6": lambda: rame(6, 15.1, 2.45, 3.48, nez_pente=0.3, jeu=0.5, fenetre=1.15, montant=0.22, portes=(1.3, 6.4),
                           largeur_porte=1.5),
    "metro8": lambda: rame(8, 15.1, 2.45, 3.48, nez_pente=0.3, jeu=0.5, fenetre=1.15, montant=0.22, portes=(1.3, 6.4),
                           largeur_porte=1.5),
    # RER à deux niveaux (A, C, D, E) : 5 voitures de 22,4 m ; RER B (un niveau) : 8 voitures de 25,6 m.
    "rer": lambda: rame(5, 22.4, 2.9, 4.32, etages=2, nez_pente=0.55, jeu=0.6, fenetre=1.5, montant=0.3,
                        portes=(1.4, 9.4), largeur_porte=1.95, pantographes=(1, 3)),
    "rerb": lambda: rame(8, 25.6, 2.88, 3.95, etages=1, nez_pente=0.45, jeu=0.6, fenetre=1.6, montant=0.3,
                         portes=(1.6, 7.6, 13.6), largeur_porte=1.6, pantographes=(1, 5)),
    # Transilien (Francilien) : 7 voitures, un niveau.
    "train": lambda: rame(7, 16.0, 2.92, 4.1, etages=1, nez_pente=0.6, jeu=0.5, fenetre=1.5, montant=0.28,
                          portes=(1.4, 8.6), largeur_porte=1.9, pantographes=(2,)),
    "cabine": cabine,
}


# --- glTF binaire ----------------------------------------------------------------------------------------------------

def glb(maillage: Maillage, matieres_gardees, nuit: bool, nom: str) -> bytes:
    groupes = [(mat, g) for mat, g in sorted(maillage.groupes.items()) if mat in matieres_gardees and g["indices"]]
    binaire = bytearray()
    accessors, views, primitives, materials = [], [], [], []

    def vue(donnees: bytes, cible):
        while len(binaire) % 4:
            binaire.append(0)
        offset = len(binaire)
        binaire.extend(donnees)
        views.append({"buffer": 0, "byteOffset": offset, "byteLength": len(donnees), "target": cible})
        return len(views) - 1

    for mat, g in groupes:
        positions = g["positions"]
        normales = g["normales"]
        indices = g["indices"]
        large = len(positions) > 65535
        pos_bytes = b"".join(struct.pack("<3f", *p) for p in positions)
        nor_bytes = b"".join(struct.pack("<3f", *unite(n)) for n in normales)
        idx_bytes = b"".join(struct.pack("<I" if large else "<H", i) for i in indices)
        vp = vue(pos_bytes, 34962)
        vn = vue(nor_bytes, 34962)
        vi = vue(idx_bytes, 34963)
        mins = [min(p[k] for p in positions) for k in range(3)]
        maxs = [max(p[k] for p in positions) for k in range(3)]
        accessors.append({"bufferView": vp, "componentType": 5126, "count": len(positions), "type": "VEC3",
                          "min": mins, "max": maxs})
        ap = len(accessors) - 1
        accessors.append({"bufferView": vn, "componentType": 5126, "count": len(normales), "type": "VEC3"})
        an = len(accessors) - 1
        accessors.append({"bufferView": vi, "componentType": 5125 if large else 5123, "count": len(indices),
                          "type": "SCALAR"})
        ai = len(accessors) - 1
        d = MATIERES[mat]
        materiau = {
            "name": mat,
            "pbrMetallicRoughness": {
                "baseColorFactor": [*d["couleur"], 1.0],
                "metallicFactor": d["metal"],
                "roughnessFactor": d["rugosite"],
            },
        }
        emission = d.get("nuit") if nuit else d.get("jour")
        if emission:
            materiau["emissiveFactor"] = list(emission)
        materials.append(materiau)
        primitives.append({"attributes": {"POSITION": ap, "NORMAL": an}, "indices": ai,
                           "material": len(materials) - 1, "mode": 4})

    gltf = {
        "asset": {"version": "2.0", "generator": "Mon Réseau IDF — scripts/modeles3d.py"},
        "scene": 0,
        "scenes": [{"nodes": [0]}],
        "nodes": [{"mesh": 0, "name": nom}],
        "meshes": [{"name": nom, "primitives": primitives}],
        "materials": materials,
        "accessors": accessors,
        "bufferViews": views,
        "buffers": [{"byteLength": len(binaire)}],
    }
    json_bytes = json.dumps(gltf, separators=(",", ":"), ensure_ascii=False).encode("utf-8")
    while len(json_bytes) % 4:
        json_bytes += b" "
    while len(binaire) % 4:
        binaire.append(0)
    total = 12 + 8 + len(json_bytes) + 8 + len(binaire)
    sortie = bytearray()
    sortie += struct.pack("<III", 0x46546C67, 2, total)
    sortie += struct.pack("<II", len(json_bytes), 0x4E4F534A) + json_bytes
    sortie += struct.pack("<II", len(binaire), 0x004E4942) + binaire
    return bytes(sortie)


CAISSE = {"caisse", "vitre", "parebrise", "toit", "sombre", "gris", "phare", "feu", "girouette"}
LIVREE = {"livree"}


def generer(dossier: str) -> dict:
    os.makedirs(dossier, exist_ok=True)
    resume = {}
    for nom, fabrique in VEHICULES.items():
        maillage, longueur = fabrique()
        fichiers = {
            f"{nom}.glb": glb(maillage, CAISSE, nuit=False, nom=nom),
            f"{nom}-nuit.glb": glb(maillage, CAISSE, nuit=True, nom=nom),
            f"{nom}-livree.glb": glb(maillage, LIVREE, nuit=False, nom=f"{nom}-livree"),
        }
        for fichier, donnees in fichiers.items():
            with open(os.path.join(dossier, fichier), "wb") as f:
                f.write(donnees)
        resume[nom] = {"longueur": round(longueur, 2), "triangles": maillage.triangles(),
                       "octets": sum(len(d) for d in fichiers.values())}
    return resume


if __name__ == "__main__":
    racine = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
    dossier = sys.argv[1] if len(sys.argv) > 1 else os.path.join(racine, "Ligne", "Map", "Modeles")
    for nom, infos in generer(dossier).items():
        print(f"{nom:8s} {infos['longueur']:7.2f} m  {infos['triangles']:6d} triangles  {infos['octets'] / 1024:7.1f} Ko")
