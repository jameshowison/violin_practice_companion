import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:musicxml_tools/musicxml_tools.dart';

import '../services/providers.dart';

/// Opens the lyrics editor on the selected piece (plan.md §8, Phase 4).
Future<void> showLyricsEditor(BuildContext context, WidgetRef ref) async {
  final piece = ref.read(selectedPieceProvider);
  if (piece == null) return;
  final xml = await ref.read(pieceRepositoryProvider).loadMusicXml(piece);
  if (!context.mounted) return;
  await Navigator.of(context).push(MaterialPageRoute<void>(
    builder: (_) => LyricsEditorScreen(sourceXml: xml),
  ));
}

/// Add or correct a verse of lyrics: type or paste the words, and see them
/// laid on the notes, one syllable to a note, held over ties and slurs.
/// A syllable in the wrong place is moved by tapping it and then a note,
/// by dragging it there, or by nudging it a note at a time; the words
/// after it follow. Saving writes that verse's `<lyric>`s and nothing else
/// ([LyricXmlInjector.setVerse]).
///
/// Works on the source score, so the note indices are the source's; the
/// note names shown are the view's (another key, another clef) where it
/// has the same notes.
///
/// A verse's text has one line per printed system when the score records
/// its systems (a scan does). While the line count matches, each line is
/// laid on its own system, so a word missing from one line moves only that
/// line, and a line that looks short for its notes is marked
/// ([LyricAligner.alignBySystem], [LyricAligner.shortfalls]). A score
/// with no printed systems uses its ABC lines instead.
///
/// More words than notes can't be saved, but they are still laid out as
/// far as they go, line by line where the lines match, with the words left
/// over shown after the line that runs over ([LyricAligner.fitting]).
class LyricsEditorScreen extends ConsumerStatefulWidget {
  final String sourceXml;

  /// Text to open verse 1 on in place of what the score has: the words a
  /// scan read off the page, OCR's extra text and all, for the player to
  /// tidy (plan.md §8, Phase 4.7).
  final String? initialText;

  const LyricsEditorScreen(
      {super.key, required this.sourceXml, this.initialText});

  @override
  ConsumerState<LyricsEditorScreen> createState() => _LyricsEditorScreenState();
}

class _LyricsEditorScreenState extends ConsumerState<LyricsEditorScreen> {
  late final ParsedPiece _source;
  late final List<LyricSlot> _slots;
  late final int _verseCount;

  /// The first slot of each printed system, or ABC line
  /// ([LyricAligner.systemStarts]).
  late final List<int> _systemStarts;
  final _text = TextEditingController();

  /// The text box's focus. While it has the keyboard, the box shrinks and
  /// a Done button shows, so the notes stay in sight on a small phone; a
  /// drag on the notes or a tap on one puts the keyboard away.
  final _textFocus = FocusNode();
  bool _typing = false;

  /// Note names as the player sees them, by slot key.
  late final Map<(int, int), String> _shownPitch;

  int _verse = 1;
  List<LyricToken> _tokens = const [];

  /// [_tokens] line by line, as typed.
  List<List<LyricToken>> _lines = const [];

  /// Whether the lines are laid each on its own system, and if so how many
  /// tokens each looks short by.
  bool _bySystem = false;
  List<int> _short = const [];

  /// How many tokens each line has beyond its notes, line by line.
  List<int> _over = const [];

  /// While the words don't fit ([_at] null): each token's slot as far as
  /// they go, null for those left over. Shown, not saved.
  List<int?> _preview = const [];
  Map<int, int> _pins = {};
  List<int>? _at;

  /// The token picked to move, if any.
  int? _selected;
  bool _dirty = false;
  bool _saving = false;

