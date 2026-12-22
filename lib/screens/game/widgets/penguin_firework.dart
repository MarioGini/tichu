import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:material_ui/material_ui.dart';

/// The penguins a firework can burst into, from the smallest to the
/// grandest. Their colours come from the show ([FireworkColors]).
enum Penguin {
  /// Small and round.
  littleBlue,

  /// Rings round the eyes.
  adelie,

  /// A stripe over the head.
  gentoo,

  /// Crest feathers over the eyes.
  rockhopper,

  /// Tall, with neck patches, a chest band, a crown and a glow.
  emperor,
}

/// The colours of one show: penguin outlines and rockets in [main], bellies
/// in [light], beaks, feet, crests and the like in [accent].
class FireworkColors {
  const FireworkColors({
    required this.main,
    required this.light,
    required this.accent,
  });

  static const silver = FireworkColors(
    main: Color(0xFFCFD8DC),
    light: Color(0xFFFFFFFF),
    accent: Color(0xFF90A4AE),
  );
  static const sapphire = FireworkColors(
    main: Color(0xFF2979FF),
    light: Color(0xFF82B1FF),
    accent: Color(0xFF00E5FF),
  );
  static const emerald = FireworkColors(
    main: Color(0xFF00E676),
    light: Color(0xFFB9F6CA),
    accent: Color(0xFF76FF03),
  );
  static const ruby = FireworkColors(
    main: Color(0xFFFF1744),
    light: Color(0xFFFF8A80),
    accent: Color(0xFFFF9100),
  );
  static const gold = FireworkColors(
    main: Color(0xFFFFC107),
    light: Color(0xFFFFF8E1),
    accent: Color(0xFFFFD740),
  );

  final Color main;
  final Color light;
  final Color accent;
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
  static const double life = 2.6;
}

/// The penguin [bursts] of one show in [colors]. Holds images while it runs:
/// call [dispose] after the last frame.
class PenguinShow {
  PenguinShow(this.bursts, this.colors);

  final List<PenguinBurst> bursts;
  final FireworkColors colors;

  final Map<PenguinBurst, _SparkBatch> _batches = {};

  /// Paints the bursts at [seconds] into the show, faded by [fade], on a
  /// screen of [pixelRatio] device pixels per logical one.
  void paint(
    Canvas canvas,
    Size size, {
    required double seconds,
    required double fade,
    required double pixelRatio,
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
      var batch = _batches[burst];
      if (batch == null ||
          batch.unit != unit ||
          batch.pixelRatio != pixelRatio) {
        batch?.dispose();
        batch = _batches[burst] = _SparkBatch(
          _sparks[burst.penguin]!,
          unit: unit,
          pixelRatio: pixelRatio,
        );
      }
      _paintBurst(
        canvas,
        t,
        batch: batch,
        center: center,
        launchFrom: Offset(center.dx, size.height + 10),
        fade: fade,
        colors: colors,
        halo: burst.penguin == Penguin.emperor,
      );
    }
  }

  void dispose() {
    for (final batch in _batches.values) {
      batch.dispose();
    }
    _batches.clear();
  }
}

/// Draws all sparks of one burst in one call: each is a white glow and a
/// white core, drawn once into an image and tinted per spark. Blurring
/// every spark anew in every frame took hundreds of blurs per frame.
class _SparkBatch {
  _SparkBatch(this.sparks, {required this.unit, required this.pixelRatio}) {
    final radii = {for (final spark in sparks) spark.radius}.toList();
    final largest = radiusOf(radii.reduce(math.max));
    double cellFor(double radius) =>
        ((radius + 1) * 2 * pixelRatio).ceilToDouble();
    final glowCell = cellFor(largest * _glowScale + 2.5 * _blur);
    // Its own size: a core in a glow's cell would mostly draw nothing.
    final coreCell = cellFor(largest);
    _glowHalf = glowCell / pixelRatio / 2;
    _coreHalf = coreCell / pixelRatio / 2;
    final recorder = ui.PictureRecorder();
    final canvas = Canvas(recorder)..scale(pixelRatio);
    final glow = Paint()
      ..color = Colors.white
      ..maskFilter = const MaskFilter.blur(BlurStyle.normal, _blur);
    final core = Paint()..color = Colors.white;
    // One column per radius: the glow, below it the core.
    for (final (i, radius) in radii.indexed) {
      final r = radiusOf(radius);
      final left = i * _glowHalf * 2;
      canvas
        ..drawCircle(Offset(left + _glowHalf, _glowHalf), r * _glowScale, glow)
        ..drawCircle(
          Offset(left + _coreHalf, _glowHalf * 2 + _coreHalf),
          r,
          core,
        );
    }
    final picture = recorder.endRecording();
    _image = picture.toImageSync(
      (glowCell * radii.length).toInt(),
      (glowCell + coreCell).toInt(),
    );
    picture.dispose();

    for (final (i, spark) in sparks.indexed) {
      final left = radii.indexOf(spark.radius) * glowCell;
      _rects
        ..setAll(i * 8, [left, 0, left + glowCell, glowCell])
        ..setAll(i * 8 + 4, [
          left,
          glowCell,
          left + coreCell,
          glowCell + coreCell,
        ]);
    }
  }

