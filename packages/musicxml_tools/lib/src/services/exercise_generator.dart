import '../models/exercise_recipe.dart';
import 'musicxml_normalizer.dart';

/// One note of a rhythm pattern, in sixteenths.
///
/// A slur here joins two notes of one pitch (every note of a pattern is
/// the same pitch): one bow, two pulses. The score is marked as keeping its
/// slurs ([MusicXmlNormalizer.keepSlurs]), so "Ties or slurs?" never asks.
class RhythmStep {
  final int sixteenths;

  /// A slur starts on this note, or ends on it.
  final bool slurStart;
  final bool slurStop;
  final bool accent;

  const RhythmStep(this.sixteenths,
      {this.slurStart = false, this.slurStop = false, this.accent = false});
}

/// Who a rhythm is for: the builder lists a group only where it applies.
enum RhythmGroup {
  plain('Plain'),
  twinkle('Twinkle rhythms'),
  fiddle('Fiddle rhythms'),
  picking('Picking'),
  strum('Strums');

  const RhythmGroup(this.label);
  final String label;
}

/// A rhythm the player puts on every note of a scale, or on one note.
///
/// Its [words] are the name a child says while playing it, one syllable to
/// a note, so the words ARE the rhythm (`Run po-ny` is an eighth and two
/// sixteenths); [notation] says the same in note values, second.
class ExerciseRhythm {
  final String id;
  final String words;
  final String notation;
  final RhythmGroup group;
  final List<RhythmStep> steps;

  const ExerciseRhythm(this.id, this.words, this.notation, this.group, this.steps);

  /// The words as sung, a syllable to each step: `Run po-ny` is `Run`,
  /// `po` (a word going on) and `ny`. Empty for the plain rhythm, which has
  /// no words.
  List<({String text, String syllabic})> get syllables {
    if (group == RhythmGroup.plain) return const [];
    final out = <({String text, String syllabic})>[];
    for (final word in words.split(RegExp(r'\s+'))) {
      final parts = [
        for (final p in word.replaceAll(RegExp(r'[,.!?]'), '').split('-'))
          if (p.isNotEmpty) p,
      ];
      for (var i = 0; i < parts.length; i++) {
        out.add((
          text: parts[i],
          syllabic: parts.length == 1
              ? 'single'
              : i == 0
                  ? 'begin'
                  : i == parts.length - 1
                      ? 'end'
                      : 'middle',
        ));
      }
    }
    return out;
  }

  /// The pattern's length in sixteenths.
  int get length => steps.fold(0, (a, s) => a + s.sixteenths);

  /// The bar it fills: 2/4 for a two-beat pattern, otherwise 4/4.
  int get beatsPerBar => length == 8 ? 2 : 4;

  /// Whether every note carries its direction (picking and strums, where
  /// the direction is the exercise), not only the first pattern or two.
  bool get marksEveryNote =>
      group == RhythmGroup.picking || group == RhythmGroup.strum;

  bool availableFor(MarkStyle marks) => switch (group) {
        RhythmGroup.plain || RhythmGroup.twinkle => true,
        RhythmGroup.fiddle => marks == MarkStyle.bow,
        RhythmGroup.picking || RhythmGroup.strum => marks == MarkStyle.pick,
      };

  static ExerciseRhythm byId(String id) =>
      all.where((r) => r.id == id).firstOrNull ?? all.first;

  static const quarters = ExerciseRhythm(
      'quarters', 'One note each', 'quarter notes', RhythmGroup.plain, [
    RhythmStep(4),
  ]);

