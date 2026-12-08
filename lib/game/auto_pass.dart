import 'package:tichu/game/turn/tichu_data.dart';

/// When the game passes for the human player on their own.
enum AutoPassMode {
  /// Never: the player always passes by hand.
  off('Off', 'Always pass by hand.'),

  /// Only when no hand of the player's size could beat the trick, whatever
  /// its cards. The pass then depends only on what everyone can see (the
  /// trick and the player's card count), so it gives nothing away.
  impossible(
    'Only when impossible',
    'Pass when no hand with your number of cards could beat the trick. '
        'Gives nothing away.',
  ),

  /// Whenever the player's own cards have no legal play. Faster, but an
  /// instant pass tells attentive opponents that the hand holds nothing
  /// that beats the trick, not even a bomb.
  cannotPlay(
    'Whenever I cannot play',
    'Pass whenever your cards cannot beat the trick. An instant pass '
        'tells attentive opponents you have no bomb.',
  );

  const AutoPassMode(this.label, this.description);

  final String label;
  final String description;
}

/// Whether no hand of [handSize] cards, whatever its cards, could beat
/// [trick]. Uses only public information, so passing on it reveals nothing.
///
/// Played cards are not counted: a bomb of four is taken to be possible in
/// any hand of four or more cards.
bool noHandCanBeat(TichuTurn trick, int handSize) {
  switch (trick.type) {
    case TurnType.none || TurnType.empty || TurnType.dog:
      // A lead: there is nothing to beat.
      return false;
    case TurnType.bomb:
      // A longer straight flush, or a higher bomb of the same length.
      if (handSize > trick.cards.length) return false;
      if (handSize < trick.cards.length) return true;
      return trick.value >= _highestBombValue(handSize);
    case TurnType.single ||
        TurnType.pair ||
        TurnType.pairStraight ||
        TurnType.triplet ||
        TurnType.fullHouse ||
        TurnType.straight:
      // Any non-bomb falls to a bomb of four.
      if (handSize >= 4) return false;
      if (handSize < trick.cards.length) return true;
      return trick.value >= _highestValue(trick.type);
  }
}

/// The highest bomb of [length] cards: four aces, or a straight flush up
/// to the ace.
double _highestBombValue(int length) => length == 4
    ? Card.getValue(CardFace.ace)
    : 20 + Card.getValue(CardFace.ace);

/// The highest value a combination of [type] can take with fewer than four
/// cards (single, pair or triplet).
double _highestValue(TurnType type) => type == TurnType.single
    ? Card.getValue(CardFace.dragon)
    : Card.getValue(CardFace.ace);
