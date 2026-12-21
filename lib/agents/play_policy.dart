import 'package:tichu/game/game_snapshot.dart';
import 'package:tichu/game/turn/tichu_data.dart';

/// How a bot plays its turns: the play net (`NnPlaySelectionStrategy`) or
/// the transformer play net (`TransformerPlayStrategy`).
///
/// It chooses from the legal turns the agent gives it (`botTurnOptions`):
/// the hard rules (go out when possible, the wish, never finish ahead of
/// a partner who called Tichu) are applied before it is asked.
abstract interface class PlayPolicy {
  /// The chosen play among [legalTurns], or `null` to pass (only when
  /// [canPass]).
  TichuTurn? selectTurnOrPass(
    GameSnapshot snapshot,
    List<TichuTurn> legalTurns,
    DeckState deck,
    List<Card> hand, {
    required bool canPass,
  });

  /// The value of each of [plays] (same order) in round points (us minus
  /// them) and, with [canPass], of the pass (last): the prior and the
  /// candidate order of a decision-time search (`EndgameSearcher`).
  List<double> pointValues(
    GameSnapshot snapshot,
    List<TichuTurn> plays, {
    required bool canPass,
  });
}
