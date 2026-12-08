import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:musicxml_tools/musicxml_tools.dart' show ChordSuggester;

import '../models/chord_palette.dart' show chordLabelText;
import '../services/chord_analysis.dart';
import '../services/chord_melody.dart';
import '../services/chord_melody_providers.dart';
import '../services/fingering_annotation_builder.dart' show noteNameOf;
import '../services/midi_generator.dart' show HighlightEvent;
import '../services/providers.dart';
import '../services/wind_fingering.dart';
import '../ui/adaptive/adaptive.dart' show appSelectionHaptic;
import 'chord_diagram.dart';
import 'chord_swatch.dart';

/// The chord-melody panel's width, in logical pixels.
const double chordMelodyPanelWidth = 170;

/// The mandolin's side panel in landscape: a chord or double stop to play
/// under the current note, with that note on top.
///
/// Three bands, top to bottom: the shape to play (the easiest, or the one
/// picked for this note), the other shapes to pick from (hideable), and the
/// next chord spot, pinned at the bottom. Every downbeat is a spot ("Chord
/// here"); any other note can be tapped for its shapes too ("Chord option").
///
/// The current note is the one [focusIndex] gives, as for the wind panel:
/// the playing note while the player runs, else the tapped one.
class ChordMelodyPanel extends ConsumerWidget {
  final ValueListenable<HighlightEvent?> highlight;
  final List<HighlightEvent> Function() events;

  const ChordMelodyPanel({
    super.key = const ValueKey('chord_melody_panel'),
    required this.highlight,
    required this.events,
  });

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final parsed = ref.watch(parsedPieceProvider).valueOrNull;
    final tapped = ref.watch(fingeringFocusProvider);
    final sel = ref.watch(measureSelectionProvider);
    final spots = ref.watch(chordMelodySpotsProvider);
    final scheme = Theme.of(context).colorScheme;
    return DecoratedBox(
      decoration: BoxDecoration(
        color: scheme.surfaceContainerLow,
        border: Border(left: BorderSide(color: scheme.outlineVariant)),
      ),
      child: parsed == null
          ? const SizedBox.expand()
          : ValueListenableBuilder<HighlightEvent?>(
              valueListenable: highlight,
              builder: (context, playing, _) {
                final order = playingOrder(parsed, events());
                final i = focusIndex(order,
                    playing: playing,
                    tapped: tapped,
                    selection: sel == null
                        ? null
                        : (
                            startMeasure: sel.startMeasure,
                            startNote: sel.startNote,
                            endMeasure: sel.endMeasure,
                            startPerf: sel.startPerf,
                          ));
                if (i == null) return const SizedBox.expand();
                bool isSpot(PlayedNote n) =>
                    spots.contains((n.measureNumber, n.noteIndex));
                PlayedNote? next;
                for (var j = i + 1; j < order.length; j++) {
                  if (isSpot(order[j])) {
                    next = order[j];
                    break;
                  }
                }
                return _PanelBody(
                    current: order[i],
                    spot: isSpot(order[i]),
                    next: next,
                    stopped: playing == null);
              },
            ),
    );
  }
}

class _PanelBody extends ConsumerWidget {
  final PlayedNote current;
  final bool spot;
  final PlayedNote? next;

  /// Nothing is playing: the panel is for looking things up, so it offers
  /// the bar's notes as chips ([_NoteChips]).
  final bool stopped;

  const _PanelBody(
      {required this.current, required this.spot, this.next, this.stopped = true});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final muted = scheme.onSurfaceVariant;
    final at = (current.measureNumber, current.noteIndex);
    final choices = ref.watch(chordMelodyChoicesProvider(at));
    final prefs = ref.watch(chordMelodyPrefProvider);
    final showOthers = ref.watch(chordMelodyShowOthersProvider);
    final vs = choices.voicings;
    final chosen = chosenVoicing(vs, prefs, at.$1, at.$2);
    final picked = chosen != null && chosen.key != vs.first.key;

