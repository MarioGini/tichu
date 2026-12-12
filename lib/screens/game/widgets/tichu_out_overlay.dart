import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';
import 'package:tichu/screens/game/widgets/penguin_firework.dart';

/// What the overlay celebrates, from the smallest to the grandest. Each
/// step has its own colour, climbing like gems: silver, sapphire, emerald,
/// ruby, gold. Penguins, rockets, glow and title all take it. Each step up
/// also has more rockets and penguins; the golden Grand Tichu match ends on
/// the emperor penguin.
enum Celebration {
  tichu(
    'TICHU',
    colors: FireworkColors.silver,
    seconds: 3.1,
    rockets: 9,
    titleAt: 0.37,
    penguins: [
      PenguinBurst(
        Penguin.littleBlue,
        at: 0.41,
        center: Offset(0.5, 0.3),
        size: 0.17,
      ),
    ],
  ),
  grandTichu(
    'GRAND TICHU',
    colors: FireworkColors.sapphire,
    seconds: 3.6,
    rockets: 12,
    titleAt: 0.37,
    penguins: [
      PenguinBurst(
        Penguin.adelie,
        at: 0.37,
        center: Offset(0.5, 0.3),
        size: 0.22,
      ),
      PenguinBurst(
        Penguin.littleBlue,
        at: 0.82,
        center: Offset(0.18, 0.2),
        size: 0.1,
      ),
      PenguinBurst(
        Penguin.littleBlue,
        at: 0.98,
        center: Offset(0.82, 0.22),
        size: 0.1,
      ),
    ],
  ),
  match(
    'MATCH',
    colors: FireworkColors.emerald,
    seconds: 3.9,
    rockets: 12,
    titleAt: 0.37,
    penguins: [
      PenguinBurst(
        Penguin.gentoo,
        at: 0.33,
        center: Offset(0.5, 0.3),
        size: 0.27,
      ),
      PenguinBurst(
        Penguin.adelie,
        at: 0.82,
        center: Offset(0.17, 0.22),
        size: 0.12,
      ),
      PenguinBurst(
        Penguin.adelie,
        at: 0.98,
        center: Offset(0.83, 0.24),
        size: 0.12,
      ),
    ],
  ),
  tichuMatch(
    'TICHU MATCH',
    colors: FireworkColors.ruby,
    seconds: 4.4,
    rockets: 16,
    titleAt: 0.37,
    penguins: [
      PenguinBurst(
        Penguin.rockhopper,
        at: 0.33,
        center: Offset(0.5, 0.3),
        size: 0.28,
      ),
      PenguinBurst(
        Penguin.gentoo,
        at: 0.82,
        center: Offset(0.16, 0.22),
        size: 0.13,
      ),
      PenguinBurst(
        Penguin.gentoo,
        at: 0.98,
        center: Offset(0.84, 0.24),
        size: 0.13,
      ),
      PenguinBurst(
        Penguin.littleBlue,
        at: 1.48,
        center: Offset(0.3, 0.1),
        size: 0.07,
      ),
      PenguinBurst(
        Penguin.littleBlue,
        at: 1.64,
        center: Offset(0.7, 0.1),
        size: 0.07,
      ),
    ],
  ),

  /// A parade of every other penguin, then the emperor with the title.
  grandTichuMatch(
    'GRAND TICHU MATCH',
    colors: FireworkColors.gold,
    seconds: 5.2,
    rockets: 22,
    rocketsUntil: 1.8,
    titleAt: 2.62,
    penguins: [
      PenguinBurst(
        Penguin.littleBlue,
        at: 0.16,
        center: Offset(0.2, 0.16),
        size: 0.1,
      ),
      PenguinBurst(
        Penguin.adelie,
        at: 0.49,
        center: Offset(0.8, 0.18),
        size: 0.11,
      ),
      PenguinBurst(
        Penguin.gentoo,
        at: 0.82,
        center: Offset(0.22, 0.4),
        size: 0.12,
      ),
      PenguinBurst(
        Penguin.rockhopper,
        at: 1.15,
        center: Offset(0.78, 0.42),
        size: 0.12,
      ),
      PenguinBurst(
        Penguin.emperor,
        at: 2.09,
        center: Offset(0.5, 0.3),
        size: 0.33,
      ),
    ],
  );

