import 'package:tichu/game/card_identifiers.dart';
import 'package:tichu/game/engine_state.dart';
import 'package:tichu/game/game_actions.dart';
import 'package:tichu/game/game_snapshot.dart';
import 'package:tichu/game/game_types.dart';
import 'package:tichu/game/round_log.dart';
import 'package:tichu/game/scoring/score_data.dart';
import 'package:tichu/game/scoring/score_tracker.dart';
import 'package:tichu/game/turn/tichu_data.dart';
import 'package:tichu/game/turn/utils/bomb_utils.dart';

/// Full-information snapshot of [state] (all hands).
GameSnapshot buildGameSnapshot(
  GameEngineState state, {
  String? pendingOpponentPlayerId,
  List<Card>? pendingOpponentCards,
  bool pendingOpponentPass = false,
  bool opponentAwaitingConfirmation = false,
}) {
  final currentPlayer = state.players[state.currentPlayerIndex];
  final snapshotHands = {
    for (final entry in state.hands.entries)
      entry.key: List<Card>.from(entry.value),
  };
  final snapshotDeck =
      DeckState(
          TichuTurn(
            state.deck.turn.type,
            List<Card>.from(state.deck.turn.cards),
          ),
          state.deck.wish,
        )
        ..currentWinner = _trickWinner(state)
        ..cardStack = List<Card>.from(state.deck.cardStack);

  return GameSnapshot(
    gameId: state.gameId,
    players: _frozen(state.players, _frozenPlayers),
    hands: snapshotHands,
    deck: snapshotDeck,
    trickPoints: pointsForCards(state.currentTrickCards),
    activeWish: state.deck.wish,
    currentPlayerId: currentPlayer.id,
    consecutivePasses: state.consecutivePasses,
    lastPlayedBy: state.lastPlayedBy,
    lastPlayedTurn: state.lastPlayedTurn,
    lastDragonGiveBy: state.lastDragonGiveBy,
    lastDragonGiveTo: state.lastDragonGiveTo,
    pendingDragonGiveBy: state.pendingDragonGiveBy,
    pendingDragonGiveTargets: List<String>.from(state.pendingDragonGiveTargets),
    pendingOpponentPlayerId: pendingOpponentPlayerId,
    pendingOpponentCards: List<Card>.from(
      pendingOpponentCards ?? const <Card>[],
    ),
    pendingOpponentPass: pendingOpponentPass,
    scoreState: state.scoreTracker.state,
    opponentAwaitingConfirmation: opponentAwaitingConfirmation,
    phase: state.phase,
    canCallTichuByPlayer: {
      for (final player in state.players)
        player.id: canPlayerCallTichu(state, player.id),
    },
    grandTichuDecisions: Map<String, bool>.of(state.grandTichuDecisions),
    schupfCompletedPlayers: List<String>.from(state.schupfSelections.keys),
    schupfSelections: Map<String, SchupfAction>.of(
      state.schupfSelections.isNotEmpty
          ? state.schupfSelections
          : state.completedSchupfSelections,
    ),
    schupfReceipts: Map<String, List<SchupfReceipt>>.of(state.schupfReceipts),
    roundLog: _frozen(state.roundLog, _frozenLogs),
  );
}

