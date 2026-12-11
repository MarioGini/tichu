import 'dart:async';
import 'dart:math';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart' hide Card;
import 'package:tichu/game/engine.dart';
import 'package:tichu/game/game_actions.dart';
import 'package:tichu/game/game_match.dart';
import 'package:tichu/game/game_session.dart';
import 'package:tichu/game/game_snapshot.dart';
import 'package:tichu/game/game_types.dart';
import 'package:tichu/game/player_agent.dart';
import 'package:tichu/game/turn/engine/engine_impl.dart';
import 'package:tichu/game/turn/find_turn.dart';
import 'package:tichu/game/turn/tichu_data.dart';
import 'package:tichu/game/turn/wish_logic.dart';
import 'package:tichu/game/turn_rules_adapter.dart';
import 'package:tichu/screens/game/game_screen.dart';
import 'package:tichu/services/local/local_match_runtime.dart';
import 'package:tichu/services/local/table_authority.dart';

/// A game situation to start a [TestTable] in, by seat: seat 0 is the
/// person at the screen, 1 their left opponent, 2 their partner, 3 their
/// right opponent.
class TablePosition {
  TablePosition({
    required this.hands,
    this.trick = const [],
    this.trickBySeat,
    this.toMove = 0,
    this.wish = CardFace.none,
  }) {
    if (hands.length != 4 || hands.any((hand) => hand.isEmpty)) {
      throw ArgumentError('Four hands, none of them empty.');
    }
    if (trick.isNotEmpty && trickBySeat == null) {
      throw ArgumentError('A trick needs the seat that played it.');
    }
  }

  /// Each seat's hand.
  final List<List<Card>> hands;

  /// The cards on the table to beat; empty for a lead.
  final List<Card> trick;

  /// Who played [trick].
  final int? trickBySeat;

  /// Whose turn it is.
  final int toMove;

  /// The Mah Jong wish in force.
  final CardFace wish;
}

/// A bot move in a script: a play of [cards], or a pass.
class BotMove {
  const BotMove.play(this.cards);

  const BotMove.pass() : cards = const [];

  final List<Card> cards;
}

/// A bot that makes the moves of its script in order. With the script used
/// up it passes when it may and otherwise plays its first legal move; it
/// never calls Tichu, gives the Dragon to its first choice and schupfs its
/// first three cards. Each move takes [thinkTime], as a real bot's does.
class ScriptedBot extends PlayerAgent {
  ScriptedBot(this.playerId, this._script, {this.thinkTime = Duration.zero});

  @override
  final String playerId;
  final List<BotMove> _script;

  /// How long the bot takes to choose a move.
  final Duration thinkTime;
  final TurnRulesAdapter _rules = TurnRulesAdapter();

  @override
  Future<bool> shouldCallGrandTichu(GameSnapshot snapshot) async => false;

  @override
  Future<bool> shouldCallTichu(GameSnapshot snapshot) async => false;

  @override
  Future<SchupfAction> selectSchupfCards(GameSnapshot snapshot) async {
    final hand = snapshot.hands[playerId]!;
    return SchupfAction(
      playerId: playerId,
      toLeft: hand[0],
      toPartner: hand[1],
      toRight: hand[2],
    );
  }

  @override
  Future<GameAction> selectTurn(GameSnapshot snapshot) async {
    if (thinkTime > Duration.zero) await Future<void>.delayed(thinkTime);
    if (_script.isNotEmpty) {
      final move = _script.removeAt(0);
      return move.cards.isEmpty
          ? PassAction(playerId: playerId)
          : PlayTurnAction(playerId: playerId, cards: move.cards);
    }
    final hand = snapshot.hands[playerId]!;
    final trickType = snapshot.deck.turn.type;
    final leading = trickType == TurnType.empty || trickType == TurnType.none;
    final mustFulfilWish = mahJong(
      snapshot.deck,
      TichuTurn(TurnType.none, const []),
      hand,
    );
    if (!leading && !mustFulfilWish) return PassAction(playerId: playerId);
    final turn = _rules.legalTurns(snapshot.deck, hand).first;
    return PlayTurnAction(playerId: playerId, cards: turn.cards);
  }