  @override
  void initState() {
    super.initState();
    _textFocus.addListener(() {
      if (_typing != _textFocus.hasFocus) {
        setState(() => _typing = _textFocus.hasFocus);
      }
    });
    _source = MusicXmlParser().parse(widget.sourceXml);
    _slots = LyricAligner.slots(_source);
    _verseCount = _source.verseCount;
    _systemStarts = LyricAligner.systemStarts(_slots);
    final view = ref.read(parsedPieceProvider).valueOrNull;
    final viewSlots = view == null ? null : LyricAligner.slots(view);
    final same = viewSlots != null && viewSlots.length == _slots.length;
    _shownPitch = {
      for (var j = 0; j < _slots.length; j++)
        _slots[j].key: _pitchName((same ? viewSlots[j] : _slots[j]).note.pitch),
    };
    final initial = widget.initialText;
    if (initial != null) {
      _loadText(1, initial);
    } else {
      final shown = ref.read(lyricVerseProvider);
      _load(shown != null && shown <= _verseCount ? shown : 1);
    }
  }

  @override
  void dispose() {
    _text.dispose();
    _textFocus.dispose();
    super.dispose();
  }

  static String _pitchName(String pitch) =>
      pitch.replaceAll(RegExp(r'-?\d+$'), '');

  /// Verse [verse] as it is written: every syllable pinned where it stands.
  void _load(int verse) {
    final e = LyricAligner.existing(_slots, verse);
    _verse = verse;
    _tokens = e.tokens;
    _pins = e.pins;
    // One line per printed system, so editing it keeps to the systems.
    final perSystem = [for (final _ in _systemStarts) <Lyric>[]];
    var system = 0;
    for (var k = 0; k < e.tokens.length; k++) {
      final slot = e.pins[k]!;
      while (system + 1 < _systemStarts.length &&
          _systemStarts[system + 1] <= slot) {
        system++;
      }
      perSystem[system].add(Lyric(e.tokens[k].text, syllabic: e.tokens[k].syllabic));
    }
    _text.text = e.tokens.isEmpty || _systemStarts.length < 2
        ? LyricText.format([
            for (final t in e.tokens) Lyric(t.text, syllabic: t.syllabic),
          ])
        : LyricText.formatLines(perSystem);
    _lines = LyricText.parseLines(_text.text);
    _selected = null;
    _dirty = false;
    _relay();
  }

  /// Verse [verse] as [text] would lay it, with nothing pinned: changed
  /// from what the score has unless the score already has exactly that.
  void _loadText(int verse, String text) {
    _verse = verse;
    _text.text = text;
    _lines = LyricText.parseLines(text);
    _tokens = [for (final l in _lines) ...l];
    _pins = {};
    _selected = null;
    _relay();
    final at = _at;
    final written = at != null &&
        _mapEquals(LyricAligner.lyricsAt(_tokens, at, _slots), {
          for (final s in _slots) s.key: ?s.note.lyrics[verse],
        });
    _dirty = !written;
  }

  static bool _mapEquals<K, V>(Map<K, V> a, Map<K, V> b) =>
      a.length == b.length &&
      a.entries.every((e) => b.containsKey(e.key) && b[e.key] == e.value);

  void _relay() {
    final bySystem =
        LyricAligner.alignBySystem(_lines, _slots, pins: _pins);
    _bySystem = bySystem != null;
    _at = bySystem ?? LyricAligner.alignRelaxed(_tokens, _slots, _pins);
    _preview = _at == null ? LyricAligner.fitting(_lines, _slots) : const [];
    // Words that don't fit are still shown line by line where they can be.
    if (_at == null &&
        _systemStarts.length >= 2 &&
        _lines.length == _systemStarts.length) {
      _bySystem = true;
    }
    _short = _bySystem
        ? LyricAligner.shortfalls(_lines, _slots) ?? const []
        : const [];
    _over = _systemStarts.length >= 2
        ? LyricAligner.overflows(_lines, _slots) ?? const []
        : const [];
  }

  void _onText(String text) {
    // A paste into an empty box is split into syllables at once; typing
    // arrives a letter at a time and is left alone.
    final pasted = _tokens.isEmpty &&
        !text.contains('-') &&
        text.trim().split(RegExp(r'\s+')).length >= 3;
    if (pasted) {
      final split = LyricText.hyphenate(text);
      _text.value = TextEditingValue(
          text: split,
          selection: TextSelection.collapsed(offset: split.length));
      text = split;
    }
    final lines = LyricText.parseLines(text);
    final next = [for (final l in lines) ...l];
    setState(() {
      _pins = LyricAligner.carryPins(_pins, _tokens, next);
      _tokens = next;
      _lines = lines;
      _selected = null;
      _dirty = true;
      _relay();
    });
  }

