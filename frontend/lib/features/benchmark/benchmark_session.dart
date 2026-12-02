import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'package:flutter/widgets.dart';
import 'package:go_router/go_router.dart';
import 'package:http/http.dart' as http;
import '../../core/services/benchmark_log.dart';
import '../../core/services/system_processes.dart';
import '../../core/services/tracker_client.dart';
import '../keyboard/gaze_keyboard.dart' show flutterDwellEnabled, flutterSpacebarEnabled;

/// One benchmark session (result analysis/BENCHMARK_SESSION_PLAN.md): participant ID, session folder, the stages in
/// order, Next / Retry after each stage, and the settings used during the session (restored at the end).
///
/// Folder: <Combined System>/sessions/<P01>/<S01_yyyyMMdd_HHmm>/
///   meta.json, events.jsonl (app), gaze.csv, status.csv, input.csv, emg.csv, tracker_meta.json, calibration/ (tracker)
/// Questionnaires (SUS, NASA-TLX, comfort) are filled in on paper after the session.
enum BenchPhase { setup, intro, running, check, finished }

class BenchStage {
  final String id, title, instruction;
  final bool inKeyboard; // runs on the real keyboard screen (target selection, copy typing)
  const BenchStage(this.id, this.title, this.instruction, {this.inKeyboard = false});
}

const List<BenchStage> benchStages = [
  BenchStage('calibration', 'Calibration',
      'The normal Full Calibration. Follow the dots with your eyes. The eye video is recorded.'),
  BenchStage('dots1', 'Accuracy test',
      '15 dots appear one after another. Look at the centre of each dot until it disappears. Do not click.'),
  BenchStage('emg', 'EMG check',
      'First relax for 10 seconds. Then squeeze each time "Squeeze now" appears (10 times). Then talk for 10 seconds.'),
  BenchStage('targets', 'Target selection',
      'One key is framed in orange. Look at it and squeeze to select it. 15 keys.', inKeyboard: true),
  BenchStage('typing', 'Copy typing',
      'A sentence is shown at the top. Type it with letters, word and sentence suggestions, then select Done. '
          'The first sentence is practice.',
      inKeyboard: true),
  BenchStage('dots2', 'Accuracy test (again)', '5 dots: the 4 corners and the centre. Look at the centre of each dot.'),
  BenchStage('recentre', 'Quick Re-centre',
      'First the Quick Re-centre (5 dots in the tracker window), then the same 5 test dots once more.'),
];

/// Copy-typing sentences (BENCHMARK_SESSION_PLAN.md section 9): lower case, letters and spaces only.
const String practicePhrase = 'please bring me a glass of cold water with a straw';
const List<List<String>> phraseSets = [
  [
    'my left leg feels numb today and i cannot move it as well as yesterday',
    'the pain in my chest started after lunch and it is getting worse now',
    'please ask the nurse to check my oxygen level before i go to sleep',
    'can you call my daughter and tell her that i am feeling much better',
    'the new medicine makes me feel dizzy and tired every morning after breakfast',
  ],
  [
    'please turn me on my right side very slowly because my shoulder hurts',
    'i did not sleep well last night because of the noise in the corridor',
    'my throat hurts when i try to swallow so please give me soft food',
    'please tell the doctor that my feet are swollen and my skin feels tight',
    'i would like to sit near the window for a while and get some fresh air',
  ],
];

/// Target selection: buttons that are always on the keyboard screen (word:0 = first word box, preset:0 = "Yes.").
const List<String> targetPool = [
  'key:q', 'key:p', 'key:z', 'key:m', 'key:g', 'key:a', 'key:l', 'key:t', 'key:period',
  'key:space', 'key:backspace', 'key:delete', 'word:0', 'preset:0', 'clear',
];

class TypedPhrase {
  final String target, typed;
  final bool practice;
  final double? firstT, lastT;
  final int selections;
  TypedPhrase(this.target, this.typed, this.practice, this.firstT, this.lastT, this.selections);
}

class BenchmarkSession extends ChangeNotifier {
  BenchmarkSession._();
  static final BenchmarkSession instance = BenchmarkSession._();

  GoRouter? router; // set by the app (navigation between the runner and the keyboard)

