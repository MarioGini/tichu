import 'package:tichu/game/turn/hand_masks.dart';
import 'package:tichu/game/turn/tichu_data.dart';

final HandMasks _hand = HandMasks();

/// The bombs in [cards] (distinct cards of the deck): four of a kind in
/// the order of the cards, then per colour each maximal run of at least
/// five, highest first.
List<TichuTurn> getBombs(List<Card> cards) {
  final bombs = <TichuTurn>[];
  (_hand..load(cards)).bombs(bombs, HandMasks.anything);
  return bombs;
}

/// Whether [cards] hold a bomb ([getBombs] finds one), without building it.
bool hasBombInHand(List<Card> cards) => (_hand..load(cards)).hasBomb;
