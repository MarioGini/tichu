import 'package:tichu/agents/agent_decisions.dart';
import 'package:tichu/agents/player_agent.dart';
import 'package:tichu/agents/playout_table.dart';
import 'package:tichu/game/engine.dart';
import 'package:tichu/game/game_actions.dart';
import 'package:tichu/game/game_snapshot.dart';

/// The engine every simulation runs on: searches, solvers, rollouts and
/// training labels play out forks (`GameEngineState.copy`) of a game here,
/// never on the engine of the game itself, which may record or publish
/// moves (`RecordingGameEngine`, the match runtimes).
///
/// Its moves are pure functions of the state, and
/// forks are mid-round, so its dealing Random is never used.
final GameEngine simulationEngine = GameEngine();

/// Play [fork] to the end of the round on [simulationEngine] with [agents]
/// (by seat); returns team one's round points minus team two's.
Future<int> playOutRound(GameEngineState fork, List<PlayerAgent> agents) async {
  await playOutToLeaf(fork, agents);
  return fork.score.teamOneRound - fork.score.teamTwoRound;
}

/// Play [fork] on [simulationEngine] with [agents] (by seat) until the round
/// ends or, with [leafAfter], until the first turn of the play phase after
/// that many actions: a position for a value net to estimate; a search
/// gathers these and scores them in one batch (`LeafEvaluator.leads`).
///
/// With [table], the turns already answered in another playout from the same
/// [node] ([PlayoutTable.root], followed by the actions since) are read from
/// it, unless [reuse] is false: for agents that draw at random, whose
/// answers are not functions of what the player sees. Returns the node of
/// the last position, [node] without a table.
Future<int> playOutToLeaf(
  GameEngineState fork,
  List<PlayerAgent> agents, {
  int? leafAfter,
  PlayoutTable? table,
  int node = 0,
  bool reuse = true,
}) async {
  var at = node;
  for (var steps = 0; !fork.score.roundComplete; steps++) {
    final request = AgentDecisions.next(fork)!;
    final turn = request.decision == Decision.turn;
    if (leafAfter != null && steps >= leafAfter && turn) break;
    final hand = table != null && reuse && turn
        ? fork.hands[request.seat]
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
      agents[request.seat],
      GameSnapshot.of(fork),
    );
    final action = (answer is Future<GameAction?> ? await answer : answer)!;
    if (table != null) {
      at = hand == null ? table.after(at, action) : table.add(at, hand, action);
    }
    simulationEngine.applyAction(fork, action);
  }
  return at;
}