  static const all = <ExerciseRhythm>[
    quarters,
    ExerciseRhythm('mississippi', 'Mis-sis-sip-pi hot dog',
        'four sixteenths, two eighths', RhythmGroup.twinkle, [
      RhythmStep(1), RhythmStep(1), RhythmStep(1), RhythmStep(1),
      RhythmStep(2), RhythmStep(2),
    ]),
    ExerciseRhythm('runPony', 'Run po-ny, run po-ny',
        'an eighth and two sixteenths, twice', RhythmGroup.twinkle, [
      RhythmStep(2), RhythmStep(1), RhythmStep(1),
      RhythmStep(2), RhythmStep(1), RhythmStep(1),
    ]),
    ExerciseRhythm('apple', 'Ap-ple, ap-ple', 'four eighths',
        RhythmGroup.twinkle, [
      RhythmStep(2), RhythmStep(2), RhythmStep(2), RhythmStep(2),
    ]),
    ExerciseRhythm('walk', 'Walk, walk', 'two quarters', RhythmGroup.twinkle, [
      RhythmStep(4), RhythmStep(4),
    ]),
    ExerciseRhythm('shuffle', 'Shuf-fle a-long',
        'shuffle: two eighths in one bow, two separate', RhythmGroup.fiddle, [
      RhythmStep(2, slurStart: true), RhythmStep(2, slurStop: true),
      RhythmStep(2), RhythmStep(2),
    ]),
    ExerciseRhythm('train', 'Chug-ga chug-ga',
        'train: four eighths, the off-beats accented', RhythmGroup.fiddle, [
      RhythmStep(2), RhythmStep(2, accent: true),
      RhythmStep(2), RhythmStep(2, accent: true),
    ]),
    ExerciseRhythm('pickEighths', 'Down-up, down-up',
        'four eighths, alternate picking', RhythmGroup.picking, [
      RhythmStep(2), RhythmStep(2), RhythmStep(2), RhythmStep(2),
    ]),
    ExerciseRhythm('pickSixteenths', 'Pick-a-pick-a, pick-a-pick-a',
        'eight sixteenths, alternate picking', RhythmGroup.picking, [
      RhythmStep(1), RhythmStep(1), RhythmStep(1), RhythmStep(1),
      RhythmStep(1), RhythmStep(1), RhythmStep(1), RhythmStep(1),
    ]),
    ExerciseRhythm('strumDownDownUp', 'Strum, strum-ming',
        'a quarter and two eighths: down, down-up', RhythmGroup.strum, [
      RhythmStep(4), RhythmStep(2), RhythmStep(2),
    ]),
    ExerciseRhythm('islandStrum', 'Down, down-up, up-down-up',
        'the island strum, a bar of 4/4', RhythmGroup.strum, [
      RhythmStep(4), RhythmStep(2), RhythmStep(4), RhythmStep(2),
      RhythmStep(2), RhythmStep(2),
    ]),
  ];
}

/// What the generator needs to know about an instrument. The app builds it
/// from its `InstrumentProfile`; this package doesn't know instruments.
class ExerciseInstrument {
  final String id;

  /// The clef it reads, as MusicXML writes it.
  final String clefSign;
  final int clefLine;

  /// The written range, as MIDI numbers.
  final int lowestMidi;
  final int highestMidi;

  /// Sounding minus written pitch: the score is stored at sounding
  /// (concert) pitch.
  final int soundingSemitones;

  final MarkStyle marks;

  /// The open strings, lowest first (empty for a wind).
  final List<int> openMidi;

  /// The string names, as [openMidi].
  final List<String> strings;

  /// Whether a written note can be played at all (a wind's chart); null
  /// takes every note in range.
  final bool Function(int writtenMidi)? playable;

  const ExerciseInstrument({
    required this.id,
    required this.clefSign,
    required this.clefLine,
    required this.lowestMidi,
    required this.highestMidi,
    this.soundingSemitones = 0,
    this.marks = MarkStyle.none,
    this.openMidi = const [],
    this.strings = const [],
    this.playable,
  });
}

/// A spelled note.
typedef Spelled = ({String step, int alter, int octave, int midi});

/// Builds an exercise's MusicXML from its [ExerciseRecipe].
///
/// The notes are chosen as the instrument WRITES them (inside its range,
/// in its clef), then stored at sounding pitch, as every score is; the
/// instrument view moves a transposing instrument's back. A scale starts on
/// the lowest tonic its octaves fit above, goes up and comes back down
/// (a melodic minor comes down natural), and ends on a long tonic. A rhythm
/// is played on every note of it. One note is four bars of the rhythm.
class ExerciseGenerator {
  static const _letters = ['C', 'D', 'E', 'F', 'G', 'A', 'B'];
  static const _naturalPc = [0, 2, 4, 5, 7, 9, 11];
  static const _letterFifths = {
    'F': -1, 'C': 0, 'G': 1, 'D': 2, 'A': 3, 'E': 4, 'B': 5,
  };

  /// The tonics the builder offers, by form: every key up to six sharps or
  /// five flats, spelled as their key signatures spell them. The two lists
  /// are relatives index for index (C and A, F and D), so switching mode
  /// keeps the signature.
  static const majorTonics = [
    'C', 'G', 'D', 'A', 'E', 'B', 'F#', 'F', 'Bb', 'Eb', 'Ab', 'Db',
  ];
  static const minorTonics = [
    'A', 'E', 'B', 'F#', 'C#', 'G#', 'D#', 'D', 'G', 'C', 'F', 'Bb',
  ];

