#!/usr/bin/env python3
"""Convert the owner-approved raster into Android launcher variants.

Usage: python scripts/launcher_icon.py [--check]
Pillow is the only dependency. No artwork is synthesized or recolored.
"""
from pathlib import Path
from hashlib import sha256
from math import hypot
from argparse import ArgumentParser
from PIL import Image, ImageDraw
import xml.etree.ElementTree as ET

ROOT = Path(__file__).resolve().parents[1]
RES = ROOT / 'android/app/src/main/res'
ART = ROOT / 'docs/branding/lerua_lz_green_approved.png'
EXPECTED_SHA = 'd9f9243d618711c2d1c4da9c126f1666d5d9e0866bacb8de124876f10c1b988c'
DENSITIES = {'mdpi': 1, 'hdpi': 1.5, 'xhdpi': 2, 'xxhdpi': 3, 'xxxhdpi': 4}
S = Image.Resampling.LANCZOS


def approved_art():
    assert sha256(ART.read_bytes()).hexdigest() == EXPECTED_SHA, 'Approved artwork must remain byte-exact'
    with Image.open(ART) as i:
        assert i.size == (1254, 1254) and i.mode == 'RGB'
        return i.copy()


def extend_edges(image, outer):
    """Center the scaled artwork, stretching edge pixels only into the bleed."""
    w = image.width
    pad = (outer - w) // 2
    assert pad > 0 and w + 2 * pad == outer
    expanded = Image.new('RGB', (outer, outer))
    expanded.paste(image, (pad, pad))
    expanded.paste(image.crop((0, 0, 1, w)).resize((pad, w)), (0, pad))
    expanded.paste(image.crop((w - 1, 0, w, w)).resize((pad, w)), (pad + w, pad))
    expanded.paste(expanded.crop((0, pad, outer, pad + 1)).resize((outer, pad)), (0, 0))
    expanded.paste(expanded.crop((0, pad + w - 1, outer, pad + w)).resize((outer, pad)), (0, pad + w))
    return expanded


def circle_mask(size):
    # Supersampled mask for legacy round icons; adaptive is masked by Android.
    mask = Image.new('L', (size * 4, size * 4))
    ImageDraw.Draw(mask).ellipse((0, 0, size * 4 - 1, size * 4 - 1), fill=255)
    return mask.resize((size, size), S)


def images(source):
    for name, scale in DENSITIES.items():
        legacy = round(48 * scale)
        opaque = source.resize((legacy, legacy), S).convert('RGBA')
        yield RES / f'mipmap-{name}/ic_launcher.png', opaque
        round_icon = opaque.copy()
        round_icon.putalpha(circle_mask(legacy))
        yield RES / f'mipmap-{name}/ic_launcher_round.png', round_icon
        artwork = round(80 * scale)
        layer = round(108 * scale)
        # The artwork's visible monogram lies well inside the 66dp protected
        # zone. 80dp source area preserves its scale while extending only its
        # dark-green edges into the 108dp adaptive layer's parallax margins.
        adaptive = extend_edges(source.resize((artwork, artwork), S), layer)
        yield RES / f'drawable-{name}/ic_launcher_foreground.png', adaptive


def test_masks(source):
    # A luminance/value threshold distinguishes the cream/sage monogram from
    # the much darker background. At the smallest launcher size no bright
    # pixel is removed by a circular mask; a squircle is less restrictive.
    for name, scale in DENSITIES.items():
        layer = round(108 * scale)
        artwork = round(80 * scale)
        adaptive = extend_edges(source.resize((artwork, artwork), S), layer)
        c = (layer - 1) / 2
        bright = [(x, y) for y in range(layer) for x in range(layer)
                  if max(adaptive.getpixel((x, y))) >= 100]
        assert bright, name
        radius = max(hypot(x - c, y - c) / scale for x, y in bright)
        assert radius < 33, (name, radius)
        assert all((abs(x-c)/(36*scale))**4+(abs(y-c)/(36*scale))**4 < 1
                   for x,y in bright), name
        legacy = round(48 * scale)
        base = source.resize((legacy, legacy), S)
        mask = circle_mask(legacy)
        assert all(mask.getpixel((x,y)) == 255 for y in range(legacy) for x in range(legacy)
                   if max(base.getpixel((x,y))) >= 100), name
        print(f'{name}: legacy {legacy}px, adaptive {layer}px, bright radius {radius:.2f}dp (<33dp)')


def check_xml():
    ns = '{http://schemas.android.com/apk/res/android}'
    manifest = ET.parse(ROOT / 'android/app/src/main/AndroidManifest.xml').getroot()
    app = manifest.find('application')
    assert app.get(ns+'icon') == '@mipmap/ic_launcher'
    assert app.get(ns+'roundIcon') == '@mipmap/ic_launcher_round'
    assert not app.findall('activity-alias')
    main = app.find('activity')
    assert main.get(ns+'name') == '.MainActivity'
    assert main.find('intent-filter/action').get(ns+'name') == 'android.intent.action.MAIN'
    assert main.find('intent-filter/category').get(ns+'name') == 'android.intent.category.LAUNCHER'
    for name in ('ic_launcher','ic_launcher_round'):
        adaptive = ET.parse(RES / f'mipmap-anydpi-v26/{name}.xml').getroot()
        assert adaptive.tag == 'adaptive-icon'
        assert adaptive.find('foreground').get(ns+'drawable') == '@drawable/ic_launcher_foreground'
        assert adaptive.find('background').get(ns+'drawable') == '@color/ic_launcher_background'
        assert adaptive.find('monochrome') is None
    assert not (RES / 'mipmap-anydpi/ic_launcher.xml').exists(), 'old anydpi vector overrides legacy raster'
    assert not (RES / 'drawable/ic_launcher_foreground.xml').exists(), 'old vector shadows bitmap layer'


def main():
    args = ArgumentParser()
    args.add_argument('--check', action='store_true')
    opts = args.parse_args()
    source = approved_art()
    for path, expected in images(source):
        if opts.check:
            with Image.open(path) as actual:
                assert actual.format == 'PNG' and actual.mode == expected.mode
                assert actual.size == expected.size and actual.tobytes() == expected.tobytes(), path
        else:
            path.parent.mkdir(parents=True, exist_ok=True)
            expected.save(path, optimize=True)
    test_masks(source)
    if opts.check:
        check_xml()
        print('15 PNGs, exact source and safety masks, manifest and adaptive resource wiring: PASS')


if __name__ == '__main__':
    main()
