import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

class OverlappingCardRow extends StatelessWidget {
  const OverlappingCardRow({
    super.key,
    required this.itemCount,
    required this.itemBuilder,
    required this.cardWidth,
    required this.cardHeight,
    this.spacing = 0,
    this.minVisible = 18,
    this.height,
    this.center = true,
  });

  final int itemCount;
  final IndexedWidgetBuilder itemBuilder;
  final double cardWidth;
  final double cardHeight;
  final double spacing;
  final double minVisible;
  final double? height;
  final bool center;

  @override
  Widget build(BuildContext context) {
    final contentHeight = height ?? cardHeight;

    if (itemCount == 0) {
      return SizedBox(height: contentHeight);
    }

    return LayoutBuilder(
      builder: (context, constraints) {
        final availWidth = constraints.maxWidth;
        if (itemCount == 1) {
          final child = itemBuilder(context, 0);
          if (!availWidth.isFinite || cardWidth <= availWidth) {
            return SizedBox(
              height: contentHeight,
              child: Align(
                alignment: center ? Alignment.center : Alignment.centerLeft,
                child: child,
              ),
            );
          }

          final widthScale = (availWidth / cardWidth).clamp(0.0, 1.0);
          return SizedBox(
            height: contentHeight,
            width: availWidth,
            child: Align(
              alignment: center ? Alignment.center : Alignment.centerLeft,
              child: Transform.scale(scale: widthScale, child: child),
            ),
          );
        }

        final naturalStep = cardWidth + spacing;
        final totalNatural =
            cardWidth + math.max(0, itemCount - 1) * naturalStep;

        if (totalNatural <= availWidth) {
          return SizedBox(
            height: contentHeight,
            child: Row(
              mainAxisAlignment: center
                  ? MainAxisAlignment.center
                  : MainAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                for (int i = 0; i < itemCount; i++) ...[
                  itemBuilder(context, i),
                  if (i < itemCount - 1) SizedBox(width: spacing),
                ],
              ],
            ),
          );
        }

        Widget stack(double step, double width) => SizedBox(
          height: contentHeight,
          width: width,
          child: Stack(
            children: [
              for (int i = 0; i < itemCount; i++)
                Positioned(
                  left: i * step,
                  top: 0,
                  child: itemBuilder(context, i),
                ),
            ],
          ),
        );

        final fitStep = (availWidth - cardWidth) / (itemCount - 1);
        if (fitStep >= minVisible) return stack(fitStep, availWidth);

        // Even overlapped down to [minVisible] the cards are wider than the
        // space: shrink the whole row so that every card stays on screen.
        final minWidth = cardWidth + (itemCount - 1) * minVisible;
        return SizedBox(
          height: contentHeight,
          width: availWidth,
          child: FittedBox(
            fit: BoxFit.scaleDown,
            child: stack(minVisible, minWidth),
          ),
        );
      },
    );
  }
}
