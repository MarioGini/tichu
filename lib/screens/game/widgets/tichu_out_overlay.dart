import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

/// Shown over the table the moment a player who called (Grand) Tichu goes
/// out first. It never blocks input and removes itself via [onDone].
///
/// For the local team ([isPositive]) it is a fireworks celebration; for the
/// other team a short notification banner at the top of the table.
class TichuOutOverlay extends StatefulWidget {
  const TichuOutOverlay({
    super.key,
    required this.label,
    required this.message,
    required this.isPositive,
    required this.onDone,
  });

  final String label;
  final String message;
  final bool isPositive;
  final VoidCallback onDone;

  static const Duration celebrationDuration = Duration(milliseconds: 3800);
  static const Duration notificationDuration = Duration(milliseconds: 3000);

  @override
  State<TichuOutOverlay> createState() => _TichuOutOverlayState();
}

class _TichuOutOverlayState extends State<TichuOutOverlay>
    with SingleTickerProviderStateMixin {
  late final AnimationController _controller;
  late final List<_Rocket> _rockets;

  @override
  void initState() {
    super.initState();
    _controller = AnimationController(
      vsync: this,
      duration: widget.isPositive
          ? TichuOutOverlay.celebrationDuration
          : TichuOutOverlay.notificationDuration,
    );
    _rockets = _Rocket.show(math.Random(widget.message.hashCode));
    _controller.addStatusListener((status) {
      if (status == AnimationStatus.completed) widget.onDone();
    });
    _controller.forward();
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => IgnorePointer(
    child: widget.isPositive
        ? _Fireworks(
            controller: _controller,
            rockets: _rockets,
            label: widget.label,
            message: widget.message,
          )
        : _Banner(
            controller: _controller,
            label: widget.label,
            message: widget.message,
          ),
  );
}

/// 0 → 1 over [start, end] of the parent animation, clamped.
double _phase(double t, double start, double end) =>
    ((t - start) / (end - start)).clamp(0.0, 1.0);

class _Fireworks extends StatelessWidget {
  const _Fireworks({
    required this.controller,
    required this.rockets,
    required this.label,
    required this.message,
  });

  final AnimationController controller;
  final List<_Rocket> rockets;
  final String label;
  final String message;

  @override
  Widget build(BuildContext context) {
    final textTheme = Theme.of(context).textTheme;
    return AnimatedBuilder(
      animation: controller,
      builder: (context, child) {
        final t = controller.value;
        // Dim in quickly, hold, fade everything out at the end.
        final fadeOut = 1 - _phase(t, 0.85, 1);
        final dim = _phase(t, 0, 0.08) * fadeOut * 0.6;
        final titleIn = Curves.elasticOut.transform(_phase(t, 0.12, 0.42));
        final textOpacity = _phase(t, 0.12, 0.2) * fadeOut;
        return Stack(
          fit: StackFit.expand,
          children: [
            ColoredBox(color: Colors.black.withValues(alpha: dim)),
            CustomPaint(painter: _FireworksPainter(rockets, t, fadeOut)),
            Center(
              child: Opacity(
                opacity: textOpacity,
                child: Transform.scale(
                  scale: 0.4 + 0.6 * titleIn,
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      _GoldText(
                        '$label!',
                        style: textTheme.displayMedium?.copyWith(
                          fontWeight: FontWeight.w900,
                          letterSpacing: 3,
                        ),
                      ),
                      const SizedBox(height: 6),
                      Text(
                        message,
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
          ],
        );
      },
    );
  }
}

class _GoldText extends StatelessWidget {
  const _GoldText(this.text, {required this.style});

  final String text;
  final TextStyle? style;

  @override
  Widget build(BuildContext context) => Stack(
    children: [
      // Glow + dark outline behind the gradient fill keeps it readable on
      // any part of the table.
      Text(
        text,
        style: style?.copyWith(
          foreground: Paint()
            ..style = PaintingStyle.stroke
            ..strokeWidth = 6
            ..color = const Color(0xFF5A3300),
          shadows: const [Shadow(color: Color(0xCCFFC107), blurRadius: 24)],
        ),
      ),
      ShaderMask(
        shaderCallback: (bounds) => const LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: [Color(0xFFFFF8D6), Color(0xFFFFD54F), Color(0xFFFF9800)],
        ).createShader(bounds),
        child: Text(text, style: style?.copyWith(color: Colors.white)),
      ),
    ],
  );
}

class _Rocket {
  const _Rocket({
    required this.launch,
    required this.startX,
    required this.burst,
    required this.color,
    required this.accent,
    required this.radius,
    required this.sparks,
  });

  static const List<(Color, Color)> _palettes = [
    (Color(0xFFFFD54F), Colors.white),
    (Color(0xFFFF5252), Color(0xFFFFD54F)),
    (Color(0xFF40C4FF), Colors.white),
    (Color(0xFF69F0AE), Color(0xFFFFFF8D)),
    (Color(0xFFE040FB), Color(0xFFFF80AB)),
    (Color(0xFFFFAB40), Color(0xFFFFF59D)),
  ];

  /// Two waves of rockets spread over the width of the table.
  static List<_Rocket> show(math.Random random) {
    const count = 11;
    return [
      for (var i = 0; i < count; i++)
        () {
          final palette = _palettes[i % _palettes.length];
          final x = 0.12 + 0.76 * ((i * 0.38 + random.nextDouble() * 0.2) % 1);
          final sparkCount = 48 + random.nextInt(16);
          return _Rocket(
            launch:
                (i < 5 ? i * 0.07 : 0.3 + (i - 5) * 0.08) +
                random.nextDouble() * 0.03,
            startX: x + (random.nextDouble() - 0.5) * 0.1,
            burst: Offset(x, 0.16 + random.nextDouble() * 0.32),
            color: palette.$1,
            accent: palette.$2,
            radius: 0.24 + random.nextDouble() * 0.12,
            sparks: [
              for (var s = 0; s < sparkCount; s++)
                (
                  angle:
                      s / sparkCount * 2 * math.pi + random.nextDouble() * 0.15,
                  speed: 0.75 + random.nextDouble() * 0.25,
                ),
            ],
          );
        }(),
    ];
  }

  static const double rise = 0.11;
  static const double life = 0.36;

  final double launch;
  final double startX;
  final Offset burst;
  final Color color;
  final Color accent;
  final double radius;
  final List<({double angle, double speed})> sparks;
}

class _FireworksPainter extends CustomPainter {
  _FireworksPainter(this.rockets, this.t, this.fade);

  final List<_Rocket> rockets;
  final double t;
  final double fade;

  @override
  void paint(Canvas canvas, Size size) {
    final reach = size.shortestSide;
    final trail = Paint()
      ..strokeCap = StrokeCap.round
      ..strokeWidth = 2.8;
    final glow = Paint()
      ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 6);
    final dot = Paint();

    for (final rocket in rockets) {
      final local = t - rocket.launch;
      if (local < 0) continue;
      final burstAt = Offset(
        rocket.burst.dx * size.width,
        rocket.burst.dy * size.height,
      );

      if (local < _Rocket.rise) {
        // Rising shell with a fading tail.
        final p = Curves.easeOutCubic.transform(local / _Rocket.rise);
        final start = Offset(rocket.startX * size.width, size.height);
        final head = Offset.lerp(start, burstAt, p)!;
        final tail = Offset.lerp(start, burstAt, math.max(0, p - 0.18))!;
        trail.shader = LinearGradient(
          colors: [rocket.accent.withValues(alpha: 0), rocket.accent],
        ).createShader(Rect.fromPoints(tail, head));
        canvas
          ..drawLine(tail, head, trail)
          ..drawCircle(head, 3, dot..color = Colors.white);
        continue;
      }

      final age = (local - _Rocket.rise) / _Rocket.life;
      if (age >= 1) continue;
      final alpha = (1 - Curves.easeIn.transform(age)) * fade;

      // Bright flash at the moment of the burst.
      if (age < 0.15) {
        glow.color = rocket.accent.withValues(alpha: (1 - age / 0.15) * fade);
        canvas.drawCircle(burstAt, reach * 0.055, glow);
      }

      final spread = Curves.easeOutCubic.transform(age);
      final droop = age * age * reach * 0.12;
      final r = rocket.radius * reach;
      trail.shader = null;
      for (final (i, spark) in rocket.sparks.indexed) {
        final dir = Offset(math.cos(spark.angle), math.sin(spark.angle));
        final dist = r * spark.speed * spread;
        final tailDist = r * spark.speed * math.max(0, spread - 0.22);
        final head = burstAt + dir * dist + Offset(0, droop);
        final tail = burstAt + dir * tailDist + Offset(0, droop * 0.7);
        final color = i.isEven ? rocket.color : rocket.accent;
        trail.color = color.withValues(alpha: alpha * 0.7);
        canvas.drawLine(tail, head, trail);
        // Late sparks twinkle.
        final twinkle = age > 0.55 && (i + (age * 40).floor()).isEven
            ? 0.3
            : 1.0;
        canvas.drawCircle(
          head,
          2.8,
          dot..color = color.withValues(alpha: alpha * twinkle),
        );
      }
    }
  }

  @override
  bool shouldRepaint(_FireworksPainter oldDelegate) =>
      oldDelegate.t != t || oldDelegate.fade != fade;
}

class _Banner extends StatelessWidget {
  const _Banner({
    required this.controller,
    required this.label,
    required this.message,
  });

  final AnimationController controller;
  final String label;
  final String message;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return AnimatedBuilder(
      animation: controller,
      builder: (context, child) {
        final t = controller.value;
        final shown =
            Curves.easeOutCubic.transform(_phase(t, 0, 0.12)) -
            Curves.easeInCubic.transform(_phase(t, 0.88, 1));
        // Between the partner's seat and the trick, clear of both.
        return Align(
          alignment: const Alignment(0, -0.52),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16),
            child: Opacity(
              opacity: shown.clamp(0.0, 1.0),
              child: Transform.translate(
                offset: Offset(0, -24 * (1 - shown)),
                child: child,
              ),
            ),
          ),
        );
      },
      child: DecoratedBox(
        decoration: BoxDecoration(
          color: const Color(0xEE263238),
          borderRadius: BorderRadius.circular(28),
          boxShadow: const [
            BoxShadow(
              color: Colors.black38,
              blurRadius: 12,
              offset: Offset(0, 4),
            ),
          ],
        ),
        child: Padding(
          padding: const EdgeInsets.fromLTRB(14, 10, 20, 10),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              const Icon(Icons.campaign_outlined, color: Colors.white70),
              const SizedBox(width: 10),
              Flexible(
                child: Text.rich(
                  TextSpan(
                    children: [
                      TextSpan(
                        text: '$label  ',
                        style: const TextStyle(
                          fontWeight: FontWeight.w800,
                          letterSpacing: 1.2,
                        ),
                      ),
                      TextSpan(text: message),
                    ],
                  ),
                  style: theme.textTheme.bodyLarge?.copyWith(
                    color: Colors.white,
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
