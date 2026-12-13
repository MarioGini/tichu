import 'dart:math';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart' hide Card;
import 'package:tichu/game/auto_pass.dart';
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
import 'package:tichu/profile/game_options.dart';
import 'package:tichu/screens/game/game_screen.dart';
import 'package:tichu/services/diagnostics/client_log.dart';
import 'package:tichu/services/local/local_match_runtime.dart';
import 'package:tichu/services/local/table_authority.dart';

/// Where a [TestTable] starts, by seat: 0 is the person at the screen,
/// 1 the left opponent, 2 the partner, 3 the right opponent.
class TablePosition {
  const TablePosition({
    required this.hands,
    this.trick = const [],
    this.trickBySeat = 3,
    this.toMove = 0,
    this.wish = CardFace.none,
  });

  final List<List<Card>> hands;

  /// The cards to beat, played by [trickBySeat]; empty for a lead.
  final List<Card> trick;
  final int trickBySeat;
  final int toMove;

  /// The Mah Jong wish in force.
  final CardFace wish;
}

/// Plays [script] in order, then passes when it may and otherwise plays
/// its first legal move. Never calls Tichu.
class ScriptedBot extends PlayerAgent {
  ScriptedBot(this.playerId, [this.script = const []]);

  @override
  final String playerId;

  /// Each entry is a play of those cards; an empty one is a pass.
  final List<List<Card>> script;
  int _next = 0;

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
    final hand = snapshot.hands[playerId]!;
    final cards = _next < script.length
        ? script[_next++]
        : _mayPass(snapshot.deck, hand)
        ? const <Card>[]
        : TurnRulesAdapter().legalTurns(snapshot.deck, hand).first.cards;
    return cards.isEmpty
        ? PassAction(playerId: playerId)
        : PlayTurnAction(playerId: playerId, cards: cards);
  }

  bool _mayPass(DeckState deck, List<Card> hand) =>
      deck.turn.type != TurnType.empty &&
      deck.turn.type != TurnType.none &&
      !mahJong(deck, TichuTurn(TurnType.none, const []), hand);

  @override
  int selectDragonGive(GameSnapshot snapshot) => snapshot.players
      .firstWhere((p) => p.id == snapshot.pendingDragonGiveTargets.first)
      .seat;
}

/// The real engine, starting at a [TablePosition] instead of a random deal,
/// that keeps the moves of seat 0 it accepted.
class _TestEngine extends GameEngineImpl {
  _TestEngine(this._position) : super(random: Random(1));

  final TablePosition _position;
  final List<GameAction> personActions = [];

  @override
  void startGame(GameEngineState state) {
    super.startGame(state);
    String idAt(int seat) => state.players.firstWhere((p) => p.seat == seat).id;
    for (final (seat, hand) in _position.hands.indexed) {
      state.hands[idAt(seat)] = List.of(hand);
      state.grandTichuDecisions[idAt(seat)] = false;
    }
    state.reservedHands.updateAll((_, _) => []);
    state.phase = GamePhase.play;
    state.currentPlayerIndex = state.players.indexWhere(
      (p) => p.seat == _position.toMove,
    );
    state.deck = DeckState(state.deck.turn, _position.wish);
    if (_position.trick.isNotEmpty) {
      final by = idAt(_position.trickBySeat);
      final turn = getTurn(List.of(_position.trick));
      state.deck = DeckState(turn, _position.wish)..currentWinner = by;
      state.currentTrickCards.addAll(_position.trick);
      state.lastPlayedBy = by;
      state.lastPlayedTurn = turn;
    }
  }

  @override
  void applyAction(GameEngineState state, GameAction action) {
    super.applyAction(state, action);
    final seat = state.players.firstWhere((p) => p.id == action.playerId).seat;
    if (seat == 0) personActions.add(action);
  }
}

/// A [GameScreen] on the real local backend (lobby, match runtime, engine),
/// started at a [TablePosition] with a [ScriptedBot] in each other seat.
class TestTable {
  TestTable._(this._engine, this._seatOf);

  final _TestEngine _engine;
  final Map<String, int> _seatOf;

  /// The player id at [seat].
  String playerAt(int seat) =>
      _seatOf.entries.firstWhere((e) => e.value == seat).key;

  /// The person's moves the engine accepted, in order.
  List<GameAction> get actions => _engine.personActions;

  /// Opens the screen as the lobby does. With [replyDelay] it plays as a
  /// guest of another device: the answer to a move of its own comes that
  /// long after the views the move caused, and the bots' pace is the
  /// host's. The bot at seat n is named
  /// 'Bot n'; [scripts] are the bots' moves by seat; a bot's move shows
  /// after [opponentDelaySeconds].
  static Future<TestTable> start(
    WidgetTester tester,
    TablePosition position, {
    Map<int, List<List<Card>>> scripts = const {},
    double opponentDelaySeconds = 0,
    AutoPassMode autoPassMode = AutoPassMode.on,
    Duration? replyDelay,
    ClientLog? clientLog,
  }) async {
    final engine = _TestEngine(position);
    final seatOf = <String, int>{};
    final table = TableAuthority(
      runtimeFactory: () => LocalMatchRuntime(
        engine: engine,
        agentFactory: (id) => ScriptedBot(id, scripts[seatOf[id]] ?? const []),
      ),
    );
    final lobby = await table.createLobby(
      const CreateGameLobbyRequest(displayName: 'You'),
    );
    for (var seat = 1; seat < 4; seat++) {
      await table.claimSeat(
        lobby.lobbyId,
        accessToken: lobby.accessToken,
        seat: seat,
        type: PlayerType.automated,
        automatedDisplayName: 'Bot $seat',
      );
    }
    final seats = await table
        .watchLobby(lobby.lobbyId, accessToken: lobby.accessToken)
        .first;
    for (final seat in seats.seats) {
      seatOf[seat.playerId!] = seat.seat;
    }
    if (seatOf[lobby.playerId] != 0) {
      throw StateError('The person must sit at seat 0.');
    }
    await table.startMatch(lobby.lobbyId, accessToken: lobby.accessToken);
    final started = await table
        .watchLobby(lobby.lobbyId, accessToken: lobby.accessToken)
        .first;

    await tester.pumpWidget(
      MaterialApp(
        home: GameScreen(
          matchService: replyDelay == null
              ? table
              : _GuestMatchService(table, replyDelay),
          sessionHandle: lobby.copyWith(matchId: started.matchId),
          options: GameOptions(
            opponentDelaySeconds: opponentDelaySeconds,
            autoPassMode: autoPassMode,
          ),
          optionsStore: InMemoryGameOptionsStore(),
          clientLog: clientLog,
        ),
      ),
    );
    await tester.pump();
    return TestTable._(engine, seatOf);
  }
}

/// [GameMatchService] of a guest: a move's answer comes [replyDelay] after
/// the views it caused (the host sends them first), and the bots' pace is
/// not the guest's to set.
class _GuestMatchService implements GameMatchService {
  _GuestMatchService(this._table, this.replyDelay);

  final TableAuthority _table;
  final Duration replyDelay;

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
  }) async {
    await _table.submitAction(matchId, submission, accessToken: accessToken);
    await Future<void>.delayed(replyDelay);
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
}