  const Celebration(
    this.label, {
    required this.colors,
    required this.seconds,
    required this.rockets,
    required this.titleAt,
    required this.penguins,
    this.rocketsUntil,
  });

  /// The title, e.g. "TICHU MATCH".
  final String label;
  final FireworkColors colors;

  /// Length of the fireworks show.
  final double seconds;
  final int rockets;

  /// Seconds by which the last rocket has launched; by default early in the
  /// show's second half.
  final double? rocketsUntil;

  /// Seconds into the show when the title comes in.
  final double titleAt;
  final List<PenguinBurst> penguins;

  Duration get duration => Duration(milliseconds: (seconds * 1000).round());
}

/// Shown over the table the moment a player who called (Grand) Tichu goes
/// out first, or a team goes out first and second (a match). It never blocks
/// input and removes itself via [onDone].
///
/// For the local team ([isPositive]) it is a fireworks and penguin show; for
/// the other team a short notification banner at the top of the table. A new
/// [celebration] while it runs (a Tichu that becomes a Tichu match) plays the
/// grander show from its start, without dimming the table again.
class TichuOutOverlay extends StatefulWidget {
  const TichuOutOverlay({
    super.key,
    required this.celebration,
    required this.isPositive,
    required this.onDone,
  });

  final Celebration celebration;
  final bool isPositive;
  final VoidCallback onDone;

  static const Duration notificationDuration = Duration(milliseconds: 2500);

  /// How long it shows.
  Duration get duration =>
      isPositive ? celebration.duration : notificationDuration;

  @override
  State<TichuOutOverlay> createState() => _TichuOutOverlayState();
}

class _TichuOutOverlayState extends State<TichuOutOverlay>
    with SingleTickerProviderStateMixin {
  late final AnimationController _controller;
  late List<_Rocket> _rockets;

  /// Whether this show took over from a smaller one: the table is already
  /// dimmed.
  bool _continued = false;

  @override
  void initState() {
    super.initState();
    _controller = AnimationController(vsync: this, duration: widget.duration);
    _rockets = _rocketsFor(widget.celebration);
    _controller.addStatusListener((status) {
      if (status == AnimationStatus.completed) widget.onDone();
    });
    _controller.forward();
  }

  List<_Rocket> _rocketsFor(Celebration celebration) => _Rocket.show(
    math.Random(celebration.index),
    colors: celebration.colors,
    count: celebration.rockets,
    within: celebration.rocketsUntil ?? celebration.seconds * 0.55,
  );

  @override
  void didUpdateWidget(TichuOutOverlay oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.celebration == widget.celebration) return;
    _continued = true;
    _rockets = _rocketsFor(widget.celebration);
    _controller
      ..duration = widget.duration
      ..forward(from: 0);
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
            celebration: widget.celebration,
            continued: _continued,
          )
        : _Banner(controller: _controller, label: widget.celebration.label),
  );
}

/// 0 → 1 over [start, end] of the parent animation, clamped.
double _phase(double t, double start, double end) =>
    ((t - start) / (end - start)).clamp(0.0, 1.0);

class _Fireworks extends StatelessWidget {
  const _Fireworks({
    required this.controller,
    required this.rockets,
    required this.celebration,
    required this.continued,
  });

  final AnimationController controller;
  final List<_Rocket> rockets;
  final Celebration celebration;
  final bool continued;