  static const double _blur = 4;
  static const double _glowScale = 2.2;

  final List<_Spark> sparks;

  /// Half the penguin's height in logical pixels.
  final double unit;
  final double pixelRatio;

  // Half the side of a sprite, in logical pixels.
  late final double _glowHalf;
  late final double _coreHalf;
  late final ui.Image _image;

  // Two sprites per spark, its glow and then its core; the buffers are
  // refilled in every frame.
  late final Float32List _rects = Float32List(sparks.length * 8);
  late final Float32List _transforms = Float32List(sparks.length * 8);
  late final Int32List _colors = Int32List(sparks.length * 2);
  final Paint _paint = Paint()..filterQuality = FilterQuality.low;

  /// The core's radius of a spark of [sparkRadius], in logical pixels.
  double radiusOf(double sparkRadius) => sparkRadius * unit / 60 + 0.6;

  /// Places spark [index] at [at].
  void place(int index, Offset at, {required Color glow, required Color core}) {
    void put(int i, double half) {
      _transforms[i] = 1 / pixelRatio;
      _transforms[i + 1] = 0;
      _transforms[i + 2] = at.dx - half;
      _transforms[i + 3] = at.dy - half;
    }

    put(index * 8, _glowHalf);
    put(index * 8 + 4, _coreHalf);
    _colors[index * 2] = glow.toARGB32();
    _colors[index * 2 + 1] = core.toARGB32();
  }

  /// Draws the sparks where they were placed.
  void draw(Canvas canvas) => canvas.drawRawAtlas(
    _image,
    _transforms,
    _rects,
    _colors,
    BlendMode.modulate,
    null,
    _paint,
  );

  void dispose() => _image.dispose();
}

/// One particle: where it ends up (in unit coordinates of its shape) and
/// how it looks.
class _Spark {
  const _Spark(this.target, this.part, this.radius, this.phase, this.delay);

  final Offset target;
  final _Part part;
  final double radius;

  /// Twinkle phase, radians.
  final double phase;

  /// Launch delay as a fraction of the flight time.
  final double delay;
}

/// Which of the show's colours a spark takes.
enum _Part { outline, belly, accent }

final Map<Penguin, List<_Spark>> _sparks = {
  for (final penguin in Penguin.values)
    penguin: _penguinSparks(penguin, math.Random(penguin.index + 7)),
};

