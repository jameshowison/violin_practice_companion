import 'package:xml/xml.dart';

import '../services/musicxml_parser.dart';
import 'note_event.dart' show KeyMode, KeyModeInfo;

/// A chord quality the app offers, with its MusicXML `<kind>` and the suffix
/// it is written with (`m`, `7`, `maj7`…). The order is the picker's.
enum ChordQuality {
  major('major', ''),
  minor('minor', 'm'),
  dominant('dominant', '7'),
  minorSeventh('minor-seventh', 'm7'),
  majorSeventh('major-seventh', 'maj7'),
  sus4('suspended-fourth', 'sus4'),
  sus2('suspended-second', 'sus2'),
  diminished('diminished', 'dim'),
  augmented('augmented', 'aug'),
  majorSixth('major-sixth', '6'),
  minorSixth('minor-sixth', 'm6'),
  dominantNinth('dominant-ninth', '9'),
  diminishedSeventh('diminished-seventh', 'dim7'),
  halfDiminished('half-diminished', 'm7b5'),
  power('power', '5');

  const ChordQuality(this.kind, this.suffix);

  /// The MusicXML `<kind>` value.
  final String kind;

  /// What follows the root in a chord name: `Am7` is A + `m7`.
  final String suffix;

  /// Semitones above the root, root included.
  List<int> get intervals => switch (this) {
        major => const [0, 4, 7],
        minor => const [0, 3, 7],
        dominant => const [0, 4, 7, 10],
        minorSeventh => const [0, 3, 7, 10],
        majorSeventh => const [0, 4, 7, 11],
        sus4 => const [0, 5, 7],
        sus2 => const [0, 2, 7],
        diminished => const [0, 3, 6],
        augmented => const [0, 4, 8],
        majorSixth => const [0, 4, 7, 9],
        minorSixth => const [0, 3, 7, 9],
        dominantNinth => const [0, 2, 4, 7, 10],
        diminishedSeventh => const [0, 3, 6, 9],
        halfDiminished => const [0, 3, 6, 10],
        power => const [0, 7],
      };

  static ChordQuality? ofSuffix(String suffix) =>
      values.where((q) => q.suffix == suffix).firstOrNull;
}

/// A chord symbol: root, quality and an optional bass note, as a MusicXML
/// `<harmony>` states it. [label] is the name the parser builds from a
/// `<harmony>` ([MusicXmlParser.parseHarmonyLabel]), so a symbol read from a
/// note's `chordSymbol` and written back with [toHarmony] reads the same.
///
/// A suffix the app has no quality for (a publisher's `-7`, `add9`) is kept
/// as `<kind text="…">other</kind>`, so it still reads back verbatim.
class ChordSymbol {
  /// `C` … `B`.
  final String rootStep;

  /// Semitones: 1 sharp, −1 flat.
  final int rootAlter;

  /// Null for a suffix that isn't one of [ChordQuality]; see [suffix].
  final ChordQuality? quality;

  /// The suffix as written: [ChordQuality.suffix], or the unknown one.
  final String suffix;

  final String? bassStep;
  final int bassAlter;

  ChordSymbol(
    this.rootStep, {
    this.rootAlter = 0,
    this.quality = ChordQuality.major,
    String? suffix,
    this.bassStep,
    this.bassAlter = 0,
  }) : suffix = suffix ?? (quality?.suffix ?? '');

  static final _labelPattern =
      RegExp(r'^([A-G])([#b]*)([^/]*)(?:/([A-G])([#b]*))?$');

  /// Reads a chord name like `A`, `F#m`, `Bb7`, `D/F#`. Null when [label]
  /// doesn't start with a note letter.
  static ChordSymbol? parse(String label) {
    final m = _labelPattern.firstMatch(label.trim());
    if (m == null) return null;
    int alter(String s) =>
        s.split('').fold(0, (a, c) => a + (c == '#' ? 1 : -1));
    final suffix = m.group(3)!;
    return ChordSymbol(
      m.group(1)!,
      rootAlter: alter(m.group(2)!),
      quality: ChordQuality.ofSuffix(suffix),
      suffix: suffix,
      bassStep: m.group(4),
      bassAlter: m.group(5) == null ? 0 : alter(m.group(5)!),
    );
  }

