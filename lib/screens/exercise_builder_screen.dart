import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:musicxml_tools/musicxml_tools.dart';

import '../models/instrument_profile.dart';
import '../models/piece.dart';
import '../models/piece_filter.dart';
import '../services/exercises.dart';
import '../services/piece_list_providers.dart';
import '../services/providers.dart';
import 'piece_detail_screen.dart';

/// Opens the builder for a new exercise, or with [piece] and its [recipe]
/// to change that one.
Future<void> showExerciseBuilder(BuildContext context,
    {Piece? piece, ExerciseRecipe? recipe}) =>
    Navigator.of(context).push(MaterialPageRoute<void>(
      builder: (_) => ExerciseBuilderScreen(piece: piece, initial: recipe),
    ));

/// Saves the starter exercises for the instrument being played
/// ([starterRecipes]) and shows the Exercises tab.
Future<void> makeStarterExercises(WidgetRef ref) async {
  final profile = ref.read(instrumentProfileProvider);
  for (final r in starterRecipes(profile)) {
    await saveExercise(ref, profile, r);
  }
  ref.invalidate(piecesProvider);
  final f = ref.read(pieceFilterProvider.notifier);
  f.state = f.state.copyWith(tab: PieceTab.exercises);
}

/// Makes an exercise (plan.md §8, Phase 5): a scale, an arpeggio or one
/// note, in a key and over the octaves the instrument has, with a rhythm on
/// every note. Saving makes an ordinary piece, so it plays, loops, shows
/// fingerings and tab like any tune; changing one later rebuilds its notes.
class ExerciseBuilderScreen extends ConsumerStatefulWidget {
  const ExerciseBuilderScreen({super.key, this.piece, this.initial});

  /// The exercise being changed; null for a new one.
  final Piece? piece;
  final ExerciseRecipe? initial;

  @override
  ConsumerState<ExerciseBuilderScreen> createState() =>
      _ExerciseBuilderScreenState();
}

class _ExerciseBuilderScreenState extends ConsumerState<ExerciseBuilderScreen> {
  late InstrumentProfile _profile;
  late ExerciseInstrument _inst;
  late ExerciseRecipe _recipe;
  bool _saving = false;

  @override
  void initState() {
    super.initState();
    _profile = ref.read(instrumentProfileProvider);
    _inst = exerciseInstrumentOf(_profile);
    final start = widget.initial?.copyWith(instrument: _profile.id) ??
        (starterRecipes(_profile).firstOrNull ??
            ExerciseRecipe(kind: ExerciseKind.scale, instrument: _profile.id));
    _recipe = _settle(start);
  }

  bool _fits(ExerciseRecipe r) => ExerciseGenerator.fits(r, _inst);

  /// [r] moved to something that fits: one octave if two don't, the first
  /// key that fits if this one doesn't, the first note for one note, and a
  /// rhythm this instrument is offered.
  ExerciseRecipe _settle(ExerciseRecipe r) {
    final rhythms = rhythmsFor(_profile);
    if (!rhythms.any((x) => x.id == r.rhythm)) {
      r = r.copyWith(rhythm: rhythms.first.id);
    }
    // An arpeggio's triad is the same in every minor form.
    if (r.kind == ExerciseKind.arpeggio && r.form.isMinor) {
      r = r.copyWith(form: ScaleForm.naturalMinor);
    }
    if (r.kind == ExerciseKind.oneNote) {
      final notes = oneNoteChoices(_profile);
      if (!notes.contains(r.note) && notes.isNotEmpty) {
        r = r.copyWith(note: notes[notes.length > 1 ? notes.length - 2 : 0]);
      }
      return r;
    }
    if (_fits(r)) return r;
    if (r.octaves == 2 && _fits(r.copyWith(octaves: 1))) {
      return r.copyWith(octaves: 1);
    }
    for (final t in _tonics(r.form)) {
      for (final o in [r.octaves, 1]) {
        final c = r.copyWith(tonic: t, octaves: o);
        if (_fits(c)) return c;
      }
    }
    return r;
  }

  static List<String> _tonics(ScaleForm form) => form.isMinor
      ? ExerciseGenerator.minorTonics
      : ExerciseGenerator.majorTonics;

