#!/usr/bin/env python3
"""Builds assets/AppIcon.icns from the pi mark.

The mark itself comes from pi.dev (assets/pi-logo.svg); this script only puts it
on a macOS-style rounded background and renders the iconset. Requires Pillow and
a way to rasterise SVG (`sips` does it on macOS).
"""
import subprocess
import sys
from pathlib import Path

from PIL import Image, ImageDraw, ImageFilter

ROOT = Path(__file__).resolve().parent.parent
ASSETS = ROOT / "assets"
SVG = ASSETS / "pi-logo.svg"
WORK = ROOT / "build" / "icon"
ICONSET = WORK / "AppIcon.iconset"
SIZE = 1024


def rasterise_mark() -> Image.Image:
    WORK.mkdir(parents=True, exist_ok=True)
    out = WORK / "mark.png"
    subprocess.run(["sips", "-s", "format", "png", str(SVG), "--out", str(out)],
                   check=True, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
    mark = Image.open(out).convert("RGBA")
    bbox = mark.getbbox()
    return mark.crop(bbox) if bbox else mark


def rounded_mask(size: int, radius: int) -> Image.Image:
    mask = Image.new("L", (size, size), 0)
    ImageDraw.Draw(mask).rounded_rectangle((0, 0, size - 1, size - 1), radius=radius, fill=255)
    return mask


def build_icon(mark: Image.Image) -> Image.Image:
    # macOS icons sit inside a rounded square with a little headroom.
    canvas = Image.new("RGBA", (SIZE, SIZE), (0, 0, 0, 0))
    background = Image.new("RGBA", (SIZE, SIZE), (0, 0, 0, 0))

    # Vertical gradient (top slightly lighter) inside the rounded square.
    inset = int(SIZE * 0.06)
    square = SIZE - inset * 2
    gradient = Image.new("RGBA", (square, square))
    top, bottom = (36, 38, 44, 255), (20, 21, 26, 255)
    for y in range(square):
        t = y / max(1, square - 1)
        gradient.paste(
            tuple(int(top[i] + (bottom[i] - top[i]) * t) for i in range(4)),
            (0, y, square, y + 1),
        )
    mask = rounded_mask(square, radius=int(square * 0.2237))
    background.paste(gradient, (inset, inset), mask)

    # Soft shadow behind the mark, then the mark itself at ~60% of the canvas.
    target = int(SIZE * 0.60)
    scale = target / mark.width
    glyph = mark.resize((target, int(mark.height * scale)), Image.LANCZOS)
    position = ((SIZE - glyph.width) // 2, (SIZE - glyph.height) // 2)

    shadow = Image.new("RGBA", (SIZE, SIZE), (0, 0, 0, 0))
    shadow_alpha = glyph.split()[3].point(lambda a: int(a * 0.35))
    shadow.paste((0, 0, 0, 255), (position[0], position[1] + int(SIZE * 0.012)), shadow_alpha)
    shadow = shadow.filter(ImageFilter.GaussianBlur(radius=SIZE * 0.018))

    canvas.alpha_composite(background)
    canvas.alpha_composite(shadow)
    canvas.alpha_composite(glyph, position)
    return canvas


def main() -> int:
    if not SVG.exists():
        print(f"missing {SVG}", file=sys.stderr)
        return 1
    icon = build_icon(rasterise_mark())

    ICONSET.mkdir(parents=True, exist_ok=True)
    for size in (16, 32, 128, 256, 512):
        icon.resize((size, size), Image.LANCZOS).save(ICONSET / f"icon_{size}x{size}.png")
        icon.resize((size * 2, size * 2), Image.LANCZOS).save(ICONSET / f"icon_{size}x{size}@2x.png")

    icns = ASSETS / "AppIcon.icns"
    subprocess.run(["iconutil", "-c", "icns", str(ICONSET), "-o", str(icns)], check=True)
    icon.resize((SIZE, SIZE), Image.LANCZOS).save(ASSETS / "AppIcon.png")
    print(f"==> {icns}")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
