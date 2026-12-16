# /// script
# requires-python = ">=3.10"
# dependencies = ["google-api-python-client>=2.150", "google-auth>=2.35"]
# ///
"""Upload the framed Android screenshots to the Play listing (en-US phone slot).

    uv run scripts/push_play_images.py           # compare: what's live vs. what would go up
    uv run scripts/push_play_images.py --apply   # replace the phone screenshots

Takes build/screenshots/out/android/NN.png (made by frame_screenshots.py) in
file-name order. Compare opens a Play edit, reads the live images' hashes and
deletes the edit. --apply replaces the whole phone set (deleteall, then one
upload per file, in order) and commits. Managed publishing is off, so a
committed listing change goes to review and then live by itself.

Same service-account key as play_upload.py (1Password, read at run time).
The feature graphic and icon are left alone. docs/google-play.md, "Listing".
"""
import hashlib
import sys
from pathlib import Path

from googleapiclient.discovery import build
from googleapiclient.errors import HttpError
from googleapiclient.http import MediaFileUpload

sys.path.insert(0, str(Path(__file__).resolve().parent))
from play_upload import PACKAGE, credentials  # noqa: E402

OUT = Path(__file__).resolve().parent.parent / "build/screenshots/out/android"
LANG = "en-US"
KIND = "phoneScreenshots"


def main():
    apply = "--apply" in sys.argv
    pngs = sorted(OUT.glob("*.png"))
    if not pngs:
        sys.exit(f"nothing in {OUT}; run frame_screenshots.py android first")
    if not 2 <= len(pngs) <= 8:
        sys.exit(f"Play takes 2–8 phone screenshots; {OUT} has {len(pngs)}")

    edits = build("androidpublisher", "v3", credentials=credentials(),
                  cache_discovery=False).edits()
    edit_id = edits.insert(packageName=PACKAGE, body={}).execute()["id"]
    try:
        live = edits.images().list(packageName=PACKAGE, editId=edit_id, language=LANG,
                                   imageType=KIND).execute().get("images", [])
        live_sha = [i.get("sha256") for i in live]
        local_sha = [hashlib.sha256(p.read_bytes()).hexdigest() for p in pngs]
        print(f"{PACKAGE} {LANG} {KIND}: live {len(live)} → local {len(pngs)}")
        for n in range(max(len(live), len(pngs))):
            l = live_sha[n] if n < len(live_sha) else None
            r = local_sha[n] if n < len(local_sha) else None
            name = pngs[n].name if n < len(pngs) else "—"
            print(f"  {n + 1}. {name:<8} {'same' if l == r else 'differs'}")
        if live_sha == local_sha:
            print("\nThe listing already matches.")
            return
        if not apply:
            print("\nCompared only. --apply replaces the phone screenshots with the local set.")
            return

        edits.images().deleteall(packageName=PACKAGE, editId=edit_id, language=LANG,
                                 imageType=KIND).execute()
        for p in pngs:
            edits.images().upload(packageName=PACKAGE, editId=edit_id, language=LANG,
                                  imageType=KIND,
                                  media_body=MediaFileUpload(str(p), mimetype="image/png")
                                  ).execute()
            print(f"  ↑ {p.name}")
        edits.commit(packageName=PACKAGE, editId=edit_id).execute()
        edit_id = None
        print(f"✔ committed {len(pngs)} phone screenshots; Play reviews the change, "
              "then it goes live")
    except HttpError as e:
        sys.exit(f"✘ {e.reason or e}")
    finally:
        if edit_id:   # compare, or a failure: an open edit blocks Console edits
            try:
                edits.delete(packageName=PACKAGE, editId=edit_id).execute()
            except HttpError:
                pass


if __name__ == "__main__":
    main()
