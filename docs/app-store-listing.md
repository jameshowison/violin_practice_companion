# Stringlings — App Description

Source of truth for the App Store Connect and TestFlight fields. Last updated 2026-12-15; edit here, then `uv run scripts/push_listing.py` (offline preview), `--compare` (vs. live) and `--apply`.

## Name, subtitle and promotional text

| Field | Limit | Text | Length |
| --- | --- | --- | --- |
| App name | 30 | Stringlings | 11 |
| Subtitle | 30 | Violin practice help at home | 28 |
| Subtitle (alternative) | 30 | Practice violin with your kid | 29 |
| Promotional text | 170 | Snap a photo of violin music and get fingerings on every note. Hear any part aloud or record your teacher playing, all synced up. No signups or data collected. | 159 |

Promotional text can be changed at any time without a new build, so it can carry news later.

## Links and contact

| Field | Value |
| --- | --- |
| App Store link | https://apps.apple.com/app/id6834085392 (permanent: the Apple ID, 6834085392) |
| Support URL | https://stringlings.app/support.html |
| Privacy policy URL | https://stringlings.app/privacy.html |
| TestFlight feedback email | support@stringlings.app |

## Version details and App Review

| Field | Value |
| --- | --- |
| Copyright | 2026 James Howison |
| Primary category | MUSIC |
| Secondary category | EDUCATION |
| Content rights | USES_THIRD_PARTY_CONTENT |
| Age rating | None to every question (4+) |
| Review contact | James Howison |
| Sign-in required | No |

The review contact's phone and email come from 1Password (`review_phone`, `review_email`), never this file. App Privacy ("Data Not Collected") can't be set through the API; it's done on the web.

