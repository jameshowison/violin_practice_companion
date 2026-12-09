#!/usr/bin/env python3
"""The dev-library sync engine (docs/plan.md §9). Normally run by
scripts/sync_dev_library.sh, which stops the app first and relaunches it after.

    python3 scripts/dev_library_sync.py --sim dev-iphone-se
    python3 scripts/dev_library_sync.py --ios "Hazel iPad"
    python3 scripts/dev_library_sync.py --android 987800972719184 --name PaperT
    ... --dry-run          # say what a sync would take and send; change nothing

The library (../violin_dev_library) is a git repo. Each device has a branch,
`device/<name>`, holding exactly what that device held at its last sync, so
its tip is the merge base and the device keeps no sync state of its own.
A sync:

  1. lists the device's synced folders (size and modification time per file),
  2. copies only the files that changed into a per-device mirror on the Mac
     (~/Library/Caches/vpc_dev_library/<name>/; a simulator's own disk is
     read in place), and reads its prefs,
  3. commits what the device holds onto device/<name>, the prefs-held items
     as one file each under state/ (exercises left out),
  4. merges that into main, per path, three-way against the branch's old tip:

        library == device     nothing to do
        device == base        the device hasn't moved; it gets the library's
        library == base       the device moved on: take it (write or delete)
        all differ            conflict: take the device's, say CONFLICT; the
                              library's version is the previous commit

     except that a path the base never had, under state/pieceLibrary.json,
     state/display/ or state/alignments/, takes the library's: a device's
     first-launch seed or a setting chosen before it travelled,
  5. stages what the device lacks (`git diff device main`, nothing else) in
     its Documents/dev_library/ with a changes.json for the app to apply at
     launch (lib/services/dev_library_io.dart),
  6. moves device/<name> to main.

If the app has not applied the last changes.json by the next sync, the
listing shows it still staged; that sync starts from the changeset's `from`
commit, which is what the device still holds, and stages afresh.
"""

import argparse
import json
import os
import plistlib
import re
import shlex
import shutil
import subprocess
import sys
import tempfile
import xml.etree.ElementTree as ET

BUNDLE = "name.howison.violinPracticeCompanion"
FOLDERS = (
    "scanned_pieces", "editable_fixtures", "section_overrides", "media",
    "teacher_recordings", "scan_sources", "abc_sources", "source_originals",
    "instrument_layers",
)
STATE = "state"
STAGING = "dev_library"   # under Documents
CHANGES = "changes.json"  # in the staging folder
INDEX = "scanned_pieces/index.json"
EXERCISE_MARKER = b'name="stringlings-exercise"'
# Per-piece display settings that travel (`display.<name>.<pieceId>`); the
# rest are per device. Mirror of nothing now: Python alone decides.
SYNCED_DISPLAY = {"fretStyle"}
# Paths the merge base never had take the library's version (see above).
LIBRARY_WINS_UNSEEN = ("state/pieceLibrary.json", "state/display/", "state/alignments/")
# A folder with more changed files than this is copied whole.
WHOLE_FOLDER_OVER = 20
FILE_MODE = "100644"


class SyncError(Exception):
    pass


def log(msg=""):
    print(msg, flush=True)


# ── Paths ────────────────────────────────────────────────────────────────────

def synced(rel):
    top = rel.split("/", 1)[0]
    return top in FOLDERS or top == STATE


def file_synced(rel):
    """A file in a synced folder that travels as a file: not the title index
    (titles travel as state/titles/), not a dotfile."""
    if rel.split("/", 1)[0] not in FOLDERS or rel == INDEX:
        return False
    return not any(p.startswith(".") for p in rel.split("/"))


def belongs_to(path, ids):
    """Whether a path (`media/<id>/…`, `state/titles/<id>`,
    `state/alignments/media:<id>:<mediaId>`, …) belongs to one of `ids`: one
    of its parts, split on `:`, `/` and `.`, is the id. Ids are
    `slug_timestamp`, so no other part is ever one."""
    return bool(ids) and any(p in ids for p in re.split(r"[:/.]", path))


def safe_rel(rel):
    parts = rel.split("/")
    return rel and not rel.startswith("/") and ".." not in parts and "" not in parts


def branch_name(device):
    return "device/" + re.sub(r"[^A-Za-z0-9._-]+", "-", device).strip("-")


# ── Listing → plan ───────────────────────────────────────────────────────────

def plan_fetch(now, old, have, expected=None, whole_over=WHOLE_FOLDER_OVER):
    """What to copy off the device.

    now:      {rel: stat} the device's listing (stat: anything comparable)
    old:      {rel: stat} the listing as of the mirror's last update, or None
    have:     set of folders the mirror already holds
    expected: {rel: {"stat": stat, "oid": oid}} files the last push staged,
              with the stat they had in staging; the app moves them into place,
              which keeps the stat, so a listing entry equal to it is that blob

    Returns (whole, get, gone, from_git): folders to copy whole, files to
    copy, files gone from the device, and {rel: oid} to write from git.
    """
    expected = expected or {}
    whole, get, gone, from_git = [], [], [], {}
    for folder in FOLDERS:
        mine = {k: v for k, v in now.items() if k.split("/", 1)[0] == folder}
        was = {} if old is None else {k: v for k, v in old.items() if k.split("/", 1)[0] == folder}
        # No mirror yet, or a mirror folder gone that the listing says held
        # files: copy it whole. A folder the device didn't have last time is
        # just empty, so its new files go one by one (and the ones the last
        # push staged aren't copied at all).
        if old is None or (folder not in have and was):
            if mine:
                whole.append(folder)
            continue
        changed = []
        for k, v in mine.items():
            if was.get(k) == v:
                continue
            e = expected.get(k)
            if e is not None and list(e["stat"]) == list(v):
                from_git[k] = e["oid"]
            else:
                changed.append(k)
        if len(changed) > whole_over:
            whole.append(folder)
            for k in list(from_git):
                if k.split("/", 1)[0] == folder:
                    del from_git[k]
            continue
        get += changed
        gone += [k for k in was if k not in mine]
    return whole, sorted(get), sorted(gone), from_git


