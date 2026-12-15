# Hosting and delivering the OMR and OCR models

Status: investigation, 2026-12-15. Nothing has been uploaded, released or
published. The decisions for the user are at the end.

## Recommendation

1. **Restore buildability now with our own GitHub release of the exact pinned
   files**, on `jameshowison/homr_flutter`. Make it one release per model set
   (proposed tag `models-homr-308-367`), with **immutable releases** switched on
   before it is published. Its assets are the five bare `.onnx` files (three
   homr, two PaddleOCR) byte for byte, plus `SHA256SUMS` and the licence and
   attribution texts. The developer's local copies match every pin (checked
   below), so they are the upload.
2. **Mirror the same set to Zenodo** as the archival copy: a DOI, files that
   can't change, CERN-backed retention. Zenodo comes second in the fetch order.
   Upstream (`liebharc/homr`'s `onnx_checkpoints`, RapidOCR on ModelScope) comes
   third, as a fallback that still works for whatever upstream keeps.
3. **Teach `tool/fetch_models.py` (homr_flutter) to try mirrors in order**:
   ours, then Zenodo, then upstream. Keep the SHA-256 pins as they are, and fail
   with one clear message that lists every URL tried. The patch is
   [`homr_flutter-fetch_models-mirrors.patch`](homr_flutter-fetch_models-mirrors.patch)
   (tested; see below). It needs a homr_flutter tag and a `ref:` bump. Until
   then, an app-only stopgap works with v0.7.1 as it is (below).
4. **Track upstream with `scripts/check_homr_models.py`** (added on this branch).
   It reports whether every pinned file is still served, and which newer models
   homr has published and loads itself. Switch to one deliberately, after the
   headless evals.
5. **Delivery to users: keep bundling for now on all three stores.** The iOS
   download is 211 MB against the 200 MB cellular prompt, and the models are
   70% of it. Nothing short of taking the models out of the initial download
   saves the 11 MB needed without touching recognition (numbers below). The
   worthwhile later step is the existing plan, `docs/omr-model-download-plan.md`:
   an own HTTPS download on first scan from the mirror in (1), the same code on
   iOS 16+ and Android. The F-Droid build keeps bundling. Apple-hosted
   Background Assets and Play Asset Delivery are not worth it: each needs its
   own native integration, Background Assets needs iOS 26 (we target 16), and
   PAD can't go into the F-Droid build.

## The problem, measured (2026-12-15)

- homr's `onnx_checkpoints` release (GitHub API, unauthenticated) no longer
  lists `encoder_/decoder_pytorch_model_367-575b4737…_fp16.zip`. A HEAD on the
  encoder URL returns **404**. `segnet_308-…_fp16.zip` still returns **200**.
  The transformer fp16 zips now listed are 286, 331, 396, 509 and 617. Also
  listed: segnet 155 and 308, and three new small models (`numbers_v1`,
  `staff_pieces_h1`, `staff_relations_pdmx2`). The release's `immutable` flag
  is `false`, so upstream may delete assets at any time. **Confirmed.**
- homr's `main` branch now loads `segnet_308-3296ccd…` and
  `pytorch_model_617-b37c78a…` (`homr/segmentation/config.py`,
  `homr/transformer/configs.py`). **Confirmed.**
- The main checkout's `assets/engine/omr_models/` and `ocr_models/`, and
  `../homr_flutter/assets/omr_models/`, hold files whose SHA-256 matches every
  pin in homr_flutter v0.7.1's `tool/fetch_models.py`. **Confirmed** (`shasum -a 256`).
- ModelScope (`RapidAI/RapidOCR` at `v3.10.0`) still serves both OCR files
  (HTTP 200, and both downloaded and verified in the test below). **Confirmed.**
- So every fresh checkout, every worktree without the sibling copy, CI, and
  F-Droid's build server now fail at `scripts/fetch_omr_models.sh`.

### Licences (changed upstream)

- **homr's weights are now CC BY-SA 4.0** (`LICENSE_WEIGHTS.md`, added in
  commit `845a5ad5`, 2026-11-26). It covers "the weight files that `homr --init`
  downloads, in every format we publish (PyTorch, ONNX, fp16)". It also says:
  "Weights released before this license change were published under the
  AGPL-3.0. They are now also available under CC BY-SA 4.0." Converting formats
  is allowed, and shipping the unchanged weights doesn't make the app adapted
  material. **Confirmed.**
