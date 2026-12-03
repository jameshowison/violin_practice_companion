import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:pitch_tuner/pitch_tuner.dart';

import '../build_info.dart';
import '../models/app_edition.dart';
import '../models/violin_string_palette.dart';
import '../services/drone_player.dart';
import '../services/instrument_setting.dart';
import '../services/keep_awake.dart';
import '../services/piece_display_prefs.dart' show sharedPreferencesProvider;
import '../services/tuner_advice.dart';
import '../services/tuner_input.dart';
import '../services/tuner_recording.dart';
import '../theme/brand.dart';
import '../theme/skin_style.dart';
import '../ui/stringlings/mandolin_headstock.dart';
import '../ui/stringlings/stringling_climber.dart';
import '../debug/screenshot_mode.dart';
import '../services/players.dart' show playerKeyProvider;

/// The reference A, `tuner.a4`: 440 or 442.
const tunerA4Key = 'tuner.a4';


/// `tuner.autoString`: follow whichever string is played (Sense) rather than
/// the one tapped (Choose). Off by default; Auto as a chip beside the strings
/// confused testers, so it is a small Choose | Sense switch under Tune.
const tunerAutoStringKey = 'tuner.autoString';

/// `tuner.leftHanded`: the mandolin's headstock drawn for a left-handed
/// (mirror-image) instrument, its end on the right. Right-handed by default.
const tunerLeftHandedKey = 'tuner.leftHanded';

/// The tuner: a stringling climbs to the string being played and shows by
/// its height and face how far out of tune it is (see [StringlingClimber]).
///
/// It opens in PLAY mode, with the microphone off: the pitch slider under
/// the card is a toy, and dragging it makes the stringling squirm, so a child
/// learns what flat and sharp look like before tuning anything. Two pills in
/// the card's top corners, Play Mode and Ready to Tune, switch to listening
/// (and Tune is where the microphone permission is asked, in context); the
/// slider then shows the string's pitch instead. For violin, an arrow above
/// the string's rule shows which way to turn the fine tuner.
///
/// Tapping a string picks it; the tuner always opens on A. The Choose | Sense
/// switch under Ready to Tune makes it follow whichever string is played
/// instead. The reading is a note's settled pitch, and stays when the note
/// stops: the stringling keeps the pose of the last pluck or bow, with its
/// advice, and says when a turn went the wrong way ([TunerModel] has why).
/// Violin targets are pure fifths from A, mandolin's equal-tempered
/// (`pitch_tuner`'s [InstrumentTuning]). The reference A, with the strings'
/// frequencies, and the instrument are in the settings sheet (the cog).
///
/// The Drone button under Play Mode sounds the picked string's target, on a
/// loop, to tune by ear against. The microphone is off while it sounds (it
/// would only hear the drone); turning it off goes back to the mode it was
/// turned on from.
class TunerScreen extends ConsumerStatefulWidget {
  const TunerScreen({super.key});

  @override
  ConsumerState<TunerScreen> createState() => _TunerScreenState();
}

enum _Mic { off, starting, listening, denied, unavailable }