# ── Prefs-held items as files ────────────────────────────────────────────────

def dumps(v):
    return json.dumps(v, indent=2, sort_keys=True, ensure_ascii=False) + "\n"


def load_prefs(path):
    """The app's string prefs, without the `flutter.` prefix; None when the
    file isn't there."""
    if path is None or not os.path.exists(path):
        return None
    if path.endswith(".xml"):
        # Android's FlutterSharedPreferences.xml. Every pref read here is a
        # <string>; lists and other types are never looked at.
        root = ET.parse(path).getroot()
        raw = {e.get("name"): e.text or "" for e in root if e.tag == "string"}
    else:
        with open(path, "rb") as f:
            raw = plistlib.load(f)
    return {k[len("flutter."):]: v for k, v in raw.items()
            if k.startswith("flutter.") and isinstance(v, str)}


def read_titles(docs):
    path = os.path.join(docs, INDEX)
    if not os.path.exists(path):
        return {}
    try:
        with open(path) as f:
            rows = json.load(f)["pieces"]
        return {r["id"]: r["title"] for r in rows if r.get("title")}
    except Exception:
        return {}


def state_files(prefs, titles):
    """{path: bytes} for the prefs-held items: one file per item, so git
    merges them per item, as it does a score."""
    out = {}
    for pid, title in titles.items():
        out[f"state/titles/{pid}"] = (title + "\n").encode()
    for k, raw in prefs.items():
        if k.startswith("pieceMedia."):
            pid = k[len("pieceMedia."):]
            try:
                rows = json.loads(raw)
            except Exception:
                continue
            for r in rows if isinstance(rows, list) else []:
                if isinstance(r, dict) and isinstance(r.get("id"), str):
                    out[f"state/media/{pid}/{r['id']}.json"] = dumps(r).encode()
        elif k.startswith("display."):
            rest = k[len("display."):]
            name, dot, pid = rest.partition(".")
            if dot and name in SYNCED_DISPLAY and pid:
                out[f"state/display/{rest}"] = (raw + "\n").encode()
        elif k.startswith("mediaAlignment."):
            # The pref's raw string, never decoded: it goes back verbatim.
            out[f"state/alignments/{k[len('mediaAlignment.'):]}"] = raw.encode()
    if "pieceLibrary" in prefs:
        try:
            out["state/pieceLibrary.json"] = dumps(json.loads(prefs["pieceLibrary"])).encode()
        except Exception:
            pass
    return {p: b for p, b in out.items() if safe_rel(p)}


def strip_nl(s):
    return s[:-1] if s.endswith("\n") else s


def state_change(path, data):
    """What a state/ file means to the app: (kind, key, value), value None to
    remove. kind is title, media (key "pid/mid") or pref (key the pref name)."""
    rest = path[len("state/"):]
    if rest.startswith("titles/"):
        return "title", rest[7:], None if data is None else strip_nl(data.decode())
    if rest.startswith("media/"):
        pid, mid = rest[6:].split("/", 1)
        return "media", f"{pid}/{mid[:-5]}", None if data is None else json.loads(data)
    if rest.startswith("display/"):
        return "pref", "display." + rest[8:], None if data is None else strip_nl(data.decode())
    if rest.startswith("alignments/"):
        return "pref", "mediaAlignment." + rest[11:], None if data is None else data.decode()
    if rest == "pieceLibrary.json":
        return "pref", "pieceLibrary", None if data is None else json.dumps(
            json.loads(data), separators=(",", ":"), ensure_ascii=False)
    raise SyncError(f"unknown state file {path}")


def exercise_ids(docs):
    """Exercises are app content, not library content: each device makes its
    own and they regenerate from their recipes, so the library carries none
    (plan.md §8 Phase 5)."""
    d = os.path.join(docs, "scanned_pieces")
    out = set()
    if os.path.isdir(d):
        for n in os.listdir(d):
            if n.endswith(".musicxml"):
                try:
                    with open(os.path.join(d, n), "rb") as f:
                        if EXERCISE_MARKER in f.read():
                            out.add(n[:-len(".musicxml")])
                except OSError:
                    pass
    return out


# ── Git ──────────────────────────────────────────────────────────────────────