  @override
  Widget build(BuildContext context) {
    final textTheme = Theme.of(context).textTheme;
    final screen = MediaQuery.sizeOf(context);
    final landscape = screen.width > screen.height;
    return AnimatedBuilder(
      animation: controller,
      builder: (context, child) {
        final end = celebration.seconds;
        final s = controller.value * end;
        // Dim in quickly, hold, fade everything out at the end.
        final fadeOut = 1 - _phase(s, end - 0.45, end);
        final dim = (continued ? 1 : _phase(s, 0, 0.25)) * fadeOut * 0.6;
        final title = celebration.titleAt;
        final titleIn = Curves.elasticOut.transform(
          _phase(s, title, title + 0.9),
        );
        final textOpacity = _phase(s, title, title + 0.3) * fadeOut;
        return Stack(
          fit: StackFit.expand,
          children: [
            // The table dims into the show's colour.
            ColoredBox(
              color: Color.lerp(
                Colors.black,
                celebration.colors.main,
                0.18,
              )!.withValues(alpha: dim),
            ),
            CustomPaint(
              painter: _FireworksPainter(
                rockets,
                celebration.penguins,
                celebration.colors,
                s,
                fadeOut,
              ),
            ),
            // Below the penguins, which take more of a wide screen's height.
            Align(
              alignment: Alignment(0, landscape ? 0.8 : 0.45),
              child: Opacity(
                opacity: textOpacity,
                child: Transform.scale(
                  scale: 0.4 + 0.6 * titleIn,
                  child: Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 16),
                    // "GRAND TICHU MATCH!" fits a phone held upright.
                    child: FittedBox(
                      fit: BoxFit.scaleDown,
                      child: _TitleText(
                        '${celebration.label}!',
                        colors: celebration.colors,
                        style: textTheme.displayMedium?.copyWith(
                          fontWeight: FontWeight.w900,
                          letterSpacing: 3,
                        ),
                      ),
                    ),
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

class _TitleText extends StatelessWidget {
  const _TitleText(this.text, {required this.colors, required this.style});

  final String text;
  final FireworkColors colors;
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
            ..color = Color.lerp(colors.main, Colors.black, 0.75)!,
          shadows: [
            Shadow(color: colors.main.withValues(alpha: 0.8), blurRadius: 24),
          ],
        ),
      ),
      ShaderMask(
        shaderCallback: (bounds) => LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: [
            colors.light,
            colors.main,
            Color.lerp(colors.main, Colors.black, 0.3)!,
          ],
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

  /// Two waves of [count] rockets in [colors], spread over the width of
  /// the table, launched in the first [within] seconds.
  static List<_Rocket> show(
    math.Random random, {
    required FireworkColors colors,
    required int count,
    required double within,
  }) {
    final palettes = [
      (colors.main, colors.light),
      (colors.accent, Colors.white),
      (colors.light, colors.main),
      (colors.main, colors.accent),
    ];
    final firstWave = (count * 0.45).round();
    return [
      for (var i = 0; i < count; i++)
        () {
          final palette = palettes[i % palettes.length];
          final x = 0.12 + 0.76 * ((i * 0.38 + random.nextDouble() * 0.2) % 1);
          final sparkCount = 48 + random.nextInt(16);
          return _Rocket(
            launch:
                within *
                (i < firstWave
                    ? i / firstWave * 0.45
                    : 0.5 + (i - firstWave) / (count - firstWave) * 0.5),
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

  /// Seconds a shell rises, and its sparks then last.
  static const double rise = 0.36;
  static const double life = 1.15;

  final double launch;
  final double startX;
  final Offset burst;
  final Color color;
  final Color accent;
  final double radius;
  final List<({double angle, double speed})> sparks;
}

class _FireworksPainter extends CustomPainter {
  _FireworksPainter(
    this.rockets,
    this.penguins,
    this.colors,
    this.t,
    this.fade,
  );

  final List<_Rocket> rockets;
  final List<PenguinBurst> penguins;
  final FireworkColors colors;

  /// Seconds into the show.
  final double t;
  final double fade;

  @override
  void paint(Canvas canvas, Size size) {
    paintPenguinBursts(
      canvas,
      size,
      penguins,
      colors: colors,
      seconds: t,
      fade: fade,
    );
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
      oldDelegate.t != t ||
      oldDelegate.fade != fade ||
      oldDelegate.rockets != rockets;
}

class _Banner extends StatelessWidget {
  const _Banner({required this.controller, required this.label});

  final AnimationController controller;
  final String label;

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
              Text(
                label,
                style: theme.textTheme.bodyLarge?.copyWith(
                  color: Colors.white,
                  fontWeight: FontWeight.w800,
                  letterSpacing: 1.2,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
