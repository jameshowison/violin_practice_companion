# /// script
# requires-python = ">=3.10"
# dependencies = ["pillow"]
# ///
"""Put a caption above each raw App Store screenshot.

    uv run scripts/frame_screenshots.py            # every device folder in build/screenshots/raw/
    uv run scripts/frame_screenshots.py iphone     # just one

Reads   build/screenshots/raw/<device>/NN.png  (straight `simctl io screenshot`
        or `adb exec-out screencap -p` captures, already rotated if the
        device was in landscape)
Writes  build/screenshots/out/<device>/NN.png  at exactly the store size
        for that device and orientation, RGB with no alpha (App Store Connect
        and Play both reject alpha).

Captions come from docs/app-store-listing.md, section "Screenshots": the table
row whose # is NN. A row may also give a magnifier for one device, in that
capture's own pixels: "iphone 419,465 → 586,1990 r440 ×2.2" draws a glass of
radius 440 centred at (586,1990), showing the spot round (419,465) 2.2 times
larger, with a thin ring on that spot. The colours are the app icon's (scripts/app_icon/
stringlings_icon.mjs) and the font is the Playful skin's Nunito, from
assets/engine/fonts/. README, "App Store screenshots", has the whole procedure.
"""
import math
import re
import sys
from pathlib import Path

from PIL import Image, ImageDraw, ImageFilter, ImageFont

ROOT = Path(__file__).resolve().parent.parent
RAW = ROOT / "build/screenshots/raw"
OUT = ROOT / "build/screenshots/out"
LISTING = ROOT / "docs/app-store-listing.md"
FONT = ROOT / "assets/engine/fonts/Nunito-ExtraBold.ttf"

# Portrait sizes App Store Connect takes for the 6.9" iPhone and 13" iPad
# slots; landscape is the same pair swapped. "android" is the Play and F-Droid
# phone set: Play wants each side 320–3840 px and the long side at most twice
# the short one, so exactly 1:2 (the 1080×2400 capture is scaled under the
# caption band to fit).
SIZES = {"iphone": (1320, 2868), "ipad": (2064, 2752), "android": (1440, 2880)}
PHONES = {"iphone", "android"}

PAPER_TOP, PAPER_BOTTOM = (0xFF, 0xF9, 0xEE), (0xF2, 0xE5, 0xCE)
INK = (0x2B, 0x23, 0x40)


def captions() -> dict[str, tuple[str, str]]:
    md = LISTING.read_text()
    m = re.search(r"\n## Screenshots\n(.*?)(?=\n## |\Z)", md, re.S)
    if not m:
        sys.exit("listing: no '## Screenshots' section")
    rows = {}
    for line in m.group(1).splitlines():
        cells = [c.strip() for c in line.strip().strip("|").split("|")]
        if line.startswith("|") and len(cells) >= 2 and re.fullmatch(r"\d+[a-z]?", cells[0]):
            rows[cells[0].zfill(2)] = (cells[1].replace("**", ""),
                                       cells[3] if len(cells) > 3 else "")
    return rows


MAGNIFIER = re.compile(r"(\w+) (\d+),(\d+) → (\d+),(\d+) r(\d+) ×([\d.]+)")