class Git:
    def __init__(self, repo):
        self.repo = repo

    def run(self, *args, input=None, env=None, check=True):
        e = dict(os.environ, **(env or {}))
        r = subprocess.run(["git", "-C", self.repo, *args], input=input,
                           capture_output=True, env=e)
        if check and r.returncode != 0:
            raise SyncError(f"git {' '.join(args[:3])}: {r.stderr.decode().strip()}")
        return r.stdout

    def out(self, *args, **kw):
        return self.run(*args, **kw).decode().strip()

    def rev(self, ref):
        r = self.run("rev-parse", "--verify", "-q", ref + "^{commit}", check=False)
        return r.decode().strip() or None

    def is_ancestor(self, a, b):
        return subprocess.run(["git", "-C", self.repo, "merge-base", "--is-ancestor", a, b],
                              capture_output=True).returncode == 0

    def ls(self, rev, only_synced=True):
        """{path: (mode, oid)} of a commit's files."""
        if rev is None:
            return {}
        out = {}
        for rec in self.run("ls-tree", "-r", "-z", rev).split(b"\0"):
            if not rec:
                continue
            meta, path = rec.split(b"\t", 1)
            mode, _, oid = meta.decode().split()
            path = path.decode()
            if not only_synced or synced(path):
                out[path] = (mode, oid)
        return out

    def hash_paths(self, paths):
        if not paths:
            return []
        out = self.run("hash-object", "-w", "--no-filters", "--stdin-paths",
                       input="".join(p + "\n" for p in paths).encode())
        oids = out.decode().split()
        assert len(oids) == len(paths)
        return oids

    def hash_bytes(self, blobs):
        """{key: bytes} -> {key: oid}, written to the object store."""
        with tempfile.TemporaryDirectory() as tmp:
            keys = list(blobs)
            paths = []
            for i, k in enumerate(keys):
                p = os.path.join(tmp, str(i))
                with open(p, "wb") as f:
                    f.write(blobs[k])
                paths.append(p)
            return dict(zip(keys, self.hash_paths(paths)))

    def blob(self, oid):
        return self.run("cat-file", "blob", oid)

    def write_tree(self, entries):
        with tempfile.TemporaryDirectory() as tmp:
            env = {"GIT_INDEX_FILE": os.path.join(tmp, "index")}
            self.run("read-tree", "--empty", env=env)
            info = "".join(f"{m} {o}\t{p}\n" for p, (m, o) in sorted(entries.items()))
            if info:
                self.run("update-index", "--index-info", input=info.encode(), env=env)
            return self.out("write-tree", env=env)

    def commit(self, tree, parents, message):
        args = ["commit-tree", tree]
        for p in parents:
            args += ["-p", p]
        return self.out(*args, "-m", message)

    def tree_of(self, rev):
        return self.out("rev-parse", rev + "^{tree}")


# ── The three-way merge ──────────────────────────────────────────────────────

def merge3(base, lib, dev):
    """Per path, today's table (module docstring). Each argument is
    {path: (mode, oid)}. Returns (result, taken, conflicts)."""
    result, taken, conflicts = {}, [], []
    for path in sorted(set(base) | set(lib) | set(dev)):
        b, l, d = base.get(path), lib.get(path), dev.get(path)
        if b is None and l is not None and path.startswith(LIBRARY_WINS_UNSEEN):
            b = d
        if l == d or d == b:
            pick = l
        else:
            pick = d
            taken.append(path)
            if l != b:
                conflicts.append(path)
        if pick is not None:
            result[path] = pick
    return result, taken, conflicts


# ── The first sync of a device synced the old way ────────────────────────────

def fnv1a(data):
    h = 0x811c9dc5
    for b in data:
        h = ((h ^ b) * 0x01000193) & 0xffffffff
    return format(h, "x")


def canonical_json(v):
    return json.dumps(v, sort_keys=True, separators=(",", ":"), ensure_ascii=False)


def old_key(path):
    """The key the old sync's base (`devLibrary.base`) used for a path."""
    if not path.startswith("state/"):
        return "file:" + path
    kind, key, _ = state_change(path, None)
    if kind == "title":
        return "title:" + key
    if kind == "media":
        return "media:" + key
    if key.startswith("display."):
        return "display:" + key[len("display."):]
    if key.startswith("mediaAlignment."):
        return "alignment:" + key[len("mediaAlignment."):]
    return "pieceLibrary"


def old_fingerprint(git, path, oid):
    if path.startswith(("media/", "teacher_recordings/", "scan_sources/")):
        return "s" + git.out("cat-file", "-s", oid)
    data = git.blob(oid)
    if not path.startswith("state/"):
        return "h" + fnv1a(data)
    _, key, value = state_change(path, data)
    if key == "pieceLibrary":
        value = json.loads(value)
    return "j" + fnv1a(canonical_json(value).encode())


def synthetic_base(git, old_base, lib, dev):
    """A base tree rebuilt from the old sync's fingerprints, so a device's
    first sync after the switch merges exactly as the old sync would have.
    Per path the base had: the device's blob if it still matches, else the
    library's if that does, else a placeholder that matches neither (both
    changed: a conflict, as it would have been)."""
    placeholder = git.hash_bytes({0: b"(base content unknown: synced before the base was kept in git)\n"})[0]
    keys = {}
    for path in set(lib) | set(dev):
        keys.setdefault(old_key(path), path)
    base = {}
    for key, fp in old_base.items():
        if key.startswith("file:"):
            path = key[5:]
        elif key in keys:
            path = keys[key]
        else:
            continue  # neither side has it: absent either way
        pick = (FILE_MODE, placeholder)
        for side in (dev, lib):
            e = side.get(path)
            if e is not None and old_fingerprint(git, path, e[1]) == fp:
                pick = e
                break
        base[path] = pick
    return base


