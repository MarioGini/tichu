import 'package:material_ui/material_ui.dart';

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