  static ({String letter, int alter}) parseTonic(String tonic) {
    final letter = tonic.isEmpty ? 'C' : tonic[0].toUpperCase();
    var alter = 0;
    for (final c in tonic.substring(tonic.isEmpty ? 0 : 1).split('')) {
      if (c == '#' || c == '♯') alter++;
      if (c == 'b' || c == '♭') alter--;
    }
    return (letter: _letters.contains(letter) ? letter : 'C', alter: alter);
  }

  /// `F#` → `F♯`.
  static String displayTonic(String tonic) =>
      tonic.replaceAll('#', '♯').replaceAll('b', '♭');

  /// The key signature's fifths for [tonic] in [form].
  static int keyFifths(String tonic, ScaleForm form) {
    final t = parseTonic(tonic);
    final major = _letterFifths[t.letter]! + 7 * t.alter;
    return form.isMinor ? major - 3 : major;
  }

  /// The semitones of each degree above the tonic, ascending.
  static List<int> _degrees(ScaleForm form, {bool descending = false}) =>
      switch (form) {
        ScaleForm.major => const [0, 2, 4, 5, 7, 9, 11],
        ScaleForm.naturalMinor => const [0, 2, 3, 5, 7, 8, 10],
        ScaleForm.harmonicMinor => const [0, 2, 3, 5, 7, 8, 11],
        ScaleForm.melodicMinor => descending
            ? const [0, 2, 3, 5, 7, 8, 10]
            : const [0, 2, 3, 5, 7, 9, 11],
      };

  /// The range a scale or arpeggio of [recipe] spans above its tonic.
  static int _span(ExerciseRecipe recipe) => 12 * recipe.octaves;

  /// The written tonic MIDI the exercise starts on: the lowest whose span
  /// fits the range and whose notes are all playable. Null when none does.
  static int? startMidi(ExerciseRecipe recipe, ExerciseInstrument inst) {
    if (recipe.kind == ExerciseKind.oneNote) {
      final n = recipe.note;
      if (n == null || n < inst.lowestMidi || n > inst.highestMidi) return null;
      if (inst.playable != null && !inst.playable!(n)) return null;
      return n;
    }
    final t = parseTonic(recipe.tonic);
    final pc = (_naturalPc[_letters.indexOf(t.letter)] + t.alter) % 12;
    for (var m = inst.lowestMidi; m + _span(recipe) <= inst.highestMidi; m++) {
      if (m % 12 != pc) continue;
      final notes = _sequence(recipe, m);
      if (inst.playable == null || notes.every((n) => inst.playable!(n.midi))) {
        return m;
      }
    }
    return null;
  }

  static bool fits(ExerciseRecipe recipe, ExerciseInstrument inst) =>
      startMidi(recipe, inst) != null;

  /// A note [semitones] and [letterSteps] letters above the tonic.
  static Spelled _spell(String tonic, int tonicMidi, int letterSteps, int semitones) {
    final t = parseTonic(tonic);
    final li = _letters.indexOf(t.letter) + letterSteps;
    final letter = li % 7;
    final midi = tonicMidi + semitones;
    var alter = (midi - _naturalPc[letter]) % 12;
    if (alter > 6) alter -= 12;
    final octave = (midi - alter - _naturalPc[letter]) ~/ 12 - 1;
    return (step: _letters[letter], alter: alter, octave: octave, midi: midi);
  }

  /// A note spelled on its own, with sharps.
  static Spelled spellAlone(int midi) {
    const steps = ['C', 'C', 'D', 'D', 'E', 'F', 'F', 'G', 'G', 'A', 'A', 'B'];
    const alters = [0, 1, 0, 1, 0, 0, 1, 0, 1, 0, 1, 0];
    final pc = midi % 12;
    return (
      step: steps[pc],
      alter: alters[pc],
      octave: midi ~/ 12 - 1,
      midi: midi
    );
  }

