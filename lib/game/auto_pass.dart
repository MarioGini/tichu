import 'dart:math';

import 'package:tichu/game/turn/tichu_data.dart';

/// When the game passes for the human player on their own.
enum AutoPassMode {
  /// Never: the player always passes by hand.
  off('Off', 'No autopassing'),

  /// Only when the player holds too few cards to beat the trick: fewer than
  /// the trick has, and fewer than four, so no bomb either. The card count
  /// is public, so the pass gives nothing away. Passes after
  /// [autoPassDelay], like a pass by hand.
  limited('Limited', 'When holding too few cards'),

  /// Whenever the player's own cards cannot beat the trick. Attentive
  /// opponents learn from it that the hand holds nothing that beats the
  /// trick, not even a bomb. Passes at once.
  on('On', "Whenever you can't play");

  const AutoPassMode(this.label, this.description);

  final String label;
  final String description;
}

/// Whether a hand of [handSize] cards is too small to beat [trick] at all:
/// fewer cards than the trick and fewer than a bomb needs. Depends only on
/// public information, so passing on it reveals nothing.
bool holdsTooFewCards(TichuTurn trick, int handSize) => switch (trick.type) {
  // A lead: there is nothing to beat.
  TurnType.none || TurnType.empty || TurnType.dog => false,
  TurnType.single ||
  TurnType.pair ||
  TurnType.pairStraight ||
  TurnType.triplet ||
  TurnType.fullHouse ||
  TurnType.straight ||
  TurnType.bomb => handSize < 4 && handSize < trick.cards.length,
};

/// How long [AutoPassMode.limited] waits before passing: 0.8 to 1.4 s, more
/// often near the middle, so its timing does not stand out from a pass by
/// hand.
Duration autoPassDelay(Random random) => Duration(
  milliseconds: (random.nextDouble() * 300 + random.nextDouble() * 300 + 800)
      .floor(),
);

/// How long the "Auto-passed" badge stays over the hand after an auto-pass.
const Duration autoPassBadgeDuration = Duration(milliseconds: 1500);
