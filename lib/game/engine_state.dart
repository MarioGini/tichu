import 'package:tichu/game/game_actions.dart';
import 'package:tichu/game/game_exceptions.dart';
import 'package:tichu/game/game_types.dart';
import 'package:tichu/game/round_log.dart';
import 'package:tichu/game/scoring/score_state.dart';
import 'package:tichu/game/turn/tichu_data.dart';

/// A game as the engine plays it. Players are seats 0 to 3 here and in all
/// lists by seat; [players] gives their ids, which only [GameAction]s and
/// the views sent to people use.
class GameEngineState {
  GameEngineState({
    required this.gameId,
    required this.players,
    required this.hands,
    List<List<Card>>? reserved,
    ScoreState? score,
    this.currentSeat = 0,
    this.phase = GamePhase.play,
  }) : reserved = reserved ?? noCards(),
       score = score ?? const ScoreState();

  static List<List<Card>> noCards() => [for (var s = 0; s < 4; s++) <Card>[]];

  final String gameId;

  /// By seat.
  final List<GamePlayer> players;
  final List<List<Card>> hands;

  /// The last six cards of each seat until the Grand Tichu decisions.
  final List<List<Card>> reserved;

  ScoreState score;
  GamePhase phase;
  int currentSeat;

  /// The trick: its top play, who made it, all its cards and the passes
  /// since. The top play and its player stay after the trick is won.
  DeckState deck = DeckState.empty();
  int? lastPlayedBy;
  TichuTurn? lastPlayedTurn;
  final List<Card> trickCards = [];
  int consecutivePasses = 0;

  /// The winner of a trick with the Dragon who has yet to give it away, and
  /// the last such gift.
  int? pendingDragonGiveBy;
  int? lastDragonGiveBy;
  int? lastDragonGiveTo;

  /// Whether each seat played a card this round (no Tichu call after that).
  final List<bool> hasPlayed = List.filled(4, false);

  /// Null until the seat decided.
  final List<bool?> grandTichuDecisions = List.filled(4, null);

  /// The cards each seat passes; kept for the round, as bots read what they
  /// were passed.
  final List<SchupfAction?> schupf = List.filled(4, null);

  /// The seats that have not acknowledged the cards passed to them.
  final List<bool> schupfUnread = List.filled(4, false);

  /// Every play and pass of the current round, in order (public record).
  final List<RoundLogEntry> roundLog = [];

  /// The seat of the player with [id]; actions come with ids.
  int seatOf(String id) {
    for (var seat = 0; seat < players.length; seat++) {
      if (players[seat].id == id) return seat;
    }
    throw const IllegalActionException('Not a player of this game.');
  }

  /// The seat to play after [seat]: players without cards are out.
  int seatAfter(int seat) {
    for (var next = (seat + 1) % 4; next != seat; next = (next + 1) % 4) {
      if (hands[next].isNotEmpty) return next;
    }
    return seat;
  }

  /// Tichu is callable until the player has played their first card.
  bool canCallTichu(int seat) =>
      !hasPlayed[seat] && score.tichuCalls[seat] == TichuCall.none;

  /// Whether a person has yet to acknowledge the cards passed to them.
  bool get awaitsPerson {
    for (var seat = 0; seat < 4; seat++) {
      if (schupfUnread[seat] && players[seat].type == PlayerType.human) {
        return true;
      }
    }
    return false;
  }

  /// Independent copy of the whole state (cards, turns, actions and the
  /// score are immutable and shared).
  GameEngineState copy() => GameEngineState(
    gameId: gameId,
    players: List.of(players),
    hands: noCards(),
  )..copyFrom(this);

  /// Makes this state a [copy] of [other], a state of the same game, in the
  /// lists it already has: a simulation reuses its forks instead of
  /// allocating new ones for every playout.
  void copyFrom(GameEngineState other) {
    for (var seat = 0; seat < 4; seat++) {
      refill(hands[seat], other.hands[seat]);
      refill(reserved[seat], other.reserved[seat]);
      hasPlayed[seat] = other.hasPlayed[seat];
      grandTichuDecisions[seat] = other.grandTichuDecisions[seat];
      schupf[seat] = other.schupf[seat];
      schupfUnread[seat] = other.schupfUnread[seat];
    }
    refill(trickCards, other.trickCards);
    refill(roundLog, other.roundLog);
    score = other.score;
    phase = other.phase;
    currentSeat = other.currentSeat;
    deck = other.deck;
    lastPlayedBy = other.lastPlayedBy;
    lastPlayedTurn = other.lastPlayedTurn;
    consecutivePasses = other.consecutivePasses;
    pendingDragonGiveBy = other.pendingDragonGiveBy;
    lastDragonGiveBy = other.lastDragonGiveBy;
    lastDragonGiveTo = other.lastDragonGiveTo;
  }
}

/// Makes [to] a copy of [from] in the memory it already has: `clear` and
/// `addAll` would give it back and allocate it again.
void refill<T>(List<T> to, List<T> from) {
  final n = from.length;
  if (to.length > n) to.length = n;
  final kept = to.length;
  for (var i = 0; i < kept; i++) {
    to[i] = from[i];
  }
  for (var i = kept; i < n; i++) {
    to.add(from[i]);
  }
}