  @override
  int selectDragonGive(GameSnapshot snapshot) => snapshot.players
      .firstWhere((p) => p.id == snapshot.pendingDragonGiveTargets.first)
      .seat;
}

/// The real engine, starting at a [TablePosition] instead of a random deal.
class _PositionedEngine implements GameEngine {
  _PositionedEngine(this._position);

  final TablePosition _position;
  final GameEngineImpl _engine = GameEngineImpl(random: Random(1));

  @override
  GameEngineState createGame({
    required String gameId,
    required List<GamePlayer> players,
    int targetScore = 1000,
  }) => _engine.createGame(
    gameId: gameId,
    players: players,
    targetScore: targetScore,
  );

  @override
  void startGame(GameEngineState state) {
    _engine.startGame(state);
    final idBySeat = {for (final p in state.players) p.seat: p.id};
    state.hands
      ..clear()
      ..addAll({
        for (final (seat, hand) in _position.hands.indexed)
          idBySeat[seat]!: List<Card>.from(hand),
      });
    for (final reserved in state.reservedHands.values) {
      reserved.clear();
    }
    for (final p in state.players) {
      state.grandTichuDecisions[p.id] = false;
    }
    state.phase = GamePhase.play;
    state.currentPlayerIndex = state.players.indexWhere(
      (p) => p.seat == _position.toMove,
    );
    final trick = _position.trick;
    final trickBySeat = _position.trickBySeat;
    if (trick.isEmpty || trickBySeat == null) {
      state.deck = DeckState(
        TichuTurn(TurnType.empty, const []),
        _position.wish,
      );
    } else {
      final by = idBySeat[trickBySeat]!;
      final turn = getTurn(List<Card>.from(trick));
      state.deck = DeckState(turn, _position.wish)..currentWinner = by;
      state.currentTrickCards.addAll(trick);
      state.lastPlayedBy = by;
      state.lastPlayedTurn = turn;
      state.playersWhoPlayedCardsThisRound.add(by);
    }
  }

  @override
  void startNewRound(GameEngineState state) => _engine.startNewRound(state);

  @override
  void applyAction(GameEngineState state, GameAction action) =>
      _engine.applyAction(state, action);

  @override
  GameSnapshot buildSnapshot(
    GameEngineState state, {
    String? pendingOpponentPlayerId,
    List<Card>? pendingOpponentCards,
    bool pendingOpponentPass = false,
    bool opponentAwaitingConfirmation = false,
  }) => _engine.buildSnapshot(
    state,
    pendingOpponentPlayerId: pendingOpponentPlayerId,
    pendingOpponentCards: pendingOpponentCards,
    pendingOpponentPass: pendingOpponentPass,
    opponentAwaitingConfirmation: opponentAwaitingConfirmation,
  );

  @override
  PlayerSnapshot buildPlayerSnapshot(GameSnapshot snapshot, String playerId) =>
      _engine.buildPlayerSnapshot(snapshot, playerId);

  @override
  bool hasPendingHumanSchupfReceipts(GameEngineState state) =>
      _engine.hasPendingHumanSchupfReceipts(state);

  @override
  bool shouldPauseForAutomatedOpponent(GameEngineState state, String actorId) =>
      _engine.shouldPauseForAutomatedOpponent(state, actorId);

  @override
  List<String> opponentIds(GameEngineState state, String playerId) =>
      _engine.opponentIds(state, playerId);
}

