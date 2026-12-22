import 'package:meta/meta.dart';
import 'package:tichu/game/game_actions.dart';
import 'package:tichu/game/game_types.dart';
import 'package:tichu/game/round_log.dart';
import 'package:tichu/game/scoring/score_tracker.dart';
import 'package:tichu/game/turn/tichu_data.dart';

class GameSnapshot {
  final String gameId;

  /// Unmodifiable: snapshots share it (copy before sorting).
  final List<GamePlayer> players;
  final Map<String, List<Card>> hands;
  final DeckState deck;
  final int trickPoints;

  /// Backend-owned view of the currently active wish.
  ///
  /// This is the interface field that all backends (local/cloud) must store
  /// and emit for UI consumption.
  final CardFace activeWish;
  final String currentPlayerId;
  final int consecutivePasses;
  final String? lastPlayedBy;
  final TichuTurn? lastPlayedTurn;
  final String? lastDragonGiveBy;
  final String? lastDragonGiveTo;
  final String? pendingDragonGiveBy;
  final List<String> pendingDragonGiveTargets;
  final String? pendingOpponentPlayerId;
  final List<Card> pendingOpponentCards;
  final bool pendingOpponentPass;
  final ScoreState scoreState;
  final bool opponentAwaitingConfirmation;
  final GamePhase phase;
  final Map<String, bool> canCallTichuByPlayer;
  final Map<String, bool> grandTichuDecisions;
  final List<String> schupfCompletedPlayers;
  final Map<String, List<SchupfReceipt>> schupfReceipts;

  /// This round's schupf choices by player (kept for the whole round), so a
  /// bot can see what it was passed — e.g. a strong card from the partner.
  /// Like [hands], this full snapshot holds everyone's data; agents must
  /// only read what their player is entitled to see.
  final Map<String, SchupfAction> schupfSelections;

  /// Every play and pass of the current round, in order (public record).
  /// Backends that do not track it leave it empty. Unmodifiable: snapshots
  /// share it.
  final List<RoundLogEntry> roundLog;

  const GameSnapshot({
    required this.gameId,
    required this.players,
    required this.hands,
    required this.deck,
    required this.trickPoints,
    required this.activeWish,
    required this.currentPlayerId,
    required this.consecutivePasses,
    required this.lastPlayedBy,
    required this.lastPlayedTurn,
    required this.lastDragonGiveBy,
    required this.lastDragonGiveTo,
    required this.pendingDragonGiveBy,
    required this.pendingDragonGiveTargets,
    required this.pendingOpponentPlayerId,
    required this.pendingOpponentCards,
    required this.pendingOpponentPass,
    required this.scoreState,
    required this.opponentAwaitingConfirmation,
    required this.phase,
    this.canCallTichuByPlayer = const {},
    required this.grandTichuDecisions,
    required this.schupfCompletedPlayers,
    required this.schupfReceipts,
    this.schupfSelections = const {},
    this.roundLog = const [],
  });
}

/// Client-facing snapshot that only exposes the requesting player's hand.
@immutable
class PlayerSnapshot {
  final String gameId;
  final List<GamePlayer> players;
  final List<Card> hand;
  final Map<String, int> opponentCardCounts;
  final DeckState deck;
  final int trickPoints;
  final CardFace activeWish;
  final String currentPlayerId;
  final int consecutivePasses;
  final String? lastPlayedBy;
  final TichuTurn? lastPlayedTurn;
  final String? lastDragonGiveBy;
  final String? lastDragonGiveTo;
  final String? pendingDragonGiveBy;
  final List<String> pendingDragonGiveTargets;
  final String? pendingOpponentPlayerId;
  final List<Card> pendingOpponentCards;
  final bool pendingOpponentPass;
  final ScoreState scoreState;
  final bool opponentAwaitingConfirmation;
  final GamePhase phase;
  final bool canCallTichu;
  final bool hasBombInHand;
  final bool canBomb;
  final Map<String, bool> grandTichuDecisions;
  final List<String> schupfCompletedPlayers;
  final List<SchupfReceipt> schupfReceipts;