def magnify(shot: Image.Image, spec: str, device: str) -> Image.Image:
    """Draws the row's magnifier for [device], if it gives one (see top)."""
    for m in MAGNIFIER.finditer(spec):
        if m.group(1) != device:
            continue
        sx, sy, cx, cy, R = (int(g) for g in m.groups()[1:6])
        mag = float(m.group(7))
        shot = shot.copy()
        r = R / mag
        lens = shot.crop((round(sx - r), round(sy - r), round(sx + r), round(sy + r)))
        lens = lens.resize((2 * R, 2 * R), Image.LANCZOS)
        ring = max(3, round(R * 0.06))
        d = ImageDraw.Draw(shot)
        d.ellipse((sx - r, sy - r, sx + r, sy + r), outline=INK, width=max(2, ring // 4))
        shadow = Image.new("L", shot.size, 0)
        off = round(R * 0.04)
        ImageDraw.Draw(shadow).ellipse((cx - R + off, cy - R + 3 * off, cx + R + off, cy + R + 3 * off), fill=110)
        shot.paste(Image.new("RGB", shot.size, INK), (0, 0), shadow.filter(ImageFilter.GaussianBlur(R * 0.06)))
        # The handle, down and to the right.
        a, w = math.radians(40), R * 0.16
        x0, y0 = cx + R * math.cos(a), cy + R * math.sin(a)
        x1, y1 = cx + 1.9 * R * math.cos(a), cy + 1.9 * R * math.sin(a)
        d = ImageDraw.Draw(shot)
        d.line((x0, y0, x1, y1), fill=INK, width=round(w))
        d.ellipse((x1 - w / 2, y1 - w / 2, x1 + w / 2, y1 + w / 2), fill=INK)
        mask = Image.new("L", (2 * R, 2 * R), 0)
        ImageDraw.Draw(mask).ellipse((0, 0, 2 * R - 1, 2 * R - 1), fill=255)
        shot.paste(lens, (cx - R, cy - R), mask)
        d.ellipse((cx - R, cy - R, cx + R, cy + R), outline=INK, width=ring)
    return shot


def gradient(size):
    w, h = size
    col = Image.new("RGB", (1, h))
    for y in range(h):
        t = y / (h - 1)
        col.putpixel((0, y), tuple(round(a + (b - a) * t) for a, b in zip(PAPER_TOP, PAPER_BOTTOM)))
    return col.resize(size)


def wrap(draw, text, font, width):
    lines, line = [], ""
    for word in text.split():
        trial = f"{line} {word}".strip()
        if draw.textlength(trial, font=font) <= width or not line:
            line = trial
        else:
            lines.append(line)
            line = word
    return lines + [line]


def frame(raw: Path, caption: str, device: str, magnifier: str = "") -> Image.Image:
    shot = magnify(Image.open(raw).convert("RGB"), magnifier, device)
    pw, ph = SIZES[device]
    size = (pw, ph) if shot.height >= shot.width else (ph, pw)
    W, H = size
    canvas = gradient(size)
    draw = ImageDraw.Draw(canvas)

    # Caption band: the top ~17% of the canvas, text centred in it.
    band = round(H * (0.17 if H > W else 0.16))
    font = ImageFont.truetype(str(FONT), round(min(W, H) * (0.072 if device in PHONES else 0.05)))
    lines = wrap(draw, caption, font, W * 0.86)
    if len(lines) == 2:
        # Balance the two lines, so a short word isn't left alone under a long one.
        words = caption.split()
        splits = [(" ".join(words[:i]), " ".join(words[i:])) for i in range(1, len(words))]
        fits = [s for s in splits if max(draw.textlength(l, font=font) for l in s) <= W * 0.86]
        lines = list(min(fits, key=lambda s: abs(draw.textlength(s[0], font=font)
                                                 - draw.textlength(s[1], font=font))))
    line_h = font.size * 1.18
    y = (band - line_h * len(lines)) / 2 + band * 0.08
    for line in lines:
        draw.text((W / 2, y), line, font=font, fill=INK, anchor="ma")
        y += line_h

    # The capture, scaled to fit below the band, with rounded corners and a soft shadow.
    margin = round(min(W, H) * 0.06)
    box_w, box_h = W - 2 * margin, H - band - margin
    scale = min(box_w / shot.width, box_h / shot.height)
    sw, sh = round(shot.width * scale), round(shot.height * scale)
    shot = shot.resize((sw, sh), Image.LANCZOS)
    x, y = (W - sw) // 2, band + (box_h - sh) // 2
    radius = round(min(sw, sh) * 0.06)
    mask = Image.new("L", (sw, sh), 0)
    ImageDraw.Draw(mask).rounded_rectangle((0, 0, sw - 1, sh - 1), radius, fill=255)

    shadow = Image.new("L", size, 0)
    blur = round(min(W, H) * 0.02)
    ImageDraw.Draw(shadow).rounded_rectangle((x, y + blur // 2, x + sw, y + sh + blur // 2), radius, fill=90)
    shadow = shadow.filter(ImageFilter.GaussianBlur(blur))
    canvas.paste(Image.new("RGB", size, INK), (0, 0), shadow)
    canvas.paste(shot, (x, y), mask)
    return canvas


def main():
    only = sys.argv[1:]
    text = captions()
    devices = [d for d in SIZES if not only or d in only]
    made = 0
    for device in devices:
        for raw in sorted((RAW / device).glob("*.png")):
            key = raw.stem.zfill(2)
            if key not in text:
                print(f"skip {device}/{raw.name}: no caption row '{raw.stem}' in the listing")
                continue
            out = OUT / device / raw.name
            out.parent.mkdir(parents=True, exist_ok=True)
            caption, magnifier = text[key]
            img = frame(raw, caption, device, magnifier)
            img.save(out, optimize=True)
            print(f"{device}/{raw.name}  {img.width}×{img.height}  “{caption}”")
            made += 1
    if not made:
        sys.exit(f"nothing framed; put captures in {RAW.relative_to(ROOT)}/<iphone|ipad|android>/NN.png")


if __name__ == "__main__":
    main()
