import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

/// Shown over the table when a bomb is played. It never blocks input and
/// removes itself via [onDone].
///
/// Timed to `assets/sfx/bomb.mp3`: the blast hits at once, rumbles for about
/// a second, two aftershocks land at 2.4 s and 2.7 s, and the sound dies
/// away after 3 s.
class BombOverlay extends StatefulWidget {
  const BombOverlay({super.key, required this.message, required this.onDone});

  final String message;
  final VoidCallback onDone;

  static const Duration duration = Duration(milliseconds: 3300);

  @override
  State<BombOverlay> createState() => _BombOverlayState();
}

class _BombOverlayState extends State<BombOverlay>
    with SingleTickerProviderStateMixin {
  late final AnimationController _controller;
  late final List<_Debris> _debris;
  late final List<_Smoke> _smoke;

  @override
  void initState() {
    super.initState();
    final random = math.Random(widget.message.hashCode);
    _debris = _Debris.blast(random);
    _smoke = _Smoke.cloud(random);
    _controller =
        AnimationController(vsync: this, duration: BombOverlay.duration)
          ..addStatusListener((status) {
            if (status == AnimationStatus.completed) widget.onDone();
          })
          ..forward();
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final textTheme = Theme.of(context).textTheme;
    return IgnorePointer(
      child: AnimatedBuilder(
        animation: _controller,
        builder: (context, child) {
          final s = _controller.value * _total;
          final fadeOut = 1 - _phase(s, 2.85, _total);
          final dim =
              (_phase(s, 0, 0.06) * 0.55 + _aftershock(s) * 0.1) * fadeOut;
          final flash = _flash(s);
          final shake = _shake(s);
          final kick = 1 + 0.08 * _aftershock(s);
          // Slams down from big onto the table with the blast.
          final slam = Curves.easeOutBack.transform(_phase(s, 0.02, 0.3));
          final textScale = (2.4 - 1.4 * slam) * kick;
          final textOpacity = _phase(s, 0.02, 0.1) * fadeOut;
          return Stack(
            fit: StackFit.expand,
            children: [
              ColoredBox(color: Colors.black.withValues(alpha: dim)),
              Transform.translate(
                offset: shake,
                child: CustomPaint(
                  painter: _BlastPainter(
                    seconds: s,
                    fade: fadeOut,
                    debris: _debris,
                    smoke: _smoke,
                  ),
                ),
              ),
              if (flash > 0)
                ColoredBox(
                  color: const Color(0xFFFFF3E0).withValues(alpha: flash),
                ),
              Center(
                child: Transform.translate(
                  offset: shake * 1.4,
                  child: Opacity(
                    opacity: textOpacity,
                    child: Transform.scale(
                      scale: textScale,
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          _FireText(
                            'BOMB!',
                            style: textTheme.displayLarge?.copyWith(
                              fontWeight: FontWeight.w900,
                              letterSpacing: 4,
                            ),
                          ),
                          const SizedBox(height: 4),
                          Text(
                            widget.message,
                            textAlign: TextAlign.center,
                            style: textTheme.titleMedium?.copyWith(
                              color: Colors.white,
                              fontWeight: FontWeight.w600,
                              shadows: const [Shadow(blurRadius: 8)],
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
              ),
            ],
          );
        },
      ),
    );
  }
}

/// Length of the animation in seconds; the timeline below is in seconds.
final double _total = BombOverlay.duration.inMilliseconds / 1000;

/// Seconds at which the sound's two late booms land.
const List<double> _aftershocks = [2.4, 2.68];

/// 0 → 1 over [start, end] seconds, clamped.
double _phase(double s, double start, double end) =>
    ((s - start) / (end - start)).clamp(0.0, 1.0);

/// 1 at each aftershock, decaying over 0.25 s.
double _aftershock(double s) {
  var pulse = 0.0;
  for (final at in _aftershocks) {
    if (s >= at && s < at + 0.25) {
      pulse = math.max(pulse, 1 - (s - at) / 0.25);
    }
  }
  return pulse;
}

/// White-out at the blast, a faint one at each aftershock.
double _flash(double s) {
  final blast = s < 0.04
      ? s / 0.04 * 0.85
      : 0.85 * (1 - Curves.easeOut.transform(_phase(s, 0.04, 0.4)));
  return math.max(blast, 0.18 * _aftershock(s));
}

/// Hard shake that settles into the rumble, then jolts on the aftershocks.
Offset _shake(double s) {
  final blast = 14 * (1 - _phase(s, 0.05, 1));
  final rumble = 2.5 * (1 - _phase(s, 1.6, 2.3));
  final amplitude = math.max(blast, rumble) + 9 * _aftershock(s);
  if (amplitude <= 0) return Offset.zero;
  return Offset(
        math.sin(s * 97) + 0.5 * math.sin(s * 211),
        math.cos(s * 83) + 0.5 * math.sin(s * 157),
      ) *
      (amplitude / 1.5);
}

class _FireText extends StatelessWidget {
  const _FireText(this.text, {required this.style});

  final String text;
  final TextStyle? style;

  @override
  Widget build(BuildContext context) => Stack(
    children: [
      // Glow + dark outline behind the gradient fill keeps it readable over
      // the blast.
      Text(
        text,
        style: style?.copyWith(
          foreground: Paint()
            ..style = PaintingStyle.stroke
            ..strokeWidth = 7
            ..color = const Color(0xFF3E0A00),
          shadows: const [Shadow(color: Color(0xDDFF3D00), blurRadius: 28)],
        ),
      ),
      ShaderMask(
        shaderCallback: (bounds) => const LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: [Color(0xFFFFFDE7), Color(0xFFFFCA28), Color(0xFFFF3D00)],
        ).createShader(bounds),
        child: Text(text, style: style?.copyWith(color: Colors.white)),
      ),
    ],
  );
}

/// A glowing fragment thrown out of the blast.
class _Debris {
  const _Debris({
    required this.angle,
    required this.speed,
    required this.size,
    required this.life,
    required this.color,
  });

  static const List<Color> _colors = [
    Color(0xFFFFF59D),
    Color(0xFFFFCA28),
    Color(0xFFFF9100),
    Color(0xFFFF3D00),
  ];

  static List<_Debris> blast(math.Random random) => [
    for (var i = 0; i < 70; i++)
      _Debris(
        angle: random.nextDouble() * 2 * math.pi,
        speed: 0.35 + random.nextDouble() * 0.65,
        size: 1.5 + random.nextDouble() * 3,
        life: 0.9 + random.nextDouble() * 0.9,
        color: _colors[random.nextInt(_colors.length)],
      ),
  ];

  final double angle;
  final double speed;
  final double size;

  /// Seconds until it has burnt out.
  final double life;
  final Color color;
}

/// A smoke puff that billows out after the blast.
class _Smoke {
  const _Smoke({
    required this.offset,
    required this.start,
    required this.radius,
  });

  static List<_Smoke> cloud(math.Random random) => [
    for (var i = 0; i < 14; i++)
      _Smoke(
        offset: Offset(
          (random.nextDouble() - 0.5) * 0.5,
          (random.nextDouble() - 0.5) * 0.3,
        ),
        start: 0.1 + random.nextDouble() * 0.4,
        radius: 0.12 + random.nextDouble() * 0.12,
      ),
  ];

  /// Offset from the centre, in fractions of the shortest side.
  final Offset offset;
  final double start;
  final double radius;
}

class _BlastPainter extends CustomPainter {
  _BlastPainter({
    required this.seconds,
    required this.fade,
    required this.debris,
    required this.smoke,
  });

  final double seconds;
  final double fade;
  final List<_Debris> debris;
  final List<_Smoke> smoke;

  @override
  void paint(Canvas canvas, Size size) {
    final s = seconds;
    final reach = size.shortestSide;
    final center = size.center(Offset.zero);

    _paintSmoke(canvas, center, reach);
    _paintFireball(canvas, center, reach);
    _paintShockwave(canvas, center, reach, start: 0.03, length: 0.55, by: 0.75);
    _paintShockwave(canvas, center, reach, start: 0.14, length: 0.7, by: 0.95);
    for (final at in _aftershocks) {
      _paintShockwave(canvas, center, reach, start: at, length: 0.45, by: 0.5);
    }
    _paintDebris(canvas, center, reach, s);
  }

  void _paintFireball(Canvas canvas, Offset center, double reach) {
    final s = seconds;
    final grow = Curves.easeOutCubic.transform(_phase(s, 0, 0.35));
    final glow = 1 - Curves.easeIn.transform(_phase(s, 0.15, 1.4));
    final pulse = _aftershock(s);
    final alpha = (glow + 0.5 * pulse).clamp(0.0, 1.0) * fade;
    if (alpha <= 0) return;
    final radius = reach * (0.08 + 0.3 * grow + 0.06 * pulse);
    canvas.drawCircle(
      center,
      radius,
      Paint()
        ..shader = RadialGradient(
          colors: [
            const Color(0xFFFFFDE7).withValues(alpha: alpha),
            const Color(0xFFFFB300).withValues(alpha: alpha * 0.85),
            const Color(0xFFDD2C00).withValues(alpha: alpha * 0.5),
            const Color(0x00DD2C00),
          ],
          stops: const [0, 0.25, 0.6, 1],
        ).createShader(Rect.fromCircle(center: center, radius: radius)),
    );
  }

  void _paintShockwave(
    Canvas canvas,
    Offset center,
    double reach, {
    required double start,
    required double length,
    required double by,
  }) {
    final p = _phase(seconds, start, start + length);
    if (p <= 0 || p >= 1) return;
    final radius = reach * by * Curves.easeOutCubic.transform(p);
    canvas.drawCircle(
      center,
      radius,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 10 * (1 - p) + 1
        ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 3)
        ..color = const Color(0xFFFFE0B2).withValues(alpha: (1 - p) * fade),
    );
  }

  void _paintSmoke(Canvas canvas, Offset center, double reach) {
    final paint = Paint()
      ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 18);
    for (final puff in smoke) {
      final p = _phase(seconds, puff.start, puff.start + 2.4);
      if (p <= 0) continue;
      final alpha = math.sin(p * math.pi) * 0.45 * fade;
      final drift = puff.offset * (1 + p) - Offset(0, 0.12 * p);
      paint.color = const Color(0xFF424242).withValues(alpha: alpha);
      canvas.drawCircle(
        center + drift * reach,
        reach * puff.radius * (0.4 + 0.8 * Curves.easeOut.transform(p)),
        paint,
      );
    }
  }

  void _paintDebris(Canvas canvas, Offset center, double reach, double s) {
    const start = 0.03;
    final age = s - start;
    if (age <= 0) return;
    final trail = Paint()
      ..strokeCap = StrokeCap.round
      ..strokeWidth = 2.4;
    final dot = Paint();
    for (final piece in debris) {
      final p = age / piece.life;
      if (p >= 1) continue;
      final alpha = (1 - Curves.easeIn.transform(p)) * fade;
      final dir = Offset(math.cos(piece.angle), math.sin(piece.angle));
      final distance = reach * 0.6 * piece.speed;
      final travelled = Curves.easeOutCubic.transform(p);
      final fall = Offset(0, reach * 0.25 * p * p);
      final head = center + dir * distance * travelled + fall;
      final tail =
          center + dir * distance * math.max(0, travelled - 0.12) + fall * 0.7;
      trail.color = piece.color.withValues(alpha: alpha * 0.6);
      canvas
        ..drawLine(tail, head, trail)
        ..drawCircle(
          head,
          piece.size,
          dot..color = piece.color.withValues(alpha: alpha),
        );
    }
  }

  @override
  bool shouldRepaint(_BlastPainter oldDelegate) =>
      oldDelegate.seconds != seconds || oldDelegate.fade != fade;
}
