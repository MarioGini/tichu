import 'package:tichu/game/turn/hand.dart';
import 'package:tichu/game/turn/tichu_data.dart';

/// The turn that [cards], in any order, make; [TichuTurn.invalid] when they
/// are no combination.
///
/// A Phoenix that comes with a rank keeps it when that makes a combination.
/// Otherwise (values come from clients) it stands for the highest rank that
/// does.
TichuTurn getTurn(List<Card> cards) {
  if (cards.length == 1) return singleTurn(cards.single);
  final hand = Hand(cards);
  if (hand.length != cards.length || hand.isEmpty) return TichuTurn.invalid();
  if (!hand.hasPhoenix) return combinationOf(hand, 0) ?? TichuTurn.invalid();
  final given = phoenixValueIn(cards)!;
  if (given >= 2 && given <= 14 && given == given.floorToDouble()) {
    if (combinationOf(hand, given.toInt()) case final turn?) return turn;
  }
  for (var v = 14; v >= 2; v--) {
    if (combinationOf(hand, v) case final turn?) return turn;
  }
  return TichuTurn.invalid();
}

/// The value of the Phoenix among [cards], or null.
double? phoenixValueIn(List<Card> cards) {
  for (var i = 0; i < cards.length; i++) {
    if (cards[i].face == CardFace.phoenix) return cards[i].value;
  }
  return null;
}

/// The combination of all cards of [hand], its Phoenix standing for the rank
/// [phoenix] (0: it has none); null when they make none. For two or more
/// cards.
TichuTurn? combinationOf(Hand hand, int phoenix) {
  final wild = phoenix == 0 ? 0 : 1 << phoenix;
  final four = hand.atLeast(4);
  // The Dragon and the Dog only go alone.
  if (four & wild != 0 || hand.suit(4) >> 15 & ~2 != 0) return null;
  final one = hand.atLeast(1) | wild | hand.suit(4) & 2;
  final two = hand.atLeast(2) | hand.atLeast(1) & wild;
  final three = hand.atLeast(3) | hand.atLeast(2) & wild;
  final n = hand.length;
  final ranks = bitCount(one);

  TichuTurn turn(TurnType type) => TichuTurn(type, [
    for (var v = 14; v >= 1; v--)
      if (one & (1 << v) != 0) ..._ofRank(hand, v, phoenix),
  ]);
  if (ranks == 1) {
    return switch (n) {
      2 => turn(TurnType.pair),
      3 => turn(TurnType.triplet),
      4 when wild == 0 => turn(TurnType.bomb),
      _ => null,
    };
  }
  if (n == 5 && ranks == 2 && two == one) {
    return TichuTurn(TurnType.fullHouse, [
      for (final part in [three, two & ~three])
        ..._ofRank(hand, part.bitLength - 1, phoenix),
    ]);
  }
  final low = one & -one;
  if (one & (one + low) != 0) return null; // not in a row
  if (n == ranks && n >= 5) {
    final oneSuit = [0, 1, 2, 3].any((color) => hand.suit(color) == one);
    return turn(oneSuit ? TurnType.bomb : TurnType.straight);
  }
  return n == 2 * ranks && two == one ? turn(TurnType.pairStraight) : null;
}

/// The cards of [hand] of rank [v] (1: the Mah Jong), highest colour first,
/// the Phoenix among them when it stands for [v].
List<Card> _ofRank(Hand hand, int v, int phoenix) => [
  if (v == phoenix || v == 1) cardOf(v, 4),
  for (var color = 3; color >= 0; color--)
    if (hand.suit(color) & (1 << v) != 0) cardOf(v, color),
];

/// The turn of a [card] on its own.
TichuTurn singleTurn(Card card) => TichuTurn(
  card.face == CardFace.dog ? TurnType.dog : TurnType.single,
  [card],
);
