# Google Play

How the Android app gets to Google Play. Started 2026-11-30, with the first
upload (version 1.1.0, versionCode 7).

## Identity

- **Package name: `app.stringlings`** (reversed stringlings.app). Play never
  lets it change after the first upload. The editions would be
  `app.stringlings.mandolin` and `app.stringlings.windlings`, as separate
  listings.
- It is only the `applicationId`. The Kotlin `namespace`, where
  `MainActivity` lives, stays `name.howison.violinPracticeCompanion`, and so
  does the iOS bundle id (App Store Connect already holds it). So launch by
  the activity's full name, as `$ANDROID_ACTIVITY` in
  `scripts/dev_library_android.sh` does:
  `am start -n app.stringlings/name.howison.violinPracticeCompanion.MainActivity`.
  `app.stringlings/.MainActivity` doesn't exist.
- Devices that had the app before the change (PaperT, the AVDs) still have
  the old package as a separate app, library and all. Sync the dev library
  into the new one (`scripts/sync_dev_library.sh`), then uninstall the old
  one: `adb uninstall name.howison.violinPracticeCompanion`.

## Signing

Play App Signing: Google holds the app signing key and re-signs what users
download. We sign uploads with the **upload key**, kept only in 1Password:
howison-ssh-stuff vault, item **"Google Play upload key"**. The item holds the keystore
(attached under the section "upload-keystore" as `jks`, so
`op://howison-ssh-stuff/Google Play upload key/upload-keystore/jks`), its `password`
(store and key alike) and the alias `upload`. RSA 4096, valid to 2054.
Upload certificate SHA-256:
`60:5A:F6:6D:61:11:87:B7:FC:F6:FF:C5:89:4E:A1:06:6F:01:71:54:6B:59:53:E5:E0:B0:D1:7B:73:87:48:E0`.
If it is ever lost, Play Console can reset the upload key (App integrity),
because Google, not we, holds the key users see.

Consequences:
- A Play install and a sideloaded APK have different signers, so neither can
  update the other. PaperT stays on sideloaded profile builds
  (`scripts/android_build.sh`, debug key).
- Without the upload key a release build falls back to the debug key
  (`android/app/build.gradle.kts`), which Play refuses at upload. So it
  can't reach the store by mistake.

## Building an upload

```bash
bash scripts/play_build.sh        # Touch ID for 1Password
```

It reads the key into a temp dir (deleted on exit), builds
`build/app/outputs/bundle/stringlingsRelease/app-stringlings-release.aab`,
checks that the bundle carries the Dart just compiled (the stale `libapp.so`
trap, CLAUDE.md "Installing on a physical device") and that its signer is the
upload key, and estimates the per-device download with bundletool
(`~/.local/share/bundletool/bundletool.jar`, from Google's GitHub releases).

**Bump the versionCode** (`version: x.y.z+N` in `pubspec.yaml`) before each
upload: Play refuses one it has seen. iOS and Android share the number, and
that's fine as long as it only goes up.

Measured 2026-11-30: the bundle is 268 MB, and a device downloads ~178 MB
(arm64; the OMR models are ~142 MB of it). Play's base-module limit is
500 MB. Above 200 MB, Play warns users on mobile data, so we're under that
too, but not by much: a bigger model set means fetching models on first scan
or a Play Asset Delivery pack.

## Uploading from the command line

```bash
uv run scripts/play_upload.py --check                      # key works? list the tracks
uv run scripts/play_upload.py --notes "What changed"       # -> internal testing
uv run scripts/play_upload.py --track closed --notes "…"   # -> closed testing
```

It uploads what `play_build.sh` built, refuses if the bundle's versionCode
isn't pubspec's, and replaces the track's release with this one. Google's
API can't create an app or make its first upload, so the first bundle goes
up by hand in Play Console. Until the app has been published, Play accepts
only draft releases (`--status draft`, then roll out in the Console).

One-time setup, the Play counterpart of the App Store Connect API key:
1. Google Cloud console: a project, with the **Google Play Android Developer
   API** enabled. Create a service account in it (no roles needed there),
   then Keys ▸ Add key ▸ JSON.
2. Store the JSON in 1Password as a **Document** named **"Google Play API"**
   in the howison-ssh-stuff vault, then delete the download:
   `op document create ~/Downloads/<file>.json --title "Google Play API" --vault howison-ssh-stuff`.
3. Play Console ▸ Users and permissions ▸ Invite new users: the service
   account's email, with access to Stringlings and the permission to release
   to testing tracks (and production, later). `push_play_images.py` also
   needs **Edit store listing, pricing & distribution**: without it the
   uploads succeed but the edit's commit fails with "The caller does not
   have permission" (2026-12-16), and the script deletes the edit.

## Getting to production (personal account)

A personal developer account created after November 2023 must run a **closed
test with at least 12 testers, opted in continuously for 14 days**, before it
can apply for production access. Order:

1. Play Console: create the app (free, Education), Play App Signing on.
2. Internal testing: upload the bundle, add yourself, install from Play.
3. Closed testing: 12+ testers for 14 days.
4. Store listing, Data safety, content rating, then apply for production.

**Adding closed testers: traps** (found 2026-12-16, testing the install on
the `play-android` emulator):
- A track takes **email lists or Google Groups, not both**. Switching
  drops everyone in the other kind from the track. We use email lists
  (plan.md §15 says why the group was dropped).
- Creating an email list doesn't put it on the track: its checkbox on
  the track's Testers tab starts unticked. Switched to email lists with
  none ticked, the track published with no testers at all (summary:
  "Inactive"), and the group was gone too. After any change, check the
  list is ticked and the Users count is right.
- Editing the list has a **Save** partway through the flow that's easy to
  miss. And even after saving, nothing changes until
  **Publishing overview ▸ Send changes for review**. Until then the opt-in
  link says "App not available … isn't available for this account", the
  same message a wrong account gets.
- An app on a testing track never shows in Play search. Testers come in
  only through `https://play.google.com/apps/testing/app.stringlings`.
- The email that invites a tester, with the opt-in and code steps in the
  right order, is a template in `docs/play-tester-invite.md`.
- Promo codes CSV: only the first **Download codes** per page load saves
  a file. Later clicks fetch the codes (the request returns 200) but
  nothing lands in Downloads and Chrome shows no prompt. Reload the page
  before each download. The CSVs go in the restricted checkout,
  `play_promo_codes/`.
- In Texas, Play asks the account to verify it's an adult before
  installing (state law, 2026). On the emulator the verification page came
  up blank. Verify the account on a phone or the web first.

Screenshots: six captioned phone screenshots of the Android app, taken on
the `shots-android` emulator (2026-12-15) and shared with F-Droid. Compare
with `uv run scripts/push_play_images.py`, replace with `--apply`; how
they're made is in the README, "Android store screenshots". (Before that the
listing held the iPhone set padded to 1434×2868.) Tablet sets (7" and 10")
are optional and not made yet.

Data safety: the app collects nothing (as on iOS, docs/privacy.md). But the
document scanner (`flutter_doc_scanner`, ML Kit via Play Services) sends
usage logs to Google (`firebaselogging.googleapis.com`, no images). Weigh how
to declare that when filling in the form.

Target API: Play wants API 36 for new apps (since 2026-08-31). The bundle
targets 36 (`flutter.targetSdkVersion` in Flutter 3.44), minimum 24.