  /// The written notes, in order, of a scale or arpeggio from [tonicMidi].
  static List<Spelled> _sequence(ExerciseRecipe recipe, int tonicMidi) {
    final octaves = recipe.octaves;
    final up = <({int letters, int semis})>[];
    final down = <({int letters, int semis})>[];
    if (recipe.kind == ExerciseKind.arpeggio) {
      final third = recipe.form.isMinor ? 3 : 4;
      for (var o = 0; o < octaves; o++) {
        up
          ..add((letters: 7 * o, semis: 12 * o))
          ..add((letters: 7 * o + 2, semis: 12 * o + third))
          ..add((letters: 7 * o + 4, semis: 12 * o + 7));
      }
      up.add((letters: 7 * octaves, semis: 12 * octaves));
      down.addAll(up.reversed.skip(1));
    } else {
      final asc = _degrees(recipe.form);
      final desc = _degrees(recipe.form, descending: true);
      for (var i = 0; i <= 7 * octaves; i++) {
        up.add((letters: i, semis: 12 * (i ~/ 7) + asc[i % 7]));
      }
      for (var i = 7 * octaves - 1; i >= 0; i--) {
        down.add((letters: i, semis: 12 * (i ~/ 7) + desc[i % 7]));
      }
    }
    return [
      for (final d in [...up, ...down])
        _spell(recipe.tonic, tonicMidi, d.letters, d.semis),
    ];
  }

  /// A short name, which is also the piece's title:
  /// `D major scale, 1 octave`, `Open A: Run po-ny, run po-ny`.
  static String title(ExerciseRecipe recipe, ExerciseInstrument inst) {
    final rhythm = ExerciseRhythm.byId(recipe.rhythm);
    final String what;
    if (recipe.kind == ExerciseKind.oneNote) {
      final n = recipe.note ?? inst.lowestMidi;
      final open = inst.openMidi.indexOf(n);
      final s = spellAlone(n);
      what = open >= 0
          ? 'Open ${inst.strings[open]}'
          : 'On ${s.step}${s.alter == 1 ? '♯' : ''}${s.octave}';
      return '$what: ${rhythm.words}';
    }
    final kind = recipe.kind == ExerciseKind.scale ? 'scale' : 'arpeggio';
    what = '${displayTonic(recipe.tonic)} ${recipe.form.titleWord} $kind, '
        '${recipe.octaves} octave${recipe.octaves == 1 ? '' : 's'}';
    return rhythm == ExerciseRhythm.quarters ? what : '$what: ${rhythm.words}';
  }

