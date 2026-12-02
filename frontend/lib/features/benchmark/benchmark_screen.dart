import 'dart:async';
import 'dart:math';
import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';
import 'package:google_fonts/google_fonts.dart';
import '../../core/services/benchmark_log.dart';
import '../../core/services/tracker_client.dart';
import '../../core/theme/app_colors.dart';
import '../../core/widgets/ui_kit.dart';
import '../keyboard/gaze_keyboard.dart' show spacebarTrigger;
import 'benchmark_session.dart';

/// Benchmark runner (Settings > Benchmark session): setup -> for every stage: intro -> stage -> Next / Retry.
/// Target selection and copy typing run on the keyboard screen (benchmark_session.dart switches screens).
class BenchmarkScreen extends StatelessWidget {
  const BenchmarkScreen({super.key});

  @override
  Widget build(BuildContext context) {
    final b = BenchmarkSession.instance;
    return ListenableBuilder(
      listenable: b,
      builder: (context, _) {
        final running = b.phase == BenchPhase.running;
        final full = running && const {'dots1', 'dots2', 'emg', 'recentre'}.contains(b.stage.id);
        return Scaffold(
          backgroundColor: full ? Colors.white : AppColors.appBackground,
          appBar: full
              ? null
              : AppBar(
                  backgroundColor: AppColors.keyboardDark,
                  foregroundColor: Colors.white,
                  title: Text(
                      b.active ? 'Benchmark · ${b.participant} · ${b.sessionId.split('_').first}' : 'Benchmark session',
                      style: GoogleFonts.inter(fontWeight: FontWeight.w700)),
                  leading: IconButton(icon: const Icon(Icons.arrow_back_ios_new), onPressed: () => context.go('/')),
                ),
          body: switch (b.phase) {
            BenchPhase.setup => const _SetupForm(),
            BenchPhase.intro => _Intro(b),
            BenchPhase.running => switch (b.stage.id) {
                'calibration' => const _CalibrationRun(),
                'dots1' || 'dots2' => const _DotTest(),
                'recentre' => const _RecentreRun(),
                'emg' => const _EmgCheck(),
                _ => _Centered(children: [
                    _title('${b.stage.title} is running on the keyboard screen'),
                    const SizedBox(height: 16),
                    FilledButton(onPressed: () => context.go('/'), child: const Text('Go to the keyboard')),
                  ]),
              },
            BenchPhase.check => _Check(b),
            BenchPhase.finished => _Finished(b),
          },
        );
      },
    );
  }
}

Widget _title(String t) =>
    Text(t, textAlign: TextAlign.center, style: GoogleFonts.inter(fontSize: 26, fontWeight: FontWeight.w800, color: AppColors.keyboardDark));
Widget _text(String t, {double size = 16, Color color = const Color(0xFF5F6B7A)}) =>
    Text(t, textAlign: TextAlign.center, style: GoogleFonts.inter(fontSize: size, color: color, height: 1.4));

class _Centered extends StatelessWidget {
  final List<Widget> children;
  const _Centered({required this.children});
  @override
  Widget build(BuildContext context) => Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 760),
          child: Padding(
            padding: const EdgeInsets.all(24),
            child: Column(mainAxisSize: MainAxisSize.min, children: children),
          ),
        ),
      );
}

Widget _endButton(BuildContext context) => TextButton(
      onPressed: () => BenchmarkSession.instance.end(early: true),
      child: Text('End session', style: GoogleFonts.inter(color: Colors.black45)),
    );

// ── setup ────────────────────────────────────────────────────────────────

class _SetupForm extends StatefulWidget {
  const _SetupForm();
  @override
  State<_SetupForm> createState() => _SetupFormState();
}

class _SetupFormState extends State<_SetupForm> {
  bool _returning = false;
  String? _existing;
  final Map<String, String> _intake = {
    'age_band': '18-29', 'vision': 'none', 'eye_colour': 'dark brown', 'eye_tracker_before': 'no',
    'emg_site': 'forehead / eyebrow',
  };
  final _distance = TextEditingController(text: '60');
  final _screenW = TextEditingController(text: '');
  final _notes = TextEditingController();
  String _lighting = 'normal room light';
  bool _emg = true, _targets = true;
  bool _busy = false;

