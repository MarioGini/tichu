import 'dart:math' as math;

import 'package:material_ui/material_ui.dart' hide Card;

import 'package:tichu/game/game_types.dart';
import 'package:tichu/game/turn/tichu_data.dart';
import 'package:tichu/screens/game/widgets/match_end_banner.dart';
import 'package:tichu/screens/game/widgets/schupf_layout.dart';
import 'package:tichu/screens/game/widgets/schupf_panel.dart';
import 'package:tichu/widgets/hand_display.dart';
import 'package:tichu/widgets/opponent_display.dart';

/// Builds the human player's hand area: header + hand display (or schupf panel
/// / receipt panel), optionally overlaid with match-end banner.
class PlayerHandArea extends StatelessWidget {
  const PlayerHandArea({
    super.key,
    required this.hand,
    required this.selectedIndexes,
    required this.onCardTap,
    this.cursorIndex,
    required this.isActive,
    required this.isFinished,
    required this.finishPosition,
    required this.showPoints,
    required this.humanScore,
    this.humanName,
    required this.humanTichu,
    required this.humanGrandTichu,
    required this.isSchupfActive,
    required this.hasSchupfReceipts,
    required this.schupfToLeft,
    required this.schupfToPartner,
    required this.schupfToRight,
    required this.schupfSentCards,
    required this.schupfReceipts,
    required this.schupfAckPending,
    required this.schupfCursorIndex,

    required this.onSetSchupfSlot,
    required this.onClearSchupfSlot,
    required this.onSubmitSchupf,
    required this.onAcknowledgeSchupf,
    required this.showMatchEndBanner,
    required this.winningTeam,
    required this.onMatchContinue,
  });

  // Hand display
  final List<Card> hand;
  final Set<int> selectedIndexes;
  final ValueChanged<int> onCardTap;

  /// Card the keyboard cursor is on in the play phase.
  final int? cursorIndex;
  final bool isActive;
  final bool isFinished;
  final int? finishPosition;
  final bool showPoints;
  final int humanScore;

  /// The local player's name, for the initial on their played-out tile.
  final String? humanName;
  final bool humanTichu;
  final bool humanGrandTichu;

  // Schupf panel
  final bool isSchupfActive;
  final bool hasSchupfReceipts;
  final Card? schupfToLeft;
  final Card? schupfToPartner;
  final Card? schupfToRight;
  final List<Card> schupfSentCards;
  final List<SchupfReceipt> schupfReceipts;
  final bool schupfAckPending;
  final int? schupfCursorIndex;

  final void Function(SchupfSlot slot, Card card) onSetSchupfSlot;
  final void Function(SchupfSlot slot) onClearSchupfSlot;
  final VoidCallback? onSubmitSchupf;
  final VoidCallback onAcknowledgeSchupf;

  // Match end
  final bool showMatchEndBanner;
  final int? winningTeam;
  final VoidCallback? onMatchContinue;

  /// Side of the square tile shown once the hand is played out, matching
  /// the opponents' seat tiles.
  static const double outTileSize = 112;

