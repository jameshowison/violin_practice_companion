# Rubber Band Library 4.0.0 (vendored, unmodified)

The time-stretch for slowed recordings on Android (`TimeStretchAudioProcessor.kt`,
`../rubberband_jni.cpp`): the R3 engine in real-time mode with its short window.
It replaced Media3's Sonic and then SoundTouch after blind A/B listening
(2026-12-10/11): tied with Apple's spectral stretch for best on piano at 50%,
and level with Apple's stretches at 75% on piano, violin and orchestra.

- Source: https://breakfastquay.com/files/releases/rubberband-4.0.0.tar.bz2
  (sha256 af050313ee63bc18b35b2e064e5dce05b276aaf6d1aa2b8a82ced1fe2f8028e9,
  the checksum Homebrew's `rubberband` formula pins)
- Copyright 2007-2024 Particular Programs Ltd. GPL-2.0-or-later (`COPYING`),
  used here under GPL-3.0 with the rest of the app. The app's licence page
  carries it as `assets/engine/licenses/rubberband.txt`. Its authors say the
  GPL build can't go on Apple's App Stores (a commercial licence exists), which
  is why iOS uses AVPlayer's own stretch instead.
- Only what `single/RubberBandSingle.cpp` compiles is here: `single/`, the public
  headers in `rubberband/`, and `src/common`, `src/faster`, `src/finer` plus the
  three top-level `src/*.cpp`. Not `src/ext` (other FFTs and resamplers), the
  Java wrapper, tests, plugins or build files. `README.md` and `COPYING` are
  upstream's. Every file is byte-for-byte upstream's; to update, replace them
  from a new release and change the version here and in the licence asset.