  static const _choices = {
    'age_band': ['18-29', '30-44', '45-59', '60+'],
    'vision': ['none', 'glasses', 'contact lenses'],
    'eye_colour': ['dark brown', 'brown', 'hazel / green', 'blue / grey'],
    'eye_tracker_before': ['no', 'yes'],
    'emg_site': ['forehead / eyebrow', 'temple', 'jaw', 'other'],
  };
  static const _labels = {
    'age_band': 'Age band', 'vision': 'Glasses / lenses', 'eye_colour': 'Eye colour',
    'eye_tracker_before': 'Used an eye tracker before', 'emg_site': 'EMG electrode site',
  };

  Widget _drop(String label, String value, List<String> items, ValueChanged<String> on) => ListTile(
        title: Text(label),
        trailing: DropdownButton<String>(
          value: value,
          items: [for (final i in items) DropdownMenuItem(value: i, child: Text(i))],
          onChanged: (v) => setState(() => on(v!)),
        ),
      );

  Widget _field(String label, TextEditingController c, {String? suffix, double width = 120}) => ListTile(
        title: Text(label),
        trailing: SizedBox(
          width: width,
          child: TextField(controller: c, decoration: InputDecoration(isDense: true, suffixText: suffix)),
        ),
      );

  @override
  Widget build(BuildContext context) {
    final people = BenchmarkSession.participants();
    final b = BenchmarkSession.instance;
    return MenuPage(
      child: ListView(padding: const EdgeInsets.all(20), children: [
        const SectionHeader('Participant'),
        SettingCard(children: [
          RadioListTile<bool>(
            value: false,
            groupValue: _returning,
            onChanged: (v) => setState(() => _returning = false),
            title: Text('New participant  ·  gets ID ${BenchmarkSession.nextId()}'),
          ),
          RadioListTile<bool>(
            value: true,
            groupValue: _returning,
            onChanged: people.isEmpty ? null : (v) => setState(() => _returning = true),
            title: const Text('Returning participant (new session under the same ID)'),
            secondary: !_returning || people.isEmpty
                ? null
                : DropdownButton<String>(
                    value: _existing ?? people.last['id'].toString(),
                    items: [for (final p in people) DropdownMenuItem(value: p['id'].toString(), child: Text(p['id'].toString()))],
                    onChanged: (v) => setState(() => _existing = v),
                  ),
          ),
        ]),
        if (!_returning) ...[
          const SectionHeader('About the participant (no names)'),
          SettingCard(children: [
            for (final k in _choices.keys) _drop(_labels[k]!, _intake[k]!, _choices[k]!, (v) => _intake[k] = v),
          ]),
        ],
        const SectionHeader('This session'),
        SettingCard(children: [
          _field('Eye-to-screen distance', _distance, suffix: 'cm'),
          _field('Screen width (visible area)', _screenW, suffix: 'cm'),
          _drop('Lighting', _lighting, const ['dim', 'normal room light', 'bright / daylight'], (v) => _lighting = v),
          SwitchListTile(value: _emg, onChanged: (v) => setState(() => _emg = v), title: const Text('EMG check stage')),
          SwitchListTile(
              value: _targets, onChanged: (v) => setState(() => _targets = v), title: const Text('Target selection stage')),
          _field('Notes', _notes, width: 360),
        ]),
        const SectionHeader('Before starting'),
        SettingCard(children: [
          ListTile(
            leading: const Icon(Icons.sensors, color: AppColors.primaryBlue),
            title: const Text('EMG: run Auto-calibrate in the EMG View'),
            subtitle: const Text('The settings found there are used for the whole session.'),
            trailing: OutlinedButton(onPressed: () => TrackerClient.instance.openEmgView(), child: const Text('Open EMG View')),
          ),
          ListenableBuilder(
            listenable: TrackerClient.instance,
            builder: (context, _) {
              final st = TrackerClient.instance.status;
              final ok = st != null && st.emg.ok;
              return ListTile(
                leading: Icon(ok ? Icons.check_circle : Icons.error_outline, color: ok ? AppColors.statusOnline : AppColors.statusWarning),
                title: Text(st == null ? 'Eye tracker not running' : 'EMG sensor: ${st.emg.text}'),
                subtitle: Text(st == null ? '' : 'Calibration ${st.calibrated ? 'grade ${st.gradeLetter}' : 'none yet'} · the session starts with a new calibration'),
              );
            },
          ),
        ]),
        const SizedBox(height: 20),
        if (b.error != null) Padding(padding: const EdgeInsets.only(bottom: 12), child: _text(b.error!, color: AppColors.statusOffline)),
        Align(
          alignment: Alignment.centerRight,
          child: FilledButton.icon(
            icon: const Icon(Icons.play_arrow),
            label: Text(_busy ? 'Starting…' : 'Start session'),
            onPressed: _busy
                ? null
                : () async {
                    setState(() => _busy = true);
                    await b.start(
                      existingId: _returning ? (_existing ?? people.last['id'].toString()) : null,
                      intake: _returning ? null : Map.of(_intake),
                      setup: {
                        'eye_screen_cm': double.tryParse(_distance.text.trim()),
                        'screen_width_cm': double.tryParse(_screenW.text.trim()),
                        'lighting': _lighting,
                        'notes': _notes.text.trim(),
                        'skip': [if (!_emg) 'emg', if (!_targets) 'targets'],
                      },
                    );
                    if (mounted) setState(() => _busy = false);
                  },
          ),
        ),
      ]),
    );
  }
}

