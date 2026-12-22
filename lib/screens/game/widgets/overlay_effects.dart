import 'package:material_ui/material_ui.dart';

/// 0 → 1 while [t] goes from [start] to [end], clamped.
double phase(double t, double start, double end) =>
    ((t - start) / (end - start)).clamp(0.0, 1.0);

/// Big title of an overlay: a top-to-bottom gradient fill over a glow and a
/// dark outline, which keep it readable on any part of the table.
class GradientTitle extends StatelessWidget {
  const GradientTitle(
    this.text, {
    super.key,
    required this.style,
    required this.colors,
    required this.outline,
    required this.outlineWidth,
    required this.glow,
  });

  final String text;
  final TextStyle? style;

  /// The fill, from top to bottom.
  final List<Color> colors;
  final Color outline;
  final double outlineWidth;
  final Shadow glow;

  @override
  Widget build(BuildContext context) => Stack(
    children: [
      Text(
        text,
        style: style?.copyWith(
          foreground: Paint()
            ..style = PaintingStyle.stroke
            ..strokeWidth = outlineWidth
            ..color = outline,
          shadows: [glow],
        ),
      ),
      ShaderMask(
        shaderCallback: (bounds) => LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: colors,
        ).createShader(bounds),
        child: Text(text, style: style?.copyWith(color: Colors.white)),
      ),
    ],
  );
}
