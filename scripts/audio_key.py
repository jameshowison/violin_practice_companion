# /// script
# requires-python = ">=3.10"
# dependencies = ["librosa>=0.10"]
# ///
"""Estimate a recording's key and compare it with a score's.

    uv run scripts/audio_key.py recording.m4a [score.musicxml]

Prints the recording's major key (Krumhansl profile over the whole file's
chroma) and, given a score, its key from the first <fifths>, then the
smallest shift in semitones that moves the recording onto the score's key
(e.g. -5 for F down to C). With a score, the last line is just that number,
for scripts. Major keys only: a minor-key recording reads as its relative
major, which gives the same shift as long as the score is read the same way.

The audio aligner compares pitch classes as written, so a recording in
another key aligns to nothing useful; this is the check for that.
"""
import os
import re
import subprocess
import sys
import tempfile

import numpy as np
import librosa

NAMES = "C C# D Eb E F F# G Ab A Bb B".split()
MAJOR = np.array([6.35, 2.23, 3.48, 2.33, 4.38, 4.09, 2.52, 5.19, 2.39, 3.66, 2.29, 2.88])


def recording_tonic(path: str) -> int:
    with tempfile.TemporaryDirectory() as tmp:
        wav = os.path.join(tmp, "a.wav")
        subprocess.run(["ffmpeg", "-v", "error", "-y", "-i", path, "-ac", "1",
                        "-ar", "22050", wav], check=True)
        y, sr = librosa.load(wav, sr=22050, mono=True)
    profile = librosa.feature.chroma_cqt(y=y, sr=sr, hop_length=2048).mean(axis=1)
    scores = [np.corrcoef(profile, np.roll(MAJOR, k))[0, 1] for k in range(12)]
    return int(np.argmax(scores))


def score_tonic(path: str) -> int:
    m = re.search(r"<fifths>\s*(-?\d+)\s*</fifths>", open(path, encoding="utf-8").read())
    fifths = int(m.group(1)) if m else 0
    return (7 * fifths) % 12


def main() -> None:
    if len(sys.argv) not in (2, 3):
        sys.exit(__doc__)
    rec = recording_tonic(sys.argv[1])
    print(f"recording: {NAMES[rec]} major")
    if len(sys.argv) == 3:
        sco = score_tonic(sys.argv[2])
        print(f"score:     {NAMES[sco]} major")
        shift = (sco - rec) % 12
        if shift > 6:
            shift -= 12
        print(shift)


if __name__ == "__main__":
    main()
