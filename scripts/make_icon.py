#!/usr/bin/env python3
"""Dessine l'icône de l'app (1024 × 1024, sans transparence) : un bon de livraison
qui tombe dans un carton, et une pastille verte « en marche ».

Usage : python3 scripts/make_icon.py DBLTrack/Assets.xcassets/AppIcon.appiconset/AppIcon-1024.png
"""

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


def sheet_layer():
    layer = Image.new("RGBA", (S, S), (0, 0, 0, 0))
    draw = ImageDraw.Draw(layer)
    left, top, right, bottom = 700, 360, 1340, 1260
    draw.rounded_rectangle([left, top, right, bottom], radius=48, fill=(246, 243, 236, 255))
    # En-tête et lignes du bon de livraison.
    draw.rounded_rectangle([left + 70, top + 80, left + 330, top + 140], radius=18, fill=(52, 211, 153, 255))
    for i, width in enumerate([480, 420, 470, 360, 440]):
        y = top + 220 + i * 92
        draw.rounded_rectangle([left + 70, y, left + 70 + width, y + 40], radius=20, fill=(176, 184, 196, 255))
    return layer.rotate(-9, resample=Image.BICUBIC, center=(1020, 800))


def main(path):
    image = gradient(S, (24, 31, 41), (9, 12, 16)).convert("RGBA")
    draw = ImageDraw.Draw(image)

    # Ombre douce sous le carton.
    shadow = Image.new("RGBA", (S, S), (0, 0, 0, 0))
    ImageDraw.Draw(shadow).ellipse([420, 1700, 1630, 1860], fill=(0, 0, 0, 150))
    image.alpha_composite(shadow.filter(ImageFilter.GaussianBlur(40)))

    # Rabats arrière du carton.
    draw.polygon([(430, 1020), (1024, 1020), (1024, 1090), (520, 1090)], fill=(150, 98, 52, 255))
    draw.polygon([(1024, 1020), (1618, 1020), (1528, 1090), (1024, 1090)], fill=(150, 98, 52, 255))

    # Le bon de livraison, à moitié dans le carton.
    image.alpha_composite(sheet_layer())
    draw = ImageDraw.Draw(image)

    # Face avant du carton par-dessus le bas du bon.
    draw.rounded_rectangle([440, 1080, 1608, 1760], radius=56, fill=(214, 151, 88, 255))
    draw.rectangle([440, 1080, 1608, 1150], fill=(232, 176, 116, 255))
    # Rabats avant ouverts.
    draw.polygon([(440, 1080), (1024, 1080), (930, 930), (330, 930)], fill=(236, 186, 128, 255))
    draw.polygon([(1024, 1080), (1608, 1080), (1718, 930), (1118, 930)], fill=(226, 170, 110, 255))
    # Bande adhésive et étiquette.
    draw.rectangle([960, 1150, 1088, 1760], fill=(196, 134, 74, 255))
    draw.rounded_rectangle([1180, 1420, 1500, 1640], radius=24, fill=(246, 243, 236, 255))
    for i in range(6):
        x = 1220 + i * 44
        draw.rectangle([x, 1470, x + (22 if i % 2 else 12), 1590], fill=(40, 46, 56, 255))

    # Pastille verte « en marche » avec une coche.
    cx, cy, r = 1560, 470, 250
    draw.ellipse([cx - r - 26, cy - r - 26, cx + r + 26, cy + r + 26], fill=(12, 15, 19, 255))
    draw.ellipse([cx - r, cy - r, cx + r, cy + r], fill=(52, 211, 153, 255))
    draw.line([(cx - 120, cy + 10), (cx - 30, cy + 100), (cx + 135, cy - 85)], fill=(12, 15, 19, 255), width=72, joint="curve")

    image.convert("RGB").resize((1024, 1024), Image.LANCZOS).save(path, optimize=True)


if __name__ == "__main__":
    main(sys.argv[1] if len(sys.argv) > 1 else "AppIcon-1024.png")