  void _hyphenate() {
    final split = LyricText.hyphenate(_text.text);
    if (split == _text.text) return;
    _text.text = split;
    _onText(split);
  }

  /// Puts token [k] on slot [slot] and lets the others fit round it: pins
  /// that would cross it are dropped. Moved later, the token before it is
  /// held where it is, so the gap opens just there: left free, the aligner
  /// would leave the cheapest note unsung instead, which may be bars back.
  void _move(int k, int slot) {
    if (slot < 0 || slot >= _slots.length) return;
    final at = _at;
    final before = k > 0 && at != null && at[k - 1] < slot ? at[k - 1] : null;
    setState(() {
      _pins = {
        for (final e in _pins.entries)
          if (e.key != k &&
              !(e.key < k && e.value >= slot) &&
              !(e.key > k && e.value <= slot))
            e.key: e.value,
        if (before != null && at![k] < slot) k - 1: before,
        k: slot,
      };
      _dirty = true;
      _relay();
    });
  }

  void _refit() => setState(() {
        _pins = {};
        _selected = null;
        _dirty = true;
        _relay();
      });

  Future<void> _save() async {
    final at = _at;
    if (at == null || _saving) return;
    final piece = ref.read(selectedPieceProvider);
    if (piece == null) return;
    setState(() => _saving = true);
    final messenger = ScaffoldMessenger.maybeOf(context);
    final navigator = Navigator.of(context);
    try {
      final lyrics = LyricAligner.lyricsAt(_tokens, at, _slots);
      final repo = ref.read(pieceRepositoryProvider);
      final xml = LyricXmlInjector.setVerse(
          await repo.loadMusicXml(piece), _verse, lyrics);
      final updated = await repo.writeEditedMusicXml(piece, xml);
      ref.read(selectedPieceProvider.notifier).state =
          updated.copyWith(sections: piece.sections);
      ref.invalidate(piecesProvider);
      ref.invalidate(pieceMusicXmlProvider);
      ref.read(lyricVerseProvider.notifier).state =
          lyrics.isEmpty ? null : _verse;
      _popClean(navigator);
      messenger?.showSnackBar(SnackBar(
          content: Text(lyrics.isEmpty
              ? 'Verse $_verse removed.'
              : 'Verse $_verse saved.')));
    } catch (e) {
      setState(() => _saving = false);
      messenger?.showSnackBar(
          SnackBar(content: Text('Could not save the lyrics: $e')));
    }
  }

  /// Leaves the screen with nothing left to save. [PopScope] reads
  /// `canPop` from the last build, so it must rebuild clean first.
  void _popClean(NavigatorState navigator) {
    if (mounted) setState(() => _dirty = false);
    WidgetsBinding.instance.addPostFrameCallback((_) => navigator.pop());
  }

  Future<bool> _confirmDiscard() async {
    if (!_dirty) return true;
    return await showDialog<bool>(
          context: context,
          builder: (c) => AlertDialog(
            title: const Text('Discard changes?'),
            content: Text('Verse $_verse has changes that are not saved.'),
            actions: [
              TextButton(
                  onPressed: () => Navigator.pop(c, false),
                  child: const Text('Keep editing')),
              TextButton(
                  key: const ValueKey('lyrics_discard'),
                  onPressed: () => Navigator.pop(c, true),
                  child: const Text('Discard')),
            ],
          ),
        ) ??
        false;
  }