  Widget? _buildHeader(BuildContext context) => FittedBox(
    fit: BoxFit.scaleDown,
    child: Row(
      mainAxisSize: MainAxisSize.min,
      mainAxisAlignment: MainAxisAlignment.center,
      children: [
        const Icon(Icons.person, color: Colors.white70, size: 18),
        const SizedBox(width: 4),
        Text(
          'You',
          style: Theme.of(context).textTheme.labelMedium
              ?.copyWith(color: Colors.white),
        ),
        if (hand.isNotEmpty) ...[
          const SizedBox(width: 6),
          CardCountBadge(
            key: const ValueKey('own-card-count'),
            count: hand.length,
          ),
        ],
        if (showPoints) ...[
          const SizedBox(width: 8),
          Text(
            '$humanScore pts',
            style: Theme.of(context).textTheme.labelSmall
                ?.copyWith(color: Colors.white70),
          ),
        ],
        if (humanTichu) ...[
          const SizedBox(width: 8),
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
            decoration: BoxDecoration(
              color: humanGrandTichu ? Colors.deepOrange : Colors.orange,
              borderRadius: BorderRadius.circular(8),
              boxShadow: [
                BoxShadow(
                  color: (humanGrandTichu ? Colors.deepOrange : Colors.orange)
                      .withValues(alpha: 0.4),
                  blurRadius: 8,
                  spreadRadius: 1,
                ),
              ],
            ),
            child: Text(
              humanGrandTichu ? 'GRAND' : 'TICHU',
              style: Theme.of(context).textTheme.labelSmall?.copyWith(
                color: Colors.white,
                fontWeight: FontWeight.w700,
                letterSpacing: 1.2,
              ),
            ),
          ),
        ],
      ],
    ),
  );

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, constraints) {
      final maxHeight = constraints.maxHeight.isFinite
          ? constraints.maxHeight
          : null;
      final showHeader = maxHeight == null || maxHeight >= 100;
      final headerWidget = showHeader ? _buildHeader(context) : null;

      // Played out: a square seat tile like the opponents' instead of a
      // wide, flat bar across the bottom of the screen.
      final playedOut = hand.isEmpty && (isFinished || finishPosition != null);
      final tileSize = math.min(maxHeight ?? outTileSize, outTileSize);
      final handDisplay = playedOut
          ? Align(
              heightFactor: 1,
              child: SizedBox.square(
                dimension: tileSize,
                child: OpponentDisplay(
                  name: 'You',
                  cardCount: 0,
                  isActive: isActive,
                  isFinished: isFinished,
                  tichuDeclared: humanTichu,
                  grandTichuDeclared: humanGrandTichu,
                  finishPosition: finishPosition,
                  isBot: false,
                  avatarName: humanName,
                  isOurTeam: true,
                  teamScore: humanScore,
                  showPoints: showPoints,
                ),
              ),
            )
          : HandDisplay(
              cards: hand,
              selectedIndexes: selectedIndexes,
              onCardTap: onCardTap,
              isActive: isActive,
              isFinished: isFinished,
              finishPosition: finishPosition,
              header: headerWidget,
              cursorIndex: cursorIndex,
            );

      final hasPendingSchupfReceiptTransition =
          !isSchupfActive &&
          !schupfAckPending &&
          schupfSentCards.isNotEmpty &&
          schupfReceipts.isEmpty;
      final showSchupfReceiptPanel =
          hasSchupfReceipts || hasPendingSchupfReceiptTransition;

      final baseContent = isSchupfActive
          ? SchupfPanel(
              hand: hand,
              header: headerWidget,
              mode: SchupfSelectionMode(
                schupfToLeft: schupfToLeft,
                schupfToPartner: schupfToPartner,
                schupfToRight: schupfToRight,
                onSetSlot: onSetSchupfSlot,
                onClearSlot: onClearSchupfSlot,
                onSubmit: onSubmitSchupf,
                schupfCursorIndex: schupfCursorIndex,
              ),
            )
          : showSchupfReceiptPanel
          ? SchupfPanel(
              hand: hand,
              header: headerWidget,
              mode: SchupfReceiptMode(
                schupfSentCards: schupfSentCards,
                receipts: schupfReceipts,
                onAcknowledge: onAcknowledgeSchupf,
                schupfAckPending: schupfAckPending,
              ),
            )
          : handDisplay;

      // Once the match is over the hand no longer matters: show the result.
      final handContent = showMatchEndBanner && winningTeam != null
          ? MatchEndBanner(
              winningTeam: winningTeam!,
              onContinue: onMatchContinue,
            )
          : baseContent;

      return ConstrainedBox(
        constraints: BoxConstraints(maxHeight: maxHeight ?? double.infinity),
        child: handContent,
      );
    },
  );
}