  void _set(ExerciseRecipe r) => setState(() => _recipe = _settle(r));

  Future<void> _save() async {
    if (_saving || !_fits(_recipe)) return;
    setState(() => _saving = true);
    final navigator = Navigator.of(context);
    final messenger = ScaffoldMessenger.maybeOf(context);
    try {
      final editing = widget.piece;
      if (editing != null) {
        final updated =
            await rebuildExercise(ref, _profile, editing, _recipe);
        // Changed from the piece screen: show the new notes there. From the
        // list's menu nothing is selected, and nothing should be.
        if (ref.read(selectedPieceProvider)?.id == editing.id) {
          ref.read(selectedPieceProvider.notifier).state = updated;
        }
        ref.invalidate(piecesProvider);
        ref.invalidate(pieceMusicXmlProvider);
        navigator.pop();
        return;
      }
      final piece = await saveExercise(ref, _profile, _recipe);
      ref.invalidate(piecesProvider);
      final f = ref.read(pieceFilterProvider.notifier);
      f.state = f.state.copyWith(tab: PieceTab.exercises);
      ref.read(selectedPieceProvider.notifier).state = piece;
      ref.read(measureSelectionProvider.notifier).state = null;
      navigator.pushReplacement(
        MaterialPageRoute(builder: (_) => const PieceDetailScreen()),
      );
    } catch (e) {
      if (!mounted) return;
      setState(() => _saving = false);
      messenger?.showSnackBar(
          SnackBar(content: Text('Could not make the exercise: $e')));
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final r = _recipe;
    final oneNote = r.kind == ExerciseKind.oneNote;
    final rhythms = rhythmsFor(_profile);
    final editing = widget.piece != null;

    Widget header(String text) => Padding(
          padding: const EdgeInsets.only(top: 20, bottom: 8),
          child: Text(text, style: theme.textTheme.titleSmall),
        );

    return Scaffold(
      appBar: AppBar(
          title: Text(editing ? 'Change exercise' : 'New exercise')),
      body: SafeArea(
        child: Column(
          children: [
            Expanded(
              child: ListView(
                key: const ValueKey('exercise_builder_list'),
                padding: const EdgeInsets.fromLTRB(16, 8, 16, 16),
                children: [
                  Text('For ${_profile.displayName.toLowerCase()}',
                      style: theme.textTheme.bodySmall
                          ?.copyWith(color: theme.hintColor)),
                  const SizedBox(height: 8),
                  SegmentedButton<ExerciseKind>(
                    key: const ValueKey('exercise_kind'),
                    showSelectedIcon: false,
                    segments: [
                      for (final k in ExerciseKind.values)
                        ButtonSegment(
                            value: k,
                            label: Text(k.label,
                                key: ValueKey('exercise_kind_${k.name}'))),
                    ],
                    selected: {r.kind},
                    onSelectionChanged: (s) => _set(r.copyWith(kind: s.single)),
                  ),
                  if (!oneNote) ..._keyControls(r, header),
                  if (oneNote) ...[
                    header('Note'),
                    Wrap(
                      spacing: 8,
                      runSpacing: 4,
                      children: [
                        for (final m in oneNoteChoices(_profile))
                          ChoiceChip(
                            key: ValueKey('exercise_note_$m'),
                            label: Text(_noteLabel(m)),
                            selected: r.note == m,
                            onSelected: (_) => _set(r.copyWith(note: m)),
                          ),
                      ],
                    ),
                  ],
                  header('Rhythm'),
                  for (final group in RhythmGroup.values)
                    if (rhythms.any((x) => x.group == group)) ...[
                      if (group != RhythmGroup.plain)
                        Padding(
                          padding: const EdgeInsets.only(top: 8, bottom: 2),
                          child: Text(group.label,
                              style: theme.textTheme.labelMedium
                                  ?.copyWith(color: theme.hintColor)),
                        ),
                      for (final x in rhythms.where((x) => x.group == group))
                        ListTile(
                          key: ValueKey('exercise_rhythm_${x.id}'),
                          contentPadding: EdgeInsets.zero,
                          dense: true,
                          visualDensity: VisualDensity.compact,
                          leading: Icon(r.rhythm == x.id
                              ? Icons.radio_button_checked
                              : Icons.radio_button_unchecked),
                          title: Text(x.words),
                          subtitle: Text(x.notation),
                          onTap: () => _set(r.copyWith(rhythm: x.id)),
                        ),
                    ],
                ],
              ),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 4, 16, 16),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Text(
                    _fits(r)
                        ? ExerciseGenerator.title(r, _inst)
                        : 'That doesn’t fit the ${_profile.displayName.toLowerCase()}’s range.',
                    key: const ValueKey('exercise_preview_title'),
                    textAlign: TextAlign.center,
                    style: theme.textTheme.bodyMedium,
                  ),
                  const SizedBox(height: 8),
                  _saving
                      ? const Center(child: CircularProgressIndicator.adaptive())
                      : FilledButton.icon(
                          key: const ValueKey('exercise_make_button'),
                          onPressed: _fits(r) ? _save : null,
                          icon: const Icon(Icons.fitness_center),
                          label: Text(editing ? 'Save' : 'Make exercise'),
                        ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  List<Widget> _keyControls(
      ExerciseRecipe r, Widget Function(String) header) {
    final minor = r.form.isMinor;
    return [
      header('Key'),
      SegmentedButton<bool>(
        key: const ValueKey('exercise_mode'),
        showSelectedIcon: false,
        segments: const [
          ButtonSegment(value: false, label: Text('Major')),
          ButtonSegment(
              value: true,
              label: Text('Minor', key: ValueKey('exercise_mode_minor'))),
        ],
        selected: {minor},
        onSelectionChanged: (s) {
          if (s.single == minor) return;
          // The relative key, so the signature the player knows stays.
          final tonics = _tonics(r.form);
          final i = tonics.indexOf(r.tonic);
          final other = s.single
              ? ExerciseGenerator.minorTonics
              : ExerciseGenerator.majorTonics;
          _set(r.copyWith(
            form: s.single ? ScaleForm.naturalMinor : ScaleForm.major,
            tonic: i >= 0 ? other[i] : other.first,
          ));
        },
      ),
      const SizedBox(height: 8),
      Wrap(
        spacing: 6,
        runSpacing: 2,
        children: [
          for (final t in _tonics(r.form))
            ChoiceChip(
              key: ValueKey('exercise_tonic_$t'),
              label: Text(ExerciseGenerator.displayTonic(t)),
              selected: r.tonic == t,
              onSelected: _fits(r.copyWith(tonic: t, octaves: 1))
                  ? (_) => _set(r.copyWith(tonic: t))
                  : null,
            ),
        ],
      ),
      if (minor && r.kind == ExerciseKind.scale) ...[
        const SizedBox(height: 8),
        SegmentedButton<ScaleForm>(
          key: const ValueKey('exercise_minor_form'),
          showSelectedIcon: false,
          segments: const [
            ButtonSegment(value: ScaleForm.naturalMinor, label: Text('Natural')),
            ButtonSegment(
                value: ScaleForm.harmonicMinor,
                label: Text('Harmonic', key: ValueKey('exercise_form_harmonic'))),
            ButtonSegment(
                value: ScaleForm.melodicMinor,
                label: Text('Melodic', key: ValueKey('exercise_form_melodic'))),
          ],
          selected: {r.form},
          onSelectionChanged: (s) => _set(r.copyWith(form: s.single)),
        ),
      ],
      header('Octaves'),
      SegmentedButton<int>(
        key: const ValueKey('exercise_octaves'),
        showSelectedIcon: false,
        segments: [
          const ButtonSegment(value: 1, label: Text('1 octave')),
          ButtonSegment(
              value: 2,
              enabled: _fits(r.copyWith(octaves: 2)),
              label: const Text('2 octaves',
                  key: ValueKey('exercise_octaves_2'))),
        ],
        selected: {r.octaves},
        onSelectionChanged: (s) => _set(r.copyWith(octaves: s.single)),
      ),
    ];
  }

  String _noteLabel(int midi) {
    final open = _profile.openMidi.indexOf(midi);
    if (open >= 0) return 'Open ${_profile.strings[open]}';
    final s = ExerciseGenerator.spellAlone(midi);
    return '${s.step}${s.alter == 1 ? '♯' : ''}${s.octave}';
  }
}