/// Passes every call to the table and records the person's actions.
class _RecordingMatchService
    implements GameMatchService, AdjustableAutomatedActionDelay {
  _RecordingMatchService(this._table);

  final TableAuthority _table;
  final List<GameAction> actions = [];

  @override
  Stream<GameMatchView> watchMatch(
    String matchId, {
    required String accessToken,
  }) => _table.watchMatch(matchId, accessToken: accessToken);

  @override
  Stream<GameMatchConnectionSnapshot> watchConnection(
    String matchId, {
    required String accessToken,
  }) => _table.watchConnection(matchId, accessToken: accessToken);

  @override
  Future<void> submitAction(
    String matchId,
    GameActionSubmission submission, {
    required String accessToken,
  }) {
    actions.add(submission.action);
    return _table.submitAction(matchId, submission, accessToken: accessToken);
  }

  @override
  Future<void> acknowledgeRoundSummary(
    String matchId,
    RoundSummaryAcknowledgement acknowledgement, {
    required String accessToken,
  }) => _table.acknowledgeRoundSummary(
    matchId,
    acknowledgement,
    accessToken: accessToken,
  );

  @override
  Future<void> leaveMatch(String matchId, {required String accessToken}) =>
      _table.leaveMatch(matchId, accessToken: accessToken);

  @override
  Future<void> setMatchAutomatedActionDelay(
    String matchId, {
    required String accessToken,
    required Duration delay,
  }) => _table.setMatchAutomatedActionDelay(
    matchId,
    accessToken: accessToken,
    delay: delay,
  );
}

/// A [GameScreen] on the real local backend (lobby, match runtime, engine
/// and bot turns, as in the app), started from a [TablePosition] with
/// [ScriptedBot]s in seats 1 to 3.
class TestTable {
  TestTable._(this._service, this.handle);

  final _RecordingMatchService _service;

  /// The person's session at seat 0.
  final GameSessionHandle handle;

  /// Every action the person sent, in order.
  List<GameAction> get actions => _service.actions;

  /// The person's player id.
  String get playerId => handle.playerId;

  /// Closes the screen and lets the bots' pending moves run out, so no
  /// timer outlives the test. Call it last.
  Future<void> close(WidgetTester tester) async {
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(minutes: 1));
  }

  /// Opens the screen on [position]. Each bot takes [botThinkTime] to
  /// choose a move, which shows after [opponentDelaySeconds], as the
  /// screen's setting of that name.
  static Future<TestTable> start(
    WidgetTester tester, {
    required TablePosition position,
    Map<int, List<BotMove>> botScripts = const {},
    Duration botThinkTime = Duration.zero,
    double opponentDelaySeconds = 0,
  }) async {
    final botSeats = <String, int>{};
    final table = TableAuthority(
      runtimeFactory: () => LocalMatchRuntime(
        engine: _PositionedEngine(position),
        agentFactory: (id) => ScriptedBot(
          id,
          List.of(botScripts[botSeats[id]] ?? const []),
          thinkTime: botThinkTime,
        ),
      ),
    );
    addTearDown(table.dispose);

    final lobbyHandle = await table.createLobby(
      const CreateGameLobbyRequest(displayName: 'You'),
    );
    if (lobbyHandle.seat != 0) {
      throw StateError('The person sits at seat ${lobbyHandle.seat}.');
    }
    for (var seat = 1; seat < 4; seat++) {
      await table.claimSeat(
        lobbyHandle.lobbyId,
        accessToken: lobbyHandle.accessToken,
        seat: seat,
        type: PlayerType.automated,
        automatedDisplayName: 'Bot $seat',
      );
    }
    final lobby = await table
        .watchLobby(lobbyHandle.lobbyId, accessToken: lobbyHandle.accessToken)
        .first;
    for (final seat in lobby.seats) {
      if (seat.seat != 0) botSeats[seat.playerId!] = seat.seat;
    }
    await table.setReadyState(
      lobbyHandle.lobbyId,
      accessToken: lobbyHandle.accessToken,
      isReady: true,
    );
    // The match starts as in the app: the screen opens on the lobby's
    // match while the bots may already be moving. A failure fails the test.
    unawaited(
      table.startMatch(
        lobbyHandle.lobbyId,
        accessToken: lobbyHandle.accessToken,
      ),
    );
    final active = await table
        .watchLobby(lobbyHandle.lobbyId, accessToken: lobbyHandle.accessToken)
        .firstWhere((snapshot) => snapshot.matchId != null);
    final handle = lobbyHandle.copyWith(matchId: active.matchId);

    final service = _RecordingMatchService(table);
    await tester.pumpWidget(
      MaterialApp(
        home: GameScreen(
          matchService: service,
          sessionHandle: handle,
          initialOpponentDelaySeconds: opponentDelaySeconds,
        ),
      ),
    );
    await tester.pump();
    return TestTable._(service, handle);
  }
}
