import 'package:tichu/agents/player_agent.dart';
import 'package:tichu/game/engine.dart';
import 'package:tichu/game/game_actions.dart';
import 'package:tichu/game/game_snapshot.dart';
import 'package:tichu/game/game_types.dart';
import 'package:tichu/game/turn/hand.dart';
import 'package:tichu/game/turn/tichu_data.dart';

Card fxCard(CardFace face, CardColor color) => Card(face, color);

class FakePlayerAgent extends PlayerAgent {
  @override
  final int seat;

  final GameAction action;
  final SchupfAction schupfAction;
  final int dragonSeat;

  FakePlayerAgent({
    required this.seat,
    required this.action,
    required this.schupfAction,
    this.dragonSeat = 0,
  });

  @override
  Future<GameAction> selectAction(GameSnapshot snapshot) async => action;

  @override
  int selectDragonGive(GameSnapshot snapshot) => dragonSeat;

  @override
  Future<SchupfAction> selectSchupfCards(GameSnapshot snapshot) async =>
      schupfAction;

  @override
  Future<GameAction> selectTurn(GameSnapshot snapshot) async => action;

  @override
  Future<bool> shouldCallGrandTichu(GameSnapshot snapshot) async => false;

  @override
  Future<bool> shouldCallTichu(GameSnapshot snapshot) async => false;
}

/// The real engine with games that start where [_setUp] puts them, keeping
/// the actions it applied.
class SetUpEngine extends GameEngine {
  SetUpEngine(this._setUp);

  final void Function(GameEngineState state) _setUp;
  final List<GameAction> appliedActions = [];

  @override
  GameEngineState createGame({
    required String gameId,
    required List<GamePlayer> players,
    int targetScore = 1000,
  }) {
    final state = super.createGame(
      gameId: gameId,
      players: players,
      targetScore: targetScore,
    );
    _setUp(state);
    return state;
  }

  @override
  void applyAction(GameEngineState state, GameAction action) {
    super.applyAction(state, action);
    appliedActions.add(action);
  }
}

/// The play phase, seat 0 to lead: every seat holds the 2, 3 and 4 of a
/// colour.
void playPhase(GameEngineState state) {
  state.phase = GamePhase.play;
  for (var seat = 0; seat < 4; seat++) {
    state.reserved[seat] = Hand.empty;
    state.hands[seat] = Hand([
      for (final face in [CardFace.two, CardFace.three, CardFace.four])
        fxCard(face, CardColor.values[seat]),
    ]);
  }
}

final fxPlayers = <GamePlayer>[
  const GamePlayer(id: 'p0', name: 'P0', seat: 0, type: PlayerType.human),
  const GamePlayer(id: 'p1', name: 'P1', seat: 1, type: PlayerType.automated),
  const GamePlayer(id: 'p2', name: 'P2', seat: 2, type: PlayerType.human),
  const GamePlayer(id: 'p3', name: 'P3', seat: 3, type: PlayerType.human),
];

final automatedLeadPlayers = <GamePlayer>[
  const GamePlayer(id: 'p0', name: 'P0', seat: 0, type: PlayerType.automated),
  const GamePlayer(id: 'p1', name: 'P1', seat: 1, type: PlayerType.human),
  const GamePlayer(id: 'p2', name: 'P2', seat: 2, type: PlayerType.human),
  const GamePlayer(id: 'p3', name: 'P3', seat: 3, type: PlayerType.human),
];