# ── Devices ──────────────────────────────────────────────────────────────────

class Device:
    """Where a device's files are read from and how a changeset reaches it.

    workdir():    the folder holding (a mirror of) the device's Documents
    refresh():    bring the workdir up to date; returns (pending, prefs path)
    push(stage):  put the staging folder (holding changes.json) in place
    """
    name = None
    mirrored = True

    def __init__(self, cache):
        self.cache = cache

    def workdir(self):
        return os.path.join(self.cache, "Documents")

    # Overridden by devices with a mirror.
    def list_files(self):
        raise NotImplementedError

    def fetch(self, whole, get, dest):
        raise NotImplementedError

    def fetch_extra(self, tmp, pending):
        """Copy the prefs file and, if pending, the staged changes.json into
        tmp. Returns (prefs path or None, changes path or None)."""
        raise NotImplementedError

    def staged_listing(self):
        return {}

    def refresh(self, git, tmp):
        """Copy only what changed into the mirror. Returns (pending, prefs,
        changes path)."""
        docs = self.workdir()
        listing_path = os.path.join(self.cache, "listing.json")
        expected_path = os.path.join(self.cache, "expected.json")
        if os.environ.get("DEV_LIBRARY_FULL_PULL"):
            shutil.rmtree(self.cache, ignore_errors=True)
        os.makedirs(docs, exist_ok=True)
        now, pending = self.list_files()
        old = read_json(listing_path)
        expected = read_json(expected_path) or {}
        have = {f for f in FOLDERS if os.path.isdir(os.path.join(docs, f))}
        whole, get, gone, from_git = plan_fetch(now, old, have, expected)
        for folder in whole:
            shutil.rmtree(os.path.join(docs, folder), ignore_errors=True)
        if whole or get:
            self.fetch(whole, get, docs)
        for rel, oid in from_git.items():
            dst = os.path.join(docs, rel)
            os.makedirs(os.path.dirname(dst), exist_ok=True)
            with open(dst, "wb") as f:
                f.write(git.blob(oid))
        for rel in gone:
            p = os.path.join(docs, rel)
            if os.path.exists(p):
                os.remove(p)
        prune_empty(docs)
        # Only now, with every copy done, is the mirror as the listing says.
        write_json(listing_path, now)
        # The record of the last push is spent once the app has applied it;
        # while its changeset is still staged, the files haven't moved yet.
        if not pending and os.path.exists(expected_path):
            os.remove(expected_path)
        log(f"pull: copied {len(get)} changed file(s), {len(whole)} whole folder(s)"
            f"{f', {len(from_git)} known from the last push' if from_git else ''}"
            f" from {self.name}")
        prefs, changes = self.fetch_extra(tmp, pending)
        return pending, prefs, changes

    def remember_push(self, staged_oids):
        """After a push: the stat each staged file has in staging, which the
        app keeps when it moves it into place, so the next pull knows it
        without copying it back."""
        listing = self.staged_listing()
        expected = {rel: {"stat": listing[rel], "oid": oid}
                    for rel, oid in staged_oids.items() if rel in listing}
        write_json(os.path.join(self.cache, "expected.json"), expected)


def read_json(path):
    if not os.path.exists(path):
        return None
    with open(path) as f:
        return json.load(f)


def write_json(path, value):
    os.makedirs(os.path.dirname(path), exist_ok=True)
    with open(path + ".tmp", "w") as f:
        json.dump(value, f)
    os.replace(path + ".tmp", path)


def prune_empty(root):
    for folder in FOLDERS:
        top = os.path.join(root, folder)
        for dirpath, dirs, files in os.walk(top, topdown=False):
            if dirpath != top and not os.listdir(dirpath):
                os.rmdir(dirpath)


class SimDevice(Device):
    """A simulator: its container is on this disk, read in place."""
    mirrored = False

    def __init__(self, cache, name):
        super().__init__(cache)
        self.name = name
        data = subprocess.run(["xcrun", "simctl", "get_app_container", name, BUNDLE, "data"],
                              capture_output=True, text=True)
        if data.returncode != 0:
            raise SyncError(f"the app isn't installed on {name}: {data.stderr.strip()}")
        self.data = data.stdout.strip()

    def workdir(self):
        return os.path.join(self.data, "Documents")

    def refresh(self, git, tmp):
        os.makedirs(self.cache, exist_ok=True)
        prefs = os.path.join(self.data, "Library/Preferences", BUNDLE + ".plist")
        changes = os.path.join(self.workdir(), STAGING, CHANGES)
        pending = os.path.exists(changes)
        return pending, prefs if os.path.exists(prefs) else None, changes if pending else None

    def push(self, stage):
        dst = os.path.join(self.workdir(), STAGING)
        shutil.rmtree(dst, ignore_errors=True)
        shutil.copytree(stage, dst)

    def remember_push(self, staged_oids):
        pass  # nothing to save: the next pull reads the disk