    void pick(MelodyVoicing v) {
      appSelectionHaptic();
      final key = chordMelodyPrefKey(at.$1, at.$2);
      final map = {...ref.read(chordMelodyPrefProvider)};
      // Back to the easiest is no choice at all: the default can improve.
      if (v.key == vs.first.key) {
        map.remove(key);
      } else {
        map[key] = v.key;
      }
      ref.read(chordMelodyPrefProvider.notifier).state = map;
    }

    final label = theme.textTheme.labelSmall
        ?.copyWith(color: muted, letterSpacing: 0.6);

    return Padding(
      padding: const EdgeInsets.fromLTRB(8, 6, 8, 6),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (stopped) ...[
            _NoteChips(measure: current.measureNumber, current: current.noteIndex),
            const SizedBox(height: 6),
          ],
          // ── top: the shape to play ──
          Row(
            children: [
              Expanded(
                child: Text(noteNameOf(current.pitch),
                    key: const ValueKey('chord_melody_note'),
                    style: theme.textTheme.headlineSmall
                        ?.copyWith(fontWeight: FontWeight.w800, height: 1.0)),
              ),
              _Badge(
                  spot: spot,
                  onTap: () {
                    appSelectionHaptic();
                    toggleChordMelodySpot(ref, at.$1, at.$2);
                  }),
            ],
          ),
          const SizedBox(height: 4),
          if (chosen == null)
            Text('No shape under this note',
                style: theme.textTheme.bodySmall?.copyWith(color: muted))
          else ...[
            Text(picked ? 'YOUR PICK' : 'SUGGESTED · EASIEST',
                style: label?.copyWith(
                    color: scheme.primary, fontWeight: FontWeight.w700)),
            const SizedBox(height: 2),
            Row(children: [
              if (chosen.chord case final c?)
                Flexible(
                  flex: 0,
                  child: FittedBox(
                    fit: BoxFit.scaleDown,
                    child: ChordNamePill(c,
                        key: const ValueKey('chord_melody_chord')),
                  ),
                ),
              if (_detail(chosen, choices.inEffect) case final d?)
                Flexible(
                  child: Padding(
                    padding: const EdgeInsets.only(left: 6),
                    child: Text(d,
                        overflow: TextOverflow.ellipsis,
                        style: theme.textTheme.labelSmall?.copyWith(color: muted)),
                  ),
                ),
            ]),
            const SizedBox(height: 4),
            LayoutBuilder(
              builder: (context, c) => ChordDiagram(
                chosen.shape,
                width: c.maxWidth,
                height: 72,
                melodyString: chosen.melodyString,
                showName: false,
                fretboard: true,
                fretNumbers: true,
              ),
            ),
          ],
          const SizedBox(height: 4),
          // ── middle: the other shapes, hideable ──
          if (vs.length > 1)
            InkWell(
              key: const ValueKey('chord_melody_toggle'),
              onTap: () => ref
                  .read(chordMelodyShowOthersProvider.notifier)
                  .state = !showOthers,
              child: Container(
                decoration: BoxDecoration(
                    border: Border(top: BorderSide(color: scheme.outlineVariant))),
                padding: const EdgeInsets.only(top: 5, bottom: 3),
                child: Row(children: [
                  Expanded(
                      child: Text('OTHER SHAPES (${vs.length - 1})',
                          maxLines: 1, overflow: TextOverflow.ellipsis, style: label)),
                  Text(showOthers ? 'Hide ▾' : 'Show ▸', maxLines: 1, style: label),
                ]),
              ),
            ),
          Expanded(
            child: !showOthers || vs.length < 2
                ? const SizedBox.shrink()
                : LayoutBuilder(builder: (context, c) {
                    final w = (c.maxWidth - 4) / 2;
                    return SingleChildScrollView(
                      child: Wrap(
                        spacing: 4,
                        runSpacing: 4,
                        children: [
                          for (final v in vs)
                            _Alternative(
                              voicing: v,
                              width: w,
                              selected: v.key == chosen?.key,
                              onTap: () => pick(v),
                            ),
                        ],
                      ),
                    );
                  }),
          ),
          // ── bottom: the next chord spot ──
          _NextSpot(next: next),
        ],
      ),
    );
  }

  /// "passing" for a chord other than the one in effect; a double stop's
  /// interval.
  static String? _detail(MelodyVoicing v, String? inEffect) {
    final passing = inEffect != null && v.chord != inEffect;
    final parts = [?v.intervalName, if (passing) 'passing'];
    return parts.isEmpty ? null : parts.join(' · ');
  }
}

