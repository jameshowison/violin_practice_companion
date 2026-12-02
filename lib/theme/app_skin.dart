import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:score_view/score_view.dart' show ScoreFonts;

import '../services/piece_display_prefs.dart' show sharedPreferencesProvider;
import '../services/players.dart' show playerKeyProvider;

/// The app's look. Same screens and controls either way; a skin changes
/// colours, type, shapes and how the piece list draws its rows.
enum AppSkin {
  /// Clean, iOS-flavoured: grey grouped background, blue accent, list rows.
  classic,

  /// Board 3 of the design canvas: warm cream, Nunito, purple accent, rounder
  /// shapes, colourful cards, friendlier words.
  playful,

  /// Playful, with the score handwritten: Verovio's Petaluma music font,
  /// rough lines and Comic Neue words ([ScoreFonts.handwritten]), and a
  /// stringling for every open string in the fingering row
  /// ([openStringStringlingsProvider]).
  handwritten,
}

/// Whether the fingering row draws each open string ("0") as a stringling
/// peeking over its string's rule, as on the app icon: the Handwritten look.
final openStringStringlingsProvider = Provider<bool>(
    (ref) => ref.watch(appSkinProvider) == AppSkin.handwritten);

/// The fonts the score is engraved in, by the look: only Handwritten
/// changes them. Everything that engraves a score for the screen watches
/// this; print keeps the standard fonts.
final scoreFontsProvider = Provider<ScoreFonts>((ref) =>
    ref.watch(appSkinProvider) == AppSkin.handwritten
        ? ScoreFonts.handwritten
        : ScoreFonts.standard);

/// The preference key, `app.skin`, holding the [AppSkin]'s name.
const appSkinKeyBase = 'app.skin';

/// The first player's key for the skin (another's is under `playerKey`).
const appSkinKey = appSkinKeyBase;

/// The app-wide [AppSkin], copied from `instrumentSetProvider`'s pattern:
/// read synchronously from [sharedPreferencesProvider] so the first frame is
/// already in the right skin, a missing or unreadable value is
/// [AppSkin.classic], and a write that would change nothing is skipped. With
/// no preferences (tests, the harness) it lives for the session only.
final appSkinProvider = StateProvider<AppSkin>((ref) {
  const fallback = AppSkin.classic;
  final prefs = ref.watch(sharedPreferencesProvider);
  if (prefs == null) return fallback;
  // The look is the player's.
  final appSkinKey = ref.watch(playerKeyProvider)(appSkinKeyBase);

  ref.listenSelf((_, next) {
    final stored = prefs.getString(appSkinKey);
    if (stored == next.name || (stored == null && next == fallback)) return;
    prefs.setString(appSkinKey, next.name);
  });

  final stored = prefs.getString(appSkinKey);
  if (stored == null) return fallback;
  try {
    return AppSkin.values.byName(stored);
  } catch (_) {
    return fallback;
  }
});
