/// What a person has said about a recording beyond its window and its
/// [PlayingPlan] (docs/plan.md §10.3): which ways it differs from the score,
/// the words they used, and their answers about its sound. Like the window
/// and the plan, a fact a person supplied, kept on the medium so it survives
/// a realign; unlike them, the aligner reads none of it yet. It is shown back
/// on the alignment screen and sent to an agent with "Ask an agent".
class AlignmentHints {
  /// The choices ticked under "What's different about this recording?".
  final Set<RecordingDifference> differences;

  /// "It starts or stops partway": the first and last bars it plays, by the
  /// score's bar numbers; null where it doesn't.
  final int? startBar;
  final int? endBar;

  /// "It plays the parts in another order", in their words ("A B A").
  final String? order;

  /// "Something else", in their words.
  final String? notes;

  /// The answers to the sound questions asked before sharing with an agent,
  /// by [SoundQuestion.id]: the chosen answer, or free text.
  final Map<String, String> sound;

  const AlignmentHints({
    this.differences = const {},
    this.startBar,
    this.endBar,
    this.order,
    this.notes,
    this.sound = const {},
  });

  static const none = AlignmentHints();

  bool get isEmpty =>
      differences.isEmpty &&
      startBar == null &&
      endBar == null &&
      _blank(order) &&
      _blank(notes) &&
      sound.isEmpty;

  static bool _blank(String? s) => s == null || s.trim().isEmpty;

  bool has(RecordingDifference d) => differences.contains(d);

  /// With [d] ticked or not. Skipping the repeats and playing one part a
  /// different number of times are both answers about the same counts, so
  /// ticking either unticks the other.
  AlignmentHints toggled(RecordingDifference d, bool on) {
    final next = Set<RecordingDifference>.of(differences);
    if (on) {
      next.add(d);
      if (d == RecordingDifference.skipsRepeats) {
        next.remove(RecordingDifference.partCount);
      }
      if (d == RecordingDifference.partCount) {
        next.remove(RecordingDifference.skipsRepeats);
      }
    } else {
      next.remove(d);
    }
    return copyWith(differences: next);
  }

  AlignmentHints copyWith({
    Set<RecordingDifference>? differences,
    int? Function()? startBar,
    int? Function()? endBar,
    String? Function()? order,
    String? Function()? notes,
    Map<String, String>? sound,
  }) =>
      AlignmentHints(
        differences: differences ?? this.differences,
        startBar: startBar != null ? startBar() : this.startBar,
        endBar: endBar != null ? endBar() : this.endBar,
        order: order != null ? order() : this.order,
        notes: notes != null ? notes() : this.notes,
        sound: sound ?? this.sound,
      );

  /// With the [question]'s answer set, or cleared by null or blank text.
  AlignmentHints withSound(String question, String? answer) {
    final next = Map<String, String>.of(sound);
    if (answer == null || answer.trim().isEmpty) {
      next.remove(question);
    } else {
      next[question] = answer;
    }
    return copyWith(sound: next);
  }

  /// What is kept: free text that is only spaces is dropped, and so are
  /// the follow-ups of a choice that is no longer ticked.
  AlignmentHints get tidied => AlignmentHints(
        differences: differences,
        startBar: has(RecordingDifference.partway) ? startBar : null,
        endBar: has(RecordingDifference.partway) ? endBar : null,
        order: has(RecordingDifference.order) && !_blank(order)
            ? order!.trim()
            : null,
        notes: has(RecordingDifference.other) && !_blank(notes)
            ? notes!.trim()
            : null,
        sound: sound,
      );

  Map<String, dynamic> toJson() => {
        if (differences.isNotEmpty)
          'differences': [
            for (final d in RecordingDifference.values)
              if (differences.contains(d)) d.name,
          ],
        'startBar': ?startBar,
        'endBar': ?endBar,
        'order': ?order,
        'notes': ?notes,
        if (sound.isNotEmpty) 'sound': sound,
      };

  /// Null for nothing, or for anything that isn't a map; unknown choices
  /// (from a newer build) are skipped.
  static AlignmentHints? fromJson(Object? json) {
    if (json is! Map) return null;
    final diffs = json['differences'];
    final sound = json['sound'];
    final hints = AlignmentHints(
      differences: {
        if (diffs is List)
          for (final name in diffs)
            ...RecordingDifference.values.where((d) => d.name == name),
      },
      startBar: (json['startBar'] as num?)?.toInt(),
      endBar: (json['endBar'] as num?)?.toInt(),
      order: json['order'] is String ? json['order'] as String : null,
      notes: json['notes'] is String ? json['notes'] as String : null,
      sound: {
        if (sound is Map)
          for (final e in sound.entries)
            if (e.key is String && e.value is String)
              e.key as String: e.value as String,
      },
    );
    return hints.isEmpty ? null : hints;
  }

  @override
  bool operator ==(Object other) =>
      other is AlignmentHints &&
      _setEq(other.differences, differences) &&
      other.startBar == startBar &&
      other.endBar == endBar &&
      other.order == order &&
      other.notes == notes &&
      _mapEq(other.sound, sound);

  @override
  int get hashCode => Object.hash(
      Object.hashAllUnordered(differences),
      startBar,
      endBar,
      order,
      notes,
      Object.hashAllUnordered(sound.entries.map((e) => '${e.key}=${e.value}')));

  static bool _setEq<T>(Set<T> a, Set<T> b) =>
      a.length == b.length && a.containsAll(b);

  static bool _mapEq(Map<String, String> a, Map<String, String> b) =>
      a.length == b.length && a.entries.every((e) => b[e.key] == e.value);
}

/// The choices under "What's different about this recording?", in the
/// order they are shown.
enum RecordingDifference {
  skipsRepeats('It skips the repeats', 'Plays straight through, no going back'),
  wholeMore('It plays the whole tune more than once',
      'e.g. once to listen, once to play along'),
  partCount('It plays one part more or fewer times',
      'A repeat taken once, or three times'),
  partway('It starts or stops partway',
      'Just the B part, or stops before the end'),
  order('It plays the parts in another order',
      'A B A, or goes back to the start'),
  other('Something else', 'Tell us in your own words');

  const RecordingDifference(this.label, this.example);
  final String label;
  final String example;
}

/// A question about a recording's sound, asked before sharing it with an
/// agent (docs/plan.md §10.3). Its answer goes to the agent in the
/// question's own words.
class SoundQuestion {
  final String id;
  final String question;
  final List<String> answers;

  /// Whether the answer is typed rather than chosen.
  final bool freeText;
  final String? hint;

  const SoundQuestion(this.id, this.question,
      {this.answers = const [], this.freeText = false, this.hint});

  static const all = [
    SoundQuestion('players', "Who's playing?", answers: [
      'Just the tune',
      'The tune with piano',
      'A band or orchestra',
      'Several players together',
      'Only the accompaniment',
    ]),
    SoundQuestion('key', 'Is it in the same key as the score?',
        answers: ['Yes', 'No, higher', 'No, lower', 'Not sure']),
    SoundQuestion('intro', 'Is there an introduction before the tune?',
        answers: ['No', 'Yes, music', 'Yes, talking']),
    SoundQuestion('tempo', 'Does it keep a steady speed?', answers: [
      'Steady',
      'Slows at the end',
      'Pauses on held notes',
      'Free, like singing',
    ]),
    SoundQuestion('gaps', 'Is there a gap between the times through?',
        answers: ['No', 'A pause', 'Someone talks', 'An interlude']),
    SoundQuestion('wrong', 'Where does it go wrong?',
        freeText: true, hint: 'e.g. bars 14–20, or from about 0:45'),
  ];
}
