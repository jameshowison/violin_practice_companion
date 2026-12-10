# SoundTouch 2.4.1 (vendored, unmodified)

The time-stretch for slowed recordings on Android (`TimeStretchAudioProcessor.kt`):
WSOLA tuned for music, in place of Media3's Sonic, which is built for speech and
smears a piano into a warble below 100%.

- Source: https://codeberg.org/soundtouch/soundtouch/archive/2.4.1.tar.gz
  (sha256 35d404e6e8c2ebd12fb4000da6fadd75c99e37eed2126a04721828c11c0377ec,
  the checksum Homebrew's `sound-touch` formula pins)
- Copyright (c) Olli Parviainen. LGPL-2.1 (`COPYING.TXT`); the app's licence
  page carries it as `assets/engine/licenses/soundtouch.txt`.
- Only the time-stretch's files are here: `include/` and `source/SoundTouch/`
  without BPMDetect, PeakFinder and the MMX (integer-sample) routines.
  Every file is byte-for-byte upstream's; to update, replace them from a new
  release and change the version above and in the licence asset.