  BenchPhase phase = BenchPhase.setup;
  String participant = '';
  String sessionId = '';
  String dir = '';
  int stageIndex = 0;
  final Map<String, int> attempts = {};
  final Set<String> skipStages = {};
  String summary = '';
  String? error;
  int _seed = 0;
  int _setIndex = 0;
  Map<String, dynamic> _restore = {};

  BenchStage get stage => benchStages[stageIndex];
  int get attempt => attempts[stage.id] ?? 0;
  bool get active => phase != BenchPhase.setup && phase != BenchPhase.finished;

  /// Keyboard: increments when the text box must be emptied (new sentence / stage start).
  final ValueNotifier<int> clearText = ValueNotifier<int>(0);

  static String get root {
    final r = SystemProcesses.instance.rootDir ?? Directory.current.path;
    return '$r${Platform.pathSeparator}sessions';
  }

  static String _p(String a, [String? b, String? c]) =>
      [a, if (b != null) b, if (c != null) c].join(Platform.pathSeparator);

  static String _two(int n) => n.toString().padLeft(2, '0');
  static String _stamp(DateTime d) =>
      '${d.year}${_two(d.month)}${_two(d.day)}_${_two(d.hour)}${_two(d.minute)}';

  // ── participants ───────────────────────────────────────────────────────
  static File get _registry => File(_p(root, 'participants.json'));

  static List<Map<String, dynamic>> participants() {
    try {
      final d = jsonDecode(_registry.readAsStringSync()) as Map<String, dynamic>;
      return ((d['participants'] as List?) ?? const []).map((e) => (e as Map).cast<String, dynamic>()).toList();
    } catch (_) {
      return [];
    }
  }

  static String nextId() {
    var n = 0;
    for (final p in participants()) {
      final v = int.tryParse(p['id'].toString().substring(1)) ?? 0;
      if (v > n) n = v;
    }
    return 'P${_two(n + 1)}';
  }

  static void _writeJson(String path, Object data) {
    File(path)
      ..parent.createSync(recursive: true)
      ..writeAsStringSync(const JsonEncoder.withIndent('  ').convert(data));
  }

  // ── session start / end ────────────────────────────────────────────────
  /// [intake] only for a new participant (null = returning). [setup] = this session's measurements and notes.
  Future<void> start({String? existingId, Map<String, dynamic>? intake, required Map<String, dynamic> setup}) async {
    error = null;
    final now = DateTime.now();
    final list = participants();
    if (existingId == null) {
      participant = nextId();
      list.add({'id': participant, 'created': now.toIso8601String(), 'intake': intake ?? {}});
      _writeJson(_registry.path, {'participants': list});
      _writeJson(_p(root, participant, 'participant.json'), {'id': participant, 'intake': intake ?? {}});
    } else {
      participant = existingId;
    }
    final pDir = Directory(_p(root, participant))..createSync(recursive: true);
    final before = pDir.listSync().whereType<Directory>().where((d) => d.uri.pathSegments.reversed
        .firstWhere((s) => s.isNotEmpty, orElse: () => '').startsWith('S')).length;
    sessionId = 'S${_two(before + 1)}_${_stamp(now)}';
    dir = _p(pDir.path, sessionId);
    Directory(dir).createSync(recursive: true);
    _seed = now.millisecondsSinceEpoch & 0x7fffffff;
    _setIndex = before % 2; // a returning participant gets the other sentence set first
    attempts.clear();
    skipStages
      ..clear()
      ..addAll(((setup['skip'] as List?) ?? const []).map((e) => e.toString()));

    final log = BenchmarkLog.instance;
    log.open(dir);
    log.stage = 'setup';
    log.attempt = 1;

    // settings for the session (restored in end()): EMG click only, no dwell, eye mouse on, fresh Benchmark profile
    final st = TrackerClient.instance.status;
    _restore = {
      'dwell': flutterDwellEnabled.value,
      'spacebar': flutterSpacebarEnabled.value,
      'emg': st?.emg.enabled ?? false,
      'profile': await _activeProfile(),
    };
    flutterDwellEnabled.value = false;
    await TrackerClient.instance.setSpacebarClick(true);
    await TrackerClient.instance.setEmgEnabled(true);
    await TrackerClient.instance.setMouseEnabled(true);
    final profileOk = await _setProfile('Benchmark', fresh: true);

    final appTime = BenchmarkLog.now();
    Map<String, dynamic>? clock;
    try {
      final r = await http
          .post(Uri.parse('${TrackerClient.baseUrl}/benchmark/start'),
              headers: {'Content-Type': 'application/json'}, body: jsonEncode({'dir': dir, 'app_time': appTime}))
          .timeout(const Duration(seconds: 5));
      clock = (jsonDecode(r.body) as Map).cast<String, dynamic>();
      if (clock['ok'] != true) error = 'Eye tracker did not start logging: ${clock['error']}';
    } catch (e) {
      error = 'Eye tracker not reachable: gaze is NOT recorded ($e)';
    }

    final views = WidgetsBinding.instance.platformDispatcher.views;
    final view = views.isEmpty ? null : views.first;
    final meta = {
      'participant': participant,
      'session': sessionId,
      'session_number': before + 1,
      'started': now.toIso8601String(),
      'app_version': '1.2.0',
      'selection': 'gaze + EMG click (dwell off)',
      'sentence_set': _setIndex == 0 ? 'A' : 'B',
      'stages': [for (final s in benchStages) s.id],
      'skipped_by_setup': skipStages.toList(),
      'setup': setup,
      'window_px': view == null ? null : [view.physicalSize.width.round(), view.physicalSize.height.round()],
      'device_pixel_ratio': view?.devicePixelRatio,
      'settings_before': _restore,
      'prediction_profile': profileOk ? 'Benchmark (fresh)' : 'NOT switched (backend not reachable)',
      'tracker_status_at_start': st?.raw,
      'clock': {'app_time': appTime, 'tracker_reply': clock},
      'seed': _seed,
    };
    _writeJson(_p(dir, 'meta.json'), meta);
    log.event('session_start', {'participant': participant, 'session': sessionId, 'setup': setup, 'clock': clock});
    log.event('stage_end', {'stage_id': 'setup'});

    stageIndex = 0;
    _skipForward();
    phase = BenchPhase.intro;
    notifyListeners();
  }

