import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

/// A firework that launches a rocket and bursts into the outline of a
/// penguin, with two plain bursts on the sides. Plays [cycles] times.
class PenguinFirework extends StatefulWidget {
  const PenguinFirework({super.key, this.cycles = 3});

  final int cycles;

  /// Length of one launch → burst → hold → fade cycle.
  static const cycleDuration = Duration(milliseconds: 3400);

  @override
  State<PenguinFirework> createState() => _PenguinFireworkState();
}

class _PenguinFireworkState extends State<PenguinFirework>
    with SingleTickerProviderStateMixin {
  late final AnimationController _controller;
  late final List<_Spark> _penguin = _penguinSparks(math.Random(7));
  late final List<_Spark> _ring = _ringSparks(math.Random(11));

  @override
  void initState() {
    super.initState();
    _controller = AnimationController(
      vsync: this,
      duration: PenguinFirework.cycleDuration * widget.cycles,
    )..forward();
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => RepaintBoundary(
    child: CustomPaint(
      size: Size.infinite,
      painter: _FireworkPainter(
        progress: _controller,
        cycles: widget.cycles,
        penguin: _penguin,
        ring: _ring,
      ),
    ),
  );
}

/// One particle: where it ends up (in unit coordinates of its shape) and
/// how it looks.
class _Spark {
  const _Spark(this.target, this.color, this.radius, this.phase, this.delay);

  final Offset target;
  final Color color;
  final double radius;

  /// Twinkle phase, radians.
  final double phase;

  /// Launch delay as a fraction of the flight time.
  final double delay;
}

const _outline = Color(0xFF80D8FF);
const _belly = Color(0xFFFFFFFF);
const _orange = Color(0xFFFFA726);

/// Sparks along the outlines of a penguin in a box of x, y ∈ [-1, 1]
/// (y down).
List<_Spark> _penguinSparks(math.Random random) {
  final head = Path()
    ..addOval(Rect.fromCircle(center: const Offset(0, -0.55), radius: 0.33));
  final body = Path()
    ..addOval(
      Rect.fromCenter(center: const Offset(0, 0.2), width: 1.1, height: 1.42),
    );
  final silhouette = Path.combine(PathOperation.union, head, body);
  final belly = Path()
    ..addOval(
      Rect.fromCenter(center: const Offset(0, 0.3), width: 0.68, height: 1),
    );
  final leftWing = Path()
    ..moveTo(-0.5, -0.08)
    ..quadraticBezierTo(-0.82, 0.18, -0.9, 0.5)
    ..quadraticBezierTo(-0.7, 0.42, -0.53, 0.36);
  final rightWing = leftWing.transform(
    (Matrix4.identity()..scaleByDouble(-1, 1, 1, 1)).storage,
  );
  final beak = Path()
    ..moveTo(-0.1, -0.47)
    ..lineTo(0.1, -0.47)
    ..lineTo(0, -0.32)
    ..close();
  Path foot(double x) => Path()
    ..addOval(
      Rect.fromCenter(center: Offset(x, 0.93), width: 0.34, height: 0.14),
    );

  final sparks = <_Spark>[];
  void sample(Path path, double spacing, Color color, double radius) {
    for (final metric in path.computeMetrics()) {
      final count = math.max(3, (metric.length / spacing).round());
      for (var i = 0; i < count; i++) {
        final tangent = metric.getTangentForOffset(metric.length * i / count)!;
        sparks.add(
          _Spark(
            tangent.position,
            color,
            radius,
            random.nextDouble() * math.pi * 2,
            random.nextDouble() * 0.25,
          ),
        );
      }
    }
  }

  sample(silhouette, 0.045, _outline, 1);
  sample(belly, 0.06, _belly, 0.85);
  sample(leftWing, 0.05, _outline, 0.9);
  sample(rightWing, 0.05, _outline, 0.9);
  sample(beak, 0.035, _orange, 0.9);
  sample(foot(-0.22), 0.05, _orange, 0.85);
  sample(foot(0.22), 0.05, _orange, 0.85);
  for (final eyeX in const [-0.13, 0.13]) {
    for (var i = 0; i < 3; i++) {
      sparks.add(
        _Spark(
          Offset(eyeX + (i - 1) * 0.02, -0.6),
          _belly,
          1.3,
          random.nextDouble() * math.pi * 2,
          random.nextDouble() * 0.25,
        ),
      );
    }
  }
  return sparks;
}

/// Sparks of a plain round burst on the unit circle.
List<_Spark> _ringSparks(math.Random random) => [
  for (var i = 0; i < 40; i++)
    _Spark(
      Offset.fromDirection(
        i / 40 * math.pi * 2,
        0.75 + random.nextDouble() * 0.25,
      ),
      Colors.white,
      0.9,
      random.nextDouble() * math.pi * 2,
      random.nextDouble() * 0.15,
    ),
];

class _FireworkPainter extends CustomPainter {
  _FireworkPainter({
    required this.progress,
    required this.cycles,
    required this.penguin,
    required this.ring,
  }) : super(repaint: progress);

  final Animation<double> progress;
  final int cycles;
  final List<_Spark> penguin;
  final List<_Spark> ring;

  // Phases of one cycle, as fractions of it.
  static const _launchEnd = 0.2;
  static const _flightEnd = 0.42;
  static const _holdEnd = 0.76;

  @override
  void paint(Canvas canvas, Size size) {
    final total = progress.value * cycles;
    if (total >= cycles) return;
    final t = total - total.floorToDouble();

    final unit = math.min(size.width * 0.28, size.height * 0.15);
    final center = Offset(size.width / 2, size.height * 0.21);
    _paintBurst(
      canvas,
      t,
      sparks: penguin,
      center: center,
      unit: unit,
      launchFrom: Offset(size.width / 2, size.height + 10),
      tint: null,
    );

    // Two plain bursts on the sides, a little later.
    final sideUnit = unit * 0.55;
    _paintBurst(
      canvas,
      _shifted(t, 0.12),
      sparks: ring,
      center: Offset(size.width * 0.17, size.height * 0.3),
      unit: sideUnit,
      launchFrom: Offset(size.width * 0.2, size.height + 10),
      tint: const Color(0xFFFF80AB),
    );
    _paintBurst(
      canvas,
      _shifted(t, 0.24),
      sparks: ring,
      center: Offset(size.width * 0.83, size.height * 0.36),
      unit: sideUnit,
      launchFrom: Offset(size.width * 0.8, size.height + 10),
      tint: const Color(0xFFFFD740),
    );
  }

  /// Time of a burst that starts [delay] into the cycle, rescaled so it
  /// still runs to its end (fade-out included) by the end of the cycle;
  /// -1 before it starts.
  double _shifted(double t, double delay) =>
      t < delay ? -1 : (t - delay) / (1 - delay);

  void _paintBurst(
    Canvas canvas,
    double t, {
    required List<_Spark> sparks,
    required Offset center,
    required double unit,
    required Offset launchFrom,
    required Color? tint,
  }) {
    if (t < 0) return;
    final glow = Paint()
      ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 4);
    final core = Paint();
    final streak = Paint()..strokeCap = StrokeCap.round;

    if (t < _launchEnd) {
      // Rocket rising with a fading trail.
      final u = Curves.easeOutCubic.transform(t / _launchEnd);
      for (var i = 0; i < 8; i++) {
        final back = math.max(0, u - i * 0.025);
        final p = Offset.lerp(launchFrom, center, back.toDouble())!;
        final alpha = 1 - i / 8;
        glow.color = const Color(0xFFFFE082).withValues(alpha: alpha * 0.5);
        canvas.drawCircle(p, 4, glow);
        core.color = Colors.white.withValues(alpha: alpha);
        canvas.drawCircle(p, 2.2 - i * 0.2, core);
      }
      return;
    }

    // Flash at the burst.
    final flash = (t - _launchEnd) / 0.07;
    if (flash < 1) {
      glow.color = Colors.white.withValues(alpha: 0.7 * (1 - flash));
      canvas.drawCircle(center, unit * 0.3 * (0.5 + flash), glow);
    }

    final fade = t < _holdEnd ? 1.0 : 1 - (t - _holdEnd) / (1 - _holdEnd);
    final droop = t < _holdEnd ? 0.0 : math.pow(t - _holdEnd, 2) * unit * 3;
    for (final spark in sparks) {
      final flight =
          ((t - _launchEnd) / (_flightEnd - _launchEnd) - spark.delay) /
          (1 - spark.delay);
      final reach = Curves.easeOutCubic.transform(flight.clamp(0, 1));
      final target = center + spark.target * unit;
      final p = Offset.lerp(center, target, reach)! + Offset(0, droop);
      final twinkle = t < _flightEnd
          ? 1.0
          : 0.7 + 0.3 * math.sin(t * 60 + spark.phase);
      final alpha = (fade * twinkle).clamp(0.0, 1.0);
      final color = tint ?? spark.color;
      final radius = spark.radius * unit / 60 + 0.6;

      if (flight > 0 && flight < 1) {
        // Streak behind the moving spark.
        final behind = Offset.lerp(
          center,
          target,
          Curves.easeOutCubic.transform((flight - 0.18).clamp(0, 1)),
        )!;
        canvas.drawLine(
          behind,
          p,
          streak
            ..color = color.withValues(alpha: 0.45)
            ..strokeWidth = radius * 0.9,
        );
      }
      glow.color = color.withValues(alpha: alpha * 0.55);
      canvas.drawCircle(p, radius * 2.2, glow);
      core.color = Color.lerp(
        color,
        Colors.white,
        0.45,
      )!.withValues(alpha: alpha);
      canvas.drawCircle(p, radius, core);
    }
  }

  @override
  bool shouldRepaint(_FireworkPainter oldDelegate) =>
      oldDelegate.progress != progress ||
      oldDelegate.cycles != cycles ||
      oldDelegate.penguin != penguin ||
      oldDelegate.ring != ring;
}
