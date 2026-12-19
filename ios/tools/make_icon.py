"""Renders the iOS app icon (1024x1024, opaque) from docs/icon.svg.

docs/icon.svg is drawn on Android's adaptive-icon grid, where the artwork sits inside a small
safe zone. iOS shows the whole square, so this crops to the middle 80x80 of the 108x108 canvas.

    pip install resvg-py pillow
    python ios/tools/make_icon.py
"""

import io
from pathlib import Path

import resvg_py
from PIL import Image

ROOT = Path(__file__).resolve().parents[2]
SVG = ROOT / "docs" / "icon.svg"
OUT = ROOT / "ios" / "Alibi" / "Resources" / "Assets.xcassets" / "AppIcon.appiconset" / "AppIcon.png"
BACKGROUND = (49, 53, 168)  # the gradient's darker end; only shows if the SVG had gaps

svg = SVG.read_text(encoding="utf-8")
cropped = svg.replace('viewBox="0 0 108 108"', 'viewBox="14 14 80 80"', 1)
if cropped == svg:
    raise SystemExit("docs/icon.svg no longer has the expected 108x108 viewBox; update this script")

png = bytes(resvg_py.svg_to_bytes(svg_string=cropped, width=1024, height=1024))
image = Image.open(io.BytesIO(png)).convert("RGBA")
opaque = Image.new("RGB", image.size, BACKGROUND)  # App Store icons must not have alpha
opaque.paste(image, mask=image.split()[-1])
opaque.save(OUT, optimize=True)
print(f"wrote {OUT.relative_to(ROOT)}")
