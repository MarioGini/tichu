import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

/// The penguins a firework can burst into, from the smallest to the
/// grandest.
enum Penguin {
  /// Small and round, blue all over.
  littleBlue,

  /// White rings round the eyes, short dark beak.
  adelie,

  /// White stripe over the head, orange beak and feet.
  gentoo,

  /// Yellow crest feathers and red eyes.
  rockhopper,

  /// Tall, with golden ear patches and a golden chest.
  emperor,
}

/// One penguin burst of a show: which penguin, where, how big and when.
class PenguinBurst {
  const PenguinBurst(
    this.penguin, {
    required this.at,
    required this.center,
    required this.size,
  });

  final Penguin penguin;

  /// Seconds into the show when its rocket launches.
  final double at;

  /// Where it bursts, in fractions of the width and height.
  final Offset center;

  /// Half its height, as a fraction of the screen's shortest side.
  final double size;

  /// Seconds from launch until it has faded away.
  static const double life = 3.2;
}

/// Paints [bursts] at [seconds] into the show, faded by [fade].
void paintPenguinBursts(
  Canvas canvas,
  Size size,
  List<PenguinBurst> bursts, {
  required double seconds,
  required double fade,
}) {
  for (final burst in bursts) {
    final t = (seconds - burst.at) / PenguinBurst.life;
    if (t < 0 || t >= 1) continue;
    final unit = burst.size * size.shortestSide;
    // Low enough that the head (and the emperor's crown) stays on screen.
    final center = Offset(
      burst.center.dx * size.width,
      math.max(burst.center.dy * size.height, unit * 1.25),
    );
    _paintBurst(
      canvas,
      t,
      sparks: _sparks[burst.penguin]!,
      center: center,
      unit: unit,
      launchFrom: Offset(center.dx, size.height + 10),
      fade: fade,
      halo: burst.penguin == Penguin.emperor,
    );
  }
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

const _ice = Color(0xFF80D8FF);
const _blue = Color(0xFF4FC3F7);
const _white = Color(0xFFFFFFFF);
const _orange = Color(0xFFFFA726);
const _pink = Color(0xFFF48FB1);
const _grey = Color(0xFFB0BEC5);
const _yellow = Color(0xFFFFEB3B);
const _gold = Color(0xFFFFC107);
const _red = Color(0xFFFF5252);

final Map<Penguin, List<_Spark>> _sparks = {
  for (final penguin in Penguin.values)
    penguin: _penguinSparks(penguin, math.Random(penguin.index + 7)),
};

/// Sparks along the outlines of [penguin] in a box of x ∈ [-1, 1],
/// y ∈ [-1, 1] (y down).
List<_Spark> _penguinSparks(Penguin penguin, math.Random random) {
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

  void dot(Offset at, Color color, double radius) {
    for (var i = 0; i < 3; i++) {
      sparks.add(
        _Spark(
          at + Offset((i - 1) * 0.02, 0),
          color,
          radius,
          random.nextDouble() * math.pi * 2,
          random.nextDouble() * 0.25,
        ),
      );
    }
  }

  Path oval(Offset center, double width, double height) => Path()
    ..addOval(Rect.fromCenter(center: center, width: width, height: height));
  Path mirrored(Path path) =>
      path.transform((Matrix4.identity()..scaleByDouble(-1, 1, 1, 1)).storage);

  final emperor = penguin == Penguin.emperor;
  final little = penguin == Penguin.littleBlue;
  final outline = switch (penguin) {
    Penguin.littleBlue => _blue,
    Penguin.emperor => const Color(0xFFB3E5FC),
    _ => _ice,
  };

  // Body proportions: the little blue is round, the emperor tall.
  final headY = emperor ? -0.68 : -0.55;
  final headR = emperor ? 0.26 : (little ? 0.36 : 0.33);
  final body = emperor
      ? oval(const Offset(0, 0.18), 0.95, 1.6)
      : oval(const Offset(0, 0.22), little ? 1.2 : 1.1, little ? 1.3 : 1.42);
  final head = Path()
    ..addOval(Rect.fromCircle(center: Offset(0, headY), radius: headR));
  sample(Path.combine(PathOperation.union, head, body), 0.045, outline, 1);
  sample(
    emperor
        ? oval(const Offset(0, 0.3), 0.6, 1.15)
        : oval(const Offset(0, 0.3), 0.68, 1),
    0.06,
    _white,
    0.85,
  );

  final leftWing = Path()
    ..moveTo(emperor ? -0.45 : -0.5, -0.08)
    ..quadraticBezierTo(-0.82, 0.18, -0.9, 0.5)
    ..quadraticBezierTo(-0.7, 0.42, -0.53, 0.36);
  sample(leftWing, 0.05, outline, 0.9);
  sample(mirrored(leftWing), 0.05, outline, 0.9);

  final beakColor = switch (penguin) {
    Penguin.littleBlue || Penguin.adelie => _grey,
    _ => _orange,
  };
  final beakTip = emperor ? headY + 0.3 : headY + 0.23;
  sample(
    Path()
      ..moveTo(-0.08, headY + 0.08)
      ..lineTo(0.08, headY + 0.08)
      ..lineTo(0, beakTip)
      ..close(),
    0.035,
    beakColor,
    0.9,
  );

  final feet = switch (penguin) {
    Penguin.gentoo || Penguin.emperor => _orange,
    _ => _pink,
  };
  for (final x in const [-0.22, 0.22]) {
    sample(oval(Offset(x, 0.95), 0.34, 0.14), 0.05, feet, 0.85);
  }

  final eyeY = headY - 0.05;
  final eye = penguin == Penguin.rockhopper ? _red : _white;
  for (final x in const [-0.13, 0.13]) {
    dot(Offset(x, eyeY), eye, 1.3);
  }

  switch (penguin) {
    case Penguin.littleBlue:
      break;
    case Penguin.adelie:
      for (final x in const [-0.13, 0.13]) {
        sample(oval(Offset(x, eyeY), 0.14, 0.14), 0.03, _white, 0.75);
      }
    case Penguin.gentoo:
      sample(
        Path()
          ..moveTo(-0.2, eyeY - 0.05)
          ..quadraticBezierTo(0, headY - headR - 0.02, 0.2, eyeY - 0.05),
        0.035,
        _white,
        0.85,
      );
    case Penguin.rockhopper:
      final crest = Path()
        ..moveTo(-0.15, eyeY - 0.08)
        ..lineTo(-0.48, headY - 0.38)
        ..moveTo(-0.15, eyeY - 0.08)
        ..lineTo(-0.55, headY - 0.22)
        ..moveTo(-0.15, eyeY - 0.08)
        ..lineTo(-0.42, headY - 0.48);
      sample(crest, 0.035, _yellow, 0.9);
      sample(mirrored(crest), 0.035, _yellow, 0.9);
    case Penguin.emperor:
      final patch = oval(Offset(-0.27, headY + 0.3), 0.13, 0.3);
      sample(patch, 0.03, _gold, 1);
      sample(mirrored(patch), 0.03, _gold, 1);
      sample(
        Path()
          ..moveTo(-0.24, -0.2)
          ..quadraticBezierTo(0, -0.02, 0.24, -0.2),
        0.035,
        _gold,
        0.95,
      );
      // A crown of sparks over the head.
      for (var i = 0; i < 5; i++) {
        final x = (i - 2) * 0.12;
        final y = headY - headR - 0.12 - (i == 2 ? 0.1 : (i.isOdd ? 0.04 : 0));
        dot(Offset(x, y), _gold, 1.2);
      }
  }
  return sparks;
}

// Phases of one burst, as fractions of its life.
const _launchEnd = 0.2;
const _flightEnd = 0.42;
const _holdEnd = 0.76;

void _paintBurst(
  Canvas canvas,
  double t, {
  required List<_Spark> sparks,
  required Offset center,
  required double unit,
  required Offset launchFrom,
  required double fade,
  required bool halo,
}) {
  final glow = Paint()..maskFilter = const MaskFilter.blur(BlurStyle.normal, 4);
  final core = Paint();
  final streak = Paint()..strokeCap = StrokeCap.round;

  if (t < _launchEnd) {
    // Rocket rising with a fading trail.
    final u = Curves.easeOutCubic.transform(t / _launchEnd);
    for (var i = 0; i < 8; i++) {
      final back = math.max(0, u - i * 0.025);
      final p = Offset.lerp(launchFrom, center, back.toDouble())!;
      final alpha = (1 - i / 8) * fade;
      glow.color = const Color(0xFFFFE082).withValues(alpha: alpha * 0.5);
      canvas.drawCircle(p, 4, glow);
      core.color = Colors.white.withValues(alpha: alpha);
      canvas.drawCircle(p, 2.2 - i * 0.2, core);
    }
    return;
  }

  final hold = t < _holdEnd ? 1.0 : 1 - (t - _holdEnd) / (1 - _holdEnd);
  final alphaAll = hold * fade;

  // Flash at the burst.
  final flash = (t - _launchEnd) / 0.07;
  if (flash < 1) {
    glow.color = Colors.white.withValues(alpha: 0.7 * (1 - flash) * fade);
    canvas.drawCircle(center, unit * 0.3 * (0.5 + flash), glow);
  }
  if (halo) {
    // A golden glow behind the emperor.
    final grow = Curves.easeOutCubic.transform(
      ((t - _launchEnd) / (_flightEnd - _launchEnd)).clamp(0, 1),
    );
    canvas.drawCircle(
      center,
      unit * 1.5 * grow,
      Paint()
        ..shader = RadialGradient(
          colors: [
            _gold.withValues(alpha: 0.35 * alphaAll),
            _gold.withValues(alpha: 0),
          ],
        ).createShader(Rect.fromCircle(center: center, radius: unit * 1.5)),
    );
  }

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
    final alpha = (alphaAll * twinkle).clamp(0.0, 1.0);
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
          ..color = spark.color.withValues(alpha: 0.45 * fade)
          ..strokeWidth = radius * 0.9,
      );
    }
    glow.color = spark.color.withValues(alpha: alpha * 0.55);
    canvas.drawCircle(p, radius * 2.2, glow);
    core.color = Color.lerp(
      spark.color,
      Colors.white,
      0.45,
    )!.withValues(alpha: alpha);
    canvas.drawCircle(p, radius, core);
  }
}
