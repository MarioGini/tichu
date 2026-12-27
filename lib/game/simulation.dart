import 'package:tichu/game/agent_decisions.dart';
import 'package:tichu/game/engine.dart';
import 'package:tichu/game/game_actions.dart';
import 'package:tichu/game/player_agent.dart';
import 'package:tichu/game/playout_table.dart';
import 'package:tichu/game/turn/engine/engine_impl.dart';
import 'package:tichu/game/turn/utils/engine/snapshots.dart';

/// The engine every simulation runs on: searches, solvers, rollouts and
/// training labels play out forks (`GameEngineState.copy`) of a game here,
/// never on the engine of the game itself, which may record or publish
/// moves (`RecordingGameEngine`, the match runtimes).
///
/// A plain [GameEngineImpl]: its moves are pure functions of the state, and
/// forks are mid-round, so its dealing Random is never used.
final GameEngine simulationEngine = GameEngineImpl();

/// Play [fork] to the end of the round on [simulationEngine] with
/// [agents]; returns team one's round points minus team two's, or null when
/// the playout got stuck.
Future<int?> playOutRound(
  GameEngineState fork,
  Map<String, PlayerAgent> agents,
) async {
  final points = await playOutRoundPoints(fork, agents);
  if (points == null) return null;
  return (points.$1 - points.$2).round();
}

/// Estimated round points (team one, team two) of [state], in which
/// [playerId] is to play: a value net's guess where a playout stops early.
typedef LeafValue = (double, double) Function(
  GameEngineState state,
  String playerId,
);

/// Play [fork] on [simulationEngine] with [agents] and return the round
/// points of team one and team two, or null when the playout got stuck.
///
/// With [leaf], the playout stops at the first turn of the play phase after
/// [leafAfter] actions and returns [leaf]'s estimate there instead (a
/// truncated rollout: the search pays for [leafAfter] moves, not for the
/// whole round). Without it, the round is played to the end.
Future<(double, double)?> playOutRoundPoints(
  GameEngineState fork,
  Map<String, PlayerAgent> agents, {
  int leafAfter = 0,
  LeafValue? leaf,
}) async {
  final playout = await playOutToLeaf(
    fork,
    agents,
    leafAfter: leaf == null ? null : leafAfter,
  );
  return switch (playout) {
    null => null,
    PlayoutEnd(:final teamOne, :final teamTwo) => (teamOne, teamTwo),
    PlayoutLeaf(:final playerId) => leaf!(fork, playerId),
  };
}

/// How [playOutToLeaf] ended.
sealed class Playout {
  const Playout();
}

/// The round is over: team one's and team two's round points.
class PlayoutEnd extends Playout {
  final double teamOne;
  final double teamTwo;

  const PlayoutEnd(this.teamOne, this.teamTwo);
}

/// Stopped at a turn of [playerId] (the fork holds the position), for a
/// value net to estimate; a search gathers these and scores them in one
/// batch (`LeafEvaluator.leads`).
class PlayoutLeaf extends Playout {
  final String playerId;

  /// The node of the position in the table of the playout, 0 without one.
  final int node;

  const PlayoutLeaf(this.playerId, [this.node = 0]);
}

/// Play [fork] on [simulationEngine] with [agents] until the round ends or,
/// with [leafAfter], until the first turn of the play phase after that many
/// actions; null when the playout got stuck.
///
/// With [table], the turns already answered in another playout from the same
/// [node] ([PlayoutTable.root], followed by the actions since) are read from
/// it, unless [reuse] is false: for agents that draw at random, whose
/// answers are not functions of what the player sees.
Future<Playout?> playOutToLeaf(
  GameEngineState fork,
  Map<String, PlayerAgent> agents, {
  int? leafAfter,
  PlayoutTable? table,
  int node = 0,
  bool reuse = true,
}) async {
  var at = node;
  for (var steps = 0; steps < 5000; steps++) {
    final score = fork.scoreTracker.state;
    if (score.roundComplete) {
      return PlayoutEnd(
        score.teamOneRound.toDouble(),
        score.teamTwoRound.toDouble(),
      );
    }
    final request = AgentDecisions.next(simulationEngine, fork);
    if (request == null) return null;
    if (leafAfter != null && steps >= leafAfter && request is TurnRequest) {
      return PlayoutLeaf(request.playerId, at);
    }
    final hand = table != null && reuse && request is TurnRequest
        ? fork.hands[request.playerId]
        : null;
    if (hand != null) {
      final known = table!.find(at, hand);
      if (known >= 0) {
        simulationEngine.applyAction(fork, table.action(known));
        at = table.next(known);
        continue;
      }
    }
    final answer = AgentDecisions.resolve(
      request,
      agents[request.playerId]!,
      viewGameSnapshot(fork),
      fork,
    );
    final action = answer is Future<GameAction?> ? await answer : answer;
    if (action == null) continue;
    if (table != null) {
      at = hand == null ? table.after(at, action) : table.add(at, hand, action);
    }
    simulationEngine.applyAction(fork, action);
  }
  return null;
}
