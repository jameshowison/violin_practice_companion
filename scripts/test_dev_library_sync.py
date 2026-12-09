"""Tests for scripts/dev_library_sync.py: listing → plan, the merge rules,
and whole syncs against a scratch library repo and a device that is just a
folder (Documents + a prefs plist), with the app's changeset applier
imitated in Python (the real one is lib/services/dev_library_io.dart, tested
by test/dev_library_test.dart).

    python3 -m unittest scripts/test_dev_library_sync.py
"""

import io
import json
import os
import plistlib
import shutil
import subprocess
import sys
import tempfile
import unittest
from contextlib import redirect_stdout

sys.path.insert(0, os.path.dirname(__file__))
import dev_library_sync as s  # noqa: E402


class FolderDevice(s.Device):
    """A device that is a folder on this disk, like a simulator."""
    mirrored = False

    def __init__(self, root, name):
        super().__init__(os.path.join(root, "cache"))
        self.name = name
        self.docs = os.path.join(root, "Documents")
        self.prefs = os.path.join(root, "prefs.plist")
        os.makedirs(self.docs, exist_ok=True)
        self.set_pref("library.normalized", "1")  # a launched app has prefs

    def workdir(self):
        return self.docs

    def refresh(self, git, tmp):
        os.makedirs(self.cache, exist_ok=True)
        changes = os.path.join(self.docs, s.STAGING, s.CHANGES)
        pending = os.path.exists(changes)
        return pending, self.prefs if os.path.exists(self.prefs) else None, changes if pending else None

    def push(self, stage):
        dst = os.path.join(self.docs, s.STAGING)
        shutil.rmtree(dst, ignore_errors=True)
        shutil.copytree(stage, dst)

    def remember_push(self, oids):
        pass

    # ── what the app does ──
    def write(self, rel, text):
        p = os.path.join(self.docs, rel)
        os.makedirs(os.path.dirname(p), exist_ok=True)
        with open(p, "w") as f:
            f.write(text)

    def read(self, rel):
        p = os.path.join(self.docs, rel)
        return open(p).read() if os.path.exists(p) else None

    def get_prefs(self):
        if not os.path.exists(self.prefs):
            return {}
        return plistlib.load(open(self.prefs, "rb"))

    def set_pref(self, key, value):
        p = self.get_prefs()
        if value is None:
            p.pop("flutter." + key, None)
        else:
            p["flutter." + key] = value
        plistlib.dump(p, open(self.prefs, "wb"))

    def titles(self):
        return s.read_titles(self.docs)

    def set_title(self, pid, title):
        t = self.titles()
        if title is None:
            t.pop(pid, None)
        else:
            t[pid] = title
        self.write(s.INDEX, json.dumps({"version": 2, "pieces": [{"id": k, "title": v} for k, v in t.items()]}))

    def launch(self):
        """The app's DevLibraryApplier, in miniature."""
        stage = os.path.join(self.docs, s.STAGING)
        ch_path = os.path.join(stage, s.CHANGES)
        if not os.path.exists(ch_path):
            shutil.rmtree(stage, ignore_errors=True)
            return None
        ch = json.load(open(ch_path))
        for rel in ch["files"]:
            src = os.path.join(stage, rel)
            if os.path.exists(src):
                dst = os.path.join(self.docs, rel)
                os.makedirs(os.path.dirname(dst), exist_ok=True)
                os.replace(src, dst)
        for rel in ch["delete"]:
            p = os.path.join(self.docs, rel)
            if os.path.exists(p):
                os.remove(p)
        for pid, title in ch["titles"].items():
            self.set_title(pid, title)
        for pid, rows in ch["media"].items():
            cur = json.loads(self.get_prefs().get(f"flutter.pieceMedia.{pid}", "[]"))
            nxt = [rows.get(r["id"], r) if r["id"] in rows else r for r in cur]
            nxt = [r for r in nxt if r is not None]
            nxt += [r for mid, r in rows.items() if r is not None and all(c["id"] != mid for c in cur)]
            self.set_pref(f"pieceMedia.{pid}", json.dumps(nxt) if nxt else None)
        for k, v in ch["prefs"].items():
            self.set_pref(k, v)
        self.set_pref("devLibrary.base", None)
        shutil.rmtree(stage)
        return ch


