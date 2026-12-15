import 'package:tichu/game/engine.dart';
import 'package:tichu/game/game_actions.dart';
import 'package:tichu/game/game_snapshot.dart';
import 'package:tichu/game/game_types.dart';
import 'package:tichu/game/scoring/score_tracker.dart';
import 'package:tichu/game/turn/tichu_data.dart';
import 'package:tichu/game/turn/utils/engine/snapshots.dart';

import 'local_match_runtime_fakes.dart';

class SchupfFlowEngine implements GameEngine {
  final List<GameAction> appliedActions = [];

  @override
  GameEngineState createGame({
    required String gameId,
    required List<GamePlayer> players,
    int targetScore = 1000,
  }) {
    final score = LocalScoreTracker();
    score.startNewRound(players);
    return GameEngineState(
      gameId: gameId,
      players: players,
      hands: {
        for (final player in players)
          player.id: [
            fxCard(CardFace.two, CardColor.red),
            fxCard(CardFace.three, CardColor.red),
            fxCard(CardFace.four, CardColor.red),
          ],
      },
      reservedHands: {for (final player in players) player.id: <Card>[]},
      deck: DeckState(TichuTurn(TurnType.empty, const []), CardFace.none),
      currentPlayerIndex: 0,
      scoreTracker: score,
      phase: GamePhase.schupf,
    );
  }

  @override
  void applyAction(GameEngineState state, GameAction action) {
    appliedActions.add(action);
    if (action is SchupfAction) {
      state.schupfSelections[action.playerId] = action;
      state.phase = GamePhase.play;
      state.schupfReceipts['p0'] = [
        SchupfReceipt(
          card: fxCard(CardFace.five, CardColor.red),
          fromPlayerId: 'p1',
          direction: SchupfDirection.left,
        ),
      ];
      return;
    }
    if (action is AcknowledgeSchupfAction) {
      state.schupfReceipts.remove(action.playerId);
    }
  }

  @override
  GameSnapshot buildSnapshot(
    GameEngineState state, {
    String? pendingOpponentPlayerId,
    List<Card>? pendingOpponentCards,
    bool pendingOpponentPass = false,
    bool opponentAwaitingConfirmation = false,
  }) => buildGameSnapshot(
    state,
    pendingOpponentPlayerId: pendingOpponentPlayerId,
    pendingOpponentCards: pendingOpponentCards,
    pendingOpponentPass: pendingOpponentPass,
    opponentAwaitingConfirmation: opponentAwaitingConfirmation,
  );

  @override
  PlayerSnapshot buildPlayerSnapshot(GameSnapshot snapshot, String playerId) =>
      buildPlayerView(snapshot, playerId);

  @override
  bool hasPendingHumanSchupfReceipts(GameEngineState state) => false;

  @override
  List<String> opponentIds(GameEngineState state, String playerId) =>
      const <String>[];

  @override
  bool shouldPauseForAutomatedOpponent(GameEngineState state, String actorId) =>
      false;

  @override
  void startGame(GameEngineState state) {}

  @override
  void startNewRound(GameEngineState state) {}
}