// ── intro / check / finished ─────────────────────────────────────────────

class _Intro extends StatelessWidget {
  final BenchmarkSession b;
  const _Intro(this.b);
  @override
  Widget build(BuildContext context) {
    final n = benchStages.indexOf(b.stage) + 1;
    return _Centered(children: [
      _text('Stage $n of ${benchStages.length}${b.attempt > 0 ? ' · attempt ${b.attempt + 1}' : ''}'),
      const SizedBox(height: 8),
      _title(b.stage.title),
      const SizedBox(height: 14),
      _text(b.stage.instruction, size: 19, color: AppColors.keyboardDark),
      if (b.error != null) ...[const SizedBox(height: 12), _text(b.error!, color: AppColors.statusOffline)],
      const SizedBox(height: 28),
      SizedBox(
        width: 320,
        child: DwellActionButton(
            label: 'Start', icon: Icons.play_arrow_rounded, color: AppColors.primaryBlue, logId: 'start', onTap: b.beginStage),
      ),
      const SizedBox(height: 14),
      Row(mainAxisAlignment: MainAxisAlignment.center, children: [
        TextButton(onPressed: b.skipStage, child: Text('Skip stage', style: GoogleFonts.inter(color: Colors.black45))),
        const SizedBox(width: 12),
        _endButton(context),
      ]),
    ]);
  }
}

class _Check extends StatelessWidget {
  final BenchmarkSession b;
  const _Check(this.b);
  String get _by => BenchmarkLog.instance.lastSource == 'mouse' ? 'researcher' : 'participant';
  @override
  Widget build(BuildContext context) {
    return _Centered(children: [
      const Icon(Icons.check_circle_outline, color: AppColors.statusOnline, size: 48),
      const SizedBox(height: 8),
      _title('${b.stage.title} done'),
      const SizedBox(height: 10),
      _text(b.summary.isEmpty ? ' ' : b.summary, size: 20, color: AppColors.keyboardDark),
      const SizedBox(height: 30),
      Row(children: [
        Expanded(
          child: DwellActionButton(
              label: 'Retry', icon: Icons.replay_rounded, color: AppColors.statusWarning, height: 110, logId: 'retry',
              onTap: () => b.choose('retry', _by)),
        ),
        const SizedBox(width: 24),
        Expanded(
          child: DwellActionButton(
              label: 'Next', icon: Icons.arrow_forward_rounded, color: AppColors.statusOnline, height: 110, logId: 'next',
              onTap: () => b.choose('next', _by)),
        ),
      ]),
      const SizedBox(height: 16),
      _endButton(context),
    ]);
  }
}

class _Finished extends StatelessWidget {
  final BenchmarkSession b;
  const _Finished(this.b);
  @override
  Widget build(BuildContext context) => _Centered(children: [
        const Icon(Icons.task_alt, color: AppColors.statusOnline, size: 52),
        const SizedBox(height: 10),
        _title('Session saved'),
        const SizedBox(height: 10),
        _text('${b.participant} · ${b.sessionId}'),
        const SizedBox(height: 4),
        SelectableText(b.dir, style: GoogleFonts.inter(fontSize: 12, color: Colors.black45)),
        const SizedBox(height: 24),
        Row(mainAxisAlignment: MainAxisAlignment.center, children: [
          OutlinedButton(onPressed: () => context.go('/'), child: const Text('Back to the keyboard')),
          const SizedBox(width: 12),
          FilledButton(onPressed: b.reset, child: const Text('New session')),
        ]),
      ]);
}

// ── calibration ──────────────────────────────────────────────────────────

class _CalibrationRun extends StatefulWidget {
  const _CalibrationRun();
  @override
  State<_CalibrationRun> createState() => _CalibrationRunState();
}