/// [buildGameSnapshot] of [state] without copies: it shares the state's
/// collections, so it holds only until the next action is applied. For the
/// playouts of a simulation, whose agents read it for one decision (they
/// copy what they change); a snapshot that outlives the decision, or that a
/// client sees, is [buildGameSnapshot]'s.
GameSnapshot viewGameSnapshot(GameEngineState state) => GameSnapshot(
  gameId: state.gameId,
  players: state.players,
  hands: state.hands,
  deck: DeckState(state.deck.turn, state.deck.wish)
    ..currentWinner = _trickWinner(state)
    ..cardStack = state.deck.cardStack,
  trickPoints: pointsForCards(state.currentTrickCards),
  activeWish: state.deck.wish,
  currentPlayerId: state.players[state.currentPlayerIndex].id,
  consecutivePasses: state.consecutivePasses,
  lastPlayedBy: state.lastPlayedBy,
  lastPlayedTurn: state.lastPlayedTurn,
  lastDragonGiveBy: state.lastDragonGiveBy,
  lastDragonGiveTo: state.lastDragonGiveTo,
  pendingDragonGiveBy: state.pendingDragonGiveBy,
  pendingDragonGiveTargets: state.pendingDragonGiveTargets,
  pendingOpponentPlayerId: null,
  pendingOpponentCards: const [],
  pendingOpponentPass: false,
  scoreState: state.scoreTracker.state,
  opponentAwaitingConfirmation: false,
  phase: state.phase,
  canCallTichuByPlayer: _callers(state),
  grandTichuDecisions: state.grandTichuDecisions,
  schupfCompletedPlayers: state.schupfSelections.isEmpty
      ? const []
      : state.schupfSelections.keys.toList(),
  schupfSelections: state.schupfSelections.isNotEmpty
      ? state.schupfSelections
      : state.completedSchupfSelections,
  schupfReceipts: state.schupfReceipts,
  roundLog: state.roundLog,
);

/// The players who may still call Tichu (a missing player may not); no map
/// once nobody may, which is most of a round.
Map<String, bool> _callers(GameEngineState state) {
  Map<String, bool>? callers;
  for (final player in state.players) {
    if (canPlayerCallTichu(state, player.id)) {
      (callers ??= {})[player.id] = true;
    }
  }
  return callers ?? const {};
}

/// The player winning the current trick, '' without one. The engine never
/// sets `deck.currentWinner` itself; the player who played the current top
/// combination is the trick's winner so far.
String _trickWinner(GameEngineState state) =>
    state.deck.currentWinner.isNotEmpty
    ? state.deck.currentWinner
    : (_trickActive(state.deck) ? state.lastPlayedBy ?? '' : '');

/// Unmodifiable copies of the state's player list and round log, kept per
/// list: snapshots share one until the list changes (the log grows by a
/// trick at a time, so most snapshots in a row see the same one).
final Expando<List<GamePlayer>> _frozenPlayers = Expando();
final Expando<List<RoundLogEntry>> _frozenLogs = Expando();

/// An unmodifiable copy of [list] (kept in [cache]), reused while [list]
/// holds the identical elements (compared one by one: far cheaper than
/// the copy, and safe whatever changes the list).
List<T> _frozen<T extends Object>(List<T> list, Expando<List<T>> cache) {
  final kept = cache[list];
  if (kept != null && kept.length == list.length && _same(kept, list)) {
    return kept;
  }
  return cache[list] = List<T>.unmodifiable(list);
}

bool _same<T extends Object>(List<T> kept, List<T> list) {
  for (var i = 0; i < list.length; i++) {
    if (!identical(kept[i], list[i])) return false;
  }
  return true;
}

