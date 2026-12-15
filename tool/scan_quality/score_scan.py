#!/usr/bin/env python3
"""Score a recognised MusicXML against a reference, as one number per file.

    python3 -I tool/scan_quality/score_scan.py <reference.musicxml> <scan.musicxml>...

Flattens each file's first part to its sequence of notes and rests (bar by
bar, every voice, by onset; grace notes left out), using
scripts/compare_musicxml.py's reader, and prints per scan

    <scan>  pitch=<acc>  note=<acc>  n_ref=<N> n_scan=<M>

where acc = max(0, 1 - edit distance / N): `pitch` compares pitch names only
(rests included), `note` pitch and written type with dots. Coarser than
compare_musicxml.py's bar-by-bar view, but one number per scan is what a
threshold sweep needs.
"""
import importlib.util
import os
import sys

_here = os.path.dirname(os.path.abspath(__file__))
_spec = importlib.util.spec_from_file_location(
    "compare_musicxml", os.path.join(_here, "..", "..", "scripts", "compare_musicxml.py"))
_cm = importlib.util.module_from_spec(_spec)
_spec.loader.exec_module(_cm)


def flat(path):
    seq = []
    for _, voices in _cm.load(path):
        notes = sorted((n for v in voices.values() for n in v), key=lambda n: (n[0], n[1]))
        seq += [(p, k) for _, p, k in notes if not k.startswith("grace")]
    return seq


def edit_distance(a, b):
    prev = list(range(len(b) + 1))
    for i, x in enumerate(a, 1):
        cur = [i]
        for j, y in enumerate(b, 1):
            cur.append(min(prev[j] + 1, cur[j - 1] + 1, prev[j - 1] + (x != y)))
        prev = cur
    return prev[-1]


def acc(ref, scan):
    return max(0.0, 1 - edit_distance(ref, scan) / max(1, len(ref)))


def main(argv):
    if len(argv) < 3:
        print(__doc__.strip().splitlines()[2].strip(), file=sys.stderr)
        return 2
    ref = flat(argv[1])
    for path in argv[2:]:
        try:
            scan = flat(path)
        except Exception as e:  # unreadable or missing output = nothing read
            print(f"{path}  pitch=0.000  note=0.000  n_ref={len(ref)} n_scan=0  ({e})")
            continue
        p = acc([x[0] for x in ref], [x[0] for x in scan])
        n = acc(ref, scan)
        print(f"{path}  pitch={p:.3f}  note={n:.3f}  n_ref={len(ref)} n_scan={len(scan)}")
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv))
