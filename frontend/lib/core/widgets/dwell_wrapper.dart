import 'package:flutter/material.dart';
import '../constants/app_constants.dart';
import '../theme/app_colors.dart';
import '../services/gaze_offset_learner.dart';
import '../services/benchmark_log.dart';
import '../../features/keyboard/gaze_keyboard.dart' show spacebarTrigger, flutterDwellEnabled, selectionFeedback;

/// Dwell time for every gaze button (Settings > Dwell Time, saved). A widget can still pass its own duration.
final ValueNotifier<int> dwellDurationMs = ValueNotifier<int>(AppConstants.dwellDurationMs);

/// Draws a rounded-rect progress ring for dwell selection.
/// Shared by all interactive widgets (words, sentences, buttons).
class DwellPainter extends CustomPainter {
  final double progress;
  final Color color;
  final double radius;

  const DwellPainter({
    required this.progress,
    required this.color,
    required this.radius,
  });

  @override
  void paint(Canvas canvas, Size size) {
    if (progress <= 0) return;
    final paint = Paint()
      ..color = color
      ..strokeWidth = 3.0
      ..style = PaintingStyle.stroke
      ..strokeCap = StrokeCap.round;

    final path = Path()
      ..addRRect(RRect.fromRectAndRadius(
        Rect.fromLTWH(1.5, 1.5, size.width - 3, size.height - 3),
        Radius.circular(radius),
      ));

    for (final metric in path.computeMetrics()) {
      canvas.drawPath(metric.extractPath(0, metric.length * progress), paint);
    }
  }

  @override
  bool shouldRepaint(DwellPainter old) => old.progress != progress;
}

/// A wrapper that adds dwell auto-select behavior to any child widget.
/// When a user hovers over the widget for [dwellDuration], it auto-fires [onTap].
class DwellWrapper extends StatefulWidget {
  final Widget Function(bool hovering, AnimationController dwellCtrl) builder;
  final VoidCallback onTap;
  final Duration? dwellDuration; // null = the global Dwell Time setting
  final Color dwellColor;
  final double borderRadius;
  /// Benchmark sessions: id / kind / label of this button in events.jsonl (null = not logged)
  final String? logId;
  final String logKind;
  final String? logLabel;

  const DwellWrapper({
    super.key,
    required this.builder,
    required this.onTap,
    this.dwellDuration,
    this.dwellColor = AppColors.dwellRing,
    this.borderRadius = 8.0,
    this.logId,
    this.logKind = 'button',
    this.logLabel,
  });

  @override
  State<DwellWrapper> createState() => _DwellWrapperState();
}

class _DwellWrapperState extends State<DwellWrapper>
    with SingleTickerProviderStateMixin {
  late AnimationController _dwellCtrl;
  bool _hovering = false;
  final HoverTrail _trail = HoverTrail(); // where the cursor rested (Auto re-centre)
  Offset? _lastPos; // last cursor position over this button (benchmark log)

  @override
  void initState() {
    super.initState();
    _dwellCtrl = AnimationController(
      vsync: this,
      duration: widget.dwellDuration ?? Duration(milliseconds: dwellDurationMs.value),
    )..addStatusListener((s) {
        if (s == AnimationStatus.completed) {
          _onDwellFired('dwell');
        }
      });
    spacebarTrigger.addListener(_onSpacebarTrigger);
    dwellDurationMs.addListener(_onDwellTimeChanged);
  }

  void _onDwellTimeChanged() {
    if (widget.dwellDuration == null) {
      _dwellCtrl.duration = Duration(milliseconds: dwellDurationMs.value);
    }
  }

  void _onSpacebarTrigger() {
    if (_hovering) {
      _dwellCtrl.reset();
      _onDwellFired('space');
    }
  }

  void _run(String source) {
    final id = widget.logId;
    if (id == null) {
      widget.onTap();
    } else {
      BenchmarkLog.instance.select(context, id, widget.logKind, widget.logLabel ?? id, source, _lastPos, widget.onTap);
    }
  }

  @override
  void dispose() {
    spacebarTrigger.removeListener(_onSpacebarTrigger);
    dwellDurationMs.removeListener(_onDwellTimeChanged);
    _dwellCtrl.dispose();
    super.dispose();
  }

  void _onDwellFired(String source) {   // dwell or Spacebar (not a mouse click)
    selectionFeedback();
    GazeOffsetLearner.instance.selected(context, _trail);
    _run(source);
    _dwellCtrl.reset();
  }

  @override
  Widget build(BuildContext context) {
    final body = MouseRegion(
      cursor: SystemMouseCursors.click,
      onEnter: (e) {
        _trail
          ..clear()
          ..add(e.position);
        _lastPos = e.position;
        if (widget.logId != null) BenchmarkLog.instance.hover(context, widget.logId!, true, e.position);
        setState(() => _hovering = true);
        if (flutterDwellEnabled.value) {
          _dwellCtrl.forward();
        }
      },
      onHover: (e) {
        _trail.add(e.position);
        _lastPos = e.position;
      },
      onExit: (e) {
        if (widget.logId != null) BenchmarkLog.instance.hover(context, widget.logId!, false, e.position);
        setState(() => _hovering = false);
        _dwellCtrl.reset();
      },
      child: GestureDetector(
        onTap: () {
          _dwellCtrl.reset();
          selectionFeedback();
          _run('mouse');
        },
        child: AnimatedBuilder(
          animation: _dwellCtrl,
          builder: (context, child) {
            return Stack(
              children: [
                child!,
                if (_hovering && _dwellCtrl.value > 0)
                  Positioned.fill(
                    child: CustomPaint(
                      painter: DwellPainter(
                        progress: _dwellCtrl.value,
                        color: widget.dwellColor,
                        radius: widget.borderRadius,
                      ),
                    ),
                  ),
              ],
            );
          },
          child: widget.builder(_hovering, _dwellCtrl),
        ),
      ),
    );
    final id = widget.logId;
    if (id == null) return body;
    return BenchmarkHighlight(id: id, radius: widget.borderRadius, child: body);
  }
}

/// Benchmark target selection: an orange frame around the button whose id is BenchmarkLog.highlight.
class BenchmarkHighlight extends StatelessWidget {
  final String id;
  final double radius;
  final Widget child;
  const BenchmarkHighlight({super.key, required this.id, required this.radius, required this.child});

  static const Color color = Color(0xFFFF8F00);

  @override
  Widget build(BuildContext context) {
    return ValueListenableBuilder<String?>(
      valueListenable: BenchmarkLog.instance.highlight,
      child: child,
      // always the same Stack (the button keeps its state), passthrough = the button keeps its own size rules
      builder: (context, h, child) => Stack(fit: StackFit.passthrough, children: [
        child!,
        if (h == id)
          Positioned.fill(
            child: IgnorePointer(
              child: Container(
                decoration: BoxDecoration(
                  color: color.withValues(alpha: 0.18),
                  border: Border.all(color: color, width: 4),
                  borderRadius: BorderRadius.circular(radius),
                ),
              ),
            ),
          ),
      ]),
    );
  }
}
