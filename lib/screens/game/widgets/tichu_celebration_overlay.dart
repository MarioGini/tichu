import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

/// Overlay shown at round end, before navigating to the round summary.
///
/// When the local team achieved the event ([isPositive]) it is a celebration:
/// a golden badge pops in while confetti bursts behind it. Otherwise it is a
/// plain notification card that informs without alarm.
class TichuCelebrationOverlay extends StatelessWidget {
  const TichuCelebrationOverlay({
    super.key,
    required this.message,
    this.label = 'TICHU',
    this.isPositive = true,
  });

  final String message;
  final String label;
  final bool isPositive;

  @override
  Widget build(BuildContext context) => isPositive
      ? _Celebration(label: label, message: message)
      : _Notification(label: label, message: message);
}

void _dismiss(BuildContext context) => Navigator.of(context).pop();

Widget _nextButton(BuildContext context) => FilledButton(
  onPressed: () => _dismiss(context),
  style: FilledButton.styleFrom(
    minimumSize: const Size(140, 44),
    shape: const StadiumBorder(),
  ),
  child: const Text('Next'),
);

class _Celebration extends StatefulWidget {
  const _Celebration({required this.label, required this.message});

  final String label;
  final String message;

  @override
  State<_Celebration> createState() => _CelebrationState();
}

