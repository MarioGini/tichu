import 'package:tichu/agents/card_knowledge.dart';
import 'package:tichu/agents/table_relationships.dart';
import 'package:tichu/game/game_actions.dart';
import 'package:tichu/game/game_snapshot.dart';
import 'package:tichu/game/turn/tichu_data.dart';
import 'package:tichu/game/turn/wish_logic.dart';

abstract interface class WishStrategy {
  /// The face [playerId] wishes when playing the Mah Jong; [passed] is the
  /// player's own schupf this round, if known.
  CardFace selectWish(
    GameSnapshot snapshot,
    String playerId,
    List<Card> hand,
    DeckState deck, {
    SchupfAction? passed,
  });
}

/// Wishes only a face that binds someone else: one the own hand lacks and
/// of which some card is still unplayed. A wish for a face whose cards are
/// all played or held by the wisher binds nobody and stays on the table
/// for the rest of the round.
///
/// In order:
/// 1. The card passed to the next opponent in the schupf, then the one
///    passed to the other opponent, as long as that exact card is still
///    unplayed: then that opponent is known to hold it, and the wish can
///    force it out of a straight or bomb.
/// 2. The highest face the others may hold, A down to 2, unless the
///    partner is still playing and an opponent is out: then an unknown
///    unseen card is as likely the partner's as the last opponent's, and
///    forcing out the partner's high card (often an ace kept to win a
///    trick, or a Tichu) costs more than it gains. The wish stays empty.
///
/// Never the face of a card passed to the partner that is still unplayed:
/// the partner is known to hold it and the wish would bind them. No wish
/// at all once both opponents are out: it could only bind the partner.
class DefaultWishStrategy implements WishStrategy {
  const DefaultWishStrategy();

  static const List<CardFace> _byRankDescending = [
    CardFace.ace,
    CardFace.king,
    CardFace.queen,
    CardFace.jack,
    CardFace.ten,
    CardFace.nine,
    CardFace.eight,
    CardFace.seven,
    CardFace.six,
    CardFace.five,
    CardFace.four,
    CardFace.three,
    CardFace.two,
  ];

  @override
  CardFace selectWish(
    GameSnapshot snapshot,
    String playerId,
    List<Card> hand,
    DeckState deck, {
    SchupfAction? passed,
  }) {
    final table = TableRelationships(snapshot, playerId);
    bool inRound(String id) => (snapshot.hands[id] ?? const []).isNotEmpty;
    final opponentsIn = table.opponents.where((p) => inRound(p.id)).length;
    if (opponentsIn == 0) return CardFace.none;
    final partnerId = table.partnerId;
    final partnerIn = partnerId != null && inRound(partnerId);

    final knowledge = CardKnowledge.of(snapshot, playerId);
    final toPartner = passed?.toPartner;
    final partnerFace = toPartner != null && knowledge.isUnseen(toPartner)
        ? toPartner.face
        : null;

    bool bindsOthers(CardFace face) =>
        isWishableFace(face) &&
        face != partnerFace &&
        !hand.any((c) => c.face == face) &&
        knowledge.unseenCount(face) > 0;

    if (passed != null) {
      for (final card in [passed.toLeft, passed.toRight]) {
        if (knowledge.isUnseen(card) && bindsOthers(card.face)) {
          return card.face;
        }
      }
    }

    if (partnerIn && opponentsIn < 2) return CardFace.none;
    for (final face in _byRankDescending) {
      if (bindsOthers(face)) return face;
    }
    return CardFace.none;
  }
}