def row(mid, label="x"):
    return {"id": mid, "label": label, "kind": "imported"}


class PlanTest(unittest.TestCase):
    def test_first_listing_copies_folders_whole(self):
        whole, get, gone, _ = s.plan_fetch({"media/a/x.mp3": [1, "t"]}, None, set())
        self.assertEqual((whole, get, gone), (["media"], [], []))

    def test_changed_new_and_gone(self):
        old = {"media/a": [1, "t"], "media/b": [2, "t"], "scanned_pieces/c": [3, "t"]}
        now = {"media/a": [1, "t"], "media/b": [5, "u"], "media/n": [1, "t"], "scanned_pieces/c": [3, "t"]}
        whole, get, gone, _ = s.plan_fetch(now, old, {"media", "scanned_pieces"})
        self.assertEqual(whole, [])
        self.assertEqual(get, ["media/b", "media/n"])
        self.assertEqual(gone, [])
        whole, get, gone, _ = s.plan_fetch({"media/a": [1, "t"]}, old, {"media", "scanned_pieces"})
        self.assertEqual(gone, ["media/b", "scanned_pieces/c"])

    def test_a_folder_new_since_last_time_goes_file_by_file(self):
        now = {"media/a": [1, "t"], "media/b": [2, "t"]}
        expected = {"media/a": {"stat": [1, "t"], "oid": "abc"}}
        whole, get, _, from_git = s.plan_fetch(now, {"scanned_pieces/x": [1, "t"]}, {"scanned_pieces"}, expected)
        self.assertEqual((whole, get, from_git), ([], ["media/b"], {"media/a": "abc"}))
        # But a mirror folder that went missing is copied whole.
        whole, _, _, _ = s.plan_fetch(now, {"media/a": [1, "t"]}, set())
        self.assertEqual(whole, ["media"])

    def test_many_changes_take_the_folder(self):
        now = {f"media/{i}": [i, "t"] for i in range(30)}
        whole, get, _, _ = s.plan_fetch(now, {}, {"media"})
        self.assertEqual((whole, get), (["media"], []))

    def test_a_pushed_file_moved_into_place_is_not_copied_back(self):
        now = {"media/a": [9, "staged-time"], "media/b": [9, "other"]}
        expected = {"media/a": {"stat": [9, "staged-time"], "oid": "abc"},
                    "media/b": {"stat": [9, "staged-time"], "oid": "def"}}
        _, get, _, from_git = s.plan_fetch(now, {}, {"media"}, expected)
        self.assertEqual(from_git, {"media/a": "abc"})
        self.assertEqual(get, ["media/b"])


class MergeTest(unittest.TestCase):
    A, B, C = ("100644", "a"), ("100644", "b"), ("100644", "c")

    def test_table(self):
        base = {"same": self.A, "dev": self.A, "lib": self.A, "both": self.A,
                "devdel": self.A, "libdel": self.A, "del_vs_edit": self.A}
        lib = {"same": self.A, "dev": self.A, "lib": self.B, "both": self.B,
               "devdel": self.A, "del_vs_edit": self.B, "libnew": self.C}
        dev = {"same": self.A, "dev": self.B, "lib": self.A, "both": self.C,
               "libdel": self.A, "devnew": self.C}
        result, taken, conflicts = s.merge3(base, lib, dev)
        self.assertEqual(result, {"same": self.A, "dev": self.B, "lib": self.B, "both": self.C,
                                  "libnew": self.C, "devnew": self.C})
        self.assertEqual(sorted(taken), ["both", "del_vs_edit", "dev", "devdel", "devnew"])
        self.assertEqual(sorted(conflicts), ["both", "del_vs_edit"])

    def test_unseen_settings_take_the_library(self):
        lib = {"state/pieceLibrary.json": self.A, "state/display/fretStyle.p": self.A,
               "state/titles/p": self.A}
        dev = {"state/pieceLibrary.json": self.B, "state/display/fretStyle.p": self.B,
               "state/titles/p": self.B}
        result, taken, conflicts = s.merge3({}, lib, dev)
        self.assertEqual(result["state/pieceLibrary.json"], self.A)
        self.assertEqual(result["state/display/fretStyle.p"], self.A)
        self.assertEqual(result["state/titles/p"], self.B)
        self.assertEqual(conflicts, ["state/titles/p"])


