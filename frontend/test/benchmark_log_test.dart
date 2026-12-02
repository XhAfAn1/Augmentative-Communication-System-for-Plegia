// Benchmark sessions (2026-11-25): selections on the keyboard screen are written to events.jsonl with id, kind,
// source, screen rectangle and the text before / after; the target frame is drawn; scoring helpers.
import 'dart:convert';
import 'dart:io';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:synaptalk/core/services/benchmark_log.dart';
import 'package:synaptalk/core/widgets/dwell_wrapper.dart' show BenchmarkHighlight;
import 'package:synaptalk/features/benchmark/benchmark_session.dart';
import 'package:synaptalk/features/keyboard/keyboard_screen.dart';

void main() {
  testWidgets('selections are logged with text before / after, and the target frame shows', (tester) async {
    SharedPreferences.setMockInitialValues({});
    tester.view.physicalSize = const Size(1920, 1080);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    final dir = Directory.systemTemp.createTempSync('bench_log_test');
    addTearDown(() => dir.deleteSync(recursive: true));

    final log = BenchmarkLog.instance;
    log.open(dir.path);
    log.stage = 'typing';
    log.attempt = 1;
    final selected = <String>[];
    log.onSelect = (id, kind, source) => selected.add('$id/$kind/$source');

    await tester.pumpWidget(const MaterialApp(home: KeyboardScreen()));
    await tester.pump(const Duration(milliseconds: 100));

    await tester.tap(find.text('q'));
    await tester.pump(const Duration(milliseconds: 200));
    await tester.tap(find.text('Space'));
    await tester.pump(const Duration(milliseconds: 200));
    expect(selected, ['key:q/letter/mouse', 'key:space/space/mouse']);

    // target selection: only the framed key gets the orange overlay
    log.highlight.value = 'key:p';
    await tester.pump();
    final frames = find.descendant(of: find.byType(BenchmarkHighlight), matching: find.byType(IgnorePointer));
    expect(frames, findsOneWidget);
    log.highlight.value = null;
    await tester.pump();

    await log.close();
    final lines = File('${dir.path}${Platform.pathSeparator}events.jsonl')
        .readAsLinesSync()
        .map((l) => jsonDecode(l) as Map<String, dynamic>)
        .where((e) => e['type'] == 'select')
        .toList();
    expect(lines.length, 2);
    expect(lines[0]['id'], 'key:q');
    expect(lines[0]['text_before'], '');
    expect(lines[0]['text_after'], 'q');
    expect(lines[1]['text_after'], 'q ');
    expect(lines[0]['stage'], 'typing');
    final rect = (lines[0]['rect'] as Map).cast<String, dynamic>();
    expect(rect['w'] as int, greaterThan(20));
    expect(lines[0]['t'] as num, greaterThan(1.7e9)); // wall clock seconds
    log.onSelect = null;
    await tester.pumpWidget(const SizedBox());
  });

  test('scoring helpers: error rate and WPM', () {
    expect(BenchmarkSession.errorRate('i need water', 'I need water.'), 0); // case + final full stop ignored
    expect(BenchmarkSession.errorRate('abcd', 'abxd'), closeTo(0.25, 1e-9));
    expect(BenchmarkSession.errorRate('abcd', ''), 1);
    // 11 characters in 12 s -> (11 - 1) / 12 * 60 / 5 = 10 WPM
    expect(BenchmarkSession.wpm(TypedPhrase('x', 'hello there', false, 100, 112, 11)), closeTo(10, 1e-9));
    expect(BenchmarkSession.wpm(TypedPhrase('x', 'h', false, 100, 112, 1)), isNull);
  });
}
