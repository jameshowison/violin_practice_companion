/// Exercises (plan.md §8, Phase 5): ordinary pieces generated from a recipe
/// for the instrument being played ([ExerciseGenerator]). This file says how
/// an instrument reads to the generator, which exercises a new player starts
/// with, and how one is saved.
library;

import 'package:flutter/foundation.dart' show debugPrint;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:musicxml_tools/musicxml_tools.dart';

import '../models/instrument_profile.dart';
import '../models/piece.dart';
import '../models/piece_meta.dart';
import 'piece_repository.dart';
import 'providers.dart';

/// [profile] as the generator needs it: written range and clef, the
/// transposition, open strings, and bow or pick marks (the mandolin picks,
/// the other strings bow, a wind has none). A wind's chart rules out the
/// notes it has no fingering for.
ExerciseInstrument exerciseInstrumentOf(InstrumentProfile profile) {
  final chart = profile.fingeringChart;
  return ExerciseInstrument(
    id: profile.id,
    clefSign: profile.clef.sign,
    clefLine: profile.clef.line,
    lowestMidi: profile.lowestMidi,
    highestMidi: profile.highestMidi,
    soundingSemitones: profile.transposition.semitones,
    marks: !profile.hasStrings
        ? MarkStyle.none
        : profile.id == InstrumentProfile.mandolin.id
            ? MarkStyle.pick
            : MarkStyle.bow,
    openMidi: profile.openMidi,
    strings: profile.strings,
    playable: chart == null ? null : (m) => chart[m] != null,
  );
}

/// What a player is offered on an empty Exercises tab: a couple of
/// one-octave scales in the instrument's easiest keys, and for the strings
/// two rhythms on an open string (the second-highest, where beginners
/// start). Only recipes that fit are returned.
List<ExerciseRecipe> starterRecipes(InstrumentProfile profile) {
  final id = profile.id;
  final inst = exerciseInstrumentOf(profile);
  ExerciseRecipe scale(String tonic, {int octaves = 1}) => ExerciseRecipe(
      kind: ExerciseKind.scale, tonic: tonic, octaves: octaves, instrument: id);
  ExerciseRecipe onOpen(String rhythm) => ExerciseRecipe(
      kind: ExerciseKind.oneNote,
      note: profile.openMidi[profile.openMidi.length - 2],
      rhythm: rhythm,
      instrument: id);
  final List<ExerciseRecipe> recipes;
  if (!profile.hasStrings) {
    recipes = id == InstrumentProfile.irishFlute.id
        ? [scale('D'), scale('G'), scale('D', octaves: 2)]
        : [scale('G'), scale('D'), scale('C')];
  } else if (id == InstrumentProfile.mandolin.id) {
    recipes = [
      scale('D'), scale('A'), onOpen('pickEighths'), onOpen('strumDownDownUp'),
    ];
  } else if (profile.clef == trebleClef) {
    recipes = [scale('D'), scale('A'), onOpen('mississippi'), onOpen('runPony')];
  } else {
    recipes = [scale('C'), scale('G'), onOpen('mississippi'), onOpen('runPony')];
  }
  return [for (final r in recipes) if (ExerciseGenerator.fits(r, inst)) r];
}

/// The rhythms [profile] is offered, in the builder's order.
List<ExerciseRhythm> rhythmsFor(InstrumentProfile profile) {
  final marks = exerciseInstrumentOf(profile).marks;
  return [for (final r in ExerciseRhythm.all) if (r.availableFor(marks)) r];
}

/// The notes a one-note exercise can be on: the open strings, or for a
/// wind the naturals of its first octave that it can play.
List<int> oneNoteChoices(InstrumentProfile profile) {
  if (profile.hasStrings) return profile.openMidi;
  final chart = profile.fingeringChart;
  const naturals = {0, 2, 4, 5, 7, 9, 11};
  return [
    for (var m = profile.lowestMidi; m < profile.lowestMidi + 12; m++)
      if (naturals.contains(m % 12) && (chart == null || chart[m] != null)) m,
  ];
}

/// Generates [recipe] for [profile] and saves it as a new piece.
Future<Piece> saveExercise(
    WidgetRef ref, InstrumentProfile profile, ExerciseRecipe recipe) async {
  final inst = exerciseInstrumentOf(profile);
  final xml = ExerciseGenerator.generate(recipe, inst);
  return ref
      .read(pieceRepositoryProvider)
      .savePiece(ExerciseGenerator.title(recipe, inst), xml,
          detectSections: false);
}

/// Rebuilds [piece] from [recipe]: its notes replaced, any sections dropped
/// (they marked the old bars), its stored title the new recipe's. A rename
/// the player made stays; one that only repeats the title is dropped, since
/// renames travel with the dev library and exercises don't.
/// Returns the piece to select.
Future<Piece> rebuildExercise(WidgetRef ref, InstrumentProfile profile,
    Piece piece, ExerciseRecipe recipe) async {
  final inst = exerciseInstrumentOf(profile);
  final xml = ExerciseGenerator.generate(recipe, inst);
  final repo = ref.read(pieceRepositoryProvider);
  final updated = await repo.writeEditedMusicXml(piece, xml);
  if (piece.sections.isNotEmpty) await repo.saveSections(piece.id, const []);
  final title = ExerciseGenerator.title(recipe, inst);
  await repo.setStoredTitle(piece.id, title);
  final library = ref.read(libraryProvider).valueOrNull;
  final override = library?.titleOverrides[piece.id];
  if (override != null && (override == title || override == piece.title)) {
    await ref.read(libraryProvider.notifier).renamePiece(piece.id, null);
  }
  return updated.copyWith(title: title, sections: const []);
}

/// The instrument an exercise was made for, by its [ExerciseRecipe.instrument];
/// null for one this build doesn't know.
InstrumentProfile? profileById(String id) => const [
      InstrumentProfile.violin,
      InstrumentProfile.viola,
      InstrumentProfile.cello,
      InstrumentProfile.mandolin,
      InstrumentProfile.recorder,
      InstrumentProfile.irishFlute,
    ].where((p) => p.id == id).firstOrNull;

/// Rebuilds every exercise in [pieces] made by an older generator
/// ([ExerciseRecipe.outdated]) from its recipe, for the instrument it was
/// made for, so a change to the generator (lyrics, slurs, the tempo)
/// reaches the exercises already made, on every device. Their notes, and
/// any edits, are replaced; titles and sections are left alone. Returns how
/// many were rebuilt. One that no longer generates is left as it was.
Future<int> upgradeExercises(PieceRepository repo, List<Piece> pieces,
    Map<String, PieceMeta> meta) async {
  var rebuilt = 0;
  for (final piece in pieces) {
    final recipe = meta[piece.id]?.exercise;
    if (recipe == null || !recipe.outdated) continue;
    final profile = profileById(recipe.instrument);
    if (profile == null) continue;
    try {
      final xml =
          ExerciseGenerator.generate(recipe, exerciseInstrumentOf(profile));
      await repo.writeEditedMusicXml(piece, xml);
      rebuilt++;
    } catch (e) {
      debugPrint('[exercises] could not rebuild ${piece.id}: $e');
    }
  }
  if (rebuilt > 0) debugPrint('[exercises] rebuilt $rebuilt from their recipes');
  return rebuilt;
}
