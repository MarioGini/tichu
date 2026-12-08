import 'dart:math' as math;

import 'package:material_ui/material_ui.dart' hide Card;

import 'package:tichu/game/turn/tichu_data.dart';
import 'package:tichu/widgets/card_widget.dart';
import 'package:tichu/widgets/overlapping_card_row.dart';
import 'package:tichu/widgets/played_card_size_scope.dart';

/// A slot that always reserves one card-width of space.
/// When [cards] is non-empty, they are rendered inside that space;
/// otherwise the slot is an empty placeholder that prevents layout shift.
class PendingPlaySlot extends StatelessWidget {
  const PendingPlaySlot({
    super.key,
    this.cards = const [],
    this.isPassed = false,
    this.label,
  });

  final List<Card> cards;
  final bool isPassed;

  /// Optional player name shown above the cards, for slots that are not
  /// right next to the player's seat (the partner lane in landscape).
  final String? label;

  @override
  Widget build(BuildContext context) {
    if (cards.isEmpty || isPassed) {
      return const SizedBox.expand();
    }

    final label = this.label;
    if (label != null) {
      return Column(
        children: [
          Text(
            label,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: Theme.of(context).textTheme.labelSmall
                ?.copyWith(color: Colors.white70, fontWeight: FontWeight.w700),
          ),
          const SizedBox(height: 2),
          Expanded(
            child: PendingPlaySlot(cards: cards, isPassed: isPassed),
          ),
        ],
      );
    }

    return LayoutBuilder(
      builder: (context, constraints) {
        final maxHeight = constraints.maxHeight.isFinite
            ? constraints.maxHeight
            : CardWidget.normalHeight;
        final maxWidth = constraints.maxWidth.isFinite
            ? constraints.maxWidth
            : CardWidget.normalWidth;

        final pendingCount = cards.length;
        // Share of a card's width left visible when the cards overlap.
        const visibleFraction = 0.3;

        final scopedScale = PlayedCardSizeScope.maybeOf(context);
        final scaleByHeight =
            (math.max(0, maxHeight - 8) / (CardWidget.normalHeight + 8)).clamp(
              0.25,
              1.0,
            );
        final widthDenominator =
            CardWidget.normalWidth *
            (1 + math.max(0, pendingCount - 1) * visibleFraction);
        final scaleByWidth = (maxWidth / widthDenominator).clamp(0.25, 1.0);
        final preferredScale = scopedScale ?? scaleByHeight;
        final scale = math.min(
          preferredScale,
          math.min(scaleByHeight, scaleByWidth),
        );
        final cardW = CardWidget.normalWidth * scale;
        final cardH = CardWidget.normalHeight * scale;
        final spacing = 6 * scale;
        final minVisible = cardW * visibleFraction;
        final rowHeight = math.min(maxHeight, cardH);

        return SizedBox.expand(
          child: ClipRect(
            child: Align(
              child: OverlappingCardRow(
                itemCount: pendingCount,
                cardWidth: cardW,
                cardHeight: cardH,
                spacing: spacing,
                minVisible: minVisible,
                height: rowHeight,
                itemBuilder: (context, index) => CardWidget(
                  card: cards[index],
                  isSelected: false,
                  scale: scale,
                ),
              ),
            ),
          ),
        );
      },
    );
  }
}