class _TunerScreenState extends ConsumerState<TunerScreen>
    with WidgetsBindingObserver, SingleTickerProviderStateMixin {
  late final TunerInputBase _input;
  StreamSubscription<TunerFrame>? _sub;
  late TunerModel _model;
  final _reading = ValueNotifier<TunerReading?>(null);
  final _play = ValueNotifier<double>(0); // the slider's cents in play mode

  /// A note has begun and not yet settled (TunerModel.listening): the screen
  /// says "Listening…" and keeps the last reading until it has.
  final _hearing = ValueNotifier<bool>(false);
  _Mic _mic = _Mic.off;
  String? _error;
  int _rung = 2; // the A string until something is heard or picked
  double _a4 = 440;
  bool _mandolin = false;

  /// The viola's C G D A, when the instrument setting is the viola.
  bool _viola = false;

  /// The cello's C G D A, an octave below the viola's.
  bool _cello = false;
  bool _leftHanded = false;

  /// Where the picked mandolin course is in its round: 0 the first string
  /// (the lower of its two rules), 1 the second (the upper), matched to the
  /// first, 2 the first again, to check it held while the second was
  /// turned, 3 both played together. Each tap on the course goes on to the
  /// next; then round again.
  int _line = 0;

  /// Both strings of the course, played together: listening for beats.
  bool get _together => _mandolin && !_auto && _line == 3;

  /// The climber's rule for [_line]: 0 the lower, 1 the upper, 2 both.
  int get _ruleShown => switch (_line) { 3 => 2, 2 => 0, final l => l };

  /// The first string's last settled readings in a row that were in tune
  /// (cents, the newest last, up to [TunerModel.celebrateAfter]): the second
  /// string is tuned to their mean. Empty when its last note was out of
  /// tune, and then the second is tuned to the pitch itself. Two strings
  /// each in tune alone can be 6 cents apart and beat.
  final _firstInTune = <double>[];

  /// What the second string of the pair is matched to, in cents from the
  /// pitch; null while it is not.
  double? _matching;

  /// Turning seems to do nothing: the string may be caught in the nut.
  final _stuck = StuckWatch();
  final _unison = UnisonMeter();

  /// With both strings together: what the last pluck showed, or the prompt
  /// before one. Shown in place of the status line until the next pluck.
  final _pairSays = ValueNotifier<String?>(null);

  /// A verdict on both strings is showing, until the next pluck.
  bool _held = false;

  /// The last pluck of both strings passed: together and in tune. On a
  /// mandolin with its strings picked, this is the celebration, not a single
  /// string's run: two strings each in tune alone can still be 6 cents
  /// apart ("one slightly flat, one slightly sharp, both showing up as in
  /// tune"). Until the next pluck.
  bool _pairPassed = false;

  /// The party waits for the pair on a mandolin whose strings are picked.
  bool get _partyForPair => _mandolin && !_auto;
  bool _auto = false; // follow the string played, not the one tapped
  bool _resumeListening = false;

  /// The drone: the shown string's target pitch on a loop, to tune by ear.
  late final DronePlayerBase _drone;
  bool _droning = false;

  /// Listening when the drone was turned on: turning it off listens again.
  bool _droneWasListening = false;

  Future<void> _droneOn() async {
    if (_droning) return;
    _droneWasListening = _listening;
    setState(() => _droning = true);
    // The microphone would only hear the drone.
    if (_listening) await _stop();
    if (!mounted || !_droning) return;
    _sound();
  }

  /// Off, and back to the mode it was turned on from unless [resume] is
  /// false (the caller picks the mode itself).
  Future<void> _droneOff({bool resume = true}) async {
    if (!_droning) return;
    setState(() => _droning = false);
    await _drone.stop();
    if (resume && mounted && _droneWasListening && !_droning) await _start();
  }

  /// The drone sounds the shown string: the one picked, or in Sense the one
  /// last followed (A until something is heard).
  void _sound() => _drone.play(_model.tuning.strings[_rung].hz);

  /// Play Mode, tapped: from listening or from the drone.
  void _toPlay() => _droning ? _droneOff(resume: false) : _stop();

  /// Ready to Tune, tapped: from Play Mode or from the drone.
  Future<void> _toTune() async {
    if (_droning) await _droneOff(resume: false);
    if (mounted) await _start();
  }

  /// What the Choose | Sense switch just did, said for a moment in place of
  /// the status line.
  String? _note;
  Timer? _noteTimer;

  void _say(String note) {
    _noteTimer?.cancel();
    _noteTimer = Timer(const Duration(milliseconds: 2500), () {
      if (mounted) setState(() => _note = null);
    });
    setState(() => _note = note);
  }

  /// The developer's session recording (tuner_recording.dart): switched by
  /// a long press on the title, one session per listening run.
  bool _record = false;
  TunerRecording? _rec;

  void _toggleRecording() {
    final on = !_record;
    ref.read(sharedPreferencesProvider)?.setBool(tunerRecordSessionsKey, on);
    setState(() => _record = on);
    _say(on ? 'Recording tuning sessions on this phone' : 'Not recording');
    if (_listening) _start(); // a session starts, or ends, now
  }

  void _mark() {
    if (_rec == null) return;
    _rec!.event('mark');
    HapticFeedback.lightImpact();
    _say('Marked');
  }

  Future<void> _endRecording() async {
    _input.onPcm = null;
    final rec = _rec;
    _rec = null;
    await rec?.close();
  }

  /// Lets the play slider go back to in tune, with a little overshoot, when
  /// it is let go: every squirm ends happy.
  late final AnimationController _spring; // made in initState, like _input
  double _springFrom = 0;

  /// The easter egg: hold the dot at the flat end and the stringling loses
  /// its grip and falls to the next string down (never up), catching it
  /// one-handed. Keep holding and it falls again, down to the lowest string.
  Timer? _fallTimer;
  int _falls = 0;
  static const _fallHold = Duration(milliseconds: 1800);
  static const _fallCatch = Duration(milliseconds: 1180); // see the climber

  void _armFall(Duration after) {
    _fallTimer?.cancel();
    _fallTimer = Timer(after, _fall);
  }

  void _fall() {
    _fallTimer = null;
    if (!mounted || _listening || _rung <= 0 || _play.value > -49.5) return;
    setState(() {
      _rung--;
      _line = 0;
      _falls++;
      if (_model.pinned != null) _model.pinned = _model.tuning.strings[_rung].name;
    });
    Future.delayed(_fallCatch, HapticFeedback.heavyImpact);
    _armFall(_fallHold + const Duration(milliseconds: 1850));
  }

  /// And at the sharp end: pulled up at full stretch, it flings an arm up
  /// to the next string and pulls itself up there (never down). Keep
  /// holding and it goes again, up to the highest string.
  Timer? _stretchTimer;
  int _stretches = 0;
  static const _stretchAgain = Duration(milliseconds: 4000); // the climber's stretch (3.98s)

  void _armStretch(Duration after) {
    _stretchTimer?.cancel();
    _stretchTimer = Timer(after, _stretch);
  }

  void _stretch() {
    _stretchTimer = null;
    final top = _model.tuning.strings.length - 1;
    if (!mounted || _listening || _rung >= top || _play.value < 49.5) return;
    setState(() {
      _rung++;
      _line = 0;
      _stretches++;
      if (_model.pinned != null) _model.pinned = _model.tuning.strings[_rung].name;
    });
    Future.delayed(stretchGrab, HapticFeedback.mediumImpact);
    _armStretch(_fallHold + _stretchAgain);
  }

  void _dragTo(double c) {
    _spring.stop();
    if (c <= -49.5) {
      if (_fallTimer == null) _armFall(_fallHold);
    } else {
      _fallTimer?.cancel();
      _fallTimer = null;
    }
    if (c >= 49.5) {
      if (_stretchTimer == null) _armStretch(_fallHold);
    } else {
      _stretchTimer?.cancel();
      _stretchTimer = null;
    }
    if ((c / 10).round() != (_play.value / 10).round()) HapticFeedback.selectionClick();
    _play.value = c;
  }

  void _springBack() {
    _fallTimer?.cancel();
    _fallTimer = null;
    _stretchTimer?.cancel();
    _stretchTimer = null;
    if (MediaQuery.maybeDisableAnimationsOf(context) ?? false) {
      _play.value = 0;
      return;
    }
    _springFrom = _play.value;
    _spring.forward(from: 0);
  }

  bool get _listening => _mic == _Mic.listening || _mic == _Mic.starting;

  @override
  void initState() {
    super.initState();
    // Made here, not lazily: dispose() can't use ref, and in play mode
    // nothing else may have touched it.
    _input = ref.read(tunerInputFactoryProvider)();
    _drone = ref.read(dronePlayerFactoryProvider)();
    _spring = AnimationController(vsync: this, duration: const Duration(milliseconds: 650))
      ..addListener(() =>
          _play.value = _springFrom * (1 - Curves.easeOutBack.transform(_spring.value)));
    final prefs = ref.read(sharedPreferencesProvider);
    _a4 = (prefs?.getInt(ref.read(playerKeyProvider)(tunerA4Key)) ?? 440) == 442 ? 442 : 440;
    final set = ref.read(instrumentSetProvider);
    _viola = set == InstrumentSet.viola;
    _cello = set == InstrumentSet.cello;
    // The tuner tunes the instrument the app is set up for.
    _mandolin = set == InstrumentSet.mandolin;
    _auto = prefs?.getBool(ref.read(playerKeyProvider)(tunerAutoStringKey)) ?? false;
    _leftHanded = prefs?.getBool(ref.read(playerKeyProvider)(tunerLeftHandedKey)) ?? false;
    _record = kTunerRecording && (prefs?.getBool(tunerRecordSessionsKey) ?? false);
    _model = TunerModel(_tuning());
    if (!_auto) _model.pinned = _model.tuning.strings[_rung].name;
    WidgetsBinding.instance.addObserver(this);
    KeepAwake.enable();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    KeepAwake.disable();
    _sub?.cancel();
    _endRecording().then((_) => _input.dispose());
    _drone.dispose();
    _fallTimer?.cancel();
    _stretchTimer?.cancel();
    _noteTimer?.cancel();
    _spring.dispose();
    _reading.dispose();
    _hearing.dispose();
    _pairSays.dispose();
    _play.dispose();
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      if (_resumeListening) _start();
      _resumeListening = false;
    } else if (state == AppLifecycleState.paused || state == AppLifecycleState.hidden) {
      if (_droning) {
        // Silent in the background; back in the mode it was turned on from.
        _resumeListening = _droneWasListening;
        _droneOff(resume: false);
      } else if (_listening) {
        _resumeListening = true;
        _stop();
      }
    }
  }

  InstrumentTuning _tuning() =>
      _mandolin
          ? InstrumentTuning.mandolin(a4: _a4)
          : _viola
              ? InstrumentTuning.viola(a4: _a4)
              : _cello
                  ? InstrumentTuning.cello(a4: _a4)
                  : InstrumentTuning.violin(a4: _a4);

  Future<void> _start() async {
    if (!_input.isSupported) {
      setState(() => _mic = _Mic.unavailable);
      return;
    }
    // Not awaited: start() below stops the previous run itself.
    _sub?.cancel();
    _sub = null;
    setState(() => _mic = _Mic.starting);
    final range = _model.tuning.detectionRange;
    await _endRecording();
    if (_record) {
      final t = _model.tuning;
      final rec = await TunerRecording.start(
          header: 'instrument=${t.name} a4=${t.a4} temperament=${t.temperament.name} '
              'pinned=${_model.pinned ?? ''} build=$kBuildRef started=${DateTime.now().toIso8601String()}');
      if (!mounted) {
        await rec?.close();
        return;
      }
      _rec = rec;
      _input.onPcm = rec?.addPcm;
    }
    _aimProbe();
    try {
      final frames = await _input.start(minHz: range.minHz, maxHz: range.maxHz);
      if (!mounted) return;
      if (_droning) {
        // The drone came on while this was starting (on the permission
        // prompt, say): the microphone stays off.
        await _input.stop();
        return;
      }
      _sub = frames.listen(_onFrame, onError: (Object e) {
        if (mounted) setState(() => _error = '$e');
      });
      setState(() {
        _mic = _Mic.listening;
        _error = null;
      });
    } on TunerMicDenied {
      if (mounted) setState(() => _mic = _Mic.denied);
    } catch (e) {
      if (kDebugMode) debugPrint('[tuner] start failed: $e');
      if (mounted) {
        setState(() {
          _mic = _Mic.unavailable;
          _error = '$e';
        });
      }
    }
  }

  Future<void> _stop() async {
    _sub?.cancel();
    _sub = null;
    await _endRecording();
    if (mounted) {
      setState(() => _mic = _Mic.off);
      _reading.value = null;
      _hearing.value = false;
    }
    await _input.stop();
  }

  int _frames = 0;
  void _onFrame(TunerFrame f) {
    if (kDebugMode && f.pitch != null && ++_frames % 90 == 0) {
      final p = f.pitch!;
      debugPrint('[tuner] ${p.hz.toStringAsFixed(2)} Hz clarity ${p.clarity.toStringAsFixed(2)} '
          'rms ${p.rms.toStringAsFixed(4)} → ${_model.reading?.string.name} '
          '${_model.reading?.cents.toStringAsFixed(1)}¢');
    }
    final changed = _model.add(f);
    final b = f.bands;
    if (b != null) {
      switch (_unison.add(f.at, b,
          courseHz: _model.tuning.strings[_rung].hz, onset: _model.lastOnset, judge: _together)) {
        case UnisonEvent.plucked:
          _held = false; // a new pluck: the last verdict gives way
          _pairPassed = false;
          _pairSays.value = null;
        case UnisonEvent.judged:
          _judged();
        case UnisonEvent.none:
          break;
      }
    } else if (_model.lastOnset && _held) {
      _held = false; // no bands to go by (no probe): any note will do
      _pairSays.value = null;
    }
    // Both strings together: listening until the pluck has rung long enough
    // to hear a beat, not just until its pitch settles (and the beat's swells,
    // which the model takes for fresh notes, don't keep it listening). Then
    // the verdict holds until the next pluck.
    final hearing = _together ? _unison.waiting : !_held && _model.listening;
    final settled = _hearing.value && !hearing;
    if (settled && !_together && _model.noteRead) _settledNote(_model.reading);
    _rec?.addFrame(
        f,
        _model,
        hearing
            ? 'Listening…'
            : _says ??
                tunerStatus(_model.reading,
                    listening: true, playing: false, fineTuners: !_mandolin, hearing: hearing));
    _hearing.value = hearing;
    // While listening the last pose holds; the settled reading lands at once.
    if (hearing || _held || (!changed && !settled)) return;
    final r = _model.reading;
    if (r?.trend == TunerTrend.wrongWay && _reading.value?.trend != TunerTrend.wrongWay) {
      HapticFeedback.mediumImpact(); // a nudge: stop, the other way
    }
    _reading.value = r;
    if (r != null) {
      final i = _model.tuning.strings.indexWhere((s) => s.midi == r.string.midi);
      if (i >= 0 && i != _rung) setState(() => _rung = i);
    }
  }

  /// Said in place of the advice: the verdict on a pair, or that the string
  /// may be stuck.
  String? get _says => _pairSays.value ?? (_mandolin && _stuck.stuck ? stuckStatus : null);

  /// A note on one string has settled with [r].
  void _settledNote(TunerReading? r) {
    if (r == null) return;
    final was = _stuck.stuck;
    _stuck.add(r);
    if (_stuck.stuck && !was) _rec?.event('stuck ${r.string.name} ${r.cents.toStringAsFixed(1)}');
    if (_mandolin && !_auto && _line == 0) {
      if (!r.inTune) {
        _firstInTune.clear();
      } else {
        _firstInTune.add(r.cents);
        if (_firstInTune.length > TunerModel.celebrateAfter) _firstInTune.removeAt(0);
      }
    }
  }

  /// A pluck of both strings has rung: say what it showed. Short of
  /// together and in tune, it says to tune each string, and stays on both
  /// until the player taps (to the first string) or plucks both again.
  void _judged() {
    final v = _unison.verdict, r = _model.reading;
    _rec?.event('together ${v ?? 'too short'}');
    _pairSays.value = unisonStatus(v, r);
    // The verdict, and the pose it was given in, stay until the next pluck:
    // the pair rings on, and its beats are no reading of either string.
    _held = true;
    _reading.value = r;
    _pairPassed = unisonPassed(v, r);
    if (_pairPassed) HapticFeedback.lightImpact();
  }

  /// The course picked on a mandolin: its harmonics are watched for beats.
  void _aimProbe() =>
      _input.probeHz = _mandolin && !_auto ? _model.tuning.strings[_rung].hz : null;

  void _retune({double? a4}) {
    final prefs = ref.read(sharedPreferencesProvider);
    if (a4 != null) {
      _a4 = a4;
      prefs?.setInt(ref.read(playerKeyProvider)(tunerA4Key), a4.round());
    }
    final rangeBefore = _model.tuning.detectionRange;
    setState(() => _model.tuning = _tuning());
    _rec?.event('tuning ${_model.tuning.name} a4=${_model.tuning.a4}');
    _reading.value = null;
    _hearing.value = false;
    _line = 0;
    _unmatch();
    _unison.reset();
    _held = false;
    _pairPassed = false;
    _pairSays.value = null;
    _aimProbe();
    if (_model.tuning.detectionRange != rangeBefore && _listening) _start();
    if (_droning) _sound(); // the new target
  }

  /// A tapped string. Following what is played, it only moves the
  /// stringling there (until something else is heard).
  void _pick(int i) {
    final name = _model.tuning.strings[i].name;
    final again = _mandolin && !_auto && i == _rung && _model.pinned == name;
    final first = _line == 0 && again && _firstInTune.isNotEmpty
        ? _firstInTune.reduce((a, b) => a + b) / _firstInTune.length
        : null;
    setState(() {
      _line = again ? (_line + 1) % 4 : 0;
      _rung = i;
      if (!_auto) _model.pinned = name;
      // The pair's other string, or both: the same note, but nothing to
      // compare with.
      if (again) _model.newString();
      if (_line == 0) _firstInTune.clear(); // a new round
      // The second string: tuned to the first, if that was in tune.
      _matching = _line == 1 ? first : null;
      _model.targetCents = _matching ?? 0;
    });
    _stuck.reset();
    _unison.reset();
    _held = false;
    _pairPassed = false;
    _pairSays.value = _together ? unisonPrompt : null;
    _aimProbe();
    if (_together) {
      _say('${name[0]}: both strings together');
      _rec?.event('picked $name both');
    } else if (_mandolin && !_auto) {
      final which = _pairString(name[0], _line) == MandolinString.outer ? 'outside' : 'inside';
      final m = _matching;
      if (m != null) {
        final other = _pairString(name[0], 0) == MandolinString.outer ? 'outside' : 'inside';
        _say('${name[0]}: the $which string, to match the $other');
        _rec?.event('picked $name $which match ${m.toStringAsFixed(2)}');
      } else {
        _say('${name[0]}: the $which string${_line == 2 ? ' again' : ''}');
        _rec?.event('picked $name $which${_line == 2 ? ' again' : ''}');
      }
    } else {
      _rec?.event('picked $name');
    }
    _reading.value = null;
    _hearing.value = false;
    if (_droning) _sound();
  }

  /// The string a rule stands for. The climber's strings run as they do
  /// across the neck in the headstock picture, the G edge at the bottom: so
  /// the lower rule of G and D is the outside string, of A and E the inside.
  static MandolinString _pairString(String course, int line) =>
      (line != 1) == (course == 'G' || course == 'D') ? MandolinString.outer : MandolinString.inner;

  /// The picked rule's label: which string, matched or again, or both.
  String get _pickedLabel {
    if (_line == 3) return 'both';
    final course = _model.tuning.strings[_rung].name[0];
    String which(int line) => _pairString(course, line) == MandolinString.outer ? 'outside' : 'inside';
    return pairLabel(which(_line), again: _line == 2, matching: _matching == null ? null : which(0));
  }

  /// Back to tuning to the pitch itself.
  void _unmatch() {
    _matching = null;
    _model.targetCents = 0;
    _firstInTune.clear();
    _stuck.reset();
  }

  void _setAuto(bool on) {
    if (on == _auto) return;
    ref.read(sharedPreferencesProvider)?.setBool(ref.read(playerKeyProvider)(tunerAutoStringKey), on);
    setState(() {
      _auto = on;
      _model.pinned = on ? null : _model.tuning.strings[_rung].name;
    });
    _line = 0;
    _unmatch();
    _unison.reset();
    _held = false;
    _pairPassed = false;
    _pairSays.value = null;
    _aimProbe();
    _say(on ? 'Sense: following the string you play' : 'Choose: tap the string to tune');
    _rec?.event(on ? 'sense' : 'choose ${_model.pinned}');
    _reading.value = null;
    _hearing.value = false;
  }

  Future<void> _openSettings() async {
    if (_droning) await _droneOff();
    if (!mounted) return;
    await showModalBottomSheet<void>(
      context: context,
      showDragHandle: true,
      isScrollControlled: true, // taller than the default 9/16 on an SE
      builder: (context) => StatefulBuilder(
        builder: (context, setSheet) {
          final theme = Theme.of(context);
          return SafeArea(
            child: Padding(
              padding: const EdgeInsets.fromLTRB(20, 0, 20, 20),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text('Tuner settings', style: theme.textTheme.titleLarge),
                  const SizedBox(height: 16),
                  Text('Reference pitch', style: theme.textTheme.titleSmall),
                  const SizedBox(height: 6),
                  SegmentedButton<double>(
                    key: const ValueKey('tuner_a4'),
                    showSelectedIcon: false,
                    segments: const [
                      ButtonSegment(value: 440, label: Text('A = 440')),
                      ButtonSegment(value: 442, label: Text('A = 442')),
                    ],
                    selected: {_a4},
                    onSelectionChanged: (v) {
                      _retune(a4: v.first);
                      setSheet(() {});
                    },
                  ),
                  const SizedBox(height: 6),
                  Text(
                    '${_model.tuning.strings.map((s) => '${s.name} ${s.hz.toStringAsFixed(2)}').join(' · ')} Hz'
                    '${_mandolin ? ' (each a pair)' : ''}',
                    key: const ValueKey('tuner_string_hz'),
                    style: theme.textTheme.bodyMedium
                        ?.copyWith(fontFeatures: const [FontFeature.tabularFigures()]),
                  ),
                  const SizedBox(height: 4),
                  Text('Most teachers use 440. Some orchestras tune a little higher, to 442.',
                      style: theme.textTheme.bodySmall),
                    if (_mandolin) ...[
                      const SizedBox(height: 18),
                      Text('Playing hand', style: theme.textTheme.titleSmall),
                      const SizedBox(height: 6),
                      SegmentedButton<bool>(
                        key: const ValueKey('tuner_hand'),
                        showSelectedIcon: false,
                        segments: const [
                          ButtonSegment(value: false, label: Text('Right-handed')),
                          ButtonSegment(value: true, label: Text('Left-handed')),
                        ],
                        selected: {_leftHanded},
                        onSelectionChanged: (v) {
                          ref.read(sharedPreferencesProvider)?.setBool(ref.read(playerKeyProvider)(tunerLeftHandedKey), v.first);
                          setState(() => _leftHanded = v.first);
                          setSheet(() {});
                        },
                      ),
                      const SizedBox(height: 4),
                      Text('Which way round the headstock is drawn.', style: theme.textTheme.bodySmall),
                    ],
                ],
              ),
            ),
          );
        },
      ),
    );
  }

  static Color _colorOf(String letter) =>
      // The icon's darker E: the palette's yellow is too light on paper.
      letter == 'E' ? const Color(0xFFC9961C) : ViolinStringPalette.byString[letter] ?? ViolinStringPalette.unknown;

  /// In play mode, the slider's pretend reading on the shown string.
  TunerReading _pretend(double cents) {
    final s = _model.tuning.strings[_rung.clamp(0, _model.tuning.strings.length - 1)];
    return TunerReading(s, cents, s.hz * math.pow(2, cents / 1200), live: true);
  }

  @override
  Widget build(BuildContext context) {
    final tuning = _model.tuning;
    final rungs = [
      for (final s in tuning.strings)
        ClimberRung(letter: s.name[0], color: _colorOf(s.name[0])),
    ];
    final muted = Theme.of(context).colorScheme.onSurface.withValues(alpha: 0.45);
    final shown = Listenable.merge([_reading, _play, _hearing, _pairSays]);
    // While the drone sounds there is no reading: the stringling rests.
    TunerReading? current() =>
        _droning ? null : _listening ? _reading.value : _pretend(_play.value);

    return Scaffold(
      appBar: AppBar(
        // A long press on the title is the developer's recording switch, in builds
        // made with --dart-define=TUNER_RECORDING=true (kTunerRecording).
        title: GestureDetector(
          key: const ValueKey('tuner_title'),
          onLongPress: kTunerRecording ? _toggleRecording : null,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const Text('Tuner'),
              if (kShowDevChrome) Text(kBuildRef, style: TextStyle(fontSize: 9, color: muted)),
              if (_record)
                Text(_rec == null ? '● REC when tuning' : '● REC',
                    key: const ValueKey('tuner_rec'),
                    style: const TextStyle(
                        fontSize: 10, fontWeight: FontWeight.w800, color: Color(0xFFD7263D))),
            ],
          ),
        ),
        centerTitle: true,
        actions: [
          if (_record)
            IconButton(
              key: const ValueKey('tuner_mark'),
              icon: const Icon(Icons.flag_outlined),
              tooltip: 'Mark this moment in the recording',
              onPressed: _rec == null ? null : _mark,
            ),
          IconButton(
            key: const ValueKey('tuner_settings'),
            icon: const Icon(Icons.settings),
            tooltip: 'Tuner settings',
            onPressed: _openSettings,
          ),
        ],
      ),
      body: SafeArea(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(12, 4, 12, 8),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Expanded(
                child: DecoratedBox(
                  decoration: BoxDecoration(
                    color: kIconPaper,
                    borderRadius: BorderRadius.circular(20),
                    border: Border.all(color: const Color(0xFFE4D6BC)),
                  ),
                  child: ClipRRect(
                    borderRadius: BorderRadius.circular(20),
                    child: switch (_mic) {
                      _Mic.denied => _Message(
                          key: const ValueKey('tuner_mic_denied'),
                          text: 'The tuner needs the microphone to hear your strings. '
                              'Allow it for ${ref.read(appEditionProvider).appName} in Settings, then come back.',
                          action: 'Try again',
                          onAction: _start,
                          secondary: 'Back to playing',
                          onSecondary: () => setState(() => _mic = _Mic.off),
                        ),
                      _Mic.unavailable => _Message(
                          key: const ValueKey('tuner_unavailable'),
                          text: _error == null
                              ? 'The tuner can\'t listen on this device yet, '
                                  'but you can still play with the slider.'
                              : 'The microphone could not start.\n$_error',
                          action: _error == null ? null : 'Try again',
                          onAction: _start,
                          secondary: 'Back to playing',
                          onSecondary: () => setState(() => _mic = _Mic.off),
                        ),
                      _ => Stack(
                          children: [
                            Positioned.fill(
                              child: Column(
                                children: [
                                  Expanded(
                                    child: ListenableBuilder(
                                      listenable: shown,
                                      builder: (context, _) => StringlingClimber(
                                        key: const ValueKey('tuner_climber'),
                                        rungs: rungs,
                                        target: _rung,
                                        cents: current()?.cents,
                                        inTune: _listening ? (_pairPassed ? true : current()?.inTune) : null,
                                        inTuneRun: !_listening
                                            ? null
                                            : _partyForPair
                                                ? (_pairPassed ? TunerModel.celebrateAfter : 0)
                                                : current()?.inTuneRun ?? 0,
                                        wrongWay: _listening && current()?.trend == TunerTrend.wrongWay,
                                        doubled: _mandolin,
                                        fineTuners: !_mandolin,
                                        hearing: _listening && _hearing.value,
                                        falls: _falls,
                                        stretches: _stretches,
                                        picked: _auto && !_droning ? null : _rung,
                                        pickedLine: _mandolin && !_auto ? _ruleShown : null,
                                        pickedLabel: !_mandolin || _auto ? null : _pickedLabel,
                                        // One string of the pair: a light touch on the
                                        // other, or it rings along and can skew the reading.
                                        partnerNote: _mandolin && !_auto ? dampNote.replaceFirst(' dampen', '\ndampen') : null,
                                        onPick: _pick,
                                        party: SkinStyle.of(context).mascots,
                                      ),
                                    ),
                                  ),
                                  // A mandolin's tuners turn opposite ways on its two
                                  // sides: show the very button, and which way to roll it.
                                  if (_mandolin)
                                    SizedBox(
                                      height: (MediaQuery.sizeOf(context).height * 0.2).clamp(110.0, 190.0),
                                      child: ListenableBuilder(
                                        listenable: shown,
                                        builder: (context, _) {
                                          final r = current();
                                          final course = r?.string.name[0] ??
                                              (_auto && !_droning ? null : _model.tuning.strings[_rung].name[0]);
                                          return MandolinHeadstock(
                                            key: const ValueKey('tuner_headstock'),
                                            course: course,
                                          which: _mandolin && !_auto && _line < 3 && course == _model.tuning.strings[_rung].name[0]
                                              ? _pairString(course!, _line)
                                              : null,
                                            tighten: r == null || r.inTune || (_listening && _hearing.value)
                                              ? null
                                              : r.cents < 0,
                                            leftHanded: _leftHanded,
                                            nutPress: _listening && _stuck.stuck,
                                          );
                                        },
                                      ),
                                    ),
                                ],
                              ),
                            ),
                            // In the corners, so a sharp stringling on E
                            // pokes its head up between them.
                            Positioned(
                              top: 8,
                              left: 8,
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  _ModeButton(
                                    key: const ValueKey('tuner_mode_play'),
                                    lines: const ('Play', 'Mode'),
                                    icon: Icons.swipe,
                                    selected: !_listening && !_droning,
                                    onTap: _listening || _droning ? _toPlay : null,
                                  ),
                                  const SizedBox(height: 6),
                                  _DroneButton(
                                    on: _droning,
                                    onTap: _droning ? _droneOff : _droneOn,
                                  ),
                                ],
                              ),
                            ),
                            Positioned(
                              top: 8,
                              right: 8,
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.end,
                                children: [
                                  _ModeButton(
                                    key: const ValueKey('tuner_mode_tune'),
                                    lines: const ('Ready to', 'Tune'),
                                    icon: _listening ? Icons.mic : Icons.mic_none,
                                    selected: _listening,
                                    onTap: _listening ? null : _toTune,
                                    iconColor: _listening ? const Color(0xFFFF8A80) : null,
                                  ),
                                  const SizedBox(height: 6),
                                  _SenseSwitch(sense: _auto, onChanged: _setAuto),
                                ],
                              ),
                            ),
                          ],
                        ),
                    },
                  ),
                ),
              ),
              const SizedBox(height: 16),
              ListenableBuilder(
                listenable: shown,
                builder: (context, _) {
                  final r = current();
                  return _Readout(
                    reading: r,
                    note: _note,
                    listening: _listening,
                    hearing: _listening && _hearing.value,
                    say: _listening ? _says : null,
                    drone: _droning,
                    fineTuners: !_mandolin,
                    onDrag: _listening || _droning ? null : _dragTo,
                    onLetGo: _springBack,
                  );
                },
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// One of the two mode pills in the card's top corners: Play Mode (the
/// slider as a toy) or Ready to Tune (the microphone listening, and where its
/// permission is asked). Two lines beside an icon; the chosen one filled.
class _ModeButton extends StatelessWidget {
  const _ModeButton({
    super.key,
    required this.lines,
    required this.icon,
    required this.selected,
    required this.onTap,
    this.iconColor,
  });
  final (String, String) lines;
  final IconData icon;
  final bool selected;
  final VoidCallback? onTap;
  final Color? iconColor;

  static const ink = Color(0xFF2B2340);

  @override
  Widget build(BuildContext context) {
    final fg = selected ? Colors.white : ink;
    final style = TextStyle(color: fg, fontWeight: FontWeight.w800, fontSize: 15, height: 1.0);
    return Semantics(
      button: true,
      selected: selected,
      label: '${lines.$1} ${lines.$2}',
      excludeSemantics: true,
      child: Material(
        color: selected ? ink : Colors.white,
        shape: const StadiumBorder(side: BorderSide(color: ink, width: 1.5)),
        child: InkWell(
          customBorder: const StadiumBorder(),
          onTap: onTap ?? () {},
          child: Padding(
            padding: const EdgeInsets.fromLTRB(12, 7, 14, 7),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(icon, size: 17, color: iconColor ?? fg),
                const SizedBox(width: 6),
                Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [Text(lines.$1, style: style), Text(lines.$2, style: style)],
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// The drone switch, under Play Mode, the same size as Choose | Sense
/// opposite: a speaker and "Drone", filled while it sounds.
class _DroneButton extends StatelessWidget {
  const _DroneButton({required this.on, required this.onTap});
  final bool on;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final fg = on ? Colors.white : const Color(0xFF6A6180);
    return Semantics(
      button: true,
      toggled: on,
      label: 'Drone',
      hint: on ? 'Stop the drone' : 'Sound the string to tune by ear',
      excludeSemantics: true,
      child: Material(
        color: on ? _ModeButton.ink : const Color(0xFFEFEAF6),
        shape: StadiumBorder(
            side: BorderSide(color: on ? _ModeButton.ink : const Color(0xFFD9D1E6))),
        child: InkWell(
          key: const ValueKey('tuner_drone'),
          customBorder: const StadiumBorder(),
          onTap: onTap,
          child: Padding(
            padding: const EdgeInsets.fromLTRB(9, 5, 11, 5),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(on ? Icons.volume_up : Icons.volume_up_outlined,
                    size: 15, color: on ? const Color(0xFFFFD54F) : fg),
                const SizedBox(width: 4),
                Text('Drone',
                    style: TextStyle(fontSize: 11.5, fontWeight: FontWeight.w800, color: fg)),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// Choose | Sense, under Ready to Tune: tune the string you tap, or follow
/// whichever string is played. A white knob slides to the side that is on.
class _SenseSwitch extends StatelessWidget {
  const _SenseSwitch({required this.sense, required this.onChanged});
  final bool sense;
  final ValueChanged<bool> onChanged;

  @override
  Widget build(BuildContext context) {
    final still = MediaQuery.maybeDisableAnimationsOf(context) ?? false;
    Widget side(String label, bool on, String key) => Expanded(
          child: Semantics(
            button: true,
            selected: on,
            label: on ? '$label, on' : label,
            excludeSemantics: true,
            child: GestureDetector(
              key: ValueKey(key),
              behavior: HitTestBehavior.opaque,
              onTap: () => onChanged(label == 'Sense'),
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                child: Text(label,
                    textAlign: TextAlign.center,
                    style: TextStyle(
                        fontSize: 11.5,
                        fontWeight: FontWeight.w800,
                        color: on ? _ModeButton.ink : const Color(0xFF6A6180))),
              ),
            ),
          ),
        );
    return Container(
      padding: const EdgeInsets.all(2),
      decoration: const ShapeDecoration(
        color: Color(0xFFEFEAF6),
        shape: StadiumBorder(side: BorderSide(color: Color(0xFFD9D1E6))),
      ),
      child: IntrinsicWidth(
        child: Stack(
          children: [
            Positioned.fill(
              child: AnimatedAlign(
                alignment: sense ? Alignment.centerRight : Alignment.centerLeft,
                duration: still ? Duration.zero : const Duration(milliseconds: 200),
                curve: Curves.easeOut,
                child: const FractionallySizedBox(
                  widthFactor: 0.5,
                  heightFactor: 1,
                  child: DecoratedBox(
                    decoration: ShapeDecoration(
                      color: Colors.white,
                      shape: StadiumBorder(),
                      shadows: [BoxShadow(color: Color(0x33000000), blurRadius: 2, offset: Offset(0, 1))],
                    ),
                  ),
                ),
              ),
            ),
            Row(children: [
              side('Choose', !sense, 'tuner_choose'),
              side('Sense', sense, 'tuner_sense'),
            ]),
          ],
        ),
      ),
    );
  }
}

class _Readout extends StatelessWidget {
  const _Readout({
    required this.reading,
    this.note,
    required this.listening,
    this.hearing = false,
    this.say,
    this.drone = false,
    required this.fineTuners,
    required this.onDrag,
    required this.onLetGo,
  });

  /// The drone is sounding: the line says to tune by ear.
  final bool drone;

  /// Said in place of the advice, unless it is listening (both strings of a
  /// course together: the verdict on the last pluck).
  final String? say;

  final TunerReading? reading;

  /// Said for a moment in place of the status line.
  final String? note;
  final bool listening, hearing, fineTuners;

  /// Non-null in play mode, where the slider is a toy.
  final ValueChanged<double>? onDrag;
  final VoidCallback onLetGo;

  bool get _playing => onDrag != null;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final r = reading;
    // No figures: the stringling and the slider's dot say how far out it is
    // (and the slider tells a screen reader the cents).
    return Opacity(
      opacity: r != null && !r.live ? 0.6 : 1,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          _PitchSlider(cents: r?.cents, onChanged: onDrag, onEnd: onLetGo),
          const SizedBox(height: 4),
          // In Play mode, the hint sits here until there is advice to give.
          if (note != null)
            _OneLine(Text(note!,
                key: const ValueKey('tuner_note'),
                maxLines: 1,
                style: theme.textTheme.titleSmall?.copyWith(fontWeight: FontWeight.w800)))
          else if (_playing && _status(r).isEmpty)
            _OneLine(Text('Slide the dot to make it squirm',
                key: const ValueKey('tuner_play_hint'),
                maxLines: 1,
                style: theme.textTheme.titleSmall
                    ?.copyWith(fontWeight: FontWeight.w700, color: const Color(0xFF6A6180))))
          else
            _OneLine(Text(_status(r),
                key: const ValueKey('tuner_status'),
                maxLines: 1,
                style: theme.textTheme.titleSmall?.copyWith(fontWeight: FontWeight.w800))),
        ],
      ),
    );
  }

  String _status(TunerReading? r) => drone
      ? 'Tune by ear to the drone'
      : listening && !hearing && say != null
      ? say!
      : tunerStatus(r, listening: listening, playing: _playing, fineTuners: fineTuners, hearing: hearing);
}

/// A message under the slider: always one line, centred, so a long one
/// can't wrap and push the screen about (it did on an SE). A line too long
/// for the width is shrunk to fit rather than wrapped; the messages are
/// worded to fit an SE at full size.
class _OneLine extends StatelessWidget {
  const _OneLine(this.text);
  final Text text;

  @override
  Widget build(BuildContext context) =>
      Center(child: FittedBox(fit: BoxFit.scaleDown, child: text));
}

/// −50..+50 cents with the ±3 in-tune zone, and "flat" and "sharp" under its
/// ends. Draggable when [onChanged] is set (play mode); otherwise it shows
/// the string's pitch.
class _PitchSlider extends StatelessWidget {
  const _PitchSlider({required this.cents, required this.onChanged, required this.onEnd});
  final double? cents;
  final ValueChanged<double>? onChanged;

  /// The finger came off (or the gesture was cancelled).
  final VoidCallback onEnd;

  static const thumb = 13.0;

  @override
  Widget build(BuildContext context) {
    final soft = Theme.of(context).colorScheme.onSurface.withValues(alpha: 0.6);
    final label =
        TextStyle(fontSize: 12, fontWeight: FontWeight.w800, color: soft, letterSpacing: 0.4);
    final drag = onChanged;
    return LayoutBuilder(builder: (context, box) {
      final w = box.maxWidth;
      double toCents(double x) => ((x - thumb) / (w - 2 * thumb) * 100 - 50).clamp(-50.0, 50.0);
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Semantics(
            slider: true,
            label: 'Pitch',
            value: cents == null ? 'none' : '${cents!.round()} cents',
            increasedValue: drag == null ? null : '${((cents ?? 0) + 5).clamp(-50, 50).round()} cents',
            decreasedValue: drag == null ? null : '${((cents ?? 0) - 5).clamp(-50, 50).round()} cents',
            onIncrease: drag == null ? null : () => drag(((cents ?? 0) + 5).clamp(-50, 50)),
            onDecrease: drag == null ? null : () => drag(((cents ?? 0) - 5).clamp(-50, 50)),
            child: GestureDetector(
              key: const ValueKey('tuner_slider'),
              behavior: HitTestBehavior.opaque,
              onHorizontalDragStart: drag == null ? null : (d) => drag(toCents(d.localPosition.dx)),
              onHorizontalDragUpdate: drag == null ? null : (d) => drag(toCents(d.localPosition.dx)),
              onTapDown: drag == null ? null : (d) => drag(toCents(d.localPosition.dx)),
              // A tap that turns into a drag cancels the tap first; the drag
              // then stops the spring, so this is harmless mid-gesture.
              onTapUp: drag == null ? null : (_) => onEnd(),
              onHorizontalDragEnd: drag == null ? null : (_) => onEnd(),
              onHorizontalDragCancel: drag == null ? null : onEnd,
              child: SizedBox(
                height: 32,
                child: CustomPaint(
                    painter: _SliderPainter(cents, draggable: drag != null), size: Size.infinite),
              ),
            ),
          ),
          Row(
            children: [
              Text('flat', style: label),
              const Spacer(),
              Text('sharp', style: label),
            ],
          ),
        ],
      );
    });
  }
}

class _SliderPainter extends CustomPainter {
  _SliderPainter(this.cents, {required this.draggable});
  final double? cents;
  final bool draggable;

  @override
  void paint(Canvas canvas, Size size) {
    const t = _PitchSlider.thumb;
    final w = size.width, mid = size.height / 2;
    double x(double c) => t + (c.clamp(-50, 50) + 50) / 100 * (w - 2 * t);
    canvas.drawRRect(
        RRect.fromLTRBR(t / 2, mid - 5, w - t / 2, mid + 5, const Radius.circular(5)),
        Paint()..color = const Color(0xFFF2E5CE));
    canvas.drawRRect(RRect.fromLTRBR(x(-3), mid - 8, x(3), mid + 8, const Radius.circular(4)),
        Paint()..color = const Color(0x552E7D32));
    final tick = Paint()
      ..color = const Color(0x886A6180)
      ..strokeWidth = 1.2;
    for (final c in [-50.0, -25.0, -10.0, 0.0, 10.0, 25.0, 50.0]) {
      final half = c == 0 ? 11.0 : 7.0;
      canvas.drawLine(Offset(x(c), mid - half), Offset(x(c), mid + half), tick);
    }
    final c = cents;
    if (c == null) return;
    final a = c.abs();
    final col = a <= 3
        ? const Color(0xFF2E7D32)
        : a <= 10
            ? const Color(0xFFC9961C)
            : const Color(0xFFC62828);
    final r = draggable ? t : t * 0.62;
    if (draggable) {
      canvas.drawCircle(Offset(x(c), mid + 1.5), t, Paint()..color = const Color(0x332B2340));
    }
    canvas.drawCircle(Offset(x(c), mid), r, Paint()..color = col);
    canvas.drawCircle(
        Offset(x(c), mid),
        r,
        Paint()
          ..color = Colors.white
          ..style = PaintingStyle.stroke
          ..strokeWidth = 2.5);
  }

  @override
  bool shouldRepaint(_SliderPainter old) => old.cents != cents || old.draggable != draggable;
}

class _Message extends StatelessWidget {
  const _Message({
    super.key,
    required this.text,
    this.action,
    required this.onAction,
    this.secondary,
    this.onSecondary,
  });
  final String text;
  final String? action, secondary;
  final VoidCallback onAction;
  final VoidCallback? onSecondary;

  @override
  Widget build(BuildContext context) {
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(24),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(text,
                textAlign: TextAlign.center,
                style: const TextStyle(color: Color(0xFF2B2340), fontSize: 16, height: 1.4)),
            if (action != null) ...[
              const SizedBox(height: 14),
              FilledButton(onPressed: onAction, child: Text(action!)),
            ],
            if (secondary != null) TextButton(onPressed: onSecondary, child: Text(secondary!)),
          ],
        ),
      ),
    );
  }
}