  /// The root, as a chord name spells it: `F#`, `Bb`.
  String get rootName => '$rootStep${_sign(rootAlter)}';

  /// `F#m`, `D/F#`: what the parser makes of [toHarmony].
  String get label => '$rootName$suffix'
      '${bassStep == null ? '' : '/$bassStep${_sign(bassAlter)}'}';

  /// The root's pitch class, 0 (C) to 11.
  int get rootPitchClass => (_stepPc[rootStep]! + rootAlter) % 12;

  /// The pitch classes the chord is made of, root first; null for an
  /// unknown suffix.
  List<int>? get pitchClasses => quality == null
      ? null
      : [for (final i in quality!.intervals) (rootPitchClass + i) % 12];

  ChordSymbol withQuality(ChordQuality q) => ChordSymbol(rootStep,
      rootAlter: rootAlter, quality: q, bassStep: bassStep, bassAlter: bassAlter);

  /// A `<harmony>` for this chord, in MusicXML's child order.
  XmlElement toHarmony() {
    String alter(String name, int a) => a == 0 ? '' : '<$name>$a</$name>';
    final bass = bassStep == null
        ? ''
        : '<bass><bass-step>$bassStep</bass-step>'
            '${alter('bass-alter', bassAlter)}</bass>';
    final text = suffix.replaceAll('&', '&amp;').replaceAll('"', '&quot;')
        .replaceAll('<', '&lt;');
    return XmlDocument.parse('<harmony><root><root-step>$rootStep</root-step>'
            '${alter('root-alter', rootAlter)}</root>'
            '<kind text="$text">${quality?.kind ?? 'other'}</kind>$bass</harmony>')
        .rootElement
        .copy();
  }

  /// The triad on [degree] (0 = I … 6 = VII) of the key with [keyFifths]
  /// in its signature and [mode]: its notes are the key's own, so in D
  /// major degree 1 is Em and degree 6 is C#dim.
  static ChordSymbol diatonicTriad(int keyFifths, KeyMode mode, int degree) {
    final scale = keyScale(keyFifths, mode);
    final root = scale[degree % 7];
    final third = scale[(degree + 2) % 7];
    final fifth = scale[(degree + 4) % 7];
    final t = (third.pc - root.pc + 12) % 12;
    final f = (fifth.pc - root.pc + 12) % 12;
    final quality = switch ((t, f)) {
      (3, 7) => ChordQuality.minor,
      (3, 6) => ChordQuality.diminished,
      (4, 8) => ChordQuality.augmented,
      _ => ChordQuality.major,
    };
    return ChordSymbol(root.step, rootAlter: root.alter, quality: quality);
  }

  /// The seven notes of a key, tonic first, spelled by its signature.
  static List<({String step, int alter, int pc})> keyScale(
      int keyFifths, KeyMode mode) {
    final signed = _signatureAlters(keyFifths);
    final majorTonic = _byFifths[(keyFifths % 7 + 7) % 7];
    final start = (_steps.indexOf(majorTonic) + mode.rotation) % 7;
    return [
      for (var i = 0; i < 7; i++)
        (() {
          final step = _steps[(start + i) % 7];
          final alter = signed[step] ?? 0;
          return (step: step, alter: alter, pc: (_stepPc[step]! + alter + 12) % 12);
        })(),
    ];
  }

  static Map<String, int> _signatureAlters(int fifths) {
    const sharps = ['F', 'C', 'G', 'D', 'A', 'E', 'B'];
    return {
      for (var i = 0; i < fifths.abs().clamp(0, 7); i++)
        if (fifths > 0) sharps[i]: 1 else sharps[6 - i]: -1,
    };
  }

  static const _steps = ['C', 'D', 'E', 'F', 'G', 'A', 'B'];
  static const _byFifths = ['C', 'G', 'D', 'A', 'E', 'B', 'F'];
  static const _stepPc = {
    'C': 0, 'D': 2, 'E': 4, 'F': 5, 'G': 7, 'A': 9, 'B': 11,
  };

  static String _sign(int alter) =>
      alter > 0 ? '#' * alter : (alter < 0 ? 'b' * -alter : '');

  @override
  bool operator ==(Object other) => other is ChordSymbol && other.label == label;

  @override
  int get hashCode => label.hashCode;

  @override
  String toString() => label;
}