  /// Ends the session (also from "End session" at any stage). Data so far is kept.
  Future<void> end({bool early = false}) async {
    if (!active) return;
    final log = BenchmarkLog.instance;
    log.highlight.value = null;
    log.onSelect = null;
    log.event('session_end', {'ended_early': early});
    Map<String, dynamic>? stop;
    try {
      final r = await http
          .post(Uri.parse('${TrackerClient.baseUrl}/benchmark/stop'), headers: {'Content-Type': 'application/json'},
              body: '{}')
          .timeout(const Duration(seconds: 20));
      stop = (jsonDecode(r.body) as Map).cast<String, dynamic>();
    } catch (_) {}
    await log.close();
    try {
      final f = File(_p(dir, 'meta.json'));
      final m = (jsonDecode(f.readAsStringSync()) as Map).cast<String, dynamic>();
      m.addAll({
        'ended': DateTime.now().toIso8601String(),
        'ended_early': early,
        'attempts': attempts,
        'tracker_stop': stop,
      });
      _writeJson(f.path, m);
    } catch (_) {}
    // settings back as before the session
    flutterDwellEnabled.value = _restore['dwell'] as bool? ?? true;
    await TrackerClient.instance.setSpacebarClick(_restore['spacebar'] as bool? ?? true);
    await TrackerClient.instance.setEmgEnabled(_restore['emg'] as bool? ?? false);
    final prof = _restore['profile'] as String?;
    if (prof != null) await _setProfile(prof);
    phase = BenchPhase.finished;
    notifyListeners();
  }

  void reset() {
    phase = BenchPhase.setup;
    summary = '';
    notifyListeners();
  }

  // ── backend profile ────────────────────────────────────────────────────
  static Future<String?> _activeProfile() async {
    try {
      final r = await http.get(Uri.parse('http://127.0.0.1:8000/api/profile')).timeout(const Duration(seconds: 3));
      return (jsonDecode(r.body) as Map)['active']?.toString();
    } catch (_) {
      return null;
    }
  }