class IosDevice(Device):
    """A physical iPhone or iPad, over devicectl (cable or Wi-Fi)."""

    def __init__(self, cache, name):
        super().__init__(cache)
        self.name = name

    def _devicectl(self, *args, timeout=60):
        # --timeout on every call: a wedged CoreDevice tunnel otherwise hangs
        # forever (see device_install.sh).
        return subprocess.run(["xcrun", "devicectl", "device", *args, "--timeout", str(timeout),
                               "--device", self.name], capture_output=True, text=True)

    def _list(self, sub):
        with tempfile.TemporaryDirectory() as tmp:
            out = os.path.join(tmp, "listing.json")
            r = self._devicectl("info", "files", "--domain-type", "appDataContainer",
                                "--domain-identifier", BUNDLE, "--subdirectory", sub,
                                "--recurse", "--json-output", out)
            if r.returncode != 0:
                raise SyncError(f"listing {self.name}'s {sub} failed; stopping before anything is merged:\n"
                                + grep_errors(r.stdout + r.stderr))
            with open(out) as f:
                files = json.load(f)["result"]["files"]
        return {f["relativePath"]: [f["metadata"]["size"], f["metadata"]["lastModDate"]]
                for f in files if not f["resources"]["isDirectory"]}

    def list_files(self):
        # The listing is the only proof of what the device holds: if it
        # fails, the sync stops (above).
        everything = self._list("Documents")
        now = {k: v for k, v in everything.items() if k.split("/", 1)[0] in FOLDERS}
        return now, f"{STAGING}/{CHANGES}" in everything

    def _copy_from(self, src, dst):
        """A copy can fail because the item doesn't exist (CoreDevice error
        7000, or NSCocoaErrorDomain error 260 on newer iOS): fine, a fresh
        install has no media/. ANY other failure must stop the sync: a folder
        that silently failed to copy looks exactly like one the user emptied."""
        r = self._devicectl("copy", "from", "--quiet", "--domain-type", "appDataContainer",
                            "--domain-identifier", BUNDLE, "--source", src, "--destination", dst)
        if r.returncode != 0:
            out = r.stdout + r.stderr
            if re.search(r"error 7000|NSCocoaErrorDomain error 260", out):
                return False
            raise SyncError(f"copy of {src} from {self.name} failed; stopping before anything is merged:\n"
                            + grep_errors(out) + "\n(is the device unlocked and awake?)")
        return True

    def fetch(self, whole, get, dest):
        for folder in whole:
            self._copy_from(f"Documents/{folder}", os.path.join(dest, folder))
        for rel in get:
            os.makedirs(os.path.dirname(os.path.join(dest, rel)), exist_ok=True)
            self._copy_from(f"Documents/{rel}", os.path.join(dest, rel))

    def fetch_extra(self, tmp, pending):
        prefs = os.path.join(tmp, "prefs.plist")
        has = self._copy_from(f"Library/Preferences/{BUNDLE}.plist", prefs)
        changes = None
        if pending:
            changes = os.path.join(tmp, CHANGES)
            if not self._copy_from(f"Documents/{STAGING}/{CHANGES}", changes):
                changes = None
        return prefs if has else None, changes

    def push(self, stage):
        # NEVER --remove-existing-content: on iOS 27 (2026-11-03, Jamz) it
        # emptied the whole app container, not just the destination. The copy
        # merges over any old staging; the app reads only what changes.json
        # lists, then deletes the folder.
        r = self._devicectl("copy", "to", "--quiet", "--domain-type", "appDataContainer",
                            "--domain-identifier", BUNDLE, "--source", stage,
                            "--destination", f"Documents/{STAGING}", timeout=300)
        if r.returncode != 0:
            raise SyncError(f"push to {self.name} failed:\n" + grep_errors(r.stdout + r.stderr))

    def staged_listing(self):
        try:
            return self._list(f"Documents/{STAGING}")
        except SyncError:
            return {}


