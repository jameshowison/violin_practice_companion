#!/usr/bin/env python3
"""Compare the homr models this app is pinned to with what homr publishes.

    python3 scripts/check_homr_models.py          # report; exit 2 if a pinned file is unreachable
    python3 scripts/check_homr_models.py --quiet  # print only problems and new models

Read-only: it downloads no model and changes nothing. It reads

- the pins (filenames, and our mirror if there is one) from the RESOLVED
  homr_flutter package's tool/fetch_models.py, parsed without running it;
- homr's `onnx_checkpoints` release through the GitHub REST API
  (unauthenticated, 60 requests an hour; this makes one);
- which models homr's main branch loads (homr/segmentation/config.py and
  homr/transformer/configs.py), so "newest asset" and "what homr itself uses"
  can be told apart.

and reports, for each pinned file, whether each mirror still serves it (an
HTTP HEAD, no download), then any newer segnet or transformer upstream.
A newer model is a candidate, not an upgrade: see docs/model-hosting.md,
"Tracking upstream", for how to evaluate one before switching.

Standard library only. Needs `flutter pub get` to have run (for the package path).
"""

import argparse
import ast
import json
import os
import re
import sys
import urllib.error
import urllib.request
from urllib.parse import unquote, urlparse

API = "https://api.github.com/repos/liebharc/homr/releases/tags/onnx_checkpoints"
RAW = "https://raw.githubusercontent.com/liebharc/homr/main/"
UA = {"User-Agent": "check_homr_models"}
ROOT = os.path.normpath(os.path.join(os.path.dirname(__file__), ".."))


def package_root() -> str:
    cfg = json.load(open(os.path.join(ROOT, ".dart_tool", "package_config.json")))
    uri = next(p for p in cfg["packages"] if p["name"] == "homr_flutter")["rootUri"]
    if uri.startswith("file://"):
        return unquote(urlparse(uri).path)
    return os.path.normpath(os.path.join(ROOT, ".dart_tool", unquote(uri)))


def pins(path: str):
    """MODELS (name -> sha) and OWN_RELEASE (or None) from fetch_models.py, by AST."""
    tree = ast.parse(open(path).read())
    found = {}
    for node in tree.body:
        if isinstance(node, ast.Assign) and len(node.targets) == 1 \
                and isinstance(node.targets[0], ast.Name):
            try:
                found[node.targets[0].id] = ast.literal_eval(node.value)
            except ValueError:
                pass
    return found["MODELS"], found.get("OWN_RELEASE")


def get(url: str) -> bytes:
    with urllib.request.urlopen(urllib.request.Request(url, headers=UA), timeout=30) as r:
        return r.read()


def head_status(url: str) -> str:
    req = urllib.request.Request(url, headers=UA, method="HEAD")
    try:
        with urllib.request.urlopen(req, timeout=30) as r:
            return str(r.status)
    except urllib.error.HTTPError as e:
        return str(e.code)
    except urllib.error.URLError as e:
        return f"error ({e.reason})"


def number(name: str, prefix: str):
    m = re.search(prefix + r"_(\d+)-", name)
    return int(m.group(1)) if m else None


def main() -> int:
    ap = argparse.ArgumentParser(description=__doc__.split("\n\n")[0])
    ap.add_argument("--quiet", action="store_true")
    ap.add_argument("--fetch-models", metavar="PATH",
                    help="a fetch_models.py to read pins from (default: the resolved package's)")
    args = ap.parse_args()
    say = (lambda *a: None) if args.quiet else print

    fetch_py = args.fetch_models or os.path.join(package_root(), "tool", "fetch_models.py")
    models, own = pins(fetch_py)
    say(f"pins from {fetch_py}")

    release = json.loads(get(API))
    assets = {a["name"]: a for a in release["assets"]}

    problems = 0
    for name in models:
        stem = name[: -len(".onnx")]
        up = assets.get(f"{stem}.zip")
        line = f"  {name}\n    upstream: " + (
            f"present ({up['size']} B zip, {up.get('digest')})" if up else "GONE from onnx_checkpoints")
        if own:
            st = head_status(f"{own.rstrip('/')}/{name}")
            line += f"\n    ours:     HTTP {st}"
            reachable = st == "200" or up is not None
        else:
            line += "\n    ours:     no OWN_RELEASE in this package version"
            reachable = up is not None
        if not reachable:
            problems += 1
            line += "\n    !! no mirror serves this file: fresh checkouts cannot build"
        if not up or (own and not reachable) or not args.quiet:
            print(line)

    pinned_seg = max(n for n in (number(m, "segnet") for m in models) if n is not None)
    pinned_tr = max(n for n in (number(m, "pytorch_model") for m in models) if n is not None)
    newer_seg = sorted({n for a in assets if (n := number(a, "segnet")) and n > pinned_seg})
    newer_tr = sorted({n for a in assets
                       if a.endswith("_fp16.zip") and (n := number(a, "pytorch_model")) and n > pinned_tr})

    try:
        main_seg = re.search(r'segnet_\d+-[0-9a-f]+', get(RAW + "homr/segmentation/config.py").decode()).group(0)
        main_tr = re.search(r'pytorch_model_\d+-[0-9a-f]+', get(RAW + "homr/transformer/configs.py").decode()).group(0)
        say(f"homr main loads: {main_seg}, {main_tr}")
    except (urllib.error.URLError, AttributeError) as e:
        print(f"could not read homr main's model names: {e}")

    if newer_seg or newer_tr:
        print(f"newer upstream: segnet {newer_seg or '-'} (pinned {pinned_seg}); "
              f"transformer fp16 {newer_tr or '-'} (pinned {pinned_tr})")
    else:
        say("no newer upstream models")
    return 2 if problems else 0


if __name__ == "__main__":
    sys.exit(main())
