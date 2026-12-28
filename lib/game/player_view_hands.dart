import 'package:tichu/game/game_snapshot.dart';
import 'package:tichu/game/turn/full_deck.dart';
import 'package:tichu/game/turn/hand.dart';
import 'package:tichu/game/turn/tichu_data.dart';

/// Hands by seat for a [GameSnapshot] built from [view] in the play phase,
/// the view of the player at [seat] holding [hand]: the others get the cards
/// that player has not seen (neither in [hand] nor played), as many as each
/// holds. Who holds which of them is arbitrary; a bot reads only which cards
/// are still out.
///
/// [view] must carry its played cards ([PlayerSnapshot.playedCards]).
/// Throws [StateError] when the unseen cards do not match the opponents'
/// card counts.
List<Hand> handsFromPlayerView(PlayerSnapshot view, int seat, List<Card> hand) {
  final seen = Hand(hand) | Hand(view.playedCards!);
  final unseen = [
    for (final card in fullDeck)
      if (!seen.contains(card)) card,
  ];
  final counts = view.opponentCardCounts;
  final total = counts.values.fold(0, (sum, count) => sum + count);
  if (unseen.length != total) {
    throw StateError('${unseen.length} unseen cards for $total opponent cards');
  }
  var next = 0;
  return [
    for (final player in view.players)
      if (player.seat == seat)
        Hand(hand)
      else
        Hand(unseen.sublist(next, next += counts[player.id]!)),
  ];
}