  /// The exercise as MusicXML, titled [title]. Throws an [ArgumentError]
  /// when it doesn't fit the instrument ([fits]).
  static String generate(ExerciseRecipe recipe, ExerciseInstrument inst) {
    final start = startMidi(recipe, inst);
    if (start == null) {
      throw ArgumentError('${title(recipe, inst)} does not fit ${inst.id}');
    }
    final rhythm = ExerciseRhythm.byId(recipe.rhythm);
    final barLen = rhythm.beatsPerBar * 4;
    final oneNote = recipe.kind == ExerciseKind.oneNote;
    final fifths = oneNote ? 0 : keyFifths(recipe.tonic, recipe.form);
    final mode = !oneNote && recipe.form.isMinor ? 'minor' : 'major';

    // The events, each a note of one pattern (or the closing tonic).
    final events = <_Event>[];
    final notes = oneNote
        ? List.filled(4 * barLen ~/ rhythm.length, spellAlone(start))
        : _sequence(recipe, start);
    final patterned = oneNote ? notes : notes.sublist(0, notes.length - 1);
    final syllables = rhythm.syllables;
    for (var i = 0; i < patterned.length; i++) {
      for (final (j, s) in rhythm.steps.indexed) {
        events.add(_Event(patterned[i], s.sixteenths, s, i)
          ..syllable = j < syllables.length ? syllables[j] : null);
      }
    }
    if (!oneNote) {
      final used = events.fold(0, (a, e) => a + e.sixteenths);
      final rest = barLen - used % barLen;
      events.add(_Event(notes.last, rest == 0 ? barLen : rest, null, -1));
    }
    _mark(events, rhythm, inst.marks);
    _beam(events);

    final b = StringBuffer()
      ..writeln('<?xml version="1.0" encoding="UTF-8" standalone="no"?>')
      ..writeln('<!DOCTYPE score-partwise PUBLIC "-//Recordare//DTD MusicXML '
          '4.0 Partwise//EN" "http://www.musicxml.org/dtds/partwise.dtd">')
      ..writeln('<score-partwise version="4.0">')
      ..writeln('  <work><work-title>${_esc(title(recipe, inst))}</work-title></work>')
      ..writeln('  <identification>')
      ..writeln('    <encoding><software>Stringlings exercises</software></encoding>')
      ..writeln('    <miscellaneous><miscellaneous-field '
          'name="${ExerciseRecipe.miscellaneousField}">'
          '${_esc(recipe.copyWith().encode())}</miscellaneous-field>'
          '<miscellaneous-field name="${MusicXmlNormalizer.slursKeptField}">'
          'yes</miscellaneous-field></miscellaneous>')
      ..writeln('  </identification>')
      ..writeln('  <part-list><score-part id="P1"><part-name>Exercise</part-name>'
          '</score-part></part-list>')
      ..writeln('  <part id="P1">');

    final keyAlter = _keyAlters(fifths);
    var pos = 0;
    var measure = 0;
    Map<String, int> state = {};
    Map<String, int> lastBar = {};
    for (var i = 0; i < events.length; i++) {
      final e = events[i];
      if (pos % barLen == 0) {
        if (measure > 0) b.writeln('    </measure>');
        measure++;
        lastBar = state;
        state = {};
        b.writeln('    <measure number="$measure">');
        if (measure == 1) {
          b.writeln('      <attributes><divisions>4</divisions>'
              '<key><fifths>$fifths</fifths><mode>$mode</mode></key>'
              '<time><beats>${rhythm.beatsPerBar}</beats><beat-type>4</beat-type></time>'
              '<clef><sign>${inst.clefSign}</sign><line>${inst.clefLine}</line></clef>'
              '</attributes>');
          if (rhythm != ExerciseRhythm.quarters) {
            b.writeln('      <sound tempo="$rhythmTempo"/>');
          }
        }
      }
      final sounding = e.note.midi + inst.soundingSemitones;
      final p = _transposeSpelled(e.note, inst.soundingSemitones, sounding);
      final key = '${p.step}${p.octave}';
      final current = state[key] ?? keyAlter[p.step] ?? 0;
      // A courtesy accidental, too, where the bar before altered the note
      // otherwise (a melodic minor's way down).
      final courtesy = !state.containsKey(key) &&
          lastBar.containsKey(key) &&
          lastBar[key] != p.alter;
      final accidental =
          current == p.alter && !courtesy ? null : _accidentalName(p.alter);
      state[key] = p.alter;
      b.write('      <note><pitch><step>${p.step}</step>');
      if (p.alter != 0) b.write('<alter>${p.alter}</alter>');
      b.write('<octave>${p.octave}</octave></pitch>'
          '<duration>${e.sixteenths}</duration><voice>1</voice>'
          '${_type(e.sixteenths)}');
      if (accidental != null) b.write('<accidental>$accidental</accidental>');
      for (final (i, beam) in e.beams.indexed) {
        b.write('<beam number="${i + 1}">$beam</beam>');
      }
      final notations = <String>[
        if (e.step?.slurStart ?? false) '<slur type="start" number="1"/>',
        if (e.step?.slurStop ?? false) '<slur type="stop" number="1"/>',
        if (e.mark != null)
          '<technical>${e.mark! ? '<down-bow/>' : '<up-bow/>'}</technical>',
        if (e.step?.accent ?? false) '<articulations><accent/></articulations>',
      ];
      if (notations.isNotEmpty) b.write('<notations>${notations.join()}</notations>');
      if (e.syllable case final syl?) {
        b.write('<lyric number="1"><syllabic>${syl.syllabic}</syllabic>'
            '<text>${_esc(syl.text)}</text></lyric>');
      }
      b.writeln('</note>');
      pos += e.sixteenths;
    }
    b
      ..writeln('      <barline location="right"><bar-style>light-heavy</bar-style></barline>')
      ..writeln('    </measure>')
      ..writeln('  </part>')
      ..writeln('</score-partwise>');
    return b.toString();
  }

  /// Bow or pick directions, as `true` for down. A bow changes direction
  /// at every new stroke (a slurred note continues one); a pick is down on
  /// its grid's beats and up between. Only the first pattern is marked (two
  /// when a pattern's strokes are odd, so both starts are shown), except
  /// where the direction is the exercise ([ExerciseRhythm.marksEveryNote]).
  static void _mark(List<_Event> events, ExerciseRhythm rhythm, MarkStyle style) {
    if (style == MarkStyle.none) return;
    var strokesPerPattern = 0;
    var slurred = false;
    for (final s in rhythm.steps) {
      if (!slurred) strokesPerPattern++;
      if (s.slurStart) slurred = true;
      if (s.slurStop) slurred = false;
    }
    final markedPatterns = strokesPerPattern.isOdd ? 2 : 1;
    final grid = rhythm.steps.any((s) => s.sixteenths.isOdd) ? 1 : 2;
    var down = true;
    var pos = 0;
    var inSlur = false;
    for (final e in events) {
      final markIt = rhythm.marksEveryNote ||
          (e.pattern >= 0 && e.pattern < markedPatterns);
      if (style == MarkStyle.bow) {
        if (!inSlur) {
          if (markIt) e.mark = down;
          down = !down;
        }
        if (e.step?.slurStart ?? false) inSlur = true;
        if (e.step?.slurStop ?? false) inSlur = false;
      } else {
        if (markIt && e.pattern >= 0) e.mark = (pos ~/ grid).isEven;
      }
      pos += e.sixteenths;
    }
  }

