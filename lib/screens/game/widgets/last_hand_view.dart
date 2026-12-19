import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';
import 'package:tichu/game/last_hand.dart';
import 'package:tichu/game/scoring/score_data.dart';
import 'package:tichu/theme/team_colors.dart';
import 'package:tichu/widgets/card_widget.dart';
import 'package:tichu/widgets/overlapping_card_row.dart';

/// The cards the last player was left with, and the points they give the
/// opposing team.
class LastHandView extends StatelessWidget {
  const LastHandView({
    super.key,
    required this.lastHand,
    required this.localTeam,
  });

  static const double _maxScale = 0.6;

  /// Height of the two text lines and the gaps around the cards.
  static const double _textHeight = 52;

  final LastHand lastHand;

  /// The local player's team (0 = even seats, 1 = odd seats).
  final int localTeam;

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, constraints) => _build(
      context,
      math.min(
        _maxScale,
        math.max(0, constraints.maxHeight - _textHeight) /
            CardWidget.normalHeight,
      ),
    ),
  );

  Widget _build(BuildContext context, double scale) {
    final textTheme = Theme.of(context).textTheme;
    final cards = lastHand.cards;
    final points = pointsForCards(cards);
    final toUs = lastHand.player.seat % 2 != localTeam;
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        Text(
          'Left in hand: ${lastHand.player.name}',
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: textTheme.labelLarge?.copyWith(color: Colors.white70),
        ),
        const SizedBox(height: 6),
        OverlappingCardRow(
          itemCount: cards.length,
          cardWidth: CardWidget.normalWidth * scale,
          cardHeight: CardWidget.normalHeight * scale,
          spacing: 4,
          itemBuilder: (context, index) =>
              CardWidget(card: cards[index], isSelected: false, scale: scale),
        ),
        const SizedBox(height: 6),
        Text(
          '${points < 0 ? '−' : ''}${points.abs()} points to '
          '${toUs ? 'your team' : 'the other team'}',
          style: textTheme.titleSmall?.copyWith(
            color: toUs ? TeamColors.ours : TeamColors.theirs,
          ),
        ),
      ],
    );
  }
}
