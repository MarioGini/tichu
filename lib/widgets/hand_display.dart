import 'dart:math' as math;

import 'package:material_ui/material_ui.dart' hide Card;

import 'package:tichu/game/turn/tichu_data.dart';
import 'package:tichu/widgets/card_widget.dart';
import 'package:tichu/widgets/overlapping_card_row.dart';
import 'package:tichu/widgets/player_state_frame.dart';

/// Displays the player's hand cards, scaling to fit the parent's constraints.
///
/// Card size is the smaller of
///  * the height fit: the height left under the header, and
///  * the width fit: a full 14-card hand overlaps so that every card still
///    shows its rank corner ([visibleFraction] of a card width).
/// Sizing for a full hand keeps cards the same size all round long (as in
/// most mobile card games) instead of growing as the hand empties.
class HandDisplay extends StatelessWidget {
  const HandDisplay({
    super.key,
    required this.cards,
    required this.selectedIndexes,
    required this.onCardTap,
    this.isActive = false,
    this.isFinished = false,
    this.finishPosition,
    this.header,
    this.cursorIndex,
  });

  final List<Card> cards;
  final Set<int> selectedIndexes;
  final ValueChanged<int> onCardTap;
  final bool isActive;
  final bool isFinished;
  final int? finishPosition;
  final Widget? header;

  /// Card the keyboard cursor is on, if the player uses the keyboard.
  final int? cursorIndex;

  /// Share of a card's width left visible when cards overlap.
  static const double visibleFraction = 0.34;

  /// Hand size the card size is computed for.
  static const int referenceHandSize = 14;

  @override
  Widget build(BuildContext context) {
    if (cards.isEmpty) {
      return _buildEmpty(context);
    }

    return LayoutBuilder(
      builder: (context, constraints) {
        // The width of a full hand caps the card size; the height is what
        // the header leaves (measured below, not estimated).
        const framePad = 16.0; // horizontal padding (8 + 8)
        final widthScale =
            (constraints.maxWidth - framePad) /
            (CardWidget.normalWidth *
                (1 + (referenceHandSize - 1) * visibleFraction));
        final maxScale = math.min(1, widthScale).toDouble();

        return Align(
          alignment: Alignment.topCenter,
          heightFactor: 1,
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
            decoration: buildPlayerStateFrameDecoration(
              isActive: isActive,
              isFinished: isFinished,
              borderRadius: 16,
            ),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                if (header != null) ...[header!, const SizedBox(height: 4)],
                if (finishPosition != null)
                  buildPlayerOutLabel(context, finishPosition!),
                Flexible(child: _cardRow(maxScale)),
              ],
            ),
          ),
        );
      },
    );
  }

  /// Room above the cards for a selected card's lift, at scale 1.
  static const double _selectionLift = 8;

  /// The cards at the largest scale up to [maxScale] that fits the height
  /// left for them.
  Widget _cardRow(double maxScale) => LayoutBuilder(
    builder: (context, constraints) {
      var scale = maxScale;
      if (constraints.maxHeight.isFinite) {
        scale = math.min(
          scale,
          constraints.maxHeight / (CardWidget.normalHeight + _selectionLift),
        );
      }
      scale = math.max(0, scale);
      final cardW = CardWidget.normalWidth * scale;
      final cardH = CardWidget.normalHeight * scale;
      final spacing = 8.0 * scale;
      final n = cards.length;
      final naturalW = cardW + math.max(0, n - 1) * (cardW + spacing);

      return SizedBox(
        width: math.min(naturalW, constraints.maxWidth),
        height: cardH + _selectionLift * scale,
        child: Padding(
          padding: EdgeInsets.only(top: _selectionLift * scale),
          child: OverlappingCardRow(
            itemCount: n,
            cardWidth: cardW,
            cardHeight: cardH,
            spacing: spacing,
            height: cardH,
            itemBuilder: (context, index) => CardWidget(
              card: cards[index],
              isSelected: selectedIndexes.contains(index),
              hasCursor: cursorIndex == index,
              onTap: () => onCardTap(index),
              scale: scale,
            ),
          ),
        ),
      );
    },
  );

  /// Hand played out: a slim full-width bar with the header and position.
  Widget _buildEmpty(BuildContext context) {
    if (header == null && finishPosition == null) {
      return const SizedBox.shrink();
    }
    return Container(
      width: double.infinity,
      constraints: const BoxConstraints(minHeight: 48),
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
      decoration: buildPlayerStateFrameDecoration(
        isActive: isActive,
        isFinished: isFinished,
        borderRadius: 16,
      ),
      child: FittedBox(
        fit: BoxFit.scaleDown,
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            ?header,
            if (finishPosition != null) ...[
              const SizedBox(width: 12),
              Container(
                padding: const EdgeInsets.symmetric(
                  horizontal: 10,
                  vertical: 3,
                ),
                decoration: BoxDecoration(
                  color: Colors.greenAccent.withValues(alpha: 0.16),
                  borderRadius: BorderRadius.circular(999),
                  border: Border.all(color: Colors.greenAccent),
                ),
                child: Text(
                  finishPlaceLabel(finishPosition!),
                  style: Theme.of(context).textTheme.labelLarge
                      ?.copyWith(color: Colors.greenAccent),
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }
}
