import 'dart:convert';

/// What an exercise is built from (plan.md §8, Phase 5): an ordinary piece
/// made from a recipe of key, range and pattern, so fingerings, tab,
/// playback, loops and the tuner work on it as on any tune.
///
/// The recipe travels inside the piece's MusicXML
/// ([ExerciseRecipe.miscellaneousField]), so an exercise is known as one
/// wherever the score goes (a share, the dev library) and can be rebuilt
/// from it.
enum ExerciseKind {
  scale('Scale'),
  arpeggio('Arpeggio'),
  oneNote('One note');

  const ExerciseKind(this.label);
  final String label;
}

/// A scale's form. The minors are natural unless asked otherwise.
enum ScaleForm {
  major('major', 'Major'),
  naturalMinor('minor', 'Natural minor'),
  harmonicMinor('harmonic minor', 'Harmonic minor'),
  melodicMinor('melodic minor', 'Melodic minor');

  const ScaleForm(this.titleWord, this.label);

  /// How a title names it: `D major`, `A harmonic minor`.
  final String titleWord;
  final String label;

  bool get isMinor => this != major;
}

/// How bow or pick directions are marked on an exercise.
enum MarkStyle {
  /// None: a wind.
  none,

  /// A bowed string: each new stroke changes direction, starting down (a
  /// slurred note continues its stroke).
  bow,

  /// A plectrum: down on the beat's grid, up between ([ExerciseRhythm]'s
  /// smallest note sets the grid).
  pick,
}

class ExerciseRecipe {
  static const version = 1;

  /// The generator's own version: bumped whenever the same recipe would
  /// come out differently (lyrics, slurs, the tempo), so exercises made
  /// before are rebuilt (`upgradeExercises` in the app). 1 was the first,
  /// which wrote none.
  static const currentGenerator = 2;

  /// The `<miscellaneous-field name=…>` the recipe is stored under.
  static const miscellaneousField = 'stringlings-exercise';

  final ExerciseKind kind;

  /// The tonic as written: `D`, `F#`, `Bb`.
  final String tonic;
  final ScaleForm form;

  /// 1 or 2; ignored for [ExerciseKind.oneNote].
  final int octaves;

  /// An [ExerciseRhythm.id].
  final String rhythm;

  /// For [ExerciseKind.oneNote]: the note, as a WRITTEN MIDI number for
  /// [instrument].
  final int? note;

  /// The instrument the exercise was made for (`InstrumentProfile.id`):
  /// its range, clef and marks.
  final String instrument;

  /// The [currentGenerator] it was made by. A new recipe, or any changed
  /// one ([copyWith]), is the current one's.
  final int generator;

  bool get outdated => generator < currentGenerator;

  const ExerciseRecipe({
    required this.kind,
    this.tonic = 'D',
    this.form = ScaleForm.major,
    this.octaves = 1,
    this.rhythm = 'quarters',
    this.note,
    required this.instrument,
    this.generator = currentGenerator,
  });

  ExerciseRecipe copyWith({
    ExerciseKind? kind,
    String? tonic,
    ScaleForm? form,
    int? octaves,
    String? rhythm,
    int? note,
    String? instrument,
  }) =>
      ExerciseRecipe(
        kind: kind ?? this.kind,
        tonic: tonic ?? this.tonic,
        form: form ?? this.form,
        octaves: octaves ?? this.octaves,
        rhythm: rhythm ?? this.rhythm,
        note: note ?? this.note,
        instrument: instrument ?? this.instrument,
      );

  Map<String, dynamic> toJson() => {
        'v': version,
        'kind': kind.name,
        'tonic': tonic,
        'form': form.name,
        'octaves': octaves,
        'rhythm': rhythm,
        if (note != null) 'note': note,
        'instrument': instrument,
        'gen': generator,
      };

  String encode() => jsonEncode(toJson());

  /// Null when [json] isn't a recipe this version can read.
  static ExerciseRecipe? tryParse(String json) {
    try {
      final m = jsonDecode(json);
      if (m is! Map) return null;
      final kind = ExerciseKind.values
          .where((k) => k.name == m['kind'])
          .firstOrNull;
      final form =
          ScaleForm.values.where((f) => f.name == m['form']).firstOrNull;
      final instrument = m['instrument'];
      if (kind == null || instrument is! String) return null;
      return ExerciseRecipe(
        kind: kind,
        tonic: m['tonic'] is String ? m['tonic'] as String : 'D',
        form: form ?? ScaleForm.major,
        octaves: m['octaves'] is int ? (m['octaves'] as int).clamp(1, 2) : 1,
        rhythm: m['rhythm'] is String ? m['rhythm'] as String : 'quarters',
        note: m['note'] is int ? m['note'] as int : null,
        instrument: instrument,
        generator: m['gen'] is int ? m['gen'] as int : 1,
      );
    } catch (_) {
      return null;
    }
  }

  /// The recipe stored in [xml]'s header, or null when it is no exercise.
  /// Pattern matching, not a parse: the piece list reads every header.
  static ExerciseRecipe? fromScore(String xml) {
    final m = _fieldRe.firstMatch(xml);
    if (m == null) return null;
    return tryParse(_unescape(m.group(1)!));
  }

  static final _fieldRe = RegExp(
      '<miscellaneous-field\\s+name="$miscellaneousField"\\s*>([^<]*)</miscellaneous-field>');

  static String _unescape(String s) => s
      .replaceAll('&quot;', '"')
      .replaceAll('&apos;', "'")
      .replaceAll('&lt;', '<')
      .replaceAll('&gt;', '>')
      .replaceAll('&amp;', '&');

  @override
  bool operator ==(Object other) =>
      other is ExerciseRecipe && other.encode() == encode();

  @override
  int get hashCode => encode().hashCode;
}
