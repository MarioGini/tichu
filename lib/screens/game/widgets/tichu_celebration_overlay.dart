import 'package:material_ui/material_ui.dart';

/// Full-screen overlay shown at the game end, before the round summary: the
/// game result and a button to go on.
class TichuCelebrationOverlay extends StatelessWidget {
  const TichuCelebrationOverlay({
    super.key,
    required this.message,
    this.isPositive = true,
  });

  final String message;
  final bool isPositive;

  @override
  Widget build(BuildContext context) => Material(
    // Dim the table so the message reads clearly over the cards.
    color: Colors.black.withValues(alpha: 0.55),
    child: SafeArea(
      child: Center(
        child: FittedBox(
          fit: BoxFit.scaleDown,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(
                message,
                style: Theme.of(context).textTheme.titleLarge?.copyWith(
                  color: isPositive ? Colors.white : Colors.red.shade100,
                  fontWeight: FontWeight.w700,
                ),
                textAlign: TextAlign.center,
              ),
              const SizedBox(height: 16),
              FilledButton(
                onPressed: () => Navigator.of(context).pop(),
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
    ),
  );
}
