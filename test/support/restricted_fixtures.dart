// Fixtures that may be under copyright live outside this public repo, in the
// maintainer's private companion checkout (see CONTRIBUTING.md, "Content and
// copyright"). Tests that need one ask for it here and skip when it's absent,
// so a fresh public clone runs the suite green.
//
// Looks in $VPC_RESTRICTED_DIR, else ../violin_practice_restricted.
import 'dart:io';

/// Root of the private companion checkout, or null if there isn't one.
Directory? restrictedDir() {
  final env = Platform.environment['VPC_RESTRICTED_DIR'];
  final dir = Directory(env ?? '../violin_practice_restricted');
  return dir.existsSync() ? dir : null;
}

/// `<restricted>/<relativePath>` if it exists, else null.
File? restrictedFile(String relativePath) {
  final root = restrictedDir();
  if (root == null) return null;
  final f = File('${root.path}/$relativePath');
  return f.existsSync() ? f : null;
}

/// The `skip:` value for a test that needs [relativePath]: null to run it, a
/// reason string to skip it.
String? skipUnlessRestricted(String relativePath) =>
    restrictedFile(relativePath) == null
        ? 'needs $relativePath from the private companion repo '
            '(set VPC_RESTRICTED_DIR)'
        : null;

/// The file's contents. Only call from a test guarded by
/// [skipUnlessRestricted]; throws if it is missing.
String readRestricted(String relativePath) {
  final f = restrictedFile(relativePath);
  if (f == null) throw StateError('missing restricted fixture $relativePath');
  return f.readAsStringSync();
}

// The restricted fixtures the suite uses, relative to the companion checkout.
const kGundagaiLyrics = 'fixtures/lyrics/gundagai_lyrics.musicxml';
const kGundagaiScan = 'fixtures/lyrics/gundagai_scan.musicxml';
const kVerovioVerseSvg = 'fixtures/svg/verovio_verse.svg';
// The original WAVs of the bundled play-along melodies; the app ships only the
// mp3s, which it decodes natively (package:audio_decoder) to align.
const kLightlyRowMelodyWav = 'fixtures/audio/lightly_row/melody.wav';
const kSaltCreekMelodyWav = 'fixtures/audio/salt_creek/melody.wav';
// A teacher's practice video (talking intro, twelve identical bars of rest
// and A, a long page-turn pause in a rest) and the scan it was aligned to.
const kHanukkahTeacherWav = 'fixtures/audio/sounds_of_hanukkah/teacher_video.wav';
const kHanukkahScore = 'fixtures/audio/sounds_of_hanukkah/score.musicxml';
// A teacher's play-along set (melody track, backing tracks at 60/80/100 bpm,
// the score scanned and corrected): a 32-bar tune with a quarter pickup.
const kBillyMelodyScore =
    'fixtures/audio/billy_in_the_lowground/melody.musicxml';