class _CalibrationRunState extends State<_CalibrationRun> {
  StreamSubscription<String>? _sub;
  String _status = 'Starting the calibration…';

  @override
  void initState() {
    super.initState();
    final c = TrackerClient.instance;
    _sub = c.messages.listen((m) {
      final s = BenchmarkSession.instance;
      if (s.phase != BenchPhase.running || s.stage.id != 'calibration') return;
      if (m.startsWith('Calibration complete')) {
        final st = c.status;
        s.finishStage(m.replaceFirst('Calibration complete · ', ''),
            {'grade': st?.grade, 'mean_error_px': st?.meanErrorPx, 'message': m});
      } else if (m.toLowerCase().contains('calibration') && m.toLowerCase().contains('cancel')) {
        s.finishStage('Calibration cancelled', {'message': m, 'cancelled': true});
      } else if (m.contains('not running') || m.contains('already running')) {
        setState(() => _status = m);
      }
    });
    c.useFastPolling(true);
    unawaited(c.startCalibration());
  }

  @override
  void dispose() {
    _sub?.cancel();
    TrackerClient.instance.useFastPolling(false);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => _Centered(children: [
        const CircularProgressIndicator(),
        const SizedBox(height: 20),
        _title('Calibration'),
        const SizedBox(height: 10),
        _text('$_status\nThe calibration runs in the tracker window; this page continues when it ends.'),
        const SizedBox(height: 20),
        TextButton(
          onPressed: () => BenchmarkSession.instance.finishStage('Calibration result not received', {'manual': true}),
          child: Text('Continue without result', style: GoogleFonts.inter(color: Colors.black45)),
        ),
      ]);
}

// ── accuracy test (15 dots, then 5 dots) ──────────────────────────────────────────────

class _DotTest extends StatefulWidget {
  final bool five; // the 5 drift-check dots (accuracy test 2 and after the re-centre)
  final void Function(String summary, Map<String, dynamic> result)? onDone; // null = finishes the stage
  const _DotTest({this.five = false, this.onDone});
  @override
  State<_DotTest> createState() => _DotTestState();
}

class _DotTestState extends State<_DotTest> with SingleTickerProviderStateMixin {
  static const Duration showFor = Duration(milliseconds: 1500);
  static const double margin = 0.07;
  final GlobalKey _area = GlobalKey();
  late final AnimationController _ring = AnimationController(vsync: this, duration: showFor);
  late final List<Offset> _order; // fractions of the area
  int _i = -1;
  Timer? _timer;
  final List<double> _errors = [];
  final List<List<int>> _cursorSamples = [];
  List<int>? _dotPx;
  double _dotT = 0;

  @override
  void initState() {
    super.initState();
    // test 1: 5 columns x 3 rows = 15 dots; test 2 (drift check): the 4 corners and the centre (same positions as
    // dots of test 1, so the error can be compared point by point)
    const cols = 5, rows = 3;
    Offset at(int c, int r) =>
        Offset(margin + c * (1 - 2 * margin) / (cols - 1), margin + r * (1 - 2 * margin) / (rows - 1));
    final pts = widget.five || BenchmarkSession.instance.stage.id == 'dots2'
        ? <Offset>[at(0, 0), at(cols - 1, 0), at(2, 1), at(0, rows - 1), at(cols - 1, rows - 1)]
        : <Offset>[for (var r = 0; r < rows; r++) for (var c = 0; c < cols; c++) at(c, r)];
    _order = pts..shuffle(Random(DateTime.now().millisecondsSinceEpoch));
    TrackerClient.instance.useFastPolling(true);
    TrackerClient.instance.addListener(_sample);
    _timer = Timer(const Duration(milliseconds: 1200), _next);
  }

  @override
  void dispose() {
    _timer?.cancel();
    _ring.dispose();
    TrackerClient.instance.removeListener(_sample);
    TrackerClient.instance.useFastPolling(false);
    super.dispose();
  }

  /// Rough live check only (smoothed cursor, ~7 samples/s): the real accuracy comes from gaze.csv afterwards.
  void _sample() {
    final cur = TrackerClient.instance.status?.cursor;
    if (_dotPx == null || cur == null || cur.length < 2) return;
    if (BenchmarkLog.now() - _dotT < 0.6) return; // the eyes and the cursor arrive first
    _cursorSamples.add([(cur[0] as num).round(), (cur[1] as num).round()]);
  }