/// "Chord here" on a chord spot, "+ Chord" elsewhere: a switch that makes
/// the note a spot, or takes the spot away.
class _Badge extends StatelessWidget {
  final bool spot;
  final VoidCallback onTap;
  const _Badge({required this.spot, required this.onTap});

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    return Semantics(
      button: true,
      toggled: spot,
      label: 'Chord here',
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(8),
        child: _badgeBox(theme, scheme)));
  }

  Widget _badgeBox(ThemeData theme, ColorScheme scheme) {
    return Container(
      key: ValueKey(spot ? 'chord_melody_spot' : 'chord_melody_option'),
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
      decoration: BoxDecoration(
        color: spot ? scheme.tertiary : null,
        border: spot ? null : Border.all(color: scheme.outlineVariant),
        borderRadius: BorderRadius.circular(8),
      ),
      child: Text(spot ? 'CHORD HERE ✓' : '+ CHORD HERE',
          style: theme.textTheme.labelSmall?.copyWith(
              fontSize: 9,
              fontWeight: FontWeight.w700,
              letterSpacing: 0.5,
              color: spot ? scheme.onTertiary : scheme.onSurfaceVariant)),
    );
  }
}

class _Alternative extends StatelessWidget {
  final MelodyVoicing voicing;
  final double width;
  final bool selected;
  final VoidCallback onTap;

  const _Alternative({
    required this.voicing,
    required this.width,
    required this.selected,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final name = voicing.chord ?? '';
    return Semantics(
      button: true,
      selected: selected,
      label: '$name ${voicing.intervalName ?? 'chord'}',
      child: InkWell(
        key: ValueKey('chord_melody_alt_${voicing.key}'),
        onTap: onTap,
        borderRadius: BorderRadius.circular(6),
        child: Container(
          width: width,
          padding: const EdgeInsets.fromLTRB(2, 3, 2, 1),
          decoration: BoxDecoration(
            color: scheme.surface,
            borderRadius: BorderRadius.circular(6),
            border: Border.all(
                color: selected ? scheme.primary : scheme.outlineVariant,
                width: selected ? 2 : 1),
          ),
          child: Column(children: [
            ChordDiagram(voicing.shape,
                width: width - 6,
                height: 28,
                melodyString: voicing.melodyString,
                showName: false,
                fretboard: true),
            const SizedBox(height: 2),
            FittedBox(
              fit: BoxFit.scaleDown,
              child: Row(mainAxisSize: MainAxisSize.min, children: [
                if (voicing.chord case final c?) ChordNamePill(c, height: 15),
                if (voicing.isDoubleStop)
                  Text(' ·2',
                      style: theme.textTheme.labelSmall
                          ?.copyWith(fontWeight: FontWeight.w600, fontSize: 10)),
              ]),
            ),
          ]),
        ),
      ),
    );
  }
}

class _NextSpot extends ConsumerWidget {
  final PlayedNote? next;
  const _NextSpot({required this.next});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final muted = scheme.onSurfaceVariant;
    final n = next;
    MelodyVoicing? v;
    if (n != null) {
      final vs = ref
          .watch(chordMelodyChoicesProvider((n.measureNumber, n.noteIndex)))
          .voicings;
      v = chosenVoicing(
          vs, ref.watch(chordMelodyPrefProvider), n.measureNumber, n.noteIndex);
    }
    return Container(
      key: const ValueKey('chord_melody_next'),
      decoration: BoxDecoration(
          border: Border(top: BorderSide(color: scheme.outlineVariant))),
      padding: const EdgeInsets.only(top: 5),
      child: Row(children: [
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(n == null ? 'Last chord' : 'Next chord · bar ${n.measureNumber}',
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: theme.textTheme.labelSmall?.copyWith(color: muted)),
              if (v?.chord case final c?) ...[
                const SizedBox(height: 2),
                FittedBox(
                    fit: BoxFit.scaleDown, child: ChordNamePill(c, height: 16)),
              ],
            ],
          ),
        ),
        if (v != null)
          ChordDiagram(v.shape,
              width: 62,
              height: 26,
              melodyString: v.melodyString,
              showName: false,
                fretboard: true),
      ]),
    );
  }
}

