import 'dart:convert';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:musicxml_tools/musicxml_tools.dart';

import '../models/gdae_tuning.dart';
import '../models/note_annotation.dart';
import 'chord_melody.dart';
import 'instrument_setting.dart' show instrumentFeaturesProvider;
import 'piece_display_prefs.dart';
import 'players.dart' show playerKeyProvider;
import 'providers.dart' show parsedPieceProvider;

/// The selected piece's chord-melody spots ([chordMelodySpots]), the
/// player's own choices ([chordMelodySpotPrefProvider]) applied; empty when
/// the instrument has no chord-melody panel.
final chordMelodySpotsProvider = Provider<Set<(int, int)>>((ref) {
  if (!ref.watch(instrumentFeaturesProvider).chordMelody) return const {};
  final parsed = ref.watch(parsedPieceProvider).valueOrNull;
  if (parsed == null) return const {};
  return chordMelodySpots(parsed, overrides: {
    for (final e in ref.watch(chordMelodySpotPrefProvider).entries)
      if (_parseAt(e.key) case final at?) at: e.value,
  });
});

/// The spots the piece has before any choice: what a toggle compares with,
/// so turning a spot back to its default forgets the choice.
final _defaultSpotsProvider = Provider<Set<(int, int)>>((ref) {
  final parsed = ref.watch(parsedPieceProvider).valueOrNull;
  return parsed == null ? const {} : chordMelodySpots(parsed);
});

/// The notes the player has made a chord spot (true) or taken one from
/// (false), by [chordMelodyPrefKey]. Per piece and per player.
final chordMelodySpotPrefProvider = pieceDisplayPref<Map<String, bool>>(
  'chordMelodySpots',
  const {},
  encode: jsonEncode,
  decode: (s) => (jsonDecode(s) as Map<String, dynamic>).cast<String, bool>(),
);

(int, int)? _parseAt(String key) {
  final parts = key.split(':');
  if (parts.length != 3) return null;
  final m = int.tryParse(parts[1]), n = int.tryParse(parts[2]);
  return m == null || n == null ? null : (m, n);
}

/// Turns the chord spot at note [noteIndex] of bar [measure] on or off.
void toggleChordMelodySpot(WidgetRef ref, int measure, int noteIndex) {
  final at = (measure, noteIndex);
  final on = !ref.read(chordMelodySpotsProvider).contains(at);
  final key = chordMelodyPrefKey(measure, noteIndex);
  final map = {...ref.read(chordMelodySpotPrefProvider)};
  if (ref.read(_defaultSpotsProvider).contains(at) == on) {
    map.remove(key);
  } else {
    map[key] = on;
  }
  ref.read(chordMelodySpotPrefProvider.notifier).state = map;
}

/// Suggested chords for a piece that has none of its own, so a spot still
/// has a chord in effect to lead with.
final _suggestedChordsProvider = Provider<List<ChordSuggestion>>((ref) {
  if (!ref.watch(instrumentFeaturesProvider).chordMelody) return const [];
  final parsed = ref.watch(parsedPieceProvider).valueOrNull;
  if (parsed == null) return const [];
  final hasChords = parsed.measures.any((m) => m.notes.any((n) => n.chordSymbol != null));
  return hasChords ? const [] : ChordSuggester.suggest(parsed);
});

/// What the panel shows under note [noteIndex] (the top of its stack) of
/// bar [measure]: the chord in effect, and the shapes with that note on
/// top, easiest first.
typedef ChordMelodyChoices = ({String? inEffect, List<MelodyVoicing> voicings});

final chordMelodyChoicesProvider =
    Provider.family<ChordMelodyChoices, (int, int)>((ref, at) {
  const none = (inEffect: null, voicings: <MelodyVoicing>[]);
  if (!ref.watch(instrumentFeaturesProvider).chordMelody) return none;
  final parsed = ref.watch(parsedPieceProvider).valueOrNull;
  if (parsed == null) return none;
  final (measure, noteIndex) = at;
  final m = parsed.measures.where((m) => m.number == measure).firstOrNull;
  if (m == null || noteIndex < 0 || noteIndex >= m.notes.length) return none;
  final note = m.notes[noteIndex];
  if (note.isRest) return none;
  final inEffect = chordInEffect(parsed, measure, noteIndex,
      suggested: ref.watch(_suggestedChordsProvider));
  final string = note.fingerString ?? GdaeTuning.stringFor(note.midiNumber);
  return (
    inEffect: inEffect,
    voicings: ChordMelodyVoicer.under(
      note.midiNumber,
      inEffect: inEffect,
      candidates: chordMelodyCandidates(parsed, measure, inEffect: inEffect),
      preferredString: const ['G', 'D', 'A', 'E'].indexOf(string),
    ),
  );
});

/// The shape picked for each note, by [chordMelodyPrefKey], as
/// [MelodyVoicing.key]s. Per piece and per player; a note with none uses
/// the first (easiest) shape.
final chordMelodyPrefProvider = pieceDisplayPref<Map<String, String>>(
  'chordMelody',
  const {},
  encode: jsonEncode,
  decode: (s) => (jsonDecode(s) as Map<String, dynamic>).cast<String, String>(),
);

/// The key a note's chosen shape is kept under. The instrument is in it
/// because the fiddle's shapes of the same note will differ.
String chordMelodyPrefKey(int measure, int noteIndex) => 'mandolin:$measure:$noteIndex';

/// The shape the panel leads with at a note: the one picked, else the
/// easiest. Null when there is none.
MelodyVoicing? chosenVoicing(
        List<MelodyVoicing> voicings, Map<String, String> prefs, int measure, int noteIndex) =>
    voicings.isEmpty
        ? null
        : voicings.firstWhere(
            (v) => v.key == prefs[chordMelodyPrefKey(measure, noteIndex)],
            orElse: () => voicings.first);

/// Whether the panel's other shapes are showing: one choice per player, for
/// every piece.
final chordMelodyShowOthersProvider = StateProvider<bool>((ref) {
  final prefs = ref.watch(sharedPreferencesProvider);
  if (prefs == null) return true;
  final key = ref.watch(playerKeyProvider)('chordMelody.showOthers');
  ref.listenSelf((_, next) => prefs.setBool(key, next));
  return prefs.getBool(key) ?? true;
});