  void _closeDot() {
    if (_dotPx != null && _cursorSamples.isNotEmpty) {
      final xs = _cursorSamples.map((p) => p[0]).toList()..sort();
      final ys = _cursorSamples.map((p) => p[1]).toList()..sort();
      final mx = xs[xs.length ~/ 2], my = ys[ys.length ~/ 2];
      _errors.add(sqrt(pow(mx - _dotPx![0], 2) + pow(my - _dotPx![1], 2)));
    }
    _cursorSamples.clear();
  }

  void _next() {
    if (!mounted) return;
    _closeDot();
    _i++;
    if (_i >= _order.length) {
      BenchmarkLog.instance.event('cue', {'target': 'end'});
      final e = List.of(_errors)..sort();
      final med = e.isEmpty ? null : e[e.length ~/ 2];
      final text = med == null
          ? '${_order.length} dots shown'
          : '${_order.length} dots shown · cursor error ≈ ${med.round()} px (rough live value)';
      final result = {'dots': _order.length, 'rough_cursor_median_px': med};
      (widget.onDone ?? BenchmarkSession.instance.finishStage)(text, result);
      return;
    }
    setState(() {});
    WidgetsBinding.instance.addPostFrameCallback((_) {
      final box = _area.currentContext?.findRenderObject() as RenderBox?;
      if (box == null) return;
      final f = _order[_i];
      final global = box.localToGlobal(Offset(f.dx * box.size.width, f.dy * box.size.height));
      _dotPx = BenchmarkLog.screenPoint(global);
      _dotT = BenchmarkLog.now();
      BenchmarkLog.instance.event('cue', {'target': 'dot', 'trial': _i + 1, 'fx': f.dx, 'fy': f.dy, 'x': _dotPx![0], 'y': _dotPx![1]});
      _ring.forward(from: 0);
    });
    _timer = Timer(showFor, _next);
  }

  @override
  Widget build(BuildContext context) {
    return Stack(key: _area, children: [
      Positioned(
        left: 16,
        top: 12,
        child: Text(_i < 0 ? 'Get ready…' : 'Dot ${_i + 1} of ${_order.length}',
            style: GoogleFonts.inter(fontSize: 14, color: Colors.black38)),
      ),
      Positioned(right: 8, top: 4, child: _endButton(context)),
      if (_i >= 0 && _i < _order.length)
        LayoutBuilder(builder: (context, c) {
          final f = _order[_i];
          return Stack(children: [
            Positioned(
              left: f.dx * c.maxWidth - 40,
              top: f.dy * c.maxHeight - 40,
              width: 80,
              height: 80,
              child: AnimatedBuilder(
                animation: _ring,
                builder: (context, _) => CustomPaint(painter: _DotPainter(_ring.value)),
              ),
            ),
          ]);
        }),
    ]);
  }
}

class _DotPainter extends CustomPainter {
  final double t;
  _DotPainter(this.t);
  @override
  void paint(Canvas canvas, Size size) {
    final c = size.center(Offset.zero);
    final double r = 10 + 28 * (1 - min(1.0, t * 2.5)).toDouble(); // shrinking ring draws the eyes to the centre
    canvas.drawCircle(c, r, Paint()
      ..color = AppColors.primaryBlue.withValues(alpha: 0.5)
      ..style = PaintingStyle.stroke
      ..strokeWidth = 3);
    canvas.drawCircle(c, 7, Paint()..color = AppColors.primaryBlue);
    canvas.drawCircle(c, 2, Paint()..color = Colors.white);
  }

  @override
  bool shouldRepaint(_DotPainter old) => old.t != t;
}

// ── Quick Re-centre + 5-dot re-test ──────────────────────────────────────

class _RecentreRun extends StatefulWidget {
  const _RecentreRun();
  @override
  State<_RecentreRun> createState() => _RecentreRunState();
}

class _RecentreRunState extends State<_RecentreRun> {
  StreamSubscription<String>? _sub;
  String? _result; // tracker message; set = the re-centre is over and the dot re-test runs

  @override
  void initState() {
    super.initState();
    final c = TrackerClient.instance;
    _sub = c.messages.listen((m) {
      if (_result != null || !(m.startsWith('Re-centre') || m.startsWith('Shift too large'))) return;
      BenchmarkLog.instance.event('recentre_result', {'message': m});
      if (mounted) setState(() => _result = m);
    });
    unawaited(c.startRecentre());
  }

