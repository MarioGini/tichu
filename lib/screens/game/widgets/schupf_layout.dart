import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

import 'package:tichu/game/scoring/score_state.dart';
import 'package:tichu/widgets/card_widget.dart';
import 'package:tichu/widgets/overlapping_card_row.dart';
import 'package:tichu/widgets/player_state_frame.dart';

/// Largest card scales in the schupf panels. The cards themselves take the
/// room the panel has left once its text and buttons are laid out (see
/// [SchupfTargetBox] and [SchupfHandRow]), so no height is estimated and
/// nothing can overflow; these only stop them from growing further.
typedef SchupfCardLimits = ({double slotScale, double handScale});

/// Phones keep compact cards; large landscape windows (laptops, desktop)
/// let them grow into the height they have.
SchupfCardLimits schupfCardLimits({required bool large}) => large
    ? (slotScale: 1.0, handScale: 1.2)
    : (slotScale: 0.85, handScale: 110 / CardWidget.compactHeight);

/// Space between the cards of the hand row, at [scale].
double schupfHandSpacing(double scale) => 6 * scale;

/// Width of [cardCount] hand cards side by side at [scale].
double schupfHandWidth(int cardCount, double scale) {
  if (cardCount == 0) return 0;
  final cardWidth = CardWidget.compactWidth * scale;
  return cardWidth + (cardCount - 1) * (cardWidth + schupfHandSpacing(scale));
}

/// Inset of a card inside its slot box.
const double schupfSlotInset = 8;

/// Gap between the three slots.
const double schupfSlotGap = 12;

/// Width of the three slots at [scale].
double schupfSlotRowWidth(double scale) =>
    3 * (CardWidget.compactWidth * scale + 2 * schupfSlotInset) +
    2 * schupfSlotGap;

/// Shared container decoration for schupf panels.
Widget buildSchupfPanelContainer({
  required double panelWidth,
  required TichuCall call,
  required Widget child,
}) => Align(
  alignment: Alignment.topCenter,
  heightFactor: 1,
  child: SizedBox(
    width: panelWidth,
    child: TichuCallOutline(
      call: call,
      borderRadius: 16,
      child: Container(
        padding: const EdgeInsets.all(12),
        decoration: BoxDecoration(
          color: Colors.black.withValues(alpha: 0.25),
          borderRadius: BorderRadius.circular(16),
          border: Border.all(color: Colors.white24),
        ),
        child: child,
      ),
    ),
  ),
);

/// A schupf slot: its label above a box for one card. The box takes the
/// height left under the label and the width it is given, at most
/// [maxCardScale]; [content] is built for the card scale that fits.
class SchupfTargetBox extends StatelessWidget {
  const SchupfTargetBox({
    super.key,
    required this.label,
    required this.maxCardScale,
    required this.content,
    this.isActive = false,
    this.labelGap = 4,
    this.onTap,
  });

  final String label;
  final double maxCardScale;
  final Widget Function(double cardScale) content;
  final bool isActive;
  final double labelGap;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) => Column(
    mainAxisSize: MainAxisSize.min,
    children: [
      Text(
        label,
        style: Theme.of(context).textTheme.labelSmall
            ?.copyWith(color: Colors.white70),
        textAlign: TextAlign.center,
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
      ),
      SizedBox(height: labelGap),
      Flexible(
        child: LayoutBuilder(
          builder: (context, constraints) {
            final scale = _fittingScale(constraints);
            return GestureDetector(
              onTap: onTap,
              child: AnimatedContainer(
                duration: const Duration(milliseconds: 150),
                width: CardWidget.compactWidth * scale + 2 * schupfSlotInset,
                height: CardWidget.compactHeight * scale + 2 * schupfSlotInset,
                padding: const EdgeInsets.all(schupfSlotInset),
                decoration: BoxDecoration(
                  color: isActive
                      ? Colors.amber.withValues(alpha: 0.15)
                      : Colors.black.withValues(alpha: 0.2),
                  borderRadius: BorderRadius.circular(12),
                  border: Border.all(
                    color: isActive ? Colors.amber : Colors.white24,
                  ),
                ),
                clipBehavior: Clip.hardEdge,
                child: Center(child: content(scale)),
              ),
            );
          },
        ),
      ),
    ],
  );

  /// The largest card scale whose box fits [constraints].
  double _fittingScale(BoxConstraints constraints) {
    var scale = maxCardScale;
    if (constraints.maxHeight.isFinite) {
      scale = math.min(
        scale,
        (constraints.maxHeight - 2 * schupfSlotInset) /
            CardWidget.compactHeight,
      );
    }
    if (constraints.maxWidth.isFinite) {
      scale = math.min(
        scale,
        (constraints.maxWidth - 2 * schupfSlotInset) / CardWidget.compactWidth,
      );
    }
    return math.max(0, scale);
  }
}

/// The hand under the schupf slots: the cards take the height they are
/// given (at most [maxScale]) and overlap when the width runs short.
class SchupfHandRow extends StatelessWidget {
  const SchupfHandRow({
    super.key,
    required this.cardCount,
    required this.maxScale,
    required this.itemBuilder,
  });

  final int cardCount;
  final double maxScale;

  /// Builds the card at the index, drawn at the scale.
  final Widget Function(BuildContext context, int index, double scale)
  itemBuilder;

  /// Room above the cards for a selected card's lift.
  static const double _liftRoom = 8;

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, constraints) {
      var scale = maxScale;
      if (constraints.maxHeight.isFinite) {
        scale = math.min(
          scale,
          (constraints.maxHeight - _liftRoom) / CardWidget.compactHeight,
        );
      }
      scale = math.max(0, scale);
      final cardWidth = CardWidget.compactWidth * scale;
      final cardHeight = CardWidget.compactHeight * scale;
      return ClipRect(
        child: SizedBox(
          width: math.min(
            schupfHandWidth(cardCount, scale),
            constraints.maxWidth,
          ),
          height: cardHeight + _liftRoom,
          child: OverlappingCardRow(
            itemCount: cardCount,
            cardWidth: cardWidth,
            cardHeight: cardHeight,
            spacing: schupfHandSpacing(scale),
            minVisible: 14 * scale,
            height: cardHeight + _liftRoom,
            itemBuilder: (context, index) => itemBuilder(context, index, scale),
          ),
        ),
      );
    },
  );
}
