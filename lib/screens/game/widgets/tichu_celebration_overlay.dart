import 'package:material_ui/material_ui.dart';

import 'package:tichu/screens/game/widgets/penguin_firework.dart';
import 'package:tichu/screens/game/widgets/trick_event_overlay.dart';

/// Full-screen celebration overlay shown at round end (a Tichu call that
/// succeeded, the game result, or a match with a penguin firework instead of
/// the badge), before the round summary.
class TichuCelebrationOverlay extends StatefulWidget {
  const TichuCelebrationOverlay({
    super.key,
    required this.message,
    required this.label,
    this.isPositive = true,
    this.showPenguinFirework = false,
  });

  final String message;

  /// Text of the slam badge; no badge when null.
  final String? label;
  final bool isPositive;

  /// Fires a penguin-shaped firework behind the content.
  final bool showPenguinFirework;

  @override
  State<TichuCelebrationOverlay> createState() =>
      _TichuCelebrationOverlayState();
}

class _TichuCelebrationOverlayState extends State<TichuCelebrationOverlay>
    with SingleTickerProviderStateMixin {
  late final AnimationController _controller;
  late final Animation<Offset> _slide;
  late final Animation<double> _scale;

  @override
  void initState() {
    super.initState();
    _controller = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 560),
      reverseDuration: const Duration(milliseconds: 300),
    );
    _slide = Tween<Offset>(begin: const Offset(0, -1.6), end: Offset.zero)
        .animate(
          CurvedAnimation(
            parent: _controller,
            curve: Curves.easeInCubic,
            reverseCurve: Curves.easeIn,
          ),
        );
    _scale = Tween<double>(begin: 0.9, end: 1).animate(
      CurvedAnimation(
        parent: _controller,
        curve: Curves.easeOutBack,
        reverseCurve: Curves.easeIn,
      ),
    );
    _controller.forward();
  }

  void _dismiss() {
    if (!mounted) return;
    Navigator.of(context).pop();
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => Material(
    // Dim the table so the message reads clearly over the cards.
    color: Colors.black.withValues(alpha: 0.55),
    child: Stack(
      children: [
        if (widget.showPenguinFirework)
          const Positioned.fill(child: IgnorePointer(child: PenguinFirework())),
        _buildContent(context, widget.label),
      ],
    ),
  );

  Widget _buildContent(BuildContext context, String? label) => SafeArea(
    child: Center(
      child: FittedBox(
        fit: BoxFit.scaleDown,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (label != null) ...[
              EventSlamOverlay(
                slide: _slide,
                scale: _scale,
                icon: widget.isPositive
                    ? Icons.emoji_events
                    : Icons.warning_amber,
                label: label,
                gradientColors: widget.isPositive
                    ? [
                        Colors.orangeAccent,
                        Colors.deepOrange.shade700,
                        Colors.black87,
                      ]
                    : [Colors.pinkAccent, Colors.red.shade800, Colors.black87],
              ),
              const SizedBox(height: 10),
            ],
            Text(
              widget.message,
              style: Theme.of(context).textTheme.titleMedium?.copyWith(
                color: widget.isPositive ? Colors.white : Colors.red.shade100,
              ),
              textAlign: TextAlign.center,
            ),
            const SizedBox(height: 16),
            FilledButton(
              onPressed: _dismiss,
              style: FilledButton.styleFrom(
                minimumSize: const Size(140, 44),
                shape: const StadiumBorder(),
              ),
              child: const Text('Next'),
            ),
          ],
        ),
      ),
    ),
  );
}
