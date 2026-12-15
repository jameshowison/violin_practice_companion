# /// script
# requires-python = ">=3.10"
# dependencies = ["google-api-python-client>=2.150", "google-auth>=2.35"]
# ///
"""Upload the Play bundle and release it to a testing track (docs/google-play.md).

    uv run scripts/play_upload.py --check                   # key works? show the tracks
    uv run scripts/play_upload.py                           # bundle -> internal testing
    uv run scripts/play_upload.py --track closed --notes "Bar selection fixes"
    uv run scripts/play_upload.py --status draft            # upload, don't roll out

Build first with `bash scripts/play_build.sh`; this uploads what it made.

Needs the Play Console app to exist and to have had its first bundle uploaded
by hand: Google's API can't create an app or make its first upload.

The service-account key lives in 1Password only: a Document item named
"Google Play API" in the howison-ssh-stuff vault (the JSON Google Cloud gave). It is
read with `op document get` at run time and never written to disk.

Tracks: internal, closed (Play's "alpha"), open ("beta"), production. A
release replaces whatever the track had. While the app has never been
published, Play accepts only draft releases; --status draft does that, and
the release is then rolled out from the Console.
"""
import argparse
import json
import re
import subprocess
import sys
from pathlib import Path

from google.oauth2 import service_account
from googleapiclient.discovery import build
from googleapiclient.errors import HttpError
from googleapiclient.http import MediaFileUpload

ROOT = Path(__file__).resolve().parent.parent
PACKAGE = "app.stringlings"
AAB = ROOT / "build/app/outputs/bundle/stringlingsRelease/app-stringlings-release.aab"
OP_ITEM = "Google Play API"
TRACKS = {"internal": "internal", "closed": "alpha", "open": "beta",
          "production": "production"}
NOTES_LIMIT = 500   # Play's "What's new", per language


def credentials():
    out = subprocess.run(["op", "document", "get", OP_ITEM, "--vault", "howison-ssh-stuff"],
                         capture_output=True, text=True)
    if out.returncode:
        sys.exit(f"✘ couldn't read the Document '{OP_ITEM}' from 1Password: "
                 f"{out.stderr.strip()}")
    return service_account.Credentials.from_service_account_info(
        json.loads(out.stdout),
        scopes=["https://www.googleapis.com/auth/androidpublisher"])


def pubspec_version():
    m = re.search(r"^version:\s*(\S+)\+(\d+)", (ROOT / "pubspec.yaml").read_text(), re.M)
    return m.group(1), int(m.group(2))


def show_tracks(edits, edit_id):
    for t in edits.tracks().list(packageName=PACKAGE, editId=edit_id).execute().get("tracks", []):
        rels = t.get("releases") or []
        desc = "; ".join(f"{r.get('name', '?')} [{','.join(r.get('versionCodes', []))}] "
                         f"{r.get('status')}" for r in rels) or "(empty)"
        print(f"  {t['track']:<11} {desc}")


def main():
    ap = argparse.ArgumentParser(description=__doc__.split("\n")[0])
    ap.add_argument("--track", choices=TRACKS, default="internal")
    ap.add_argument("--status", choices=["completed", "draft"], default="completed")
    ap.add_argument("--notes", help=f"What's new, en-US (max {NOTES_LIMIT} chars)")
    ap.add_argument("--aab", type=Path, default=AAB)
    ap.add_argument("--check", action="store_true",
                    help="only read: confirm the key works and list the tracks")
    a = ap.parse_args()

    if a.notes and len(a.notes) > NOTES_LIMIT:
        sys.exit(f"✘ notes are {len(a.notes)} chars; Play allows {NOTES_LIMIT}")
    name, code = pubspec_version()

    edits = build("androidpublisher", "v3", credentials=credentials(),
                  cache_discovery=False).edits()
    try:
        edit_id = edits.insert(packageName=PACKAGE, body={}).execute()["id"]
    except HttpError as e:
        if e.resp.status == 404:
            sys.exit(f"✘ Play doesn't know {PACKAGE} for this service account. Either the "
                     "app's first bundle hasn't been uploaded by hand in Play Console yet, "
                     "or the service account hasn't been invited to the app "
                     "(Users and permissions).")
        if e.resp.status == 403:
            sys.exit("✘ Play says the service account has no permission for "
                     f"{PACKAGE} ({e.reason}). Invite its email in Play Console "
                     "▸ Users and permissions, with Stringlings and \"Release apps "
                     "to testing tracks\"; a new invite can take a while to work.")
        raise
    try:
        print(f"▶ {PACKAGE} on Play now:")
        show_tracks(edits, edit_id)
        if a.check:
            return

        if not a.aab.is_file():
            sys.exit(f"✘ no {a.aab}: run bash scripts/play_build.sh")
        print(f"▶ uploading {a.aab.name} ({a.aab.stat().st_size / 1e6:.0f} MB), "
              f"pubspec says {name}+{code}")
        req = edits.bundles().upload(
            packageName=PACKAGE, editId=edit_id,
            media_body=MediaFileUpload(str(a.aab), mimetype="application/octet-stream",
                                       resumable=True, chunksize=16 * 1024 * 1024))
        resp = None
        while resp is None:
            status, resp = req.next_chunk()
            if status:
                print(f"    {status.progress() * 100:.0f}%", flush=True)
        uploaded = resp["versionCode"]
        if uploaded != code:
            sys.exit(f"✘ the bundle is versionCode {uploaded}, pubspec says {code}: "
                     "rebuild with play_build.sh")
        print(f"✔ uploaded versionCode {uploaded}")

        release = {"name": f"{name}+{code}",   # as pubspec and What to Test write it
                   "versionCodes": [str(code)],
                   "status": a.status}
        if a.notes:
            release["releaseNotes"] = [{"language": "en-US", "text": a.notes}]
        track = TRACKS[a.track]
        edits.tracks().update(packageName=PACKAGE, editId=edit_id, track=track,
                              body={"track": track, "releases": [release]}).execute()
        edits.commit(packageName=PACKAGE, editId=edit_id).execute()
        edit_id = None
        print(f"✔ {name}+{code} released to {a.track} ({track}), status {a.status}")
    except HttpError as e:
        msg = e.reason or str(e)
        if "draft" in msg.lower() and a.status != "draft":
            msg += ("\n  The app hasn't been published yet, so Play takes only drafts: "
                    "re-run with --status draft and roll it out in Play Console.")
        if "already been used" in msg.lower():
            msg += "\n  Bump the +N in pubspec.yaml and rebuild."
        sys.exit(f"✘ {msg}")
    finally:
        if edit_id:   # an edit left open blocks Console edits; drop it
            try:
                edits.delete(packageName=PACKAGE, editId=edit_id).execute()
            except HttpError:
                pass


if __name__ == "__main__":
    main()
