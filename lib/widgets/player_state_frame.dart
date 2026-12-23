import 'package:material_ui/material_ui.dart';
import 'package:tichu/game/scoring/score_state.dart';

/// Orange for Tichu, red for Grand Tichu.
Color tichuCallColor({required bool isGrand}) =>
    isGrand ? const Color(0xFFE53935) : const Color(0xFFFF7A00);

/// A glowing outline in the colour of [call] around the frame of the player
/// who made it. Drawn outside [child], whose own border keeps telling whose
/// turn it is and who is out.
class TichuCallOutline extends StatelessWidget {
  const TichuCallOutline({
    super.key,
    required this.call,
    required this.borderRadius,
    required this.child,
  });

  static const double _width = 3;

  final TichuCall call;

  /// The corner radius of [child].
  final double borderRadius;
  final Widget child;

  // The same widgets without a call, so that a call never rebuilds [child]
  // from scratch.
  @override
  Widget build(BuildContext context) {
    final called = call != TichuCall.none;
    final color = tichuCallColor(isGrand: call == TichuCall.grandTichu);
    return CustomPaint(
      painter: called
          ? _GlowPainter(color: color, borderRadius: borderRadius)
          : null,
      child: DecoratedBox(
        decoration: called
            ? BoxDecoration(
                borderRadius: BorderRadius.circular(borderRadius),
                border: Border.all(
                  color: color,
                  width: _width,
                  strokeAlign: BorderSide.strokeAlignOutside,
                ),
              )
            : const BoxDecoration(),
        child: child,
      ),
    );
  }
}

/// A blurred stroke around the box. Not a [BoxShadow]: that would fill the
/// see-through frame too, and [BlurStyle.outer] leaves a box in its middle.
class _GlowPainter extends CustomPainter {
  const _GlowPainter({required this.color, required this.borderRadius});

  final Color color;
  final double borderRadius;

  @override
  void paint(Canvas canvas, Size size) {
    final box = (Offset.zero & size).inflate(TichuCallOutline._width);
    canvas.drawRRect(
      RRect.fromRectAndRadius(
        box,
        Radius.circular(borderRadius + TichuCallOutline._width),
      ),
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 6
        ..color = color
        ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 5),
    );
  }

  @override
  bool shouldRepaint(_GlowPainter oldDelegate) =>
      oldDelegate.color != color || oldDelegate.borderRadius != borderRadius;
}

BoxDecoration buildPlayerStateFrameDecoration({
  required bool isActive,
  required bool isFinished,
  required double borderRadius,
}) {
  final Color borderColor;
  final double borderWidth;
  if (isFinished) {
    borderColor = Colors.greenAccent;
    borderWidth = 2.5;
  } else if (isActive) {
    borderColor = Colors.amber;
    borderWidth = 2;
  } else {
    borderColor = Colors.white24;
    borderWidth = 1;
  }

  return BoxDecoration(
    color: Colors.black.withValues(alpha: isActive ? 0.35 : 0.2),
    borderRadius: BorderRadius.circular(borderRadius),
    border: Border.all(color: borderColor, width: borderWidth),
  );
}

Widget buildPlayerOutLabel(BuildContext context, int finishPosition) => Padding(
  padding: const EdgeInsets.only(top: 6),
  child: Text(
    finishPlaceLabel(finishPosition),
    style: Theme.of(context).textTheme.bodySmall
        ?.copyWith(color: Colors.greenAccent),
  ),
);

/// How a finish position reads: "1st out", "2nd out", ...
String finishPlaceLabel(int finishPosition) =>
    '${switch (finishPosition) {
      1 => '1st',
      2 => '2nd',
      3 => '3rd',
      _ => '${finishPosition}th',
    }} out';

/// Medal colour of a finish position: gold, silver, bronze, then plain.
Color finishPlaceColor(int finishPosition) => switch (finishPosition) {
  1 => const Color(0xFFFFD54F),
  2 => const Color(0xFFCFD8DC),
  3 => const Color(0xFFE0A872),
  _ => Colors.white54,
};
