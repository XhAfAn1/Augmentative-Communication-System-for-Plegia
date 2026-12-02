import 'dart:convert';
import 'dart:io';
import 'package:flutter/widgets.dart';
import 'win_native.dart';

/// App side of a benchmark session (result analysis/BENCHMARK_SESSION_PLAN.md): writes `events.jsonl` in the session
/// folder, one JSON object per line. Every line has `t` (wall clock, seconds since 1970, the same clock as the
/// tracker's gaze.csv), `type`, `stage` and `attempt`. Positions are SCREEN pixels (window position added), so they
/// can be compared with the gaze directly. When no session runs, every call returns at once and writes nothing.
class BenchmarkLog {
  BenchmarkLog._();
  static final BenchmarkLog instance = BenchmarkLog._();

  RandomAccessFile? _file; // written directly (a few events per second): nothing waits in a buffer if the PC goes off
  String? dir;
  String stage = '';
  int attempt = 0;

  bool get active => _file != null;

  /// The keyboard screen's text, read before and after every selection (text_before / text_after).
  String Function()? textProvider;

  /// Target selection stage: the id of the button to select now (drawn with an orange frame), or null.
  final ValueNotifier<String?> highlight = ValueNotifier<String?>(null);

  /// Called after every logged selection (the session checks targets / counts selections).
  void Function(String id, String kind, String source)? onSelect;

  /// How the last selection was made: dwell / space (EMG or keyboard) / mouse.
  String lastSource = '';

  void open(String folder) {
    close();
    dir = folder;
    _file = File('$folder${Platform.pathSeparator}events.jsonl').openSync(mode: FileMode.append);
  }

  Future<void> close() async {
    final f = _file;
    _file = null;
    highlight.value = null;
    if (f != null) {
      try {
        f.flushSync();
        f.closeSync();
      } catch (_) {}
    }
  }

  static double now() => DateTime.now().microsecondsSinceEpoch / 1e6;

  void event(String type, [Map<String, dynamic>? fields]) {
    final f = _file;
    if (f == null) return;
    try {
      final line = jsonEncode({'t': double.parse(now().toStringAsFixed(3)), 'type': type, 'stage': stage,
          'attempt': attempt, ...?fields});
      f.writeStringSync('$line\n');
    } catch (_) {}
  }

  // ── positions ───────────────────────────────────────────────────────

  static double get _dpr {
    final v = WidgetsBinding.instance.platformDispatcher.views;
    return v.isEmpty ? 1.0 : v.first.devicePixelRatio;
  }

  /// A point in the app (global logical px) -> [x, y] in screen px.
  static List<int> screenPoint(Offset p) {
    final o = WinNative.clientOrigin();
    final d = _dpr;
    return [(o.$1 + p.dx * d).round(), (o.$2 + p.dy * d).round()];
  }

  /// The widget's box -> {x, y, w, h} in screen px (null if not laid out).
  static Map<String, int>? screenRect(BuildContext context) {
    final ro = context.findRenderObject();
    if (ro is! RenderBox || !ro.attached || !ro.hasSize) return null;
    final tl = screenPoint(ro.localToGlobal(Offset.zero));
    final d = _dpr;
    return {'x': tl[0], 'y': tl[1], 'w': (ro.size.width * d).round(), 'h': (ro.size.height * d).round()};
  }

  // ── buttons (called by DwellWrapper and KeyboardKey for buttons that have an id) ─────────────────────

  void hover(BuildContext context, String id, bool enter, Offset? cursor) {
    if (!active) return;
    event(enter ? 'hover_enter' : 'hover_exit',
        {'id': id, if (enter) 'rect': screenRect(context), if (cursor != null) 'cursor': screenPoint(cursor)});
  }

  /// Wraps a selection: logs text before / after, where it was and how it was made (dwell / space / mouse).
  void select(BuildContext context, String id, String kind, String label, String source, Offset? cursor,
      VoidCallback action) {
    lastSource = source;
    if (!active) {
      action();
      return;
    }
    final rect = screenRect(context);
    final before = textProvider?.call();
    action();
    event('select', {
      'id': id, 'kind': kind, 'label': label, 'source': source, 'rect': rect,
      if (cursor != null) 'cursor': screenPoint(cursor),
      if (before != null) 'text_before': before,
      if (textProvider != null) 'text_after': textProvider!(),
    });
    onSelect?.call(id, kind, source);
  }
}
