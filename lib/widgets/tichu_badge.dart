import 'package:material_ui/material_ui.dart';
import 'package:tichu/widgets/player_state_frame.dart';

/// "TICHU" or "GRAND" next to a player who called it.
class TichuBadge extends StatelessWidget {
  const TichuBadge({super.key, required this.isGrand, this.glow = false});

  final bool isGrand;

  /// Glows in its own colour, to stand out in the player's own header.
  final bool glow;

  @override
  Widget build(BuildContext context) {
    final color = tichuCallColor(isGrand: isGrand);
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
      decoration: BoxDecoration(
        color: color,
        borderRadius: BorderRadius.circular(8),
        boxShadow: [
          if (glow)
            BoxShadow(
              color: color.withValues(alpha: 0.4),
              blurRadius: 8,
              spreadRadius: 1,
            ),
        ],
      ),
      child: Text(
        isGrand ? 'GRAND' : 'TICHU',
        style: Theme.of(context).textTheme.labelSmall?.copyWith(
          color: Colors.white,
          fontWeight: FontWeight.w700,
          letterSpacing: 1.2,
        ),
      ),
    );
  }
}
