#!/usr/bin/env python3
"""Make degraded copies of a sharp page, for calibrating the scan-quality check.

    <python with cv2> tool/scan_quality/degrade.py <page.png> <out_dir> [--set S]

Every variant is first resized to 1920 px wide (the recogniser's working
width), so blur sizes are in the pixels the recogniser and the quality check
see. Each then gets light sensor noise (sigma 3) and a JPEG q90 round trip,
so the sharp baseline isn't unrealistically clean. Variants:

    g0                 baseline (noise + JPEG only)
    g<s>               Gaussian blur, sigma s px          (defocus)
    mh<L> / mv<L>      linear motion blur, L px, horizontal / vertical (shake)
    dark<k>            exposure scaled by k/100, then sensor noise sigma 12
    keys<d>            keystone: top edge narrowed by d% per side, page laid
                       on a darker textured background (no correction)

--set picks a subset: all (default), blur, light, persp. Written as
<out_dir>/<variant>.png. The python needs opencv and numpy; homr's own tool
environment has both (~/.local/share/uv/tools/homr/bin/python).

Generated images stay out of the repo (scratch dir); never commit them.
"""
import argparse
import os

import cv2
import numpy as np

RNG = np.random.default_rng(7)


def to_working(img):
    h, w = img.shape[:2]
    return cv2.resize(img, (1920, round(h * 1920 / w)), interpolation=cv2.INTER_AREA)


def finish(img, noise=3.0):
    f = img.astype(np.float32) + RNG.normal(0, noise, img.shape)
    f = np.clip(f, 0, 255).astype(np.uint8)
    ok, buf = cv2.imencode(".jpg", f, [cv2.IMWRITE_JPEG_QUALITY, 90])
    return cv2.imdecode(buf, cv2.IMREAD_COLOR)


def motion(img, length, angle_deg):
    k = np.zeros((length, length), np.float32)
    k[length // 2, :] = 1.0
    m = cv2.getRotationMatrix2D((length / 2 - 0.5, length / 2 - 0.5), angle_deg, 1.0)
    k = cv2.warpAffine(k, m, (length, length))
    k /= k.sum()
    return cv2.filter2D(img, -1, k)


def keystone(img, pct):
    h, w = img.shape[:2]
    pad = int(0.12 * w)
    H, W = h + 2 * pad, w + 2 * pad
    bg = np.full((H, W, 3), 90, np.float32)
    bg += RNG.normal(0, 18, (H, W, 1))
    bg = cv2.GaussianBlur(bg, (0, 0), 3)
    d = w * pct / 100.0
    src = np.float32([[0, 0], [w, 0], [w, h], [0, h]])
    dst = np.float32([[pad + d, pad + d * 0.3], [pad + w - d, pad + d * 0.3],
                      [pad + w, pad + h], [pad, pad + h]])
    m = cv2.getPerspectiveTransform(src, dst)
    page = cv2.warpPerspective(img.astype(np.float32), m, (W, H), flags=cv2.INTER_AREA)
    mask = cv2.warpPerspective(np.ones((h, w), np.float32), m, (W, H))
    out = bg * (1 - mask[..., None]) + page * mask[..., None]
    return to_working(np.clip(out, 0, 255).astype(np.uint8)), (m, pad)


def variants(which):
    v = []
    if which in ("all", "blur"):
        v += [("g0", None)]
        v += [(f"g{s}", ("g", s)) for s in (1.0, 1.5, 2.0, 2.5, 3.0, 4.0, 5.0)]
        v += [(f"mh{L}", ("m", L, 0)) for L in (5, 9, 13, 17, 25)]
        v += [(f"mv{L}", ("m", L, 90)) for L in (5, 9, 13, 17, 25)]
    if which in ("all", "light"):
        v += [(f"dark{k}", ("d", k)) for k in (50, 30, 20)]
    if which in ("all", "persp"):
        v += [(f"keys{d}", ("k", d)) for d in (3, 6, 10, 15)]
    return v


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("page")
    ap.add_argument("out_dir")
    ap.add_argument("--set", default="all")
    a = ap.parse_args()
    os.makedirs(a.out_dir, exist_ok=True)
    base = to_working(cv2.imread(a.page, cv2.IMREAD_COLOR))
    for name, spec in variants(a.set):
        if spec is None:
            out = finish(base)
        elif spec[0] == "g":
            out = finish(cv2.GaussianBlur(base, (0, 0), spec[1]))
        elif spec[0] == "m":
            out = finish(motion(base, spec[1], spec[2]))
        elif spec[0] == "d":
            out = finish((base.astype(np.float32) * spec[1] / 100).astype(np.uint8), noise=12)
        else:
            out = finish(keystone(base, spec[1])[0])
        cv2.imwrite(os.path.join(a.out_dir, name + ".png"), out)


if __name__ == "__main__":
    main()