The attachment is `docs/app-review/twilight_song_1866.jpg`, uploaded by hand under App Review Information ▸ Attachment (the API script doesn't send it): Twilight Song (H. W. Pond), cropped from p. 8 of *The Social Orchestra, for Flute or Violin* (New York: Wm. A. Pond, 1866), photographed by the Internet Archive (item `31761040789562`). Public domain. It scans clean: pickup plus 32 bars in 3/4, notes and accidentals right. Attach the crop, not the whole page: a whole page merges every tune on it into one piece.

**Review notes**

No sign-in or account is needed.

The app comes with nine pieces already installed, so every feature can be tried without scanning anything. All nine are in the public domain: traditional songs, or works published before 1850. Each is our own notes-only encoding, not a copy of any published edition.

- Lightly Row (traditional German folk song)
- Song of the Wind (traditional German folk song)
- May Song (traditional German folk song)
- Long, Long Ago (Thomas Haynes Bayly, 1833)
- The Happy Farmer (Robert Schumann, 1848)
- Gavotte (François-Joseph Gossec, 1786)
- Minuet in G (Christian Petzold, c. 1725)
- The Wellerman (traditional, 19th century)
- Old Joe Clark (traditional American tune)

To try it: open any piece and the fingering appears above each note. Play it to hear it with each note highlighted, or select a few bars to play just those.

Scanning is optional: photographing any page of printed violin music adds it as a new piece, with fingerings. I added a public domain pic as an attachment, if that's useful.

The instrument choice in Settings may also show recorder and Irish flute: they are offered only in TestFlight and review installs while players test them, and App Store installs show the string instruments only.

Playback uses the GeneralUser GS soundfont under its free license. The microphone is used only for the tuner, for recording a teacher and for calibrating a speaker's delay; the camera only to add music or to film a teacher; the photo library only to add music. The app collects no data.

## Pricing, availability and compliance

Set on the web; recorded here so the state isn't rediscovered.

- **Price:** free until 2027-01-10, then the scheduled price for all 175
  countries (Pricing and Availability ▸ Price Schedule). Free Apps and Paid
  Apps agreements, tax and banking are done; EU trader status is declared.
- **Countries:** 174 of 175. China mainland is left out: it would need an ICP
  filing, a Security Assessment and an AIGC services declaration (App
  Compliance).
- **App Privacy:** Data Not Collected. The app's privacy manifest is
  `ios/Runner/PrivacyInfo.xcprivacy`.
- **Age rating:** two newer questions (Location Sharing, Dating) are due by
  2027-01-15; both are no. `push_listing.py --apply` answers every question
  "none".
- **Release history:** 1.2.1 (build 11) submitted for review 2026-12-15,
  manual release; approved and released 2026-12-17 (first App Store
  release).

## Who gets TestFlight

Not read by `push_listing.py`; this is the policy, decided 2026-12-16.

- **Teachers and families install from the App Store.** TestFlight costs them
  an extra app, an invite and a build that expires after 90 days, which is too
  much for busy, non-technical users. Only an App Store download made while
  the app is free (until 2027-01-10) keeps it free, and a TestFlight install
  doesn't count.
- **TestFlight is for people who want to report back:** us, and anyone who
  turns out to be keen to report problems. Invite them by email to "First
  round testers" when there's a fix for them to try, rather than sending the
  general link. The public link stays on the website for anyone who goes
  looking.
- **Switching is safe both ways.** A TestFlight build installs over the App
  Store copy and keeps the library. Reinstalling from the App Store goes
  back, and the pieces stay.

## TestFlight beta app description

Stringlings helps with learning violin and other beginner instruments. Designed by and for parents helping their kids through the early stages.

- **Photo to fingerings.** Take a photo of a page of music. Stringlings reads it and writes the fingering above each note (or even without the notes, like A1, A3 ...)
- **More than violin.** Choose violin, viola, cello, mandolin, recorder or Irish flute. Fingerings, the tuner and the sound follow the instrument.
- **Practice sections.** The piece can be reflowed into short sections that follow the music's own phrases, so you can work on one at a time.
- **Hear it played.** Play the music out loud, the whole piece or just a few bars. Each note lights up as it plays.
- **The teacher's recording.** Record your teacher playing the piece. Stringlings lines the recording up with the written music, so you can hear the teacher play just the section you've selected.
- **Players.** Add each child who practises, each with their own instrument, settings and recordings.
- **Numbered notation.** Show any piece in jianpu, where the numbers 1 to 7 stand for the notes of the scale. Handy if numbers are easier to follow than the staff.

Stringlings also has a tuner for getting strings in tune, now with a drone to tune by ear.

Violin is the instrument we have tested most. Viola, cello, mandolin and the woodwinds are new and have not yet been tried with real instruments or real players, so feedback from anyone who plays them is especially welcome.

This is a beta. Use the screenshot-and-feedback option in TestFlight, and tell us what you expected to see.

## What to Test (build 1.2.1+11)

Thank you for trying Stringlings. Please try these with music your child is actually learning:

1. Photograph a page of music. Are the notes right? Are the fingerings where you'd expect them? Pieces that change time signature, triplets, and first and second endings should come through as printed. If a note or key signature is wrong, fix it right on the piece.
2. Choose a short section and play it. Does the highlighting keep up with the sound? Try the play modes (Once, Loop, Through) and the speed control.
3. Record your teacher playing a piece, then play a section of that recording. Does it start and stop on the right notes? The video can sit in the title bar, float, or be hidden.
4. Share a piece and its recordings with another device using AirDrop (Share piece and recordings… in the piece's menu).
5. Add bowing marks. Select a bar, tap the pencil to edit it, and mark notes down-bow or up-bow. Do the marks show up where you expect, and do slurs and other markings stay put when you edit a bar?
6. New: more instruments. Besides violin, Stringlings now does viola, cello, mandolin, recorder and Irish flute (choose in Settings). Viola, cello and the woodwinds have not yet been tested with real instruments or by real players, so the fingerings, the tuner and the sound may be off in ways only a player would notice. If your child plays one of them, we'd love to hear what works and what doesn't.
7. New: the piece's ⋮ menu is now in six sections (Player, Layout, Fingerings, Play & practice, Edit, Share). Can you find what you're looking for? Tempo presets have moved to the tempo menu on the playing bar.
8. New: players. If more than one child practises, add each one as a player in Settings, with their own instrument and settings.
9. Anything confusing, slow or broken: send a screenshot from TestFlight and say what you were trying to do.

Also try the tuner. Does it settle on the note quickly, and does it agree with the tuner you normally use? It can also play a drone, to tune by ear.

Also welcome feedback on additional features that could help.

## Screenshots

One set per device class: 6.9" iPhone (1320×2868) and 13" iPad (2064×2752),
captured on the `shots-iphone` and `shots-ipad` simulators. Each raw capture
gets its caption from this table (`uv run scripts/frame_screenshots.py`; README,
"App Store screenshots"). Upload with `uv run scripts/push_screenshots.py`
(compare; `--apply` replaces each device's set). A Magnifier cell draws a
magnifying glass on that device's capture (format at the top of the script).
Every piece in view must be a bundled public-domain one.

**To fix in the next version (noticed 2026-12-17 on the Mac App Store, which shows the iPad set; the iPhone set follows the same table, so fix both):**
the photo of the music ("Snap a photo of your music") should be the first
screenshot, but it's 4th, because the table below puts it 4th and the upload
follows file order. Reorder the table and the raw captures so the story runs as
on the website (photo, then the fingerings it made, then the teacher's video,
then synced), reframe, and `--apply` to the new version. The live version's
screenshots are locked until then.

| # | Caption | Screen | Magnifier |
| --- | --- | --- | --- |
| 1 | Fingerings on every note | Lightly Row, Annotated view, two bars a line, three bars selected |
| 2 | With your teacher's OK, take a video of them | The record-a-demo screen, recording, its camera picture a silhouette of a teacher (README, "App Store screenshots": `SCREENSHOT_CAMERA`) | |
| 3 | …and it's synced up, even slowed down | Same piece, one bar selected, playing at 60%, the teacher's video ("Teacher demo", a silhouette still) floating over the score |
| 4 | Snap a photo of your music | "Crop to Music" on a photo of a printed public-domain page |
| 5 | …and see fingerings, so you can help | The piece that scan made, Annotated, laid out like the printed page | iphone 405,492 → 586,1990 r440 ×2.2; android 227,350 → 480,1665 r360 ×2.2 |
| 6 | Tune up before you practice | The tuner, in the Playful look |

## App Store description and keywords

**Description**

Stringlings is a practice companion for violin, viola, cello and mandolin, made for parents helping their kids through the first years of lessons.

You don't need to read music to help. Take a photo of the page your child is learning and Stringlings does the rest.

FINGERINGS ON EVERY NOTE
Stringlings reads the photo and writes the fingering above each note, so you can both see which finger goes where.

VIOLIN, VIOLA, CELLO OR MANDOLIN
Choose the instrument your child plays. The fingerings, the tuner and the sound all follow it.

ONE FOR EACH CHILD
If more than one child practises, add each as a player, with their own instrument, settings and recordings.

PRACTICE IN SECTIONS
The piece is reflowed into short sections that follow the music's own phrases. Work on one phrase at a time instead of the whole page.

HEAR HOW IT SHOULD SOUND
Play the music out loud: the whole piece, or just the section you've selected. Each note lights up as it plays, so it's easy to follow along.

YOUR TEACHER'S PLAYING, ON DEMAND
Record your teacher playing the piece at the lesson. Stringlings lines the recording up with the written music. Select a few bars at home and hear your teacher play exactly those bars, as many times as you like.

MUSIC AS NUMBERS
Show any piece in jianpu, the numbered notation sometimes used in China, where 1 to 7 stand for the notes of the scale. If the staff is hard to follow, the numbers may be easier.

A TUNER, TOO
A built-in tuner helps you get the strings in tune before you start, with a drone to tune by ear.

PRIVATE BY DESIGN
Stringlings collects no data and has no accounts or sign-ups. Everything works on your device.

**Keywords** (97 of 100 characters; none repeat a word from the name or subtitle, since Apple combines words across all three)

```
music,family,beginner,learn,lessons,tuner,finger chart,teacher,parent,jianpu,viola,cello,mandolin
```