class SyncTest(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.mkdtemp()
        self.lib = os.path.join(self.tmp, "lib")
        os.makedirs(self.lib)
        g = lambda *a: subprocess.run(["git", "-C", self.lib, *a], check=True, capture_output=True)
        g("init", "-q", "-b", "main")
        g("config", "user.email", "t@example.com")
        g("config", "user.name", "t")
        open(os.path.join(self.lib, ".gitignore"), "w").write(".DS_Store\n")
        g("add", "-A")
        g("commit", "-q", "-m", "init")
        self.g = g

    def tearDown(self):
        shutil.rmtree(self.tmp)

    def device(self, name):
        return FolderDevice(os.path.join(self.tmp, name), name)

    def sync(self, dev, dry=False):
        with redirect_stdout(io.StringIO()) as out:
            r = s.sync(dev, self.lib, dry=dry)
        self.out = out.getvalue()
        return r

    def lib_read(self, rel):
        p = os.path.join(self.lib, rel)
        return open(p).read() if os.path.exists(p) else None

    def test_media_row_fields_travel_verbatim(self):
        # A field the sync has never heard of (a recording's playing plan,
        # its content window) reaches the other device as written.
        a, b = self.device("a"), self.device("b")
        a.write("scanned_pieces/tune_1.musicxml", "<v1/>")
        a.set_title("tune_1", "Tune")
        planned = dict(row("m1"), contentStartSeconds=3.0,
                       playingPlan={"repeatTimes": {"16": 1},
                                    "practiceTimes": {"16": 2}})
        a.set_pref("pieceMedia.tune_1", json.dumps([planned]))
        self.sync(a)
        self.sync(b)
        b.launch()
        self.assertEqual(json.loads(b.get_prefs()["flutter.pieceMedia.tune_1"]), [planned])

    def test_two_devices_converge(self):
        a, b = self.device("a"), self.device("b")
        a.write("scanned_pieces/tune_1.musicxml", "<v1/>")
        a.set_title("tune_1", "Tune")
        a.write("media/tune_1/m1/source.mp3", "audio")
        a.set_pref("pieceMedia.tune_1", json.dumps([row("m1")]))
        a.set_pref("display.fretStyle.tune_1", "classic")
        a.set_pref("display.spacing.tune_1", "wide")  # per device: stays
        a.set_pref("mediaAlignment.media:tune_1:m1", '{"anchors":[1e-05]}')
        r = self.sync(a)
        self.assertEqual(r["send"], 0)
        self.assertEqual(self.lib_read("state/titles/tune_1"), "Tune\n")
        self.assertEqual(self.lib_read("state/alignments/media:tune_1:m1"), '{"anchors":[1e-05]}')
        self.assertIsNone(self.lib_read("state/display/spacing.tune_1"))

        r = self.sync(b)
        self.assertGreater(r["send"], 0)
        ch = b.launch()
        self.assertEqual(sorted(ch["files"]), ["media/tune_1/m1/source.mp3", "scanned_pieces/tune_1.musicxml"])
        self.assertEqual(b.read("scanned_pieces/tune_1.musicxml"), "<v1/>")
        self.assertEqual(b.titles(), {"tune_1": "Tune"})
        p = b.get_prefs()
        self.assertEqual(json.loads(p["flutter.pieceMedia.tune_1"]), [row("m1")])
        self.assertEqual(p["flutter.display.fretStyle.tune_1"], "classic")
        self.assertEqual(p["flutter.mediaAlignment.media:tune_1:m1"], '{"anchors":[1e-05]}')

        # Both now converged: a dry run takes and sends nothing.
        for d in (a, b):
            r = self.sync(d, dry=True)
            self.assertEqual((r["taken"], r["send"]), ([], 0), d.name)

        # An edit on b reaches a, and only it travels.
        b.write("scanned_pieces/tune_1.musicxml", "<v2/>")
        self.sync(b)
        self.assertEqual(self.lib_read("scanned_pieces/tune_1.musicxml"), "<v2/>")
        r = self.sync(a)
        ch = a.launch()
        self.assertEqual(ch["files"], ["scanned_pieces/tune_1.musicxml"])
        self.assertEqual((ch["titles"], ch["media"], ch["prefs"]), ({}, {}, {}))
        self.assertEqual(a.read("scanned_pieces/tune_1.musicxml"), "<v2/>")

    def test_conflict_takes_the_device_and_keeps_history(self):
        a, b = self.device("a"), self.device("b")
        a.write("scanned_pieces/t.musicxml", "<base/>")
        self.sync(a)
        self.sync(b)
        b.launch()
        a.write("scanned_pieces/t.musicxml", "<from a/>")
        self.sync(a)
        b.write("scanned_pieces/t.musicxml", "<from b/>")
        r = self.sync(b)
        self.assertEqual(r["conflicts"], ["scanned_pieces/t.musicxml"])
        self.assertIn("CONFLICT", self.out)
        self.assertEqual(self.lib_read("scanned_pieces/t.musicxml"), "<from b/>")
        before = subprocess.run(["git", "-C", self.lib, "show", "HEAD^1:scanned_pieces/t.musicxml"],
                                capture_output=True, text=True).stdout
        self.assertEqual(before, "<from a/>")
        # a gets b's version next time.
        self.sync(a)
        a.launch()
        self.assertEqual(a.read("scanned_pieces/t.musicxml"), "<from b/>")

    def test_delete_travels_both_ways(self):
        a, b = self.device("a"), self.device("b")
        a.write("section_overrides/x.json", "{}")
        a.set_pref("pieceMedia.p", json.dumps([row("m1"), row("m2")]))
        self.sync(a)
        self.sync(b)
        b.launch()
        os.remove(os.path.join(b.docs, "section_overrides/x.json"))
        b.set_pref("pieceMedia.p", json.dumps([row("m2")]))
        self.sync(b)
        self.assertIsNone(self.lib_read("section_overrides/x.json"))
        self.sync(a)
        ch = a.launch()
        self.assertEqual(ch["delete"], ["section_overrides/x.json"])
        self.assertEqual(ch["media"], {"p": {"m1": None}})
        self.assertIsNone(a.read("section_overrides/x.json"))
        self.assertEqual(json.loads(a.get_prefs()["flutter.pieceMedia.p"]), [row("m2")])

    def test_unapplied_changeset_is_staged_again_with_what_is_new(self):
        a, b = self.device("a"), self.device("b")
        a.write("scanned_pieces/one.musicxml", "1")
        self.sync(a)
        self.sync(b)          # staged, but b's app never launches
        a.write("scanned_pieces/two.musicxml", "2")
        self.sync(a)
        self.sync(b)          # must not read b as having deleted one
        self.assertEqual(self.lib_read("scanned_pieces/one.musicxml"), "1")
        ch = b.launch()
        self.assertEqual(sorted(ch["files"]), ["scanned_pieces/one.musicxml", "scanned_pieces/two.musicxml"])
        r = self.sync(b, dry=True)
        self.assertEqual((r["taken"], r["send"]), ([], 0))

    def test_exercises_never_travel(self):
        a, b = self.device("a"), self.device("b")
        a.write("scanned_pieces/ex_1.musicxml", '<miscellaneous-field name="stringlings-exercise"/>')
        a.set_title("ex_1", "Scale")
        a.write("section_overrides/ex_1.sections.json", "{}")
        a.write("scanned_pieces/tune_2.musicxml", "<t/>")
        self.sync(a)
        self.assertIn("exercise items left out", self.out)
        self.assertIsNone(self.lib_read("scanned_pieces/ex_1.musicxml"))
        self.assertIsNone(self.lib_read("state/titles/ex_1"))
        self.assertIsNone(self.lib_read("section_overrides/ex_1.sections.json"))
        # b has its own exercise; the library's sync never deletes it.
        b.write("scanned_pieces/ex_9.musicxml", '<miscellaneous-field name="stringlings-exercise"/>')
        self.sync(b)
        ch = b.launch()
        self.assertNotIn("scanned_pieces/ex_9.musicxml", ch["delete"])
        self.assertIsNotNone(b.read("scanned_pieces/ex_9.musicxml"))

    def test_wiped_device_stops(self):
        a = self.device("a")
        a.write("scanned_pieces/t.musicxml", "<t/>")
        a.set_title("t", "T")
        self.sync(a)
        os.remove(a.prefs)
        with self.assertRaises(s.SyncError):
            self.sync(a)

    def test_state_json_is_split_once(self):
        state = {"version": 2, "titles": {"t": "Tune"},
                 "pieceMedia": {"t": [row("m1")]},
                 "display": {"fretStyle.t": "x", "numbers.t": "old"},
                 "alignments": {"media:t:m1": "{}"},
                 "pieceLibrary": {"collections": []}}
        json.dump(state, open(os.path.join(self.lib, "state.json"), "w"))
        self.g("add", "-A")
        self.g("commit", "-q", "-m", "old layout")
        a = self.device("a")
        a.set_pref("x", "y")
        self.sync(a)
        self.assertFalse(os.path.exists(os.path.join(self.lib, "state.json")))
        self.assertEqual(self.lib_read("state/titles/t"), "Tune\n")
        self.assertEqual(json.loads(self.lib_read("state/media/t/m1.json")), row("m1"))
        self.assertEqual(self.lib_read("state/display/fretStyle.t"), "x\n")
        self.assertIsNone(self.lib_read("state/display/numbers.t"))
        a.launch()
        self.assertEqual(a.titles(), {"t": "Tune"})
        self.assertEqual(json.loads(a.get_prefs()["flutter.pieceLibrary"]), {"collections": []})

    def test_first_sync_after_the_switch_uses_the_old_base(self):
        """A device synced the old way, with a devLibrary.base: its unchanged
        items take the library's newer versions, its edits win, and items it
        deleted stay deleted."""
        lib_file = lambda rel, text: (os.makedirs(os.path.dirname(os.path.join(self.lib, rel)), exist_ok=True),
                                      open(os.path.join(self.lib, rel), "w").write(text))
        lib_file("scanned_pieces/newer.musicxml", "<library moved on/>")
        lib_file("scanned_pieces/edited.musicxml", "<old/>")
        lib_file("scanned_pieces/deleted.musicxml", "<old/>")
        lib_file("state/titles/edited", "Old title\n")
        self.g("add", "-A")
        self.g("commit", "-q", "-m", "library")
        a = self.device("a")
        a.write("scanned_pieces/newer.musicxml", "<old/>")
        a.write("scanned_pieces/edited.musicxml", "<edited on a/>")
        a.set_title("edited", "New title")
        fp = lambda text: "h" + s.fnv1a(text.encode())
        a.set_pref("devLibrary.base", json.dumps({
            "file:scanned_pieces/newer.musicxml": fp("<old/>"),
            "file:scanned_pieces/edited.musicxml": fp("<old/>"),
            "file:scanned_pieces/deleted.musicxml": fp("<old/>"),
            "title:edited": "j" + s.fnv1a(s.canonical_json("Old title").encode()),
        }))
        r = self.sync(a)
        self.assertEqual(r["conflicts"], [])
        self.assertEqual(self.lib_read("scanned_pieces/edited.musicxml"), "<edited on a/>")
        self.assertEqual(self.lib_read("state/titles/edited"), "New title\n")
        self.assertIsNone(self.lib_read("scanned_pieces/deleted.musicxml"))
        self.assertEqual(self.lib_read("scanned_pieces/newer.musicxml"), "<library moved on/>")
        ch = a.launch()
        self.assertEqual(ch["files"], ["scanned_pieces/newer.musicxml"])
        self.assertNotIn("devLibrary.base", "".join(a.get_prefs()))

    def test_dirty_library_refuses(self):
        open(os.path.join(self.lib, ".gitignore"), "a").write("x\n")
        with self.assertRaises(s.SyncError):
            self.sync(self.device("a"))


if __name__ == "__main__":
    unittest.main()