  /// Cards played so far this round, which every player has seen: empty
  /// before the play phase, null when the sender does not track them (an
  /// older server).
  final List<Card>? playedCards;

  /// The single under the Phoenix while a lone Phoenix is on top of the
  /// trick; null when the Phoenix was led, when anything else is on top, or
  /// when the sender does not track it (an older server).
  final Card? cardUnderPhoenix;

  const PlayerSnapshot({
    required this.gameId,
    required this.players,
    required this.hand,
    required this.opponentCardCounts,
    required this.deck,
    required this.trickPoints,
    required this.activeWish,
    required this.currentPlayerId,
    required this.consecutivePasses,
    required this.lastPlayedBy,
    required this.lastPlayedTurn,
    required this.lastDragonGiveBy,
    required this.lastDragonGiveTo,
    required this.pendingDragonGiveBy,
    required this.pendingDragonGiveTargets,
    required this.pendingOpponentPlayerId,
    required this.pendingOpponentCards,
    required this.pendingOpponentPass,
    required this.scoreState,
    required this.opponentAwaitingConfirmation,
    required this.phase,
    this.canCallTichu = false,
    this.hasBombInHand = false,
    this.canBomb = false,
    required this.grandTichuDecisions,
    required this.schupfCompletedPlayers,
    required this.schupfReceipts,
    this.playedCards,
    this.cardUnderPhoenix,
  });

  /// This table with [playerId] about to play [cards]: shown at their seat,
  /// as a bot's move is before it is confirmed.
  PlayerSnapshot withPendingPlay(String playerId, List<Card> cards) =>
      PlayerSnapshot(
        gameId: gameId,
        players: players,
        hand: hand,
        opponentCardCounts: opponentCardCounts,
        deck: deck,
        trickPoints: trickPoints,
        activeWish: activeWish,
        currentPlayerId: playerId,
        consecutivePasses: consecutivePasses,
        lastPlayedBy: lastPlayedBy,
        lastPlayedTurn: lastPlayedTurn,
        lastDragonGiveBy: lastDragonGiveBy,
        lastDragonGiveTo: lastDragonGiveTo,
        pendingDragonGiveBy: pendingDragonGiveBy,
        pendingDragonGiveTargets: pendingDragonGiveTargets,
        pendingOpponentPlayerId: playerId,
        pendingOpponentCards: cards,
        pendingOpponentPass: false,
        scoreState: scoreState,
        opponentAwaitingConfirmation: false,
        phase: phase,
        canCallTichu: canCallTichu,
        hasBombInHand: hasBombInHand,
        canBomb: canBomb,
        grandTichuDecisions: grandTichuDecisions,
        schupfCompletedPlayers: schupfCompletedPlayers,
        schupfReceipts: schupfReceipts,
        playedCards: playedCards,
        cardUnderPhoenix: cardUnderPhoenix,
      );

  /// The play another person made between [previous] and this snapshot, or
  /// null when there is none (or more than one: views were lost).
  ({String playerId, List<Card> cards})? personsPlaySince(
    PlayerSnapshot previous,
  ) {
    final turn = lastPlayedTurn;
    if (turn == null ||
        phase != GamePhase.play ||
        previous.phase != GamePhase.play ||
        previous.scoreState.roundNumber != scoreState.roundNumber) {
      return null;
    }
    final played = {
      for (final MapEntry(key: id, value: count) in opponentCardCounts.entries)
        if ((previous.opponentCardCounts[id] ?? count) - count case final n
            when n > 0)
          id: n,
    };
    if (played.length != 1 || played.values.single != turn.cards.length) {
      return null;
    }
    final playerId = played.keys.single;
    final isPerson = players.any(
      (player) => player.id == playerId && player.type == PlayerType.human,
    );
    return isPerson ? (playerId: playerId, cards: turn.cards) : null;
  }
}
