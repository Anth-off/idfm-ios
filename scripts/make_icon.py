#!/usr/bin/env python3
"""Dessine l'icône de Témoin (1024 × 1024, sans transparence) : un bouclier (la preuve)
qui contient une onde de voix verte, et une pastille rouge « enregistrement ».

Usage : python3 scripts/make_icon.py Temoin/Assets.xcassets/AppIcon.appiconset/AppIcon-1024.png
"""

import math
import sys

from PIL import Image, ImageDraw, ImageFilter

S = 2048  # dessin en 2x puis réduction, pour des bords lisses


def gradient(size, top, bottom):
    image = Image.new("RGB", (size, size), top)
    draw = ImageDraw.Draw(image)
    for y in range(size):
        t = y / (size - 1)
        color = tuple(round(top[i] + (bottom[i] - top[i]) * t) for i in range(3))
        draw.line([(0, y), (size, y)], fill=color)
    return image


def bezier(p0, p1, p2, p3, steps=60):
    points = []
    for i in range(1, steps + 1):
        t = i / steps
        u = 1 - t
        x = u ** 3 * p0[0] + 3 * u * u * t * p1[0] + 3 * u * t * t * p2[0] + t ** 3 * p3[0]
        y = u ** 3 * p0[1] + 3 * u * u * t * p1[1] + 3 * u * t * t * p2[1] + t ** 3 * p3[1]
        points.append((x, y))
    return points


def shield_points(left, top, right, bottom, radius=90):
    """Bouclier classique : haut droit aux coins arrondis, flancs droits puis courbes jusqu'à la pointe."""
    cx = (left + right) / 2
    waist = top + (bottom - top) * 0.42
    points = [(left + radius, top), (right - radius, top)]
    points += bezier((right - radius, top), (right - radius * 0.45, top), (right, top + radius * 0.45), (right, top + radius), 16)
    points.append((right, waist))
    points += bezier((right, waist), (right, waist + (bottom - waist) * 0.55), (cx + (right - cx) * 0.45, bottom - (bottom - waist) * 0.18), (cx, bottom))
    points += bezier((cx, bottom), (cx - (cx - left) * 0.45, bottom - (bottom - waist) * 0.18), (left, waist + (bottom - waist) * 0.55), (left, waist))
    points.append((left, top + radius))
    points += bezier((left, top + radius), (left, top + radius * 0.45), (left + radius * 0.45, top), (left + radius, top), 16)
    return points


def main(path):
    image = gradient(S, (26, 33, 44), (8, 10, 14)).convert("RGBA")

    left, top, right, bottom = 444, 330, 1604, 1760
    outline = shield_points(left, top, right, bottom)

    # Halo bleu discret derrière le bouclier.
    glow = Image.new("RGBA", (S, S), (0, 0, 0, 0))
    ImageDraw.Draw(glow).polygon(outline, fill=(100, 210, 255, 80))
    image.alpha_composite(glow.filter(ImageFilter.GaussianBlur(80)))

    # Bouclier : bord bleu, intérieur sombre.
    layer = Image.new("RGBA", (S, S), (0, 0, 0, 0))
    draw = ImageDraw.Draw(layer)
    draw.polygon(outline, fill=(100, 210, 255, 255))
    border = 64
    inner = shield_points(left + border, top + border, right - border, bottom - border * 1.9, radius=60)
    draw.polygon(inner, fill=(22, 28, 37, 255))
    image.alpha_composite(layer)

    # Onde de voix verte : barres arrondies symétriques, dans le bouclier.
    draw = ImageDraw.Draw(image)
    heights = [150, 300, 480, 640, 480, 640, 480, 300, 150]
    bar, gap = 60, 36
    total = len(heights) * bar + (len(heights) - 1) * gap
    x = 1024 - total / 2
    mid = 960
    for h in heights:
        draw.rounded_rectangle([x, mid - h / 2, x + bar, mid + h / 2], radius=bar / 2, fill=(48, 209, 88, 255))
        x += bar + gap

    # Pastille rouge « enregistrement », sur le coin du bouclier.
    rx, ry, r = 1580, 380, 170
    draw.ellipse([rx - r - 36, ry - r - 36, rx + r + 36, ry + r + 36], fill=(12, 15, 20, 255))
    draw.ellipse([rx - r, ry - r, rx + r, ry + r], fill=(255, 69, 58, 255))

    image.convert("RGB").resize((1024, 1024), Image.LANCZOS).save(path, optimize=True)


if __name__ == "__main__":
    main(sys.argv[1] if len(sys.argv) > 1 else "AppIcon-1024.png")