class AndroidDevice(Device):
    """An emulator or Android device, by adb serial; a debuggable build, so
    run-as reaches the app's files."""

    PREFS = "shared_prefs/FlutterSharedPreferences.xml"

    def __init__(self, cache, serial, name, adb, pkg):
        super().__init__(cache)
        self.serial, self.name, self.adb, self.pkg = serial, name, adb, pkg

    def _shell(self, script, binary=False):
        """Run a script as the app's user, in its data folder."""
        cmd = f"run-as {self.pkg} sh -c {shlex.quote(script)}"
        r = subprocess.run([self.adb, "-s", self.serial, "exec-out" if binary else "shell", cmd],
                           capture_output=True)
        return r

    def list_files(self):
        folders = " ".join(FOLDERS)
        script = (f"(cd app_flutter 2>/dev/null && find {folders} -type f "
                  f"-exec stat -c '%s|%y|%n' {{}} + 2>/dev/null); "
                  f"[ -f app_flutter/{STAGING}/{CHANGES} ] && echo HAS; "
                  f"echo END")
        r = self._shell(script)
        lines = r.stdout.decode(errors="replace").replace("\r", "").splitlines()
        if not lines or lines[-1] != "END":
            raise SyncError(f"listing {self.name}'s files failed; stopping before anything is merged:\n"
                            + r.stderr.decode(errors="replace").strip())
        now, pending = {}, False
        for line in lines[:-1]:
            if line == "HAS":
                pending = True
                continue
            size, mtime, rel = line.split("|", 2)
            now[rel] = [int(size), mtime]
        return now, pending

    def _tar_off(self, paths, dest):
        """One tar of these paths (relative to the app's data folder), off the
        device binary-clean; each must arrive, or the sync stops."""
        quoted = " ".join(shlex.quote(p) for p in paths)
        r = self._shell(f"tar cf - {quoted}", binary=True)
        with tempfile.TemporaryDirectory() as tmp:
            t = os.path.join(tmp, "pull.tar")
            with open(t, "wb") as f:
                f.write(r.stdout)
            if subprocess.run(["tar", "xf", t, "-C", dest], capture_output=True).returncode != 0:
                raise SyncError(f"pull from {self.name}: the tar off the device is unreadable; "
                                "stopping before anything is merged")
        for p in paths:
            if not os.path.exists(os.path.join(dest, p)):
                raise SyncError(f"pull from {self.name}: {p} is on the device but didn't copy; "
                                "stopping before anything is merged")

    def fetch(self, whole, get, dest):
        # Into a scratch folder laid out like the data folder, then moved.
        with tempfile.TemporaryDirectory() as tmp:
            self._tar_off([f"app_flutter/{p}" for p in [*whole, *get]], tmp)
            for p in [*whole, *get]:
                dst = os.path.join(dest, p)
                os.makedirs(os.path.dirname(dst), exist_ok=True)
                if os.path.isdir(dst):
                    shutil.rmtree(dst)
                shutil.move(os.path.join(tmp, "app_flutter", p), dst)

    def fetch_extra(self, tmp, pending):
        want = [self.PREFS] + ([f"app_flutter/{STAGING}/{CHANGES}"] if pending else [])
        r = self._shell("ls -d " + " ".join(want) + " 2>/dev/null; true")
        present = [p for p in r.stdout.decode().replace("\r", "").split() if p in want]
        if present:
            self._tar_off(present, tmp)
        prefs = os.path.join(tmp, self.PREFS)
        changes = os.path.join(tmp, "app_flutter", STAGING, CHANGES)
        return (prefs if os.path.exists(prefs) else None,
                changes if os.path.exists(changes) else None)

    def push(self, stage):
        remote = "/data/local/tmp/vpc_dev_library.tar"
        with tempfile.TemporaryDirectory() as tmp:
            tarball = os.path.join(tmp, "stage.tar")
            subprocess.run(["tar", "cf", tarball, "-C", stage, "."], check=True,
                           env=dict(os.environ, COPYFILE_DISABLE="1"))
            if subprocess.run([self.adb, "-s", self.serial, "push", tarball, remote],
                              capture_output=True).returncode != 0:
                raise SyncError(f"push to {self.name} failed while copying the tar")
        subprocess.run([self.adb, "-s", self.serial, "shell", "chmod", "644", remote], capture_output=True)
        r = self._shell(f"rm -rf app_flutter/{STAGING} && mkdir -p app_flutter/{STAGING} && "
                        f"tar xf {remote} -C app_flutter/{STAGING} && echo OK")
        subprocess.run([self.adb, "-s", self.serial, "shell", "rm", "-f", remote], capture_output=True)
        if b"OK" not in r.stdout:
            raise SyncError(f"push to {self.name} failed while unpacking: {r.stderr.decode().strip()}")
        want = sum(len(fs) for _, _, fs in os.walk(stage))
        got = self._shell(f"find app_flutter/{STAGING} -type f | wc -l").stdout.decode().strip()
        if str(want) != got:
            self._shell(f"rm -f app_flutter/{STAGING}/{CHANGES}")
            raise SyncError(f"push to {self.name}: staged {got} files, expected {want}")

    def staged_listing(self):
        r = self._shell(f"cd app_flutter/{STAGING} && find . -type f -exec stat -c '%s|%y|%n' {{}} +")
        out = {}
        for line in r.stdout.decode(errors="replace").replace("\r", "").splitlines():
            if line.count("|") >= 2:
                size, mtime, rel = line.split("|", 2)
                out[rel[2:] if rel.startswith("./") else rel] = [int(size), mtime]
        return out


def grep_errors(text):
    lines = [l for l in text.splitlines() if re.search(r"error", l, re.I)]
    return "\n".join(lines[:3]) or text.strip()[-500:]


# ── The device's snapshot ────────────────────────────────────────────────────

def device_entries(git, docs, prefs, cache):
    """{path: (mode, oid)} of what the device holds, exercises left out.
    Files are hashed only when their size or time moved since the last sync
    (hashes.json in the cache), so a 300 MB media folder costs a stat per
    file, not a read."""
    hashes_path = os.path.join(cache, "hashes.json")
    old = read_json(hashes_path) or {}
    hashes, stale = {}, []
    for folder in FOLDERS:
        for dirpath, _, names in os.walk(os.path.join(docs, folder)):
            for n in names:
                path = os.path.join(dirpath, n)
                rel = os.path.relpath(path, docs)
                if not file_synced(rel):
                    continue
                st = os.stat(path)
                key = [st.st_size, st.st_mtime_ns]
                e = old.get(rel)
                if e and e[:2] == key:
                    hashes[rel] = e
                else:
                    stale.append((rel, key))
    for (rel, key), oid in zip(stale, git.hash_paths([os.path.join(docs, r) for r, _ in stale])):
        hashes[rel] = [*key, oid]
    write_json(hashes_path, hashes)
    entries = {rel: (FILE_MODE, e[2]) for rel, e in hashes.items()}
    blobs = state_files(prefs, read_titles(docs))
    for path, oid in git.hash_bytes(blobs).items():
        entries[path] = (FILE_MODE, oid)
    exercises = exercise_ids(docs)
    kept = {p: e for p, e in entries.items() if not belongs_to(p, exercises)}
    return kept, len(entries) - len(kept)


