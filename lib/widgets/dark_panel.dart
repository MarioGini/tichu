import 'package:material_ui/material_ui.dart';

/// A see-through dark box with round corners and a thin border, as the
/// screens around the game group their content.
class DarkPanel extends StatelessWidget {
  const DarkPanel({
    super.key,
    this.padding = EdgeInsets.zero,
    this.radius = 20,
    this.border = const BorderSide(color: Colors.white12),
    required this.child,
  });

  final EdgeInsets padding;
  final double radius;
  final BorderSide border;
  final Widget child;

  @override
  Widget build(BuildContext context) => DecoratedBox(
    decoration: BoxDecoration(
      color: Colors.black.withValues(alpha: 0.22),
      borderRadius: BorderRadius.circular(radius),
      border: Border.fromBorderSide(border),
    ),
    child: Padding(padding: padding, child: child),
  );
}
