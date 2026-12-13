import 'package:material_ui/material_ui.dart';

/// How long the finished round's table stays up before the round summary
/// covers it, so everyone sees the last plays (and who made them).
const Duration roundEndTableHold = Duration(seconds: 4);

/// "Show score" under the finished round's table: a bar fills up over
/// [duration], then [onDone] opens the summary; pressing it opens it now.
class RoundEndHoldButton extends StatelessWidget {
  const RoundEndHoldButton({
    required this.onDone,
    this.duration = roundEndTableHold,
    super.key,
  });

  final VoidCallback onDone;
  final Duration duration;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.symmetric(vertical: 4),
    child: SizedBox(
      width: 200,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          FilledButton(onPressed: onDone, child: const Text('Show score')),
          const SizedBox(height: 4),
          TweenAnimationBuilder<double>(
            tween: Tween(begin: 0, end: 1),
            duration: duration,
            onEnd: onDone,
            builder: (context, value, _) =>
                LinearProgressIndicator(value: value, minHeight: 3),
          ),
        ],
      ),
    ),
  );
}