- So redistributing the 308/367 weights from our mirror can rely on
  **CC BY-SA 4.0**. That means credit, a licence link, a statement that they are
  unchanged, and no DRM (CC BY-SA forbids technical measures). It needs no AGPL
  source offer for the weights. Under the older AGPL grant, whether weights are
  "object code" needing Corresponding Source (the training code and data) is
  unsettled, and CC BY-SA sidesteps it. **Inference, not legal advice.**
  homr's own FAQ warns that the training data's licences may limit what the
  weight licence can grant.
- homr_flutter's own code stays AGPL-3.0, with its source on GitHub as now.
- PaddleOCR models: Apache-2.0 (RapidOCR's ONNX conversions; `docs/title_ocr.md`).
  The mirror carries the licence text and a NOTICE.
- The app's credits (`assets/engine/licenses/homr.txt`, `thanks_screen.dart`)
  say the models are AGPL. That is still true for these pre-change weights, but
  it is now incomplete. Adding homr's requested CC BY-SA attribution line is
  optional.

## 1. Hosting options

Sizes: the three homr files are 149.2 MB (largest 94.1 MB), the two OCR files
12.7 MB, so one full fetch is about 162 MB.

| Option | Stability / who can delete | Limits and cost | Integrity | Verdict |
|---|---|---|---|---|
| **GitHub release on homr_flutter** | We control it. With immutable releases, assets can't be modified or deleted, and the tag can't move; the whole release can still be deleted, but its tag can never be reused | Free. Under 2 GiB per file, 1000 assets per release. "There is no limit on the total size of a release, nor bandwidth usage" | The API's asset `digest` is `sha256:…` (seen on homr's assets). An immutable release gets a signed attestation | **Primary** |
| **Zenodo** | Files are frozen after a 30-day grace period. Withdrawal is "exceptional", leaves a tombstone, and keeps the DOI. Retention is "for the lifetime of the repository" (CERN, 20+ years planned) | Free. 50 GB and 100 files per record. A new version is a new record with its own DOI, plus a concept DOI for all versions | MD5 stored and checked regularly. Our SHA-256 check sits on top. Direct URL `https://zenodo.org/records/<id>/files/<name>/content` (works, checked) | **Second mirror, and the citable archive** |
| Hugging Face Hub (model repo) | We control it. Revisions are addressable by commit (`/resolve/<sha>/<file>`, which plain `urllib` follows, checked), but the owner can delete or squash history | Free public storage is "best-effort". Fine for a few GB; HF asks that it be "useful to the community" | LFS/Xet SHA-256 per file | Good optional third mirror, not needed |
| Dedicated models repo with Git LFS | We control it | **10 GiB/month LFS bandwidth** on the free plan. When it runs out, "Git LFS support is disabled on your account until the next month", for the whole account. That is about 60 full fetches. Every F-Droid build, CI run and clone counts | LFS SHA-256 pointer | **No**: the quota is a build outage waiting to happen |
| Plain git repo, no LFS | We control it | Every file is under GitHub's 100 MiB block (largest 94.1 MB), but each one triggers the 50 MiB warning, and each model set adds about 160 MB of history against the "ideally less than 1 GB" advice | git SHA | No |
| GitHub Packages (ghcr.io, OCI via ORAS) | We control it | Public packages "can be pulled without authentication". But fetching a blob means a token request plus a manifest lookup, which is non-standard for a Python stdlib script and for F-Droid reviewers | OCI digest (sha256) | No: complexity for nothing |
| stringlings.app (GitHub Pages) | We control it | 1 GB per site; **soft 100 GB/month bandwidth** (about 600 full fetches); GitHub suggests releases for big files; the files would have to be in the site build | none | No (and not for a runtime download either) |
| Internet Archive | IA can remove items on claims; uploader-controlled | No firm limit | MD5/SHA-1 metadata, no guarantee we found | No; slow and the least predictable |
| Software Heritage | Archives source repos, not a download host. We could not confirm that it captures LFS objects or release assets (its docs were behind bot protection) | | SWHID | No (it keeps homr_flutter's *source* safe anyway) |
| Upstream (homr release, ModelScope) | **Not ours**: homr has just deleted a pinned file. ModelScope is a third-party host in China. No Hugging Face mirror of these two exact OCR files was found (`SWHL/RapidOCR` has no v5; `monkt/paddleocr-onnx` has a v5 det under another name, unverified) | | | **Last** in the fetch order |

**Why GitHub on homr_flutter, not on the app repo:** the pins live in
homr_flutter, it is already public, AGPL and the source offer for the code,
and the release documents itself next to the tag that pins it. The app repo
works too, but then the package's script would point at its consumer.

**Contents of each model-set release** (proposal):
`segnet_308-…_fp16.onnx`, `encoder_…367…_fp16.onnx`, `decoder_…367…_fp16.onnx`,
`ch_PP-OCRv5_det_mobile.onnx`, `latin_PP-OCRv5_rec_mobile.onnx`, `SHA256SUMS`,
`LICENSE_WEIGHTS.md` (homr's, verbatim), the Apache-2.0 text, and a release note
with homr's attribution line ("homr model weights by the homr contributors,
https://github.com/liebharc/homr, licensed under CC BY-SA 4.0"). The note
should also say the files are unchanged, give their upstream names and the
upstream asset digests, and give the date mirrored. Bare `.onnx`, not homr's
zips: the zips can't be rebuilt bit-exactly (we don't have the originals), and
the pin is on the `.onnx` anyway.

## 2. Changing `fetch_models.py` (homr_flutter) and `fetch_omr_models.sh`

**Proposed patch:** [`docs/homr_flutter-fetch_models-mirrors.patch`](homr_flutter-fetch_models-mirrors.patch),
against `packages/homr_flutter/tool/fetch_models.py` at v0.7.1 (`patch -p1`
applies cleanly). What it changes:

- `MIRRORS` / `OCR_MIRRORS`: ordered `(base URL, layout)` lists. Each layout is
  `onnx` (bare file), `zip` (homr's `<stem>.zip`) or `onnx-sub` (ModelScope's
  `det/` and `rec/`). Ours comes first (`OWN_RELEASE`, tag to be decided), then
  upstream. A Zenodo line goes between them once the record exists.
- `HOMR_MODELS_MIRROR=<url>` puts one more mirror in front, e.g. a private copy
  or `file:///path/to/models/` for offline builds.
- Each file is tried at each mirror until one serves bytes with the pinned
  SHA-256. A wrong checksum is never kept; the next mirror is tried.
- The download goes to `<name>.part` and is renamed only after verification, so
  a half file never looks ready. `--from` is verified the same way.
- On failure, it prints every URL tried with its error (404, checksum) and how
  to recover (`--from DIR` or `HOMR_MODELS_MIRROR`), then exits 1.
- `--print-urls`: each file's URLs and SHA-256, for an F-Droid recipe or a
  reviewer.
- The SHA-256 tables are unchanged. `OmrModels.releaseBaseUrl` in Dart should
  get the same "ours first" doc change.

**Tested (scratch copy, 2026-12-15):** `--ocr`, with ours 404 → ModelScope:
both fetched and verified. `HOMR_MODELS_MIRROR=file://<main checkout>/assets/engine/omr_models/`:
all three verified. With no mirror: segnet fetched from homr's zip; the
encoder failed at both mirrors with the two 404s listed; exit 1; no partial
file left.

**App side, after the bump:** `scripts/fetch_omr_models.sh` needs no change
apart from its comment ("downloaded from homr's GitHub release" → "from our
model release, then upstream"). Also update the README "OMR" section, which
still shows `ref: v0.6.0` and "AGPL via liebharc/homr".

**Stopgap that works with v0.7.1 unchanged** (if the app needs buildability
before a homr_flutter tag). In `fetch_omr_models.sh`, when no sibling copy
exists, download from our release into a temp dir and hand it to the existing
`--from`. `--from` already verifies every checksum:

```bash
OWN=https://github.com/jameshowison/homr_flutter/releases/download/models-homr-308-367
if [[ ${#FROM[@]} -eq 0 ]]; then
  TMP=$(mktemp -d); trap 'rm -rf "$TMP"' EXIT
  for f in segnet_308-3296ccd40960f90ca6ab9c035cca945675d30a0f_fp16.onnx \
           encoder_pytorch_model_367-575b4737bca815d3a7b37169269fc548d7e945b9_fp16.onnx \
           decoder_pytorch_model_367-575b4737bca815d3a7b37169269fc548d7e945b9_fp16.onnx; do
    curl -fsSL --retry 3 -o "$TMP/$f" "$OWN/$f"
  done
  FROM=(--from "$TMP")
fi
```

This duplicates the filenames, which is why the package patch is the real fix.

## 3. Tracking upstream

`python3 scripts/check_homr_models.py` (stdlib, read-only, one GitHub API call
plus HEADs) prints, for each pinned file, whether homr's release and our mirror
still serve it. It also prints homr `main`'s current segnet and transformer,
and any newer fp16 transformer or segnet in `onnx_checkpoints`. It exits 2 when
a pinned file is served by no mirror. `--fetch-models PATH` reads pins from a
given `fetch_models.py` (e.g. a patched one). Today's output:

```
encoder_…367…  upstream: GONE from onnx_checkpoints / ours: (no OWN_RELEASE yet)
decoder_…367…  upstream: GONE …
homr main loads: segnet_308-3296ccd…, pytorch_model_617-b37c78a…
newer upstream: segnet - (pinned 308); transformer fp16 [396, 509, 617] (pinned 367)
```

Run it now and then by hand, or before each release. (A scheduled CI job
would need CI, which the project doesn't have; the GitHub `pages.yml`
workflow shows Actions are available if wanted.) Watching homr's
`Changelog.md` gives the reasons: 1.0.0 brought beams, octave clefs, and "a new
model, trained without the PrIMuS and MuseTrainer datasets…".

**Before switching to a candidate** (e.g. 617):

1. **Check the port first.** homr_flutter mirrors homr's vocabulary
   (`lib/src/inference/vocabulary.dart`) and pre/post-processing. homr 1.0.0
   added tokens (beams, octave clefs), so a newer transformer is probably **not
   a drop-in** file swap. Compare homr's `Vocabulary.md` and transformer config
   at the candidate's commit with the port. **Inference.**
2. Fetch the candidate into a scratch asset dir. Run homr_flutter's own
   checks: its `integration_test/` end-to-end and benchmark tests, `tool/homr_oracle.py`
   to compare with Python homr, and `docs/omr_evaluation/` (scoring approach,
   compare data).
3. Run the app's headless scan evals (CLAUDE.md "Scan testing"). Use the
   `scanFiles` debug extension in a dev run, `integration_test/chord_scan_test.dart`
   (`CHORD_PAGES_DIR`), `title_recognition_test.dart`, `lyric_scan_eval_test.dart`,
   and the restricted pages in `../violin_practice_restricted/omr_eval/`
   (`homr/`, `chords/`, `lyrics/`). Gate on bars, key and title per piece, as
   the Android scan notes advise, and compare against the pinned model.
4. On Android, run `scripts/android_scan_flow.sh` with `--reference` on
   `dev-android-low` for memory and time: the 617 decoder is a similar size, but
   check peak PSS.
5. Only then: mirror the new set as a **new** release (`models-homr-308-617`)
   and a new Zenodo version, update the pins and `OWN_RELEASE`, tag
   homr_flutter, and bump the app. Never edit an existing model release.

## 4. Delivery to users

### iOS: the 200 MB cellular warning (version 1.2.1)

App Store Connect: 194.9 MB submitted, **211.1 MB** once processed, over the
200 MB line. Users on iOS 13+ can still download over cellular. The default
setting, "Ask If Over 200 MB", prompts first.

**(a) Models versus everything else, measured** on the 1.2.1 (build 10) archive
in the main checkout (`build/ios/archive/Runner.xcarchive`, 2026-12-14, read-only):

| Part | On disk | Compressed (gzip -6) |
|---|---|---|
| homr models (3 × fp16 ONNX) | 149.2 MB | **136.8 MB** |
| PaddleOCR models (2) | 12.7 MB | **11.8 MB** |
| Executables: `Runner` 23.2 (includes ONNX Runtime 1.24.2, linked statically), Dart AOT `App` 16.0, `Flutter` 9.3, `VerovioFFI` 5.1 | 53.8 MB | 20.9 MB, but **53.8 MB after Apple's encryption** (encrypted code doesn't compress) |
| Everything else (soundfont 3.9 MB, Verovio data 11.4 MB on disk, ~1 MB compressed, fonts, abc, licences, icons) | ~23 MB | ~9 MB |
| Whole app | 238.5 MB | zip 178.9 MB; with encrypted executables ≈ **211.8 MB** |

That reconstruction matches Apple's 211.1 MB within 0.7 MB, so the model is
right. **The models are 148.6 MB, 70% of the download. Without the homr
models the app would be about 74 MB, and without the OCR models as well about
63 MB.**

**(b) The quickest way under 200 MB without changing recognition:** there
isn't a small one. The download has to lose at least 11.1 MB.

- **Compressing the models gains nothing:** fp16 weights shrink only 8% under
  gzip, and the IPA is already compressed. Storing them zipped in the bundle would
  only add an unzip step. **Measured.**
- **No unused model or OCR file is bundled:** all five are loaded, and there
  is no duplicate copy in the IPA. **Checked.**
- **Asset trimming is too small:** the Verovio fonts the app may not use
  (Gootville, Leland) compress to ~0.2 MB. Bravura and Leipzig are ~0.5 MB
  compressed, and Leipzig is probably Verovio's default (keep it). The soundfont
  is already subset. **Under 1–2 MB in total.**
- **Smaller executables:** a reduced-operator ONNX Runtime build would compile
  in only the kernels our three models use. The xcframework's arm64 static lib
  is 41 MB, and the linked `Runner` text is 21.8 MB. Rough size −5 to −12 MB,
  with the same kernels, so the same results. But it means building ORT from
  source and replacing the `onnxruntime-c` pod used by `flutter_onnxruntime`,
  which is a real project. Dart `--split-debug-info` might save 1–3 MB of
  `App`. **Inference, unmeasured**; the two together might just clear 11 MB,
  not reliably.
- **Quantizing to int8** would roughly halve the models (about −68 MB), but it
  changes recognition and would need the full evaluation of §3. Out of scope
  here.
- So the reliable route is **taking the homr models out of the initial
  download** (−137 MB, to about 74 MB). The alternative is to accept the warning
  for now: it is a prompt, not a block.

**(c) Apple-hosted Background Assets (2025+):**

- Managed Background Assets with Apple-hosted packs **require apps targeting
  iOS 26** or later (App Store Connect help, "Overview of Apple-hosted asset
  packs"). Packs are uploaded separately from builds and go through TestFlight
  and review. Limits: 200 asset packs and 200 GB per app; the 200 GB is
  included in the Developer Program membership. There are three download
  policies: **essential** (during installation, and counted in the product
  page's "Up to" size, so it would *not* help), **prefetch** (starts with the
  install, continues in the background), and **on-demand** (when the app asks).
  **Confirmed.**
- **Our deployment target is iOS 16.0**, so iOS 16–25 users need a fallback.
  On-Demand Resources is no fallback: it is deprecated as of iOS 27, and "starting
  in early 2027, App Store Connect will no longer accept uploads containing
  On-Demand Resources from new apps or apps that have never used this feature",
  which is us. **Confirmed.** The fallback would be our own HTTPS download,
  which then works on iOS 26 too, so Background Assets adds a second path for
  little gain. **Inference.**
- **First-scan wait** (prefetch may already have finished; on-demand, or our own
  download): 149 MB is about 2 min at 10 Mbit/s, 48 s at 25 Mbit/s, and 12 s at
  100 Mbit/s. **Offline:** scanning fails until the first download completes.
  After that it is fully offline, as long as the files are kept: excluded from
  iCloud backup, in Application Support. Whether the system can purge managed
  packs under storage pressure is undocumented in what we read. **Unknown.**
- **Flutter effort:** there is no first-party support. `store_asset_packs`
  1.0.0 (MIT, unverified uploader, 1 like, ~80 downloads) wraps Background
  Assets, ODR and PAD; we would rather write a small Swift plugin around the
  Background Assets API. homr_flutter already opens models from a file path
  (`OmrModels.resolvePath` → `createSession(path)`), so the package side is
  small. The rest is the app work in `docs/omr-model-download-plan.md`: store,
  first-scan sheet, Settings row. Plus, by the parity rule, an Android
  counterpart. Estimate: Background Assets plus fallback plus Android is about
  1.5× the own-download plan alone. **Inference.**
- App Review 2.5.2 allows downloading data such as model weights (the existing
  plan's reading). Privacy: GitHub (or Zenodo) sees the device IP. Mention it
  next to the homr credit.

### Google Play

- **Today:** bundled. AAB ~273 MB, download ~176–180 MB. Android can't read an
  asset in place, so `BundledAssetPlugin` copies the models out of the APK to
  the cache: about 150 MB stored twice on the device.
- **Play Asset Delivery:** install-time packs count in the listed size;
  fast-follow and on-demand don't. Limits: 1.5 GB per pack, 4 GB for base plus
  install-time, 30 GB fast-follow plus on-demand. Packs are served by Play, and
  fast-follow/on-demand arrive as archives unpacked into internal storage (a
  real file path, which would also end the cache copy). **Confirmed.**
- **Costs:** it needs the Play asset-delivery library. That is Play Core code,
  which F-Droid's scanner rejects, so it would be Play-flavor-only code (two
  model-loading paths). Flutter has no official asset-pack support: deferred
  components are for Dart code, and asset-only components were experimental,
  Android-only. Packs exist only in AABs, so local testing goes through
  bundletool. **Confirmed / inference.** No Play cellular-size prompt
  comparable to Apple's was researched.
- **Recommendation:** none now. If the first-scan download is built, the same
  HTTPS code serves Android (and the cache copy disappears too).

### F-Droid

- **Bundling is fine:** no size limit, and an AGPL ONNX model fetched in
  prebuild with a SHA-256 check is accepted precedent (Mobile Maia). PaddleOCR
  models are bundled by MakeACopy (`docs/fdroid.md` on branch `fdroid`).
  CC BY-SA 4.0 and Apache-2.0 are free licences, so no NonFreeAssets
  (inference, consistent with that doc).
- **Runtime download:** the Anti-Features page defines NonFreeNet as "apps that
  promote or depend entirely on a proprietary network service". A one-time
  download of free files from a static host is arguably not "depending
  entirely" on a service. But a maintainer said plainly that apps that download
  models get NonFreeNet (forum t/34915, quoted in `docs/fdroid.md`), and GitHub
  itself is proprietary. The "configurable server" escape exists only for
  Tethered Network Services, not for NonFreeNet. So expect NonFreeNet for any
  runtime download, whatever the host. **Confirmed definition; the
  application is inference.** → **The F-Droid build keeps bundling** even if
  the store builds move to a download (a build-time switch, like
  `fdroid_prepare.sh`'s).
- **Build server:** `scripts/fetch_omr_models.sh` in prebuild works once the
  mirror exists and the patched homr_flutter is pinned, or with the stopgap.
  F-Droid builds from an app tag, so that needs a new app release.
- **srclib vs curl+sha256:** srclibs are VCS repositories, so a release asset
  can't be one. A srclib would need a models git repo, with the LFS problems
  above. Fetching in prebuild with pinned SHA-256s is precedent (Mobile Maia,
  Immich). Keep `fetch_omr_models.sh` (it verifies everything);
  `--print-urls` lets a reviewer see exactly what is fetched.

## Next steps

1. Create the GitHub release on homr_flutter, after the user approves the tag
   name and immutability. Upload the five files from the main checkout plus
   `SHA256SUMS` and the licence texts. Check that the API's `digest` values
   equal the pins.
2. Create the Zenodo record (same files and texts). Add its URL as the second
   mirror.
3. Apply the patch in homr_flutter (with the final tag and Zenodo URL), update
   `OmrModels`/`OcrModels.releaseBaseUrl` docs, tag v0.7.2, and bump the app's
   `ref:` (with the override parked, per CLAUDE.md).
4. Run `python3 scripts/check_homr_models.py`. It should exit 0 with "ours:
   HTTP 200" for all three. Then run a fresh worktree `bash scripts/fetch_omr_models.sh`.
5. Update the README "OMR" section (tag, licence wording, mirror) and the
   `fdroid` branch's `docs/fdroid.md` (model host).
6. Later, optionally: evaluate 617 (§3; plan in `model-617-evaluation-plan.md`), and the download, now planned for first open (`omr-model-download-plan.md`),
   whose hosting is now settled.

## Decisions for the user

- **Where:** a release on `homr_flutter` (recommended) or on the app repo?
  Tag name (`models-homr-308-367`?)
- **Immutable releases:** turn on for homr_flutter before publishing? It makes
  the mirror tamper-proof, but a mistake can only be fixed by a new tag.
- **Zenodo:** make an archival record (DOI, citable)? Under your name or as
  "homr contributors, mirrored by …"?
- **Licence basis** for redistribution: cite CC BY-SA 4.0 (recommended),
  AGPL, or both; and whether to add homr's CC BY-SA attribution line to the
  app's credits.
- **Stopgap or package bump first:** the app-only `fetch_omr_models.sh`
  stopgap, or wait for homr_flutter v0.7.2?
- **iOS 211 MB:** accept the cellular prompt for now, or schedule the
  first-scan download (−137 MB, about 74 MB app)? Background Assets is not
  recommended.
- **Upstream 617:** evaluate now or later? It is probably not a drop-in
  (vocabulary).

## Sources

- GitHub: [About releases](https://docs.github.com/en/repositories/releasing-projects-on-github/about-releases) (2 GiB per file, 1000 assets, no total-size or bandwidth limit);
  [Immutable releases](https://docs.github.com/en/code-security/supply-chain-security/understanding-your-software-supply-chain/immutable-releases),
  [GA changelog 2025-10-28](https://github.blog/changelog/2025-10-28-immutable-releases-are-now-generally-available/);
  [Release assets REST API](https://docs.github.com/en/rest/releases/assets) (`digest`);
  [LFS storage and bandwidth](https://docs.github.com/en/repositories/working-with-files/managing-large-files/about-storage-and-bandwidth-usage) (10 GiB/10 GiB free);
  [Large files](https://docs.github.com/en/repositories/working-with-files/managing-large-files/about-large-files-on-github) (50/100 MiB; repos ideally < 1 GB);
  [Packages permissions](https://docs.github.com/en/packages/learn-github-packages/about-permissions-for-github-packages) (anonymous ghcr pulls);
  [Pages limits](https://docs.github.com/en/pages/getting-started-with-github-pages/github-pages-limits).
- homr: [release `onnx_checkpoints` via API](https://api.github.com/repos/liebharc/homr/releases/tags/onnx_checkpoints);
  [LICENSE_WEIGHTS.md](https://github.com/liebharc/homr/blob/main/LICENSE_WEIGHTS.md);
  [LICENSE_FAQ.md](https://github.com/liebharc/homr/blob/main/LICENSE_FAQ.md);
  [Changelog.md](https://github.com/liebharc/homr/blob/main/Changelog.md);
  `homr/segmentation/config.py`, `homr/transformer/configs.py` on `main`.
- Zenodo: [Policies](https://about.zenodo.org/policies/) (retention, withdrawal, MD5, 50 GB);
  [About records](https://help.zenodo.org/docs/deposit/about-records/) (versioning, DOI);
  [Manage files](https://help.zenodo.org/docs/deposit/manage-files/) (100 files/50 GB, 30-day edit window).
- Hugging Face: [Storage limits](https://huggingface.co/docs/hub/storage-limits); [Downloading models](https://huggingface.co/docs/hub/models-downloading).
- Internet Archive: [Uploading tips](https://help.archive.org/help/uploading-tips/), [What is not OK to upload](https://help.archive.org/help/uploading-what-is-not-ok-or-not-ok-to-upload/).
- Apple: [Maximum build file sizes](https://developer.apple.com/help/app-store-connect/reference/app-uploads/maximum-build-file-sizes/);
  [Overview of Apple-hosted asset packs](https://developer.apple.com/help/app-store-connect/manage-asset-packs/overview-of-apple-hosted-asset-packs);
  [Apple-hosted asset pack size limits](https://developer.apple.com/help/app-store-connect/reference/app-uploads/apple-hosted-asset-pack-size-limits) (200 packs, 200 GB);
  [On-demand resources size limits](https://developer.apple.com/help/app-store-connect/reference/on-demand-resources-size-limits/) (deprecation, early-2027 upload cut-off);
  [WWDC25 session 325](https://developer.apple.com/videos/play/wwdc2025/325/);
  [Creating managed asset packs](https://developer.apple.com/documentation/backgroundassets/creating-managed-asset-packs) (essential / prefetch / on-demand);
  cellular setting: [MacRumors](https://www.macrumors.com/how-to/download-large-apps-over-cellular-iphone-ipad/), [9to5Mac 2019](https://9to5mac.com/2019/06/03/ios-13-removes-200-mb-file-size-limit-for-app-downloads-over-cellular/).
- Google: [Play Asset Delivery](https://developer.android.com/guide/playcore/asset-delivery);
  [Play size limits](https://support.google.com/googleplay/android-developer/answer/9859372);
  [Flutter deferred components](https://docs.flutter.dev/perf/deferred-components);
  [store_asset_packs](https://pub.dev/packages/store_asset_packs), [asset_delivery](https://pub.dev/packages/asset_delivery).
- F-Droid: [Anti-Features](https://f-droid.org/docs/Anti-Features/); [Inclusion Policy](https://f-droid.org/docs/Inclusion_Policy/);
  forum threads and recipes as cited in `docs/fdroid.md` (branch `fdroid`).