  @override
  void dispose() {
    _sub?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (_result == null) {
      return _Centered(children: [
        const CircularProgressIndicator(),
        const SizedBox(height: 20),
        _title('Quick Re-centre'),
        const SizedBox(height: 10),
        _text('Look at the 5 dots in the tracker window. The test dots follow here.'),
        const SizedBox(height: 20),
        TextButton(
          onPressed: () => setState(() => _result = 'no result received'),
          child: Text('Continue without result', style: GoogleFonts.inter(color: Colors.black45)),
        ),
      ]);
    }
    return _DotTest(
      five: true,
      onDone: (text, result) => BenchmarkSession.instance
          .finishStage('$_result · $text', {...result, 'recentre': _result}),
    );
  }
}

// ── EMG check ────────────────────────────────────────────────────────────

class _EmgCheck extends StatefulWidget {
  const _EmgCheck();
  @override
  State<_EmgCheck> createState() => _EmgCheckState();
}

class _EmgCheckState extends State<_EmgCheck> {
  static const int restS = 10, cues = 10, talkS = 10;
  static const double cueShowS = 1.5, matchS = 2.0;
  String _phase = 'ready';
  String _big = 'Get ready', _small = '';
  Color _color = AppColors.keyboardDark;
  int _cue = 0;
  final List<double> _cueTimes = [];
  final List<double> _presses = [];
  final Random _rnd = Random();
  Timer? _timer, _tick;
  double _phaseEnd = 0;

  @override
  void initState() {
    super.initState();
    spacebarTrigger.addListener(_press);
    _timer = Timer(const Duration(seconds: 2), _rest);
  }

  @override
  void dispose() {
    _timer?.cancel();
    _tick?.cancel();
    spacebarTrigger.removeListener(_press);
    super.dispose();
  }

  void _press() {
    final t = BenchmarkLog.now();
    _presses.add(t);
    BenchmarkLog.instance.event('space_press', {'phase': _phase});
  }

  void _set(String phase, String big, String small, Color color) {
    if (!mounted) return;
    setState(() {
      _phase = phase;
      _big = big;
      _small = small;
      _color = color;
    });
  }

  void _countdown(String phase, String big, int seconds, VoidCallback then) {
    _phaseEnd = BenchmarkLog.now() + seconds;
    BenchmarkLog.instance.event('emg_phase', {'phase': phase, 'seconds': seconds});
    _tick?.cancel();
    _tick = Timer.periodic(const Duration(milliseconds: 250), (_) {
      final left = (_phaseEnd - BenchmarkLog.now()).ceil();
      _set(phase, big, '$left s', AppColors.keyboardDark);
    });
    _timer = Timer(Duration(seconds: seconds), () {
      _tick?.cancel();
      then();
    });
  }

  void _rest() => _countdown('rest', 'Relax. Do not squeeze.', restS, _nextCue);

  void _nextCue() {
    if (_cue >= cues) {
      _countdown('talk', 'Please talk (for example count out loud)', talkS, _finish);
      return;
    }
    _set('cues', 'Wait…', 'Squeeze ${_cue + 1} of $cues comes soon', Colors.black38);
    BenchmarkLog.instance.event('emg_phase', {'phase': 'cues'});
    _timer = Timer(Duration(milliseconds: 1500 + _rnd.nextInt(1500)), () { // 1.5-3 s, random: no guessing the rhythm
      _cue++;
      _cueTimes.add(BenchmarkLog.now());
      BenchmarkLog.instance.event('cue', {'target': 'squeeze', 'trial': _cue});
      _set('cues', 'Squeeze now', '$_cue of $cues', AppColors.statusOnline);
      _timer = Timer(Duration(milliseconds: (cueShowS * 1000).round()), _nextCue);
    });
  }

  void _finish() {
    var hit = 0;
    final used = <double>{};
    for (final c in _cueTimes) {
      final m = _presses.where((p) => p >= c && p <= c + matchS && !used.contains(p));
      if (m.isNotEmpty) {
        hit++;
        used.add(m.first);
      }
    }
    final extra = _presses.length - used.length;
    BenchmarkSession.instance.finishStage('$hit of $cues squeezes detected · $extra extra clicks',
        {'cues': cues, 'detected': hit, 'extra_clicks': extra});
  }

  @override
  Widget build(BuildContext context) {
    return Stack(children: [
      Positioned(right: 8, top: 4, child: _endButton(context)),
      Center(
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          Text(_big, textAlign: TextAlign.center, style: GoogleFonts.inter(fontSize: 54, fontWeight: FontWeight.w800, color: _color)),
          const SizedBox(height: 14),
          _text(_small, size: 22),
        ]),
      ),
    ]);
  }
}
