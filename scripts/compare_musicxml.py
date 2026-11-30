#!/usr/bin/env python3
"""Compare a scanned MusicXML with a reference, bar by bar and voice by voice.

    python3 -I scripts/compare_musicxml.py <reference.musicxml> <scan.musicxml>

Prints one line per bar, plus for a bar that differs each voice's notes in
both files as `start:pitch:type`, with start in beats from the bar line.
Voices matter: a recogniser that reads a fingering as a notehead often puts
it in a second voice at the same moment, which a flat note list shows as an
extra note in sequence, making the bar look overfull. Pitch and rhythm are
compared, not marks (slurs, fingerings, dynamics). Only the first part is
read. Exit status 0 even when bars differ (scans aren't deterministic across
hardware); 2 for bad input.

Used by scripts/android_scan_flow.sh --reference.
"""
import sys
import xml.etree.ElementTree as ET
from fractions import Fraction


def pitch_name(note):
    if note.find("rest") is not None:
        return "rest"
    p = note.find("pitch")
    if p is None:
        return "unpitched"
    alter = p.findtext("alter")
    acc = {"1": "#", "-1": "b", "2": "##", "-2": "bb"}.get((alter or "").strip(), "")
    return f"{p.findtext('step')}{acc}{p.findtext('octave')}"


def load(path):
    """[(bar number, {voice: [(start beats, pitch, type)]})] for the first part."""
    root = ET.parse(path).getroot()
    part = next(root.iter("part"), None)
    if part is None:
        raise ValueError(f"{path}: no <part>")
    bars = []
    divisions = 1
    for measure in part.iter("measure"):
        d = measure.findtext("attributes/divisions")
        if d:
            divisions = int(d)
        pos = Fraction(0)
        last_start = Fraction(0)
        voices = {}
        for el in measure:
            if el.tag == "note":
                dur = Fraction(int(el.findtext("duration") or 0), divisions)
                grace = el.find("grace") is not None
                chord = el.find("chord") is not None
                start = last_start if chord else pos
                kind = (el.findtext("type") or "?") + "." * len(el.findall("dot"))
                if grace:
                    kind = "grace-" + kind
                voices.setdefault(el.findtext("voice") or "1", []).append(
                    (start, pitch_name(el), kind))
                if not chord and not grace:
                    last_start = pos
                    pos += dur
            elif el.tag == "backup":
                pos -= Fraction(int(el.findtext("duration")), divisions)
            elif el.tag == "forward":
                pos += Fraction(int(el.findtext("duration")), divisions)
        for v in voices.values():
            v.sort(key=lambda n: (n[0], n[1]))
        bars.append((measure.get("number"), voices))
    return bars


def fmt(notes):
    def beat(f):
        return str(f.numerator) if f.denominator == 1 else f"{float(f):g}"
    return " ".join(f"{beat(s)}:{p}:{k}" for s, p, k in notes) or "(nothing)"


def main(argv):
    if len(argv) != 3:
        print(__doc__.strip().splitlines()[2].strip(), file=sys.stderr)
        return 2
    try:
        ref, scan = load(argv[1]), load(argv[2])
    except (ET.ParseError, ValueError, OSError) as e:
        print(f"compare_musicxml: {e}", file=sys.stderr)
        return 2
    count = lambda bars: sum(len(n) for _, v in bars for n in v.values())
    print(f"reference {len(ref)} bars, {count(ref)} notes | scan {len(scan)} bars, {count(scan)} notes")
    same = 0
    total = max(len(ref), len(scan))
    for i in range(total):
        r = ref[i][1] if i < len(ref) else {}
        s = scan[i][1] if i < len(scan) else {}
        if r == s:
            same += 1
            continue
        print(f"✘ bar {i + 1}")
        for v in sorted(set(r) | set(s)):
            rv, sv = r.get(v, []), s.get(v, [])
            if rv == sv:
                print(f"    voice {v}: same  {fmt(rv)}")
            else:
                print(f"    voice {v}: ref   {fmt(rv)}")
                print(f"             scan  {fmt(sv)}")
    print(f"{same}/{total} bars match the reference in pitch and rhythm")
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv))
