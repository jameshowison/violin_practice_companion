# A free-software document scanner: assessment and plan

Written 2026-12-15 on the `fdroid` branch. This is a design note, not a
built feature. **Measured** means a spike below produced the number.
**Confirmed** means a linked page or the code says so. **Inference** is our
reading of the evidence.

## Recommendation

1. **Build our own capture screen in Dart on the `camera` plugin.** Use it
   first in the F-Droid build, in place of the system-camera stub, and add
   a post-capture quality check. Most of the value is in capturing a good
   photo: focus and exposure locked at the shutter, the torch, the full
   sensor resolution, and a "hold still" hint. Page-edge detection matters
   much less than expected for OMR (measured, below).
2. **Don't port a whole scanner app.** For page detection, start with
   classical OpenCV (`dartcv4`, Apache-2.0) or no detection at all: the
   uCrop step stays, and homr tolerates 15% keystone without correction
   (measured). Add a small corner model later only if real photos show the
   need. The candidate is MakeACopy's DocQuadNet256 (Apache-2.0), run on
   the ONNX Runtime we already ship.
3. **Play build:** switch to the new scanner once it beats the system
   camera on PaperT and dev-android-low. That removes the last proprietary
   dependency and the Firebase pings, and gives Play and F-Droid one code
   path. Until then, keep ML Kit on Play.
4. **iOS: keep VisionKit.** It is good, on-device and sends no data. Run the
   quality check after it on both platforms, which costs nothing extra.
   Revisit only if the shared capture screen turns out clearly better for
   music.

## What the spikes measured

Code: `tool/scan_quality/` (`degrade.py`, `score_scan.py`,
`scan_quality.dart`, `measure.dart`). Test pages:

- **Rendered:** eight bundled public-domain pieces, rendered with Verovio.
- **Real:** phone photos of printed pages from the restricted checkout
  (`omr_eval/homr`). Their copies stayed in a scratch directory.

Every variant was resized to 1920 px wide, then given sensor noise and a
JPEG q90 round trip. **homr 0.6.2 (Python)** read each variant. The scan
was scored against the bundled MusicXML by note-sequence edit distance.
The Python homr is a proxy for homr_flutter, inference: homr_flutter is a
port validated against it. One homr run takes ~11 s on an M5 Pro.

**Recognition against degradation.** The run was stopped early when the
scope was cut. The three real photos (Gossec Gavotte, two Happy Farmer
photos) are complete. **The rendered pages are unmeasured.**

| degradation (px at 1920 wide) | Gossec | Happy Farmer (no title) | Happy Farmer (retake) |
|---|---|---|---|
| baseline | 1.00 | 0.98 | 0.99 |
| Gaussian σ 1–3 | 1.00 | 0.97–0.98 | 0.99 |
| Gaussian σ 4 / σ 5 | 0.99 / **0.77** | 0.97 / 0.97 | 0.99 / 0.97 |
| horizontal motion 5 / 9 / 13 / 17 / 25 | 1.00 / 0.99 / 0.93 / **0.57** / **0.04** | 0.98 / 0.98 / **0.78** / **0.76** / **0.04** | – |
| vertical motion 5 / 9 / 13 / 17 | 1.00 / 0.99 / **0.53** / **0.67** | 0.98 / 0.98 / **0.35** / **0.31** | – |
| exposure ×0.5, noise σ 12 | 1.00 | 0.98 | 0.99 |
| exposure ×0.3 or ×0.2, noise σ 12 | **0 (nothing read)** | **0** | **0** |
| keystone 3 / 6 / 10 / 15 %, uncorrected | 1.00 / 1.00 / 0.99 / 1.00 | 0.97 / 0.98 / 0.95 / 0.99 | 0.99 (10%) |

(Pitch accuracy, 1 − edit distance / reference notes.)

What this shows:

- **homr shrugs off defocus up to σ ≈ 4 px at 1920 px.** It breaks first
  on **shake of ~13 px or more** (vertical worse than horizontal: staff
  lines smear into each other) and on **underexposure with noise**.
- **Inference:** the blurry PaperT photos are probably shake or low light
  more than focus. Downscaling a 12 MP photo to 1920 also halves any blur.
- **Perspective correction is not what OMR needs most.** Within the tested
  range, keystone made no difference.

**The quality metric** (`scan_quality.dart`, pure Dart, the `image`
package) has four measures:

- `lapMedian`: Laplacian variance over ink-bearing tiles, normalised by
  tile contrast.
- `d2x` and `d2y`: second-derivative energy along x and along y.
- `noise`: noise on blank paper.
- `white`: the paper level.

Measured on the same variants:

- **Defocus:** `lapMedian` falls from ≈0.08–0.10 sharp to 0.025 (σ 1),
  0.010 (σ 1.5) and ≈0.003 (σ 3). Below that it sits at the noise floor,
  so **it can't tell σ 3 from σ 5**. That is the very range where
  recognition starts to fail.
  - Fix: measure at half and quarter scale too, and take the coarsest scale
    that is still sharp.
  - So a Laplacian threshold tuned by eye would be **far too strict**:
    homr reads perfectly at a `lapMedian` 30× below the sharp value.
