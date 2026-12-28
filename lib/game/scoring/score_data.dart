import 'package:tichu/game/turn/hand.dart';
import 'package:tichu/game/turn/tichu_data.dart';

/// The points of [cards], for whoever wins them.
int pointsForCards(Hand cards) =>
    5 * cards.count(CardFace.five) +
    10 * (cards.count(CardFace.ten) + cards.count(CardFace.king)) +
    (cards.hasDragon ? 25 : 0) -
    (cards.hasPhoenix ? 25 : 0);
