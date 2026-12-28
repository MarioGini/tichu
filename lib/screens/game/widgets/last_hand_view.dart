import 'dart:math' as math;

import 'package:material_ui/material_ui.dart' hide Card;
import 'package:tichu/game/last_hand.dart';
import 'package:tichu/game/scoring/score_data.dart';
import 'package:tichu/game/turn/hand.dart';
import 'package:tichu/game/turn/tichu_data.dart';
import 'package:tichu/theme/team_colors.dart';
import 'package:tichu/widgets/card_widget.dart';
import 'package:tichu/widgets/overlapping_card_row.dart';

/// The cards another player was left with, shown below their seat, and the
/// points they give the opposing team. The cards wrap into as many rows as
/// make them largest in the space given.
class LastHandView extends StatelessWidget {
  const LastHandView({
    super.key,
    required this.lastHand,
    required this.localTeam,
  });

  static const double _maxScale = 0.6;
  static const int _maxRows = 4;

  /// Share of a card left visible under the next one: its rank corner.
  static const double _visibleWidth = 0.36;
  static const double _visibleHeight = 0.42;

  final LastHand lastHand;

  /// The local player's team (0 = even seats, 1 = odd seats).
  final int localTeam;

  @override
  Widget build(BuildContext context) => Column(
    mainAxisSize: MainAxisSize.min,
    children: [
      FittedBox(
        fit: BoxFit.scaleDown,
        child: LastHandPoints(lastHand: lastHand, localTeam: localTeam),
      ),
      const SizedBox(height: 3),
      Flexible(child: LayoutBuilder(builder: _buildCards)),
    ],
  );

  Widget _buildCards(BuildContext context, BoxConstraints constraints) {
    final cards = lastHand.cards;
    var perRow = cards.length;
    var scale = 0.0;
    for (var rows = 1; rows <= math.min(_maxRows, cards.length); rows++) {
      final columns = (cards.length / rows).ceil();
      final fit = math.min(
        _maxScale,
        math.min(
          constraints.maxWidth /
              (CardWidget.normalWidth * (1 + (columns - 1) * _visibleWidth)),
          constraints.maxHeight /
              (CardWidget.normalHeight * (1 + (rows - 1) * _visibleHeight)),
        ),
      );
      if (fit > scale) {
        scale = fit;
        perRow = columns;
      }
    }
    final width = CardWidget.normalWidth * scale;
    final height = CardWidget.normalHeight * scale;
    final rows = [
      for (var start = 0; start < cards.length; start += perRow)
        cards.sublist(start, math.min(start + perRow, cards.length)),
    ];
    Widget row(List<Card> cards) => OverlappingCardRow(
      itemCount: cards.length,
      cardWidth: width,
      cardHeight: height,
      spacing: 3,
      // A little under the share the scale is computed for, so that
      // rounding never makes a row shrink.
      minVisible: width * _visibleWidth * 0.95,
      itemBuilder: (context, index) =>
          CardWidget(card: cards[index], isSelected: false, scale: scale),
    );
    return SizedBox(
      height: height * (1 + (rows.length - 1) * _visibleHeight),
      child: Stack(
        children: [
          for (final (index, cards) in rows.indexed)
            Positioned(
              top: index * height * _visibleHeight,
              left: 0,
              right: 0,
              child: Center(child: row(cards)),
            ),
        ],
      ),
    );
  }
}

/// The points a last hand gives, and to whom: "15 pts to us".
class LastHandPoints extends StatelessWidget {
  const LastHandPoints({
    super.key,
    required this.lastHand,
    required this.localTeam,
  });

  final LastHand lastHand;

  /// The local player's team (0 = even seats, 1 = odd seats).
  final int localTeam;

  @override
  Widget build(BuildContext context) {
    final points = pointsForCards(Hand(lastHand.cards));
    final toUs = lastHand.player.seat % 2 != localTeam;
    return Text(
      '${points < 0 ? '−' : ''}${points.abs()} pts to ${toUs ? 'us' : 'them'}',
      maxLines: 1,
      style: Theme.of(context).textTheme.labelLarge?.copyWith(
        color: toUs ? TeamColors.ours : TeamColors.theirs,
        fontWeight: FontWeight.w700,
      ),
    );
  }
}