- **Shake:** `lapMedian` barely moves under horizontal shake (0.077 →
  0.061). The directional terms catch it:
  - horizontal shake: `d2x` collapses 0.05–0.12 → 0.002–0.009 while `d2y`
    holds;
  - vertical shake: `d2y` collapses 0.11–0.24 → 0.004–0.015 while `d2x`
    holds.
  - The test is therefore the ratio `d2x/d2y` against its sharp range
    (≈0.2–1.0), plus `lapMedian`.
- **Darkness:** the normalised sharpness measures *rise* with noise, so
  they can't flag a dark photo. `white` and `noise` do:
  - failed: paper level ≤ 73/255 with noise/contrast ≥ 0.14;
  - read fine: 110/255 with 0.10.
- **Staff size:** the `staffFrac` run-length estimate was unreliable. It
  broke under blur and read the rendered staves too small. Use homr's own
  staff detection for the "staves too small (< 4.6% of width)" check.
- **Cost:** Dart AOT on the Mac, contended by three homr runs, took
  0.2–1.6 s per image to measure and as long again to decode a PNG with
  `image`. On a device, decode with the platform codec at the target width
  (`instantiateImageCodec`), not `image`. Phone timing is unmeasured.

**Page-quad detection** (Python OpenCV; synthetic photos of the rendered
pages under perspective, ±6° rotation, uneven light and noise):