  /// Beams by the beat, as a player reads them: the notes shorter than a
  /// quarter inside one beat share a beam, and its sixteenths a second
  /// (a lone sixteenth gets a hook). Written out, because the generic
  /// beamer would join a whole 2/4 bar.
  static void _beam(List<_Event> events) {
    var pos = 0;
    final byBeat = <int, List<_Event>>{};
    for (final e in events) {
      final beat = pos ~/ 4;
      final inBeat = e.sixteenths < 4 && (pos + e.sixteenths - 1) ~/ 4 == beat;
      if (inBeat) (byBeat[beat] ??= []).add(e);
      pos += e.sixteenths;
    }
    for (final group in byBeat.values) {
      if (group.length < 2) continue;
      for (var i = 0; i < group.length; i++) {
        final first = i == 0, last = i == group.length - 1;
        final level1 = first ? 'begin' : last ? 'end' : 'continue';
        if (group[i].sixteenths != 1) {
          group[i].beams = [level1];
          continue;
        }
        final prev16 = i > 0 && group[i - 1].sixteenths == 1;
        final next16 = i < group.length - 1 && group[i + 1].sixteenths == 1;
        final level2 = prev16 && next16
            ? 'continue'
            : prev16
                ? 'end'
                : next16
                    ? 'begin'
                    : first
                        ? 'forward hook'
                        : 'backward hook';
        group[i].beams = [level1, level2];
      }
    }
  }

  /// [n] moved by [semitones] (a transposing instrument's octave), keeping
  /// its letter when the move is whole octaves.
  static Spelled _transposeSpelled(Spelled n, int semitones, int midi) {
    if (semitones % 12 == 0) {
      return (
        step: n.step,
        alter: n.alter,
        octave: n.octave + semitones ~/ 12,
        midi: midi
      );
    }
    return spellAlone(midi);
  }

  static Map<String, int> _keyAlters(int fifths) {
    const sharps = ['F', 'C', 'G', 'D', 'A', 'E', 'B'];
    return {
      if (fifths > 0)
        for (final s in sharps.take(fifths)) s: 1,
      if (fifths < 0)
        for (final s in sharps.reversed.take(-fifths)) s: -1,
    };
  }

  static String _accidentalName(int alter) => switch (alter) {
        -2 => 'flat-flat',
        -1 => 'flat',
        1 => 'sharp',
        2 => 'double-sharp',
        _ => 'natural',
      };

  static String _type(int sixteenths) => switch (sixteenths) {
        1 => '<type>16th</type>',
        2 => '<type>eighth</type>',
        3 => '<type>eighth</type><dot/>',
        4 => '<type>quarter</type>',
        6 => '<type>quarter</type><dot/>',
        8 => '<type>half</type>',
        12 => '<type>half</type><dot/>',
        16 => '<type>whole</type>',
        _ => throw ArgumentError('no note lasts $sixteenths sixteenths'),
      };

  /// The performance tempo (quarters a minute) a rhythm exercise is
  /// written at: slow, because its sixteenths are what a beginner is
  /// learning. At the app's usual 100 a rhythm wanted about 60 (60%) to be
  /// playable, and that is now 110% of this. A plain scale has no tempo of
  /// its own and takes the app's default.
  static const rhythmTempo = 55;

  static String _esc(String s) => s
      .replaceAll('&', '&amp;')
      .replaceAll('<', '&lt;')
      .replaceAll('>', '&gt;')
      .replaceAll('"', '&quot;');
}

class _Event {
  final Spelled note;
  final int sixteenths;
  final RhythmStep? step;

  /// Which pattern it belongs to (0 first); -1 for the closing tonic.
  final int pattern;

  /// Down (true) or up (false), when marked.
  bool? mark;

  /// `<beam>` values by level, from 1.
  List<String> beams = const [];

  /// The rhythm's word on this note, verse 1.
  ({String text, String syllabic})? syllable;

  _Event(this.note, this.sixteenths, this.step, this.pattern);
}