/// [snapshot] as seen by [playerId]: own hand, card counts for the others.
///
/// The bomb flags are worked out here, for this player only: the full
/// snapshot does not carry them, so training, simulations and replays,
/// which never build a player view, do not pay for them.
PlayerSnapshot buildPlayerView(GameSnapshot snapshot, String playerId) {
  final hand = snapshot.hands[playerId] ?? <Card>[];
  final hasBomb = hasBombInHand(hand);
  final opponentCardCounts = <String, int>{};
  for (final entry in snapshot.hands.entries) {
    if (entry.key == playerId) continue;
    opponentCardCounts[entry.key] = entry.value.length;
  }

  return PlayerSnapshot(
    gameId: snapshot.gameId,
    players: snapshot.players,
    hand: List<Card>.from(hand),
    opponentCardCounts: opponentCardCounts,
    deck: snapshot.deck,
    trickPoints: snapshot.trickPoints,
    activeWish: snapshot.activeWish,
    currentPlayerId: snapshot.currentPlayerId,
    consecutivePasses: snapshot.consecutivePasses,
    lastPlayedBy: snapshot.lastPlayedBy,
    lastPlayedTurn: snapshot.lastPlayedTurn,
    lastDragonGiveBy: snapshot.lastDragonGiveBy,
    lastDragonGiveTo: snapshot.lastDragonGiveTo,
    pendingDragonGiveBy: snapshot.pendingDragonGiveBy,
    pendingDragonGiveTargets: List<String>.from(
      snapshot.pendingDragonGiveTargets,
    ),
    pendingOpponentPlayerId: snapshot.pendingOpponentPlayerId,
    pendingOpponentCards: List<Card>.from(snapshot.pendingOpponentCards),
    pendingOpponentPass: snapshot.pendingOpponentPass,
    scoreState: snapshot.scoreState,
    opponentAwaitingConfirmation: snapshot.opponentAwaitingConfirmation,
    phase: snapshot.phase,
    canCallTichu: snapshot.canCallTichuByPlayer[playerId] ?? false,
    hasBombInHand: hasBomb,
    canBomb: hasBomb && _canPlayerBombNow(snapshot, playerId),
    grandTichuDecisions: Map<String, bool>.from(snapshot.grandTichuDecisions),
    schupfCompletedPlayers: List<String>.from(snapshot.schupfCompletedPlayers),
    schupfReceipts: List<SchupfReceipt>.from(
      snapshot.schupfReceipts[playerId] ?? const <SchupfReceipt>[],
    ),
    playedCards: snapshot.phase == GamePhase.play
        ? _playedCards(snapshot)
        : const <Card>[],
    cardUnderPhoenix: _cardUnderPhoenix(snapshot),
  );
}

/// See [PlayerSnapshot.cardUnderPhoenix].
Card? _cardUnderPhoenix(GameSnapshot snapshot) {
  final top = snapshot.deck.turn;
  if (top.type != TurnType.single || top.cards.first.face != CardFace.phoenix) {
    return null;
  }
  final plays = [
    for (final entry in snapshot.roundLog)
      if (!entry.isPass) entry,
  ];
  // A led Phoenix answered no single; what was played before it belongs to
  // an earlier trick.
  if (plays.length < 2 || plays.last.trickType != TurnType.single) return null;
  return plays[plays.length - 2].cards.single;
}

/// The cards no player holds: in the play phase, those played this round.
List<Card> _playedCards(GameSnapshot snapshot) {
  final held = {
    for (final hand in snapshot.hands.values)
      for (final card in hand) (card.face, card.color),
  };
  return [
    for (final card in cardIdentifiers.values)
      if (!held.contains((card.face, card.color))) card,
  ];
}

/// Tichu is callable until the player has played their first card.
bool canPlayerCallTichu(GameEngineState state, String playerId) {
  if (state.phase != GamePhase.play &&
      state.phase != GamePhase.schupf &&
      state.phase != GamePhase.grandTichu) {
    return false;
  }

  final playerCall = state.scoreTracker.state.tichuCalls[playerId];
  if (playerCall != null && playerCall != TichuCall.none) {
    return false;
  }

  return !state.playersWhoPlayedCardsThisRound.contains(playerId);
}

/// Whether a player who holds a bomb may play it now.
bool _canPlayerBombNow(GameSnapshot snapshot, String playerId) {
  if (snapshot.phase != GamePhase.play) return false;
  if (snapshot.pendingDragonGiveBy == playerId) return false;

  final deckType = snapshot.deck.turn.type;
  if (snapshot.currentPlayerId != playerId &&
      (deckType == TurnType.empty || deckType == TurnType.none)) {
    return false;
  }

  return true;
}

bool _trickActive(DeckState deck) =>
    deck.turn.type != TurnType.empty && deck.turn.type != TurnType.none;
