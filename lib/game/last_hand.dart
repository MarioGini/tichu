import 'package:tichu/game/game_snapshot.dart';
import 'package:tichu/game/game_types.dart';
import 'package:tichu/game/player_view_hands.dart';
import 'package:tichu/game/scoring/score_tracker.dart';
import 'package:tichu/game/turn/tichu_data.dart';

/// The player left with cards at a round's end, and those cards.
typedef LastHand = ({GamePlayer player, List<Card> cards});

/// The last hand of the finished round in [view], the view of [playerId].
///
/// Null when its points go to nobody (a double win), or when the sender
/// does not track the played cards (an older server).
LastHand? lastHandOf(PlayerSnapshot view, String playerId) {
  final round = view.scoreState.rounds.lastOrNull;
  if (!view.scoreState.roundComplete ||
      round == null ||
      round.roundEndType == RoundEndType.match ||
      view.playedCards == null) {
    return null;
  }
  final lastId = round.finishOrder.last;
  // Only the last player still holds cards, so the unseen ones are theirs.
  final cards = handsFromPlayerView(view, playerId, view.hand)[lastId]!;
  return (
    player: view.players.firstWhere((player) => player.id == lastId),
    cards: cards..sort(compareCardsForDisplay),
  );
}
