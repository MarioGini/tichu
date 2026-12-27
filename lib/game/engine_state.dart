import 'package:tichu/game/game_actions.dart';
import 'package:tichu/game/game_types.dart';
import 'package:tichu/game/refill.dart';
import 'package:tichu/game/round_log.dart';
import 'package:tichu/game/scoring/score_tracker.dart';
import 'package:tichu/game/turn/tichu_data.dart';

class GameEngineState {
  final String gameId;
  final List<GamePlayer> players;
  final Map<String, List<Card>> hands;
  final Map<String, List<Card>> reservedHands;
  final LocalScoreTracker scoreTracker;

  DeckState deck;
  int currentPlayerIndex;
  int consecutivePasses = 0;
  String? lastPlayedBy;
  TichuTurn? lastPlayedTurn;
  String? lastDragonGiveBy;
  String? lastDragonGiveTo;
  String? pendingDragonGiveBy;
  final List<String> pendingDragonGiveTargets = [];
  final List<Card> pendingDragonTrickCards = [];
  final List<Card> currentTrickCards = [];
  final Set<String> finishedPlayers = {};
  final Set<String> playersWhoPlayedCardsThisRound = {};

  /// Every play and pass of the current round, in order (public record).
  final List<RoundLogEntry> roundLog = [];

  GamePhase phase;
  final Map<String, bool> grandTichuDecisions = {};
  final Map<String, SchupfAction> schupfSelections = {};

  /// This round's exchange after it completed (`schupfSelections` is
  /// cleared when the cards are swapped). Cleared at round start.
  final Map<String, SchupfAction> completedSchupfSelections = {};
  final Map<String, List<SchupfReceipt>> schupfReceipts = {};
  final Map<String, List<Card>> schupfPendingAdditions = {};

  GameEngineState({
    required this.gameId,
    required this.players,
    required this.hands,
    required this.deck,
    required this.currentPlayerIndex,
    required this.scoreTracker,
    required this.reservedHands,
    required this.phase,
  });

  /// Independent deep copy of the whole state (cards are immutable values
  /// and shared; every collection is copied).
  GameEngineState copy() => GameEngineState(
    gameId: gameId,
    players: List.of(players),
    hands: {},
    deck: deck,
    currentPlayerIndex: currentPlayerIndex,
    scoreTracker: LocalScoreTracker(),
    reservedHands: {},
    phase: phase,
  )..copyFrom(this);

  /// Makes this state a [copy] of [other], a state of the same game, in the
  /// collections it already has: a simulation reuses its forks instead of
  /// allocating new ones for every playout.
  void copyFrom(GameEngineState other) {
    refillLists(hands, other.hands);
    refillLists(reservedHands, other.reservedHands);
    scoreTracker.copyFrom(other.scoreTracker);
    deck = DeckState(other.deck.turn, other.deck.wish)
      ..currentWinner = other.deck.currentWinner
      ..cardStack = other.deck.cardStack;
    currentPlayerIndex = other.currentPlayerIndex;
    consecutivePasses = other.consecutivePasses;
    lastPlayedBy = other.lastPlayedBy;
    lastPlayedTurn = other.lastPlayedTurn;
    lastDragonGiveBy = other.lastDragonGiveBy;
    lastDragonGiveTo = other.lastDragonGiveTo;
    pendingDragonGiveBy = other.pendingDragonGiveBy;
    phase = other.phase;
    refill(pendingDragonGiveTargets, other.pendingDragonGiveTargets);
    refill(pendingDragonTrickCards, other.pendingDragonTrickCards);
    refill(currentTrickCards, other.currentTrickCards);
    refill(roundLog, other.roundLog);
    refillSet(finishedPlayers, other.finishedPlayers);
    refillSet(
      playersWhoPlayedCardsThisRound,
      other.playersWhoPlayedCardsThisRound,
    );
    refillMap(grandTichuDecisions, other.grandTichuDecisions);
    refillMap(schupfSelections, other.schupfSelections);
    refillMap(completedSchupfSelections, other.completedSchupfSelections);
    refillLists(schupfReceipts, other.schupfReceipts);
    refillLists(schupfPendingAdditions, other.schupfPendingAdditions);
  }
}