  Future<void> _pickVerse(int verse) async {
    if (verse == _verse || !await _confirmDiscard()) return;
    setState(() => _load(verse));
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final syllables = _tokens.where((t) => t.isSyllable).length;
    final shortLines = _short.where((n) => n > 0).length;
    final overLines = [
      for (var l = 0; l < _over.length; l++)
        if (_over[l] > 0) l + 1,
    ];
    final leftOver = _preview.where((j) => j == null).length;
    final status = _at == null
        ? '${_tokens.length} words for ${_slots.length} notes: '
            '${_bySystem && overLines.isNotEmpty ? '${overLines.length == 1 ? 'line' : 'lines'} ${overLines.join(', ')} ${overLines.length == 1 ? 'runs' : 'run'} over' : '$leftOver left over'}.'
        : '$syllables syllables on ${_slots.length} notes'
            '${_bySystem ? ', line by line' : ''}'
            '${shortLines == 0 ? '' : ' · $shortLines ${shortLines == 1 ? 'line looks' : 'lines look'} short'}';
    return PopScope(
      canPop: !_dirty,
      onPopInvokedWithResult: (didPop, _) async {
        if (didPop) return;
        final navigator = Navigator.of(context);
        if (await _confirmDiscard()) _popClean(navigator);
      },
      child: Scaffold(
        appBar: AppBar(
          title: const Text('Lyrics'),
          actions: [
            TextButton(
              key: const ValueKey('lyrics_save'),
              onPressed: _at == null || _saving || !_dirty ? null : _save,
              child: const Text('Save'),
            ),
          ],
        ),
        body: SafeArea(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 8, 16, 0),
                child: Row(
                  children: [
                    DropdownButton<int>(
                      key: const ValueKey('lyrics_verse'),
                      value: _verse,
                      isDense: true,
                      items: [
                        for (var v = 1; v <= _verseCount; v++)
                          DropdownMenuItem(value: v, child: Text('Verse $v')),
                        DropdownMenuItem(
                          value: _verseCount + 1,
                          child: Text(_verseCount == 0
                              ? 'Verse 1'
                              : 'New verse (${_verseCount + 1})'),
                        ),
                      ],
                      onChanged: (v) => v == null ? null : _pickVerse(v),
                    ),
                    const Spacer(),
                    TextButton(
                      key: const ValueKey('lyrics_hyphenate'),
                      onPressed: _hyphenate,
                      child: const Text('Split syllables'),
                    ),
                    if (_typing)
                      TextButton(
                        key: const ValueKey('lyrics_done_typing'),
                        onPressed: _textFocus.unfocus,
                        child: const Text('Done'),
                      ),
                  ],
                ),
              ),
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 4, 16, 0),
                child: TextField(
                  key: const ValueKey('lyrics_text'),
                  controller: _text,
                  focusNode: _textFocus,
                  onChanged: _onText,
                  minLines: 2,
                  maxLines: _typing ? 3 : 6,
                  textCapitalization: TextCapitalization.sentences,
                  decoration: InputDecoration(
                    border: const OutlineInputBorder(),
                    isDense: true,
                    hintText: 'Type or paste the words',
                    helperText: _typing
                        ? null
                        : 'Syllables are split by -. _ holds a note, '
                            '* leaves one unsung.',
                    helperMaxLines: 2,
                  ),
                ),
              ),
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 4, 8, 0),
                child: Row(
                  children: [
                    Expanded(
                      child: Text(status,
                          key: const ValueKey('lyrics_status'),
                          style: theme.textTheme.bodySmall?.copyWith(
                              color: _at == null || shortLines > 0
                                  ? theme.colorScheme.error
                                  : theme.colorScheme.onSurfaceVariant)),
                    ),
                    if (_pins.isNotEmpty)
                      TextButton(
                        key: const ValueKey('lyrics_refit'),
                        onPressed: _refit,
                        child: const Text('Fit again'),
                      ),
                  ],
                ),
              ),
              const Divider(height: 8),
              Expanded(child: _notes(theme)),
              if (_selected != null && _at != null) _nudgeBar(theme),
            ],
          ),
        ),
      ),
    );
  }

  /// The piece's notes, bar by bar, each with the syllable it gets.
  Widget _notes(ThemeData theme) {
    final at = _at ?? _preview;
    final tokenAt = <int, int>{
      for (var k = 0; k < at.length; k++)
        if (at[k] != null) at[k]!: k,
    };
    // The tokens left over (words that don't fit), by line.
    final firstOfLine = <int>[];
    var count = 0;
    for (final l in _lines) {
      firstOfLine.add(count);
      count += l.length;
    }
    List<int> leftIn(int from, int to) => [
          for (var k = from; k < to && k < at.length; k++)
            if (at[k] == null) k,
        ];
    Widget leftOver(List<int> ks) => Padding(
          padding: const EdgeInsets.only(top: 6),
          child: Wrap(
            spacing: 4,
            runSpacing: 4,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              Text('Left over:',
                  style: theme.textTheme.labelMedium
                      ?.copyWith(color: theme.colorScheme.error)),
              for (final k in ks)
                Container(
                  key: ValueKey('lyrics_left_over_$k'),
                  padding:
                      const EdgeInsets.symmetric(horizontal: 4, vertical: 2),
                  decoration: BoxDecoration(
                    border: Border.all(color: theme.colorScheme.error),
                    borderRadius: BorderRadius.circular(6),
                  ),
                  child: Text(_tokens[k].label,
                      style: theme.textTheme.bodyMedium
                          ?.copyWith(color: theme.colorScheme.error)),
                ),
            ],
          ),
        );
    final bars = <int, List<int>>{};
    for (var j = 0; j < _slots.length; j++) {
      (bars[_slots[j].measureNumber] ??= []).add(j);
    }
    // Unsung notes after a syllable, up to the next: drawn held.
    final held = <int>{};
    int? lastSung;
    for (var j = 0; j < _slots.length; j++) {
      if (tokenAt.containsKey(j)) {
        lastSung = j;
      } else if (lastSung != null) {
        final k = tokenAt[lastSung]!;
        if (k + 1 < at.length) held.add(j);
      }
    }
    Widget barBox(int bar, List<int> js) => Container(
              padding: const EdgeInsets.fromLTRB(4, 2, 4, 4),
              decoration: BoxDecoration(
                border: Border.all(color: theme.colorScheme.outlineVariant),
                borderRadius: BorderRadius.circular(6),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text('$bar',
                      style: theme.textTheme.labelSmall?.copyWith(
                          color: theme.colorScheme.onSurfaceVariant)),
                  Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      for (final j in js)
                        _noteCell(theme, j, tokenAt[j], held.contains(j)),
                    ],
                  ),
                ],
              ),
            );
    Widget wrap(Iterable<MapEntry<int, List<int>>> entries) => Wrap(
          spacing: 6,
          runSpacing: 8,
          children: [for (final e in entries) barBox(e.key, e.value)],
        );
    if (!_bySystem) {
      final left = leftIn(0, at.length);
      return SingleChildScrollView(
        key: const ValueKey('lyrics_notes'),
        keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
        padding: const EdgeInsets.fromLTRB(12, 4, 12, 16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            wrap(bars.entries),
            if (left.isNotEmpty) leftOver(left),
          ],
        ),
      );
    }
    // Line by line: each system's bars under its line's number, marked
    // where the line looks short for its notes.
    int systemOf(int slot) {
      var l = 0;
      while (l + 1 < _systemStarts.length && _systemStarts[l + 1] <= slot) {
        l++;
      }
      return l;
    }

    final bySystem = <int, List<MapEntry<int, List<int>>>>{};
    for (final e in bars.entries) {
      (bySystem[systemOf(e.value.first)] ??= []).add(e);
    }
    return SingleChildScrollView(
      key: const ValueKey('lyrics_notes'),
      keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
      padding: const EdgeInsets.fromLTRB(12, 4, 12, 16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          for (final MapEntry(key: l, value: entries) in bySystem.entries) ...[
            Padding(
              padding: EdgeInsets.only(top: l == 0 ? 0 : 10, bottom: 4),
              child: Text.rich(
                key: ValueKey('lyrics_line_$l'),
                TextSpan(children: [
                  TextSpan(text: 'Line ${l + 1}'),
                  if (l < _over.length && _over[l] > 0)
                    TextSpan(
                      text: ' · ${_over[l]} over',
                      style: TextStyle(color: theme.colorScheme.error),
                    )
                  else if (l < _short.length && _short[l] > 0)
                    TextSpan(
                      text: ' · ${_short[l]} short',
                      style: TextStyle(color: theme.colorScheme.error),
                    ),
                ]),
                style: theme.textTheme.labelMedium?.copyWith(
                    color: theme.colorScheme.onSurfaceVariant),
              ),
            ),
            wrap(entries),
            if (l < firstOfLine.length)
              if (leftIn(firstOfLine[l], firstOfLine[l] + _lines[l].length)
                  case final left when left.isNotEmpty)
                leftOver(left),
          ],
        ],
      ),
    );
  }

  Widget _noteCell(ThemeData theme, int slot, int? k, bool held) {
    final scheme = theme.colorScheme;
    final token = k == null ? null : _tokens[k];
    final selected = k != null && k == _selected;
    final label = token?.label ?? (held ? '–' : '·');
    // Words that don't fit are a preview: nothing to pick up or move.
    final editable = _at != null;
    final chip = Container(
      constraints: const BoxConstraints(minWidth: 34),
      padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 3),
      decoration: BoxDecoration(
        color: selected
            ? scheme.primary
            : token != null
                ? scheme.secondaryContainer
                : null,
        borderRadius: BorderRadius.circular(6),
      ),
      child: Text(label,
          textAlign: TextAlign.center,
          style: theme.textTheme.bodyMedium?.copyWith(
              fontWeight: token != null ? FontWeight.w600 : null,
              color: selected
                  ? scheme.onPrimary
                  : token != null
                      ? scheme.onSecondaryContainer
                      : scheme.onSurfaceVariant)),
    );
    final cell = Padding(
      padding: const EdgeInsets.symmetric(horizontal: 1),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(_shownPitch[_slots[slot].key] ?? '',
              style: theme.textTheme.labelMedium),
          const SizedBox(height: 2),
          k == null || !editable
              ? chip
              : LongPressDraggable<int>(
                  data: k,
                  feedback: Material(color: Colors.transparent, child: chip),
                  childWhenDragging: Opacity(opacity: 0.3, child: chip),
                  onDragStarted: () => setState(() => _selected = k),
                  child: chip,
                ),
        ],
      ),
    );
    return DragTarget<int>(
      onWillAcceptWithDetails: (_) => true,
      onAcceptWithDetails: (d) => _move(d.data, slot),
      builder: (context, candidates, _) => InkWell(
        key: ValueKey('lyrics_note_$slot'),
        borderRadius: BorderRadius.circular(6),
        onTap: () {
          _textFocus.unfocus();
          if (!editable) return;
          if (k != null) {
            setState(() => _selected = selected ? null : k);
          } else if (_selected != null) {
            _move(_selected!, slot);
          }
        },
        child: Container(
          decoration: candidates.isEmpty
              ? null
              : BoxDecoration(
                  color: scheme.primaryContainer,
                  borderRadius: BorderRadius.circular(6)),
          child: cell,
        ),
      ),
    );
  }

  Widget _nudgeBar(ThemeData theme) {
    final k = _selected!;
    final slot = _at![k];
    final token = _tokens[k];
    return Material(
      color: theme.colorScheme.surfaceContainerHigh,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
        child: Row(
          children: [
            IconButton(
              key: const ValueKey('lyrics_nudge_earlier'),
              tooltip: 'A note earlier',
              onPressed: slot > 0 ? () => _move(k, slot - 1) : null,
              icon: const Icon(Icons.chevron_left),
            ),
            Expanded(
              child: Text(
                '"${token.text}" · bar ${_slots[slot].measureNumber}. '
                'Tap a note to move it there.',
                textAlign: TextAlign.center,
                style: theme.textTheme.bodySmall,
              ),
            ),
            IconButton(
              key: const ValueKey('lyrics_nudge_later'),
              tooltip: 'A note later',
              onPressed: slot + 1 < _slots.length
                  ? () => _move(k, slot + 1)
                  : null,
              icon: const Icon(Icons.chevron_right),
            ),
          ],
        ),
      ),
    );
  }
}

extension on LyricToken {
  /// The token as a note's chip shows it.
  String get label => switch (kind) {
        LyricTokenKind.syllable => '$continuesWordLabel$text$goesOnLabel',
        LyricTokenKind.hold => '_',
        LyricTokenKind.skip => '*',
      };

  /// The hyphen drawn before a syllable that carries on a word.
  String get continuesWordLabel =>
      syllabic == 'middle' || syllabic == 'end' ? '-' : '';

  /// The hyphen drawn after a syllable whose word goes on.
  String get goesOnLabel =>
      syllabic == 'begin' || syllabic == 'middle' ? '-' : '';
}