/// Sparks along the outlines of [penguin] in a box of x ∈ [-1, 1],
/// y ∈ [-1, 1] (y down).
List<_Spark> _penguinSparks(Penguin penguin, math.Random random) {
  final sparks = <_Spark>[];
  void sample(Path path, double spacing, _Part part, double radius) {
    for (final metric in path.computeMetrics()) {
      final count = math.max(3, (metric.length / spacing).round());
      for (var i = 0; i < count; i++) {
        final tangent = metric.getTangentForOffset(metric.length * i / count)!;
        sparks.add(
          _Spark(
            tangent.position,
            part,
            radius,
            random.nextDouble() * math.pi * 2,
            random.nextDouble() * 0.25,
          ),
        );
      }
    }
  }

  void dot(Offset at, _Part part, double radius) {
    for (var i = 0; i < 3; i++) {
      sparks.add(
        _Spark(
          at + Offset((i - 1) * 0.02, 0),
          part,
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
  const outline = _Part.outline;
  const belly = _Part.belly;
  const accent = _Part.accent;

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
    belly,
    0.85,
  );

  final leftWing = Path()
    ..moveTo(emperor ? -0.45 : -0.5, -0.08)
    ..quadraticBezierTo(-0.82, 0.18, -0.9, 0.5)
    ..quadraticBezierTo(-0.7, 0.42, -0.53, 0.36);
  sample(leftWing, 0.05, outline, 0.9);
  sample(mirrored(leftWing), 0.05, outline, 0.9);

  final beakTip = emperor ? headY + 0.3 : headY + 0.23;
  sample(
    Path()
      ..moveTo(-0.08, headY + 0.08)
      ..lineTo(0.08, headY + 0.08)
      ..lineTo(0, beakTip)
      ..close(),
    0.035,
    accent,
    0.9,
  );

  for (final x in const [-0.22, 0.22]) {
    sample(oval(Offset(x, 0.95), 0.34, 0.14), 0.05, accent, 0.85);
  }

  final eyeY = headY - 0.05;
  for (final x in const [-0.13, 0.13]) {
    dot(Offset(x, eyeY), belly, 1.3);
  }

  switch (penguin) {
    case Penguin.littleBlue:
      break;
    case Penguin.adelie:
      for (final x in const [-0.13, 0.13]) {
        sample(oval(Offset(x, eyeY), 0.14, 0.14), 0.03, belly, 0.75);
      }
    case Penguin.gentoo:
      sample(
        Path()
          ..moveTo(-0.2, eyeY - 0.05)
          ..quadraticBezierTo(0, headY - headR - 0.02, 0.2, eyeY - 0.05),
        0.035,
        belly,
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
      sample(crest, 0.035, accent, 0.9);
      sample(mirrored(crest), 0.035, accent, 0.9);
    case Penguin.emperor:
      final patch = oval(Offset(-0.27, headY + 0.3), 0.13, 0.3);
      sample(patch, 0.03, accent, 1);
      sample(mirrored(patch), 0.03, accent, 1);
      sample(
        Path()
          ..moveTo(-0.24, -0.2)
          ..quadraticBezierTo(0, -0.02, 0.24, -0.2),
        0.035,
        accent,
        0.95,
      );
      // A crown of sparks over the head.
      for (var i = 0; i < 5; i++) {
        final x = (i - 2) * 0.12;
        final y = headY - headR - 0.12 - (i == 2 ? 0.1 : (i.isOdd ? 0.04 : 0));
        dot(Offset(x, y), accent, 1.2);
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
  required _SparkBatch batch,
  required Offset center,
  required Offset launchFrom,
  required double fade,
  required FireworkColors colors,
  required bool halo,
}) {
  final unit = batch.unit;
  final glow = Paint()..maskFilter = const MaskFilter.blur(BlurStyle.normal, 4);
  final core = Paint();

  if (t < _launchEnd) {
    // Rocket rising with a fading trail.
    final u = Curves.easeOutCubic.transform(t / _launchEnd);
    for (var i = 0; i < 8; i++) {
      final back = math.max(0, u - i * 0.025);
      final p = Offset.lerp(launchFrom, center, back.toDouble())!;
      final alpha = (1 - i / 8) * fade;
      glow.color = colors.light.withValues(alpha: alpha * 0.5);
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
            colors.main.withValues(alpha: 0.35 * alphaAll),
            colors.main.withValues(alpha: 0),
          ],
        ).createShader(Rect.fromCircle(center: center, radius: unit * 1.5)),
    );
  }

  final droop = t < _holdEnd ? 0.0 : math.pow(t - _holdEnd, 2) * unit * 3;
  final streak = Paint()..strokeCap = StrokeCap.round;
  // By [_Part.index].
  final partColors = [colors.main, colors.light, colors.accent];
  final coreColors = [
    for (final color in partColors) Color.lerp(color, Colors.white, 0.25)!,
  ];
  for (final (i, spark) in batch.sparks.indexed) {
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
    final color = partColors[spark.part.index];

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
          ..color = color.withValues(alpha: 0.45 * fade)
          ..strokeWidth = batch.radiusOf(spark.radius) * 0.9,
      );
    }
    batch.place(
      i,
      p,
      glow: color.withValues(alpha: alpha * 0.55),
      core: coreColors[spark.part.index].withValues(alpha: alpha),
    );
  }
  batch.draw(canvas);
}