# ── The library ──────────────────────────────────────────────────────────────

def check_library(git):
    head = git.run("symbolic-ref", "-q", "HEAD", check=False).decode().strip()
    if head != "refs/heads/main":
        raise SyncError(f"{git.repo} is not on main ({head or 'detached'}); check out main first")
    dirty = git.out("status", "--porcelain", "--untracked-files=no")
    if dirty:
        raise SyncError(f"{git.repo} has uncommitted changes; commit or stash them first:\n{dirty}")


def migrate_state_json(git, dry):
    """One time: state.json (the old sync's) becomes one file per item."""
    lib = git.repo
    path = os.path.join(lib, "state.json")
    if not os.path.exists(path) or os.path.isdir(os.path.join(lib, STATE)):
        return
    with open(path) as f:
        st = json.load(f)
    prefs = {}
    for pid, rows in (st.get("pieceMedia") or {}).items():
        prefs[f"pieceMedia.{pid}"] = json.dumps(rows)
    for k, v in (st.get("display") or {}).items():
        if isinstance(v, str):
            prefs[f"display.{k}"] = v
    for k, v in (st.get("alignments") or {}).items():
        if isinstance(v, str):
            prefs[f"mediaAlignment.{k}"] = v
    if st.get("pieceLibrary") is not None:
        prefs["pieceLibrary"] = json.dumps(st["pieceLibrary"])
    files = state_files(prefs, {k: v for k, v in (st.get("titles") or {}).items() if v})
    if dry:
        raise SyncError("the library still has the old state.json; a real sync splits it into state/ "
                        "first (one commit), and a dry run can't compare before that")
    log(f"library: splitting state.json into {len(files)} files under state/")
    for p, data in files.items():
        os.makedirs(os.path.dirname(os.path.join(lib, p)), exist_ok=True)
        with open(os.path.join(lib, p), "wb") as f:
            f.write(data)
    git.run("rm", "-q", "state.json")
    git.run("add", "-A", STATE)
    git.run("commit", "-q", "-m", "Split state.json into one file per item (state/)")


def stage_changes(git, dev_tree, result, stage, frm, to):
    """Write what the device lacks into `stage`: the files, and changes.json
    for the app. Returns ({rel: oid} of staged files, item count)."""
    files, delete = [], []
    titles, media, prefs = {}, {}, {}
    oids = {}
    for path in sorted(set(dev_tree) | set(result)):
        d, r = dev_tree.get(path), result.get(path)
        if d == r:
            continue
        if path.startswith("state/"):
            kind, key, value = state_change(path, None if r is None else git.blob(r[1]))
            if kind == "title":
                titles[key] = value
            elif kind == "media":
                pid, mid = key.split("/", 1)
                media.setdefault(pid, {})[mid] = value
            else:
                prefs[key] = value
        elif r is None:
            delete.append(path)
        else:
            files.append(path)
            oids[path] = r[1]
            dst = os.path.join(stage, path)
            os.makedirs(os.path.dirname(dst), exist_ok=True)
            with open(dst, "wb") as f:
                f.write(git.blob(r[1]))
    changes = {"version": 3, "from": frm, "to": to, "files": files, "delete": delete,
               "titles": titles, "media": media, "prefs": prefs}
    os.makedirs(stage, exist_ok=True)
    with open(os.path.join(stage, CHANGES), "w") as f:
        json.dump(changes, f, indent=1, ensure_ascii=False)
    n = len(files) + len(delete) + len(titles) + sum(len(v) for v in media.values()) + len(prefs)
    return oids, n


# ── A sync ───────────────────────────────────────────────────────────────────

