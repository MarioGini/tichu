import 'package:material_ui/material_ui.dart';

/// "Continue to score" under the finished round's table: the table, with
/// its last plays and who made them, stays up until the player presses it
/// and [onPressed] opens the round summary.
class RoundEndHoldButton extends StatelessWidget {
  const RoundEndHoldButton({required this.onPressed, super.key});

  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.symmetric(vertical: 4),
    child: FilledButton(
      onPressed: onPressed,
      child: const Text('Continue to score'),
    ),
  );
}