class _CelebrationState extends State<_Celebration>
    with TickerProviderStateMixin {
  late final AnimationController _pop;
  late final AnimationController _confetti;
  late final AnimationController _glow;
  late final Animation<double> _scale;
  late final Animation<double> _fade;
  late final List<_ConfettiPiece> _pieces;

  @override
  void initState() {
    super.initState();
    _pop = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 650),
    );
    _confetti = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 2600),
    );
    _glow = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 1400),
    );
    _scale = CurvedAnimation(parent: _pop, curve: Curves.elasticOut);
    _fade = CurvedAnimation(
      parent: _pop,
      curve: const Interval(0, 0.4, curve: Curves.easeOut),
    );
    _pieces = _ConfettiPiece.burst(math.Random(widget.label.hashCode), 90);
    _pop.forward();
    _confetti.forward();
    _glow.repeat(reverse: true);
  }

  @override
  void dispose() {
    _pop.dispose();
    _confetti.dispose();
    _glow.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final textTheme = Theme.of(context).textTheme;
    return Material(
      color: Colors.black.withValues(alpha: 0.55),
      child: Stack(
        fit: StackFit.expand,
        children: [
          IgnorePointer(
            child: CustomPaint(painter: _ConfettiPainter(_pieces, _confetti)),
          ),
          SafeArea(
            child: Center(
              child: FittedBox(
                fit: BoxFit.scaleDown,
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    ScaleTransition(
                      scale: _scale,
                      child: AnimatedBuilder(
                        animation: _glow,
                        builder: (context, child) => _Badge(
                          label: widget.label,
                          glow: 0.35 + 0.35 * _glow.value,
                        ),
                      ),
                    ),
                    const SizedBox(height: 14),
                    FadeTransition(
                      opacity: _fade,
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Text(
                            widget.message,
                            style: textTheme.titleMedium?.copyWith(
                              color: Colors.white,
                              fontWeight: FontWeight.w600,
                            ),
                            textAlign: TextAlign.center,
                          ),
                          const SizedBox(height: 16),
                          _nextButton(context),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _Badge extends StatelessWidget {
  const _Badge({required this.label, required this.glow});

  final String label;
  final double glow;

  @override
  Widget build(BuildContext context) => Container(
    width: 150,
    height: 150,
    decoration: BoxDecoration(
      shape: BoxShape.circle,
      gradient: const RadialGradient(
        colors: [Color(0xFFFFF3B0), Color(0xFFFFC83D), Color(0xFFE08A00)],
        stops: [0, 0.55, 1],
      ),
      border: Border.all(color: Colors.white.withValues(alpha: 0.85), width: 3),
      boxShadow: [
        BoxShadow(
          color: const Color(0xFFFFD54F).withValues(alpha: glow),
          blurRadius: 40,
          spreadRadius: 8,
        ),
      ],
    ),
    child: Column(
      mainAxisAlignment: MainAxisAlignment.center,
      children: [
        const Icon(Icons.emoji_events, color: Color(0xFF6D3F00), size: 48),
        Text(
          label,
          style: Theme.of(context).textTheme.titleLarge?.copyWith(
            color: const Color(0xFF6D3F00),
            fontWeight: FontWeight.w900,
            letterSpacing: 2,
          ),
        ),
      ],
    ),
  );
}

class _ConfettiPiece {
  const _ConfettiPiece({
    required this.angle,
    required this.speed,
    required this.spin,
    required this.size,
    required this.color,
    required this.delay,
  });

  static const List<Color> _colors = [
    Color(0xFFFFD54F),
    Color(0xFFFF7043),
    Color(0xFF4FC3F7),
    Color(0xFF81C784),
    Color(0xFFBA68C8),
    Colors.white,
  ];

  static List<_ConfettiPiece> burst(math.Random random, int count) => [
    for (var i = 0; i < count; i++)
      _ConfettiPiece(
        // Mostly upward, fanning out to both sides.
        angle: -math.pi / 2 + (random.nextDouble() - 0.5) * math.pi * 1.4,
        speed: 0.55 + random.nextDouble() * 0.75,
        spin: (random.nextDouble() - 0.5) * 16,
        size: 5 + random.nextDouble() * 6,
        color: _colors[random.nextInt(_colors.length)],
        delay: random.nextDouble() * 0.15,
      ),
  ];

  final double angle;
  final double speed;
  final double spin;
  final double size;
  final Color color;
  final double delay;
}

class _ConfettiPainter extends CustomPainter {
  _ConfettiPainter(this.pieces, this.progress) : super(repaint: progress);

  final List<_ConfettiPiece> pieces;
  final Animation<double> progress;

  @override
  void paint(Canvas canvas, Size size) {
    final origin = size.center(Offset.zero);
    final reach = size.shortestSide;
    final paint = Paint();
    for (final piece in pieces) {
      final t = ((progress.value - piece.delay) / (1 - piece.delay)).clamp(
        0.0,
        1.0,
      );
      if (t <= 0) continue;
      // Fast outward burst that slows down, then gravity pulls pieces down.
      final burst = 1 - math.pow(1 - t, 3).toDouble();
      final dx = math.cos(piece.angle) * piece.speed * reach * 0.85 * burst;
      final dy =
          math.sin(piece.angle) * piece.speed * reach * 0.85 * burst +
          t * t * reach * 0.7;
      final opacity = t < 0.75 ? 1.0 : (1 - t) / 0.25;
      paint.color = piece.color.withValues(alpha: opacity);
      canvas
        ..save()
        ..translate(origin.dx + dx, origin.dy + dy)
        ..rotate(piece.spin * t)
        ..drawRect(
          Rect.fromCenter(
            center: Offset.zero,
            width: piece.size,
            height: piece.size * 0.5,
          ),
          paint,
        )
        ..restore();
    }
  }

  @override
  bool shouldRepaint(_ConfettiPainter oldDelegate) =>
      oldDelegate.pieces != pieces;
}

class _Notification extends StatefulWidget {
  const _Notification({required this.label, required this.message});

  final String label;
  final String message;

  @override
  State<_Notification> createState() => _NotificationState();
}

class _NotificationState extends State<_Notification>
    with SingleTickerProviderStateMixin {
  late final AnimationController _controller;
  late final Animation<Offset> _slide;

  @override
  void initState() {
    super.initState();
    _controller = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 320),
    );
    _slide = Tween<Offset>(
      begin: const Offset(0, -0.3),
      end: Offset.zero,
    ).animate(CurvedAnimation(parent: _controller, curve: Curves.easeOutCubic));
    _controller.forward();
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    return Material(
      color: Colors.black.withValues(alpha: 0.35),
      child: SafeArea(
        child: Center(
          child: FadeTransition(
            opacity: _controller,
            child: SlideTransition(
              position: _slide,
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 360),
                child: Card(
                  margin: const EdgeInsets.all(24),
                  color: scheme.surfaceContainerHigh,
                  elevation: 6,
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(16),
                  ),
                  child: Padding(
                    padding: const EdgeInsets.fromLTRB(20, 18, 20, 16),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Icon(
                              Icons.info_outline,
                              color: scheme.onSurfaceVariant,
                            ),
                            const SizedBox(width: 8),
                            Text(
                              widget.label,
                              style: theme.textTheme.titleMedium?.copyWith(
                                color: scheme.onSurfaceVariant,
                                fontWeight: FontWeight.w700,
                                letterSpacing: 1.5,
                              ),
                            ),
                          ],
                        ),
                        const SizedBox(height: 10),
                        Text(
                          widget.message,
                          style: theme.textTheme.bodyLarge?.copyWith(
                            color: scheme.onSurface,
                          ),
                          textAlign: TextAlign.center,
                        ),
                        const SizedBox(height: 16),
                        _nextButton(context),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