  static Future<bool> _setProfile(String name, {bool fresh = false}) async {
    try {
      final r = await http
          .post(Uri.parse('http://127.0.0.1:8000/api/profile'),
              headers: {'Content-Type': 'application/json'}, body: jsonEncode({'name': name, 'fresh': fresh}))
          .timeout(const Duration(seconds: 10));
      return r.statusCode == 200;
    } catch (_) {
      return false;
    }
  }

  // ── stages ─────────────────────────────────────────────────────────────
  void _skipForward() {
    while (stageIndex < benchStages.length && skipStages.contains(benchStages[stageIndex].id)) {
      BenchmarkLog.instance.event('skipped', {'stage_id': benchStages[stageIndex].id, 'by': 'setup'});
      stageIndex++;
    }
  }

  /// Intro -> the stage runs (keyboard stages: back to the keyboard screen).
  void beginStage() {
    final s = stage;
    attempts[s.id] = attempt + 1;
    final log = BenchmarkLog.instance;
    log.stage = s.id;
    log.attempt = attempt;
    log.event('stage_start', {'stage_id': s.id});
    summary = '';
    phase = BenchPhase.running;
    if (s.id == 'targets') _startTargets();
    if (s.id == 'typing') _startTyping();
    notifyListeners();
    if (s.inKeyboard) router?.go('/');
  }

  /// The stage is done: show Next / Retry.
  void finishStage(String text, [Map<String, dynamic>? result]) {
    final log = BenchmarkLog.instance;
    log.highlight.value = null;
    log.onSelect = null;
    log.event('stage_end', {'stage_id': stage.id, 'summary': text, ...?result});
    summary = text;
    phase = BenchPhase.check;
    notifyListeners();
    if (stage.inKeyboard) {
      clearText.value++;
      router?.push('/benchmark');
    }
  }

  void skipStage() {
    BenchmarkLog.instance.event('skipped', {'stage_id': stage.id, 'by': 'researcher'});
    _advance();
  }

  /// After a stage: 'next' / 'retry' / 'end'; [by] = 'participant' (gaze + EMG) or 'researcher' (mouse).
  Future<void> choose(String choice, String by) async {
    BenchmarkLog.instance.event('stage_choice', {'stage_id': stage.id, 'choice': choice, 'by': by});
    if (choice == 'end') return end(early: true);
    if (choice == 'retry') {
      phase = BenchPhase.intro;
      notifyListeners();
      return;
    }
    _advance();
  }

  void _advance() {
    stageIndex++;
    _skipForward();
    if (stageIndex >= benchStages.length) {
      stageIndex = benchStages.length - 1;
      unawaited(end());
      return;
    }
    phase = BenchPhase.intro;
    notifyListeners();
  }

  // ── target selection ───────────────────────────────────────────────────
  List<String> targets = [];
  int targetIndex = 0;
  double _cueT = 0;
  final List<Map<String, dynamic>> targetResults = [];

  void _startTargets() {
    targets = List.of(targetPool)..shuffle(Random(_seed + attempt));
    targetIndex = 0;
    targetResults.clear();
    clearText.value++;
    BenchmarkLog.instance.onSelect = _onTargetSelect;
    Timer(const Duration(milliseconds: 800), _cue);
  }

  void _cue() {
    if (phase != BenchPhase.running || stage.id != 'targets') return;
    final id = targets[targetIndex];
    BenchmarkLog.instance.highlight.value = id;
    _cueT = BenchmarkLog.now();
    BenchmarkLog.instance.event('cue', {'target': id, 'trial': targetIndex + 1});
    notifyListeners();
  }

  void _onTargetSelect(String id, String kind, String source) {
    if (stage.id != 'targets' || BenchmarkLog.instance.highlight.value == null) return;
    final target = targets[targetIndex];
    targetResults.add({'target': target, 'selected': id, 'correct': id == target, 'time_s': BenchmarkLog.now() - _cueT});
    BenchmarkLog.instance.highlight.value = null;
    targetIndex++;
    if (targetIndex >= targets.length) {
      final ok = targetResults.where((r) => r['correct'] == true).length;
      final mean = targetResults.map((r) => r['time_s'] as double).reduce((a, b) => a + b) / targetResults.length;
      finishStage('$ok of ${targets.length} correct · ${mean.toStringAsFixed(1)} s per selection',
          {'correct': ok, 'trials': targets.length, 'mean_time_s': mean});
      return;
    }
    notifyListeners();
    Timer(const Duration(milliseconds: 600), _cue); // short gap: the next frame is clearly a new target
  }