/// A chord's name as the staff's chord lane and the "New chords" footer
/// write it: the name-first pill (`E (V)`) in the degree's colour
/// ([ChordAnalysis]), so a shape in the panel reads as the same chord as
/// its bar on the staff. A chord outside the key gets the plain pill.
class ChordNamePill extends ConsumerWidget {
  final String chord;
  final double height;

  const ChordNamePill(this.chord, {super.key, this.height = 22});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final parsed = ref.watch(parsedPieceProvider).valueOrNull;
    final a = parsed == null
        ? null
        : ChordAnalysis.analyze(
            keyFifths: parsed.keyFifths,
            keyMode: ChordSuggester.melodyMode(parsed),
            chordName: chord,
          );
    return ChordPill(
      label: chordLabelText(chord, a?.roman),
      degree: a?.degreeIndex,
      minor: a?.minorQuality ?? false,
      height: height,
    );
  }
}

/// The current bar's notes as chips, while stopped: tap one to look at its
/// shapes (and see it outlined on the score). A chord spot is marked ▲; the
/// note the panel is on is ringed. A bar can have any number of spots.
class _NoteChips extends ConsumerWidget {
  final int measure;
  final int current;

  const _NoteChips({required this.measure, required this.current});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final parsed = ref.watch(parsedPieceProvider).valueOrNull;
    if (parsed == null) return const SizedBox.shrink();
    final notes = chordMelodyBarNotes(parsed, measure);
    final spots = ref.watch(chordMelodySpotsProvider);
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    return Column(
      key: const ValueKey('chord_melody_chips'),
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text('BAR $measure',
            style: theme.textTheme.labelSmall?.copyWith(
                color: scheme.onSurfaceVariant, letterSpacing: 0.6, fontSize: 9)),
        const SizedBox(height: 3),
        // One row, scrolling sideways in a bar of quick notes, so the
        // shapes below never move down.
        SingleChildScrollView(
          scrollDirection: Axis.horizontal,
          child: Row(
          spacing: 3,
          children: [
            for (final (:index, :note) in notes)
              _NoteChip(
                key: ValueKey('chord_melody_chip_${measure}_$index'),
                name: noteNameOf(note.pitch),
                spot: spots.contains((measure, index)),
                selected: index == current,
                onTap: () {
                  appSelectionHaptic();
                  ref.read(fingeringFocusProvider.notifier).state =
                      (measure: measure, note: index);
                },
              ),
          ],
        ),
        ),
      ],
    );
  }
}

class _NoteChip extends StatelessWidget {
  final String name;
  final bool spot;
  final bool selected;
  final VoidCallback onTap;

  const _NoteChip({
    super.key,
    required this.name,
    required this.spot,
    required this.selected,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    return Semantics(
      button: true,
      selected: selected,
      label: spot ? '$name, chord here' : name,
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(6),
        child: Container(
          constraints: const BoxConstraints(minWidth: 30, minHeight: 30),
          alignment: Alignment.center,
          padding: const EdgeInsets.symmetric(horizontal: 5),
          decoration: BoxDecoration(
            color: spot ? scheme.tertiaryContainer : scheme.surface,
            borderRadius: BorderRadius.circular(6),
            border: Border.all(
                color: selected ? scheme.tertiary : scheme.outlineVariant,
                width: selected ? 2 : 1),
          ),
          child: Text(spot ? '$name▲' : name,
              style: theme.textTheme.labelMedium?.copyWith(
                  fontWeight: FontWeight.w700,
                  color: spot ? scheme.onTertiaryContainer : scheme.onSurface)),
        ),
      ),
    );
  }
}
