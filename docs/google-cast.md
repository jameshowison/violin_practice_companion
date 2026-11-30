# Google Cast: researched, not built

Researched on 2026-11-30, and set aside. **Android shows video on a TV over
Miracast** (or an HDMI or USB-C screen); see `docs/android-parity.md`.
Pixels have no Miracast, so a Pixel can't reach a TV from the app. This note
is here in case Cast comes back. It is a research summary, not legal advice.

## Why not Google's Cast SDK

- `play-services-cast-framework` is a closed client library compiled into the
  APK. GPLv3 §1's System Library exception covers libraries that come with
  the operating system and aren't distributed with the work, so it doesn't
  apply here.
- F-Droid rejects Play Services outright
  ([Inclusion Policy](https://f-droid.org/en/docs/Inclusion_Policy/)).
- AntennaPod (GPL-3) gets round this with two builds: a `free` build without
  Cast, which is what F-Droid builds, and a `play` build that links the SDK
  ([its cast module](https://raw.githubusercontent.com/AntennaPod/AntennaPod/develop/playback/cast/build.gradle)).
  That works because AntennaPod's own copyright holders permit it.
- Our APK also contains homr's AGPL code, which isn't ours. A `play` build
  would put Google's closed library next to it, and only homr's authors could
  permit that. So: no Play-flavoured build either (`docs/plan.md`, "Android
  goes cleanly GPL").

## What an open implementation could do

- **No Google credentials are needed.** CASTV2 is TLS on port 8009 carrying
  protobuf messages. Device authentication is the sender checking the
  receiver, and a sender may skip it
  ([castv2 notes](https://npmjs.com/package/castv2)). When the 2nd-gen
  Chromecast's device certificate expired in March 2025, only senders that
  ran this check broke
  ([The Register](https://www.theregister.com/2025/03/10/google_chromecast_outage/)).
- **The TV can play the file itself.** The sender starts the Default Media
  Receiver (app id `CC1AD845`) and points it at an MP4 (H.264 and AAC) that
  the tablet serves over local HTTP. This is everyday use for catt,
  pychromecast and Home Assistant.
- **Google TV is less certain.** There are reports of breakage after Google
  Cast updates (VLC, 2024), but no deliberate lockdown of open senders was
  found.
- **Open senders**, all with licences compatible with the GPL:

  | Library | Licence | Notes |
  |---|---|---|
  | `dart_cast` (pub.dev) | MIT | Pure Dart, Android and iOS, has a position stream. Very new (0.8.1, Nov 2026). |
  | `chromecast-java-api-v2` (sfuhrm fork) | Apache-2.0 | Plain Java with protobuf-lite. Should run on Android; untested. |
  | VLC's `stream_out/chromecast` | LGPL-2.1+ | Proven on Android, but it is all of libvlc. |
  | pychromecast, node-castv2 | MIT | Protocol reference. |

- **Mirroring the whole screen** (Cast Streaming, Chromium's Open Screen
  library, BSD) has no Android build. It would mean an NDK port plus encoder
  plumbing. Not practical.

## Keeping the score in step

- `MEDIA_STATUS` has `currentTime` and `playbackRate` but no wall-clock
  stamp, and the receiver sends it only now and then: on play, pause, seek
  and buffering
  ([chrome.cast.media.Media](https://developers.google.com/cast/docs/reference/chrome/chrome.cast.media.Media)).
- Senders stamp each status when it arrives and extrapolate from there
  (pychromecast does). Asking with `GET_STATUS` every 1–2 s and keeping the
  sample with the shortest round trip tightens the estimate.
- The TV's own output delay is never reported. It would need a per-TV
  calibration, as the AirPlay and Miracast routes have.
- Estimate: 100 ms or more out without calibration, about 50 ms with it.
  Unmeasured.

## If it is picked up

1. **First, a small trial.** From PaperT, use `dart_cast` with a local HTTP
   server and the Default Media Receiver. Measure how far the reported
   position is from what the TV actually shows.
2. **If it holds up, build it as another `MediaTransport`:** the TV's own
   player, with the cursor following the estimated position plus a
   calibrated offset.

## AirPlay from Android to a Roku: tested, no

Another idea was that the app could act as an AirPlay sender, so that a
Pixel (which has no Miracast) could send a recording to a Roku's AirPlay 2
receiver. This was tested from a Mac with pyatv (MIT) against a Roku
Streaming Stick 4K (model 3810X, AirTunes 377.40.00) on 2026-11-30.

- **Pairing works.** The Roku showed a PIN, and HAP pair-setup and
  pair-verify succeeded. pyatv needed `srptools<1`, because srptools 1.x
  broke its SRP call.
- **"Play this URL" doesn't exist on the Roku.** After pairing, `POST /play`
  answered **404**, and the next `PUT /setProperty` answered 501. The Roku
  doesn't advertise the feature either: bit 0 of `features=0x7F8AD0`, which
  marks a device that plays video from a URL, is clear. So the Roku can't
  play our file itself, the way the Cast Default Media Receiver would.
- **What it does accept** is AirPlay audio (RTSP `SETUP` and `RECORD` both
  answered 200), plus screen mirroring. Audio alone doesn't put the picture
  on the TV. Mirroring needs Apple's FairPlay handshake, which no open sender
  is known to do.

The only open routes from a Pixel to a Roku's AirPlay are sound-only, or
mirroring by a separate screen-capture app with a 1–2 s delay. Neither suits
the app.