  // ── copy typing ────────────────────────────────────────────────────────
  List<String> phrases = [];
  int phraseIndex = 0;
  final List<TypedPhrase> typed = [];
  double? _firstSel, _lastSel;
  int _selections = 0;

  bool get typingActive => phase == BenchPhase.running && stage.id == 'typing';
  bool get targetsActive => phase == BenchPhase.running && stage.id == 'targets';
  String get currentPhrase => phrases.isEmpty ? '' : phrases[phraseIndex];
  bool get practice => phraseIndex == 0;

  void _startTyping() {
    // a retry uses the other set, so no sentence is typed twice
    final set = phraseSets[(_setIndex + attempt - 1) % 2];
    phrases = [practicePhrase, ...(List.of(set)..shuffle(Random(_seed + 7 * attempt)))];
    phraseIndex = 0;
    typed.clear();
    BenchmarkLog.instance.onSelect = _onTypingSelect;
    _showPhrase();
  }

  void _showPhrase() {
    _firstSel = _lastSel = null;
    _selections = 0;
    clearText.value++;
    BenchmarkLog.instance.event('phrase', {'index': phraseIndex, 'practice': practice, 'text': currentPhrase});
    notifyListeners();
  }

  void _onTypingSelect(String id, String kind, String source) {
    if (!typingActive || id == 'done') return;
    final t = BenchmarkLog.now();
    _firstSel ??= t;
    _lastSel = t;
    _selections++;
  }

  /// Done on the keyboard screen: [text] = what is in the text box.
  void phraseDone(String text) {
    if (!typingActive) return;
    final p = TypedPhrase(currentPhrase, text.trim(), practice, _firstSel, _lastSel, _selections);
    typed.add(p);
    final w = wpm(p);
    BenchmarkLog.instance.event('phrase_done', {
      'index': phraseIndex, 'practice': practice, 'target': p.target, 'typed': p.typed,
      'first_select_t': p.firstT, 'last_select_t': p.lastT, 'selections': p.selections,
      'wpm': w, 'error_rate': errorRate(p.target, p.typed),
    });
    phraseIndex++;
    if (phraseIndex >= phrases.length) {
      final test = typed.where((p) => !p.practice).toList();
      final w = test.map(wpm).whereType<double>().toList();
      final e = test.map((p) => errorRate(p.target, p.typed)).toList();
      final mw = w.isEmpty ? 0.0 : w.reduce((a, b) => a + b) / w.length;
      final me = e.isEmpty ? 0.0 : e.reduce((a, b) => a + b) / e.length;
      finishStage('${test.length} sentences · ${mw.toStringAsFixed(1)} WPM · ${(me * 100).toStringAsFixed(0)} % errors',
          {'sentences': test.length, 'mean_wpm': mw, 'mean_error_rate': me});
      return;
    }
    _showPhrase();
  }

  /// Words per minute (MacKenzie): (|T| - 1) / seconds from first to last selection * 60 / 5.
  static double? wpm(TypedPhrase p) {
    if (p.firstT == null || p.lastT == null || p.lastT! <= p.firstT! || p.typed.length < 2) return null;
    return (p.typed.length - 1) / (p.lastT! - p.firstT!) * 60 / 5;
  }

  /// Uncorrected error rate: minimum string distance / longer length (case and final full stop ignored).
  static double errorRate(String target, String typed) {
    String norm(String s) => s.toLowerCase().replaceAll(RegExp(r'[.\s]+$'), '').replaceAll(RegExp(r'\s+'), ' ').trim();
    final a = norm(target), b = norm(typed);
    final n = max(a.length, b.length);
    if (n == 0) return 0;
    var prev = List<int>.generate(b.length + 1, (i) => i);
    for (var i = 1; i <= a.length; i++) {
      final cur = List<int>.filled(b.length + 1, 0)..[0] = i;
      for (var j = 1; j <= b.length; j++) {
        cur[j] = min(min(cur[j - 1] + 1, prev[j] + 1), prev[j - 1] + (a[i - 1] == b[j - 1] ? 0 : 1));
      }
      prev = cur;
    }
    return prev[b.length] / n;
  }
}
