import 'package:tichu/agents/card_knowledge.dart';
import 'package:tichu/game/game_snapshot.dart';
import 'package:tichu/game/turn/tichu_data.dart';
import 'package:tichu/game/turn/wish_logic.dart';

abstract class WishStrategy {
  CardFace selectWish(
    GameSnapshot snapshot,
    String playerId,
    List<Card> hand,
    DeckState deck, {
    CardFace? preferredFace,
  });
}

/// Wishes the face passed to an opponent in the schupf, else the highest of
/// A, K, Q, J, 10 missing from the hand. Only a face another player may
/// still hold: a wish for a face whose four cards are all played or in the
/// own hand binds nobody and stays on the table for the rest of the round.
class DefaultWishStrategy implements WishStrategy {
  const DefaultWishStrategy();

  @override
  CardFace selectWish(
    GameSnapshot snapshot,
    String playerId,
    List<Card> hand,
    DeckState deck, {
    CardFace? preferredFace,
  }) {
    final knowledge = CardKnowledge.of(snapshot, playerId);
    bool othersMayHold(CardFace face) => knowledge.unseenCount(face) > 0;

    if (preferredFace != null &&
        isWishableFace(preferredFace) &&
        othersMayHold(preferredFace)) {
      return preferredFace;
    }

    const highCards = [
      CardFace.ace,
      CardFace.king,
      CardFace.queen,
      CardFace.jack,
      CardFace.ten,
    ];

    for (final face in highCards) {
      if (!hand.any((c) => c.face == face) && othersMayHold(face)) {
        return face;
      }
    }

    return CardFace.none;
  }
}
