# Slowing recordings down: which time-stretch, and why

Students slow a recording (a teacher's video, a piano backing track, an
ensemble) to practise along with it, usually somewhere between 50% and 100%,
and the score's cursor follows the player's clock. The stretch that keeps the
pitch while slowing is therefore heard constantly, and it has to run live:
seekable, loopable, changeable mid-play, with an exact media position.

**What ships (2026-12-11, `2d4a980`):**

| Platform | Stretch | Where |
|---|---|---|
| iOS | AVPlayer's `.spectral` (Apple's phase vocoder) | `VideoTransportPlugin.swift`, `stretch` |
| Android | Rubber Band Library 4.0.0, R3 engine, real-time mode, short window | `TimeStretchAudioProcessor.kt`, `cpp/rubberband_jni.cpp`, vendored in `android/app/src/main/cpp/rubberband/` |

At 100% neither does anything: the Android processor is inactive at 1×, so the
decoder's samples play untouched. Bundled assets that still play through
just_audio are slowed by ExoPlayer's default (Sonic) on Android.

Both were chosen by blind listening, then confirmed by ear on a tablet of
each kind (Hazel iPad, PaperT): "things are great".

## How we got here

1. **Sonic** (ExoPlayer's default, built for speech) made a piano backing
   track sound "stretched and fuzzy" below 100% on PaperT, while the iPad
   (then AVPlayer `.timeDomain`) sounded clean on the same track.
2. **SoundTouch** (WSOLA, LGPL) replaced it (`f88e2b7`). It sounded as good as
   the iPad at first listen, "but neither is perfect".
3. A research pass (below) said both are WSOLA-family stretchers, good on a
   solo line and weak on polyphony, and that frequency-domain methods are
   preferred for slowed music in published listening tests. So we listened
   properly.
4. **Blind A/B listening** chose `.spectral` for iOS and Rubber Band R3 for
   Android (`2d4a980`).

## The listening tests

Material: 20 s excerpts of a piano backing track, a bowed passage of a
teacher's violin video (an early pass picked a pizzicato stretch by mistake;
pick bowed playing by its loudness envelope, which stays up), and a
children's orchestra recording. Renders at 50% and 75%.

Candidates: Apple `.timeDomain` and `.spectral` (rendered offline through an
AVAssetExportSession with the same algorithm), SoundTouch 2.4.1
(`soundstretch`), Rubber Band R2 and R3 (offline, `rubberband -2/-3`), R3 with
the short window, and Rubber Band in real-time mode (`rubberband -R`).

**What worked as a test:** a local web page, level-matched clips (−22 dB mean),
random A/B sides, and switching between A and B at the same moment while both
loop. Then 5-second clips (from 9 s into the excerpt) compared in pairs:
a merge sort chooses the pairs (at most 17 for eight versions), or every pair
for three. "Same" is an answer. Ranking eight files at once by playing them one
after another felt unreliable to the listener; pairs didn't.

**Results** (best first; ≈ is a tie the listener heard as the same):

| | Piano | Bowed violin | Orchestra |
|---|---|---|---|
| 50% | R3 short live ≈ `.spectral` > R3 finer, R2 offline, R3 short offline (a circular three) > R2 live ≈ `.timeDomain` > SoundTouch | nearly all "same"; SoundTouch last; R2 live mid | R3 short live > `.timeDomain` > `.spectral` (small differences) |
| 75% | R3 short live > `.spectral`; `.timeDomain` ≈ both | all three finalists the same | `.timeDomain` > R3 short live; `.spectral` ≈ both |

In an earlier, longer-clip round `.timeDomain` was "really bad" on piano at
50% but top-three on solo violin, and `.spectral` the reverse. At 75% the
finalists were close everywhere; 50% on piano is where the choice shows.

## Lessons

- **Judge live mode, not offline renders.** Rubber Band R2 won piano offline,
  where it reads the whole file first to place its stretch away from attacks.
  In real-time mode, the only mode a player can use, it fell to the bottom
  with `.timeDomain`. R3 short lost nothing live. Render with `rubberband -R`.
- **Slowing is harder than speeding up** for every method, and at 50% nothing
  is transparent. Aim for "least objectionable", not "perfect".
- **Solo line vs polyphony:** WSOLA (`.timeDomain`, SoundTouch) holds a solo
  violin well and warbles or doubles piano attacks; phase-vocoder methods
  (`.spectral`, R3) are the other way round, more gently.

## Constraints that shaped the choice

- **Rubber Band can't ship on the App Store under the GPL** (its authors say
  so; a commercial licence exists). On Android it's GPL-2.0-or-later, used
  under the app's GPL-3.0. So iOS keeps AVPlayer's own stretch.
- **AirPlay goes through AVPlayer**, and developer reports say an
  MTAudioProcessingTap sees no audio once external playback is on, so a
  custom stretcher on iOS would break AirPlay. Only AVPlayer's algorithms
  (`.spectral`, `.timeDomain`, `.varispeed`) are realistic there, unless
  slowed copies are rendered ahead of time.
- **The clock must stay exact.** The Rubber Band bridge feeds
  `getPreferredStartPad()` frames of silence and drops `getStartDelay()`
  frames of output, so output frame *k* is input frame *k* × speed, and the
  processor reports media time as speed × time played. The parity test
  (`integration_test/platform_parity_test.dart`, "recording: slowed playback
  keeps time and reaches the end") holds the clock to 3% at 0.75× and 0.5×.

## Measured

| | iOS simulator | Android emulator | PaperT |
|---|---|---|---|
| Clock at 0.75× / 0.5× | 0.750 / 0.500 | 0.749 / 0.501 | 0.749 / 0.493 |
| Slowed tail reaches the end | ✔ | ✔ | ✔ |
| Stretch CPU | not measured | ~4% of a core | player thread ~25–48% of one core (of 8), no underruns |

**Not yet measured:** `.spectral`'s CPU on the iPhone SE; `.spectral` over
AirPlay (it should behave as `.timeDomain` did, but nobody has listened).

## Not chosen, and why

- **Signalsmith Stretch** (MIT, phase-locked vocoder, could run on both
  platforms): never made it into the listening tests. Its author says it
  sounds best between 0.75× and 1.5×. Worth a listen if Android's R3 ever
  needs replacing.
- **Rubber Band R2 live:** see above.
- **Pre-rendering slowed copies** at fixed speeds (as the rendered score
  does with tempo bands): the best quality possible and AirPlay-safe, but
  storage (~6× the track for four speeds) and video re-muxing. Unneeded now.
- **Bungee, élastique, Superpowered:** commercial, or no evidence of beating
  the above.

## Later, maybe

The listener suggested the stretcher could become a choice in the app one
day (e.g. per recording: a solo-violin video might prefer `.timeDomain` at
50%). Not now. The A/B listening page would be the model for how to offer
it.
