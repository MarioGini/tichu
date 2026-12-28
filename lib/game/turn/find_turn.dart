import 'package:tichu/game/turn/hand.dart';
import 'package:tichu/game/turn/tichu_data.dart';

/// The turn that [cards], in any order, make; [TichuTurn.invalid] when they
/// are no combination.
///
/// A Phoenix that comes with a rank keeps it when that makes a combination.
/// Otherwise (values come from clients) it stands for the highest rank that
/// does.
TichuTurn getTurn(List<Card> cards) {
  final hand = Hand(cards);
  // Cards twice, or that are not in the deck.
  if (hand.length != cards.length || hand.isEmpty) return TichuTurn.invalid;
  if (cards.length == 1) return singleTurn(cards.single);
  if (!hand.hasPhoenix) return combinationOf(hand, 0) ?? TichuTurn.invalid;
  final given = cards.firstWhere((c) => c.face == CardFace.phoenix).value;
  if (given >= 2 && given <= 14 && given == given.floorToDouble()) {
    if (combinationOf(hand, given.toInt()) case final turn?) return turn;
  }
  for (var v = 14; v >= 2; v--) {
    if (combinationOf(hand, v) case final turn?) return turn;
  }
  return TichuTurn.invalid;
}

/// The combination of all cards of [hand], its Phoenix standing for the rank
/// [phoenix] (0: it has none); null when they make none. For two or more
/// cards.
TichuTurn? combinationOf(Hand hand, int phoenix) {
  final wild = phoenix == 0 ? 0 : 1 << phoenix;
  final four = hand.atLeast(4);
  // The Dragon and the Dog only go alone.
  if (four & wild != 0 || hand.hasDragon || hand.hasDog) return null;
  final one = hand.atLeast(1) | wild | (hand.hasMahJong ? 2 : 0);
  final two = hand.atLeast(2) | hand.atLeast(1) & wild;
  final three = hand.atLeast(3) | hand.atLeast(2) & wild;
  final n = hand.length;
  final ranks = bitCount(one);
  final top = one.bitLength - 1;

  TichuTurn turn(TurnType type, [int? value]) =>
      TichuTurn.of(type, hand, (value ?? top).toDouble(), phoenix.toDouble());
  if (ranks == 1) {
    return switch (n) {
      2 => turn(TurnType.pair),
      3 => turn(TurnType.triplet),
      4 when wild == 0 => turn(TurnType.bomb),
      _ => null,
    };
  }
  if (n == 5 && ranks == 2 && two == one) {
    return turn(TurnType.fullHouse, three.bitLength - 1);
  }
  final low = one & -one;
  if (one & (one + low) != 0) return null; // not in a row
  if (n == ranks && n >= 5) {
    if ([0, 1, 2, 3].every((color) => hand.suit(color) != one)) {
      return turn(TurnType.straight);
    }
    final value = TichuTurn.bombValue(n, top.toDouble());
    return TichuTurn.of(TurnType.bomb, hand, value);
  }
  return n == 2 * ranks && two == one ? turn(TurnType.pairStraight) : null;
}

/// The turn of a [card] on its own.
TichuTurn singleTurn(Card card) {
  final dog = card.face == CardFace.dog;
  return TichuTurn.of(
    dog ? TurnType.dog : TurnType.single,
    Hand([card]),
    dog ? 1 : card.value,
    card.face == CardFace.phoenix ? card.value : 0,
  );
}