| setup | result |
|---|---|
| Classical pipeline: grey, close, Canny, contours, convex 4-gon at 500 px | 72/72 found within 1.5% of width (median 0.2–0.3%); ~20–30 ms on dark, mid and light backgrounds |
| A second white sheet touching the page (a book's facing page, a stack) | **0/72** |

That second case is exactly what a book on a music stand looks like
(the Gossec photo above).

The music-aware alternative was not measured; its spike crashed and was
cut with the scope. It would find the region the **staff lines** cover,
not the paper edge. Inference: it is the better fit for music, since
homr needs the staves rectified, not the paper, and staff lines are
long, parallel and easy to find.

## Survey: what exists (confirmed on the linked pages)

| project | licence | how it works | reuse value |
|---|---|---|---|
| [FairScan](https://github.com/pynicolas/FairScan) (F-Droid) | GPL-3.0 | CameraX, Kotlin. DeepLabV3+/MobileNetV2 page segmentation, 256², 4.9 MB TFLite on LiteRT, then an OpenCV quad fit | Good design reference. Its [model](https://github.com/pynicolas/fairscan-segmentation-model) is GPL-3.0, but it is trained on a **CC BY-NC-SA** [dataset](https://github.com/pynicolas/fairscan-segmentation-dataset), awkward for a paid Play build. Its `SCAN_TO_PDF` intent could be an optional external route (we import PDFs). |
| [MakeACopy](https://github.com/egdels/makeacopy) (F-Droid) | Apache-2.0, model included | CameraX, Java. **DocQuadNet256**: MobileNetV3, 4 corner heatmaps + a mask, ONNX → NCNN, 13.3 MB; refined against image gradients. Trained on UVDoc, SmartDoc 2015, CORD | Best model candidate: it already exports to ONNX, which we run. Check UVDoc's licence first. |
| [OSS Document Scanner](https://github.com/ossappscollective/OSS-DocumentScanner) (IzzyOnDroid only) | MIT | NativeScript + C++ OpenCV: Canny, morphology, contours, HoughLinesP | Classical-pipeline reference |
| [OpenNoteScanner](https://f-droid.org/en/packages/com.todobom.opennotescanner/) | GPL-3.0 | OpenCV 3.1 through OpenCV Manager, old Camera API | Dormant since 2020 |
| [Archiv](https://github.com/armanmaurya/archiv) (F-Droid) | GPL-3.0 | CameraX + a "DocumentCorNet" TFLite whose licence is ambiguous | Avoid the model |
| [dartcv4](https://pub.dev/packages/dartcv4) | Apache-2.0 | OpenCV over FFI, built from source with native-assets hooks; core + imgproc + imgcodecs only by default; Dart 3.10 / Flutter 3.38 | The OpenCV route for Dart on both platforms. APK cost unmeasured: inference, a few MB per ABI; the [zynkware SDK](https://github.com/zynkware/Document-Scanning-Android-SDK) quotes 5.6 MB for a trimmed OpenCV on arm64 (that SDK itself has no licence). |
| [edge_detection](https://pub.dev/packages/edge_detection), [flutter_document_scanner](https://pub.dev/packages/flutter_document_scanner) | Apache-2.0, MIT | OpenCV (Maven) + its own UI; stale since 2–3 years | Not worth taking on |
| [cunning_document_scanner](https://pub.dev/packages/cunning_document_scanner) | MIT | **ML Kit** on Android | Not free software in practice |
| [DocAligner](https://github.com/DocsaidLab/DocAligner) | code Apache-2.0 | Corner heatmaps in ONNX, 1.7–15 MB | Weights' licence not stated; ask before use |

**`camera` on Android** (camera_android_camerax 0.7.x, confirmed in its
source):

- supported: `setFocusPoint`, `setExposurePoint`, `FocusMode.locked`,
  `ExposureMode.locked` and `FlashMode.torch`;
- `ResolutionPreset.max` = CameraX's highest available.

One catch: the same resolution applies to preview, capture *and* the
image stream, so a live-analysis stream at `max` may lower capture
resolution or frame rate on weak devices (inference). Measure capture
size with and without the stream.

All of the above is compatible with GPL-3.0 except the unlicensed or
unclear models. ML Kit is proprietary.

## Architecture

All of it in Dart, so it runs on iOS too, behind the existing
`doc_scanner.dart` seam (`scanDocumentPages()` → page paths). Nothing in
`omr_service_io.dart` changes, and uCrop and TOCropViewController stay as
the user's final say.

1. **Capture screen**:
   - `CameraController` at `ResolutionPreset.max`, continuous AF, and
     tap-to-focus/expose;
   - a torch toggle and a framing guide;
   - at the shutter: lock focus and exposure, `takePicture`, unlock.
   - Live hints from the accelerometer (`sensors_plus`, or the existing
     motion source if there is one): "hold still" while it moves. Add
     "too dark" from a low-rate preview stream only if the stream doesn't
     cost capture resolution (above).
   - Auto-capture when the device is steady for ~0.5 s, as a setting.
2. **Quality check after capture** (all builds, also after VisionKit, ML
   Kit and the photo picker). It runs on a 1920 px decode in an isolate:
   - **multi-scale** sharpness and the `d2x/d2y` shake test;
   - paper level and noise;
   - the staff size from homr.
   - It **warns, never blocks**: "This looks shaken: retake?" with Use
     anyway. Thresholds come from the sweep (finish it first, phase 1).
3. **Page or music region:**
   - v1, none: uCrop as today. Measured: keystone up to 15% costs nothing.
   - v2: propose a crop from the staff-line region (pure Dart, homr
     already finds staves), with the classical paper-quad as a hint.
   - v3, only if needed: DocQuadNet256 on ONNX Runtime plus a perspective
     warp (dartcv4, or a Dart warp; one remap of a 1920 image is cheap).
4. **Multi-page:** a page strip with retake and delete, returning several
   paths. The orchestrator already handles multipage.

## Phased plan

| phase | what | effort | proves it |
|---|---|---|---|
| 0 | Finish the sweep (rendered pages, the fourth real photo) and add multi-scale sharpness; set thresholds | 0.5 day | headless: `tool/scan_quality/` |
| 1 | Quality check as a service plus a "retake?" sheet after any capture or pick | 1–2 days | unit tests on synthetic degradations; widget test for the sheet; device: decode and measure time on dev-android-low |
| 2 | Capture screen (focus/exposure lock, torch, steadiness hint, max resolution), behind `doc_scanner.dart`, in the F-Droid build | 3–4 days | device-only: PaperT and dev-android-low (the emulator's virtual camera can't judge focus); the iOS simulator has no camera. Compare blur stats against the system-camera stub on the same page. |
| 3 | Multi-page strip | 1–2 days | widget tests; device run |
| 4 | Staff-region crop suggestion | 2–3 days | headless on real photos: crop IoU and homr accuracy |
| 5 | Play build switches from ML Kit (and drops `flutter_doc_scanner` on Android) if phase 2 matches or beats it | 0.5 day + a tester round | side-by-side scans on PaperT and the phone |
| 6 (optional) | Corner model (DocQuadNet256 on ONNX) + perspective warp | 3–5 days, +~13 MB | headless corner error; device time |

**Risks:**

- **Camera fragmentation:** focus lock and max resolution vary by device.
- **The cost of a live stream** at max resolution.
- **Thresholds from synthetic damage** may not transfer to real photos.
  Validate on real PaperT photos with the user's help: they come off the
  device through the dev-library `scan_sources/`.
- **Scope creep:** a corner model, dewarping, OCR.
- **iOS:** our screen would be a step down from VisionKit unless it is
  clearly better.

## Decisions for the user

1. Is the F-Droid build's capture screen enough of a goal, with Play
   following only if it proves better? Or is dropping ML Kit from Play a
   goal in itself (no Firebase pings, one code path)?
2. Should the quality check warn after every source, including VisionKit,
   ML Kit and the photo picker? (Recommended.)
3. Auto-capture: on by default, or opt-in?
4. Is a ~13 MB corner model acceptable later? Or stay classical and
   staff-based, given that perspective barely affects recognition?
5. Keep VisionKit on iOS? (Recommended.)