def sync(device, lib, dry=False, reset=False):
    git = Git(lib)
    check_library(git)
    migrate_state_json(git, dry)
    branch = "refs/heads/" + branch_name(device.name)
    prev = git.rev(branch)
    if reset and prev:
        log(f"reset: forgetting what {device.name} held ({branch_name(device.name)}); it syncs as a new device")
        if not dry:
            git.run("update-ref", "-d", branch)
            shutil.rmtree(device.cache, ignore_errors=True)
        prev = None

    with tempfile.TemporaryDirectory() as tmp:
        pending, prefs_path, changes_path = device.refresh(git, tmp)
        prefs = load_prefs(prefs_path)
        if prev and prefs is None:
            # Synced before, but no prefs: the app's data was wiped or the
            # app reinstalled (2026-11-03, devicectl emptied a container).
            # Its titles and media rows are gone, so a sync would read every
            # piece as deleted on the device.
            raise SyncError(
                f"{device.name} has been synced before but has no prefs: its app data looks wiped.\n"
                "Nothing synced. To sync it as a new device (it gets the whole library, and\n"
                f"anything still on it merges in): DEV_LIBRARY_RESET_DEVICE=1 bash scripts/sync_dev_library.sh \"{device.name}\"")
        prefs = prefs or {}

        base_commit = prev
        if pending:
            frm = None
            if changes_path:
                try:
                    frm = read_json(changes_path).get("from")
                except Exception:
                    frm = None
            if frm and git.rev(frm):
                log("pending: the app hasn't applied the last sync yet; staging it again with anything new")
                base_commit = git.rev(frm)

        dev, skipped = device_entries(git, device.workdir(), prefs, device.cache)
        main = git.rev("refs/heads/main")
        lib_all = git.ls(main, only_synced=False) if main else {}
        lib_tree = {p: e for p, e in lib_all.items() if synced(p)}

        old_base = None
        if base_commit is None and prefs.get("devLibrary.base"):
            try:
                old_base = json.loads(prefs["devLibrary.base"])
            except Exception:
                old_base = None
        if base_commit:
            base = git.ls(base_commit)
        elif old_base:
            log(f"first sync of {device.name} in git: its base comes from the old sync's record")
            base = synthetic_base(git, old_base, lib_tree, dev)
        else:
            log(f"first sync of {device.name}: a conflict takes the device's version")
            base = {}

        result, taken, conflicts = merge3(base, lib_tree, dev)
        for path in taken:
            print(f"  {'take' if path in dev else 'drop'}  {path}"
                  f"{'   CONFLICT: took the device version' if path in conflicts else ''}")

        dev_tree_id = git.write_tree(dev)
        if base_commit and dev_tree_id == git.tree_of(base_commit):
            dev_commit = base_commit
        else:
            parents = [base_commit] if base_commit else []
            dev_commit = git.commit(dev_tree_id, parents, f"{device.name} as of this sync")

        new_main = main
        if result != lib_tree:
            merged = {p: e for p, e in lib_all.items() if not synced(p)}
            merged.update(result)
            tree = git.write_tree(merged)
            parents = [main] if main else []
            if not (main and git.is_ancestor(dev_commit, main)):
                parents.append(dev_commit)
            new_main = git.commit(tree, parents,
                                  f"sync from {device.name}: {len(taken)} taken, {len(conflicts)} conflicts")

        send = sum(1 for p in set(dev) | set(result) if dev.get(p) != result.get(p))
        print(f"pull: {len(taken)} taken from the device, {len(conflicts)} conflicts"
              f"{f', {skipped} exercise items left out' if skipped else ''}"
              f"{' (dry run, nothing written)' if dry else ''}")
        if dry:
            print(f"push: {send} item(s) to send" + (" (and the pending changeset)" if pending else ""))
            return {"taken": taken, "conflicts": conflicts, "send": send, "pending": pending}

        if new_main != main:
            # The new commit's first parent is main, so this only moves main
            # forward, and git refuses if it would overwrite local work.
            git.run("merge", "--ff-only", "-q", new_main)
            log(f"commit: {git.out('log', '--oneline', '-1')}")

        if send or pending:
            stage_root = os.path.join(tmp, "stage")
            stage = os.path.join(stage_root, STAGING)
            oids, n = stage_changes(git, dev, result, stage, dev_commit, new_main)
            device.push(stage)
            device.remember_push(oids)
            log(f"push: staged {n} item(s) on {device.name}"
                f"{f' ({len(oids)} files)' if oids else ''}")
        else:
            log(f"push: nothing to send, {device.name} already matches the library")
        git.run("update-ref", branch, new_main)
        return {"taken": taken, "conflicts": conflicts, "send": send, "pending": pending}


def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    g = ap.add_mutually_exclusive_group(required=True)
    g.add_argument("--sim")
    g.add_argument("--ios")
    g.add_argument("--android", metavar="SERIAL")
    ap.add_argument("--name", help="the device's name for its branch (Android)")
    ap.add_argument("--lib", default=os.path.join(os.path.dirname(__file__), "..", "..", "violin_dev_library"))
    ap.add_argument("--adb", default=os.path.expanduser("~/Library/Android/sdk/platform-tools/adb"))
    ap.add_argument("--pkg", default=os.environ.get("ANDROID_PKG", "app.stringlings"))
    ap.add_argument("--dry-run", action="store_true")
    args = ap.parse_args()
    lib = os.path.abspath(args.lib)
    if not os.path.isdir(os.path.join(lib, ".git")):
        sys.exit(f"{lib} is not a git repo")
    name = args.sim or args.ios or args.name or args.android
    cache_root = os.environ.get("DEV_LIBRARY_CACHE") or os.path.join(
        os.environ.get("XDG_CACHE_HOME") or os.path.expanduser("~/Library/Caches"), "vpc_dev_library")
    cache = os.path.join(cache_root, name)
    try:
        if args.sim:
            device = SimDevice(cache, args.sim)
        elif args.ios:
            device = IosDevice(cache, args.ios)
        else:
            device = AndroidDevice(cache, args.android, name, args.adb, args.pkg)
        sync(device, lib, dry=args.dry_run, reset=bool(os.environ.get("DEV_LIBRARY_RESET_DEVICE")))
    except SyncError as e:
        sys.exit(str(e))


if __name__ == "__main__":
    main()
