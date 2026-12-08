import 'package:tichu/game/card_identifiers.dart';
import 'package:tichu/game/game_snapshot.dart';
import 'package:tichu/game/turn/tichu_data.dart';

/// Hands for a [GameSnapshot] built from [view] in the play phase, the
/// view of [playerId]
/// holding [hand]: the opponents get the cards [playerId] has not seen
/// (neither in [hand] nor played), as many as each holds. Who holds which
/// of them is arbitrary; a bot reads only which cards are still out.
///
/// [view] must carry its played cards ([PlayerSnapshot.playedCards]).
/// Throws [StateError] when the unseen cards do not match the opponents'
/// card counts.
Map<String, List<Card>> handsFromPlayerView(
  PlayerSnapshot view,
  String playerId,
  List<Card> hand,
) {
  final opponents = [
    for (final p in view.players)
      if (p.id != playerId) p.id,
  ];
  final seen = {
    for (final card in [...hand, ...view.playedCards!]) (card.face, card.color),
  };
  final unseen = [
    for (final card in cardIdentifiers.values)
      if (!seen.contains((card.face, card.color))) card,
  ];
  final total = opponents.fold<int>(
    0,
    (sum, id) => sum + (view.opponentCardCounts[id] ?? 0),
  );
  if (unseen.length != total) {
    throw StateError('${unseen.length} unseen cards for $total opponent cards');
  }
  var next = 0;
  return {
    playerId: List<Card>.from(hand),
    for (final id in opponents)
      id: unseen.sublist(next, next += view.opponentCardCounts[id] ?? 0),
  };
}
