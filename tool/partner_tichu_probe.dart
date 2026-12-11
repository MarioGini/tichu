// Measures a partner-Tichu rule only where it changes a decision.
//
//   dart run tool/partner_tichu_probe.dart [--positions 100] [--seed 1]
//
// Plays first rounds of fresh games with the shipped play net (no search)
// and stops at every lead where the partner's Tichu is open and the
// policy's play leaves one card while a play keeping two exists. From that
// state (the real hands) it plays the round out twice with the same bots:
// once after the policy's play, once after the best play (by the net's Q)
// that keeps two cards, until it has found --positions of them. Prints, per position and in total, the round
// result of the leader's team for both and their paired difference.
import 'dart:io';
import 'dart:math';

import 'package:tichu/agents/bot_config.dart';
import 'package:tichu/agents/play_selection_strategy.dart';
import 'package:tichu/agents/shipped_bots.dart';
import 'package:tichu/agents/smart_ai_agent.dart';
import 'package:tichu/game/agent_decisions.dart';
import 'package:tichu/game/engine.dart';
import 'package:tichu/game/game_actions.dart';
import 'package:tichu/game/game_types.dart';
import 'package:tichu/game/scoring/score_state.dart';
import 'package:tichu/game/simulation.dart';
import 'package:tichu/game/turn/engine/engine_impl.dart';
import 'package:tichu/game/turn/tichu_data.dart';

Future<void> main(List<String> args) async {
  int intArg(String flag, int fallback) {
    final i = args.indexOf(flag);
    return i >= 0 && i + 1 < args.length ? int.parse(args[i + 1]) : fallback;
  }

  final positions = intArg('--positions', 100);
  final seed = intArg('--seed', 1);
  LoadedNet net(String asset) =>
      LoadedNet.fromBytes(File(asset).readAsBytesSync());
  final bots = BotConfig(
    play: net(ShippedBots.playPolicyAsset),
    schupf: net(ShippedBots.schupfAsset),
    schupfExtended: ShippedBots.schupfExtended,
    simdInference: true,
  );
  final players = [
    for (var seat = 0; seat < 4; seat++)
      GamePlayer(
        id: 'p$seat',
        name: 'P$seat',
        seat: seat,
        type: PlayerType.automated,
      ),
  ];

  final diffs = <double>[];
  var keptWins = 0;
  var policyWins = 0;
  var r = 0;
  for (; diffs.length < positions; r++) {
    final engine = GameEngineImpl(random: Random(seed * 1000003 + r));
    final state = engine.createGame(gameId: 'probe_$r', players: players);
    engine.startGame(state);
    final agents = {for (final p in players) p.id: bots.build(p.id)};
    for (var steps = 0; steps < 5000; steps++) {
      if (state.scoreTracker.state.roundComplete) break;
      final request = AgentDecisions.next(engine, state);
      if (request == null) {
        throw StateError('round $r stuck');
      }
      final snapshot = engine.buildSnapshot(state);
      final agent = agents[request.playerId]!;
      final action = await AgentDecisions.resolve(
        request,
        agent,
        snapshot,
        state,
      );
      if (action == null) continue;
      if (request is TurnRequest &&
          action is PlayTurnAction &&
          agent is SmartAiAgent) {
        final kept = _keepingAlternative(state, agent, action);
        if (kept != null && diffs.length < positions) {
          final team = players.firstWhere((p) => p.id == agent.playerId).seat;
          final policy = await _playOut(state, action, bots, team);
          final keep = await _playOut(state, kept, bots, team);
          final d = keep - policy;
          diffs.add(d);
          if (d > 0) keptWins++;
          if (d < 0) policyWins++;
          final hand = state.hands[agent.playerId]!;
          stdout.writeln(
            'round $r: ${agent.playerId} ${hand.length} cards; '
            'policy ${_cards(action.cards)} $policy, '
            'keep ${_cards((kept as PlayTurnAction).cards)} $keep',
          );
        }
      }
      engine.applyAction(state, action);
    }
  }
  final n = diffs.length;
  if (n == 0) {
    stdout.writeln('No position in $r rounds.');
    return;
  }
  final mean = diffs.reduce((a, b) => a + b) / n;
  final variance =
      diffs.map((d) => (d - mean) * (d - mean)).reduce((a, b) => a + b) /
      max(1, n - 1);
  stdout.writeln(
    '\n$n positions in $r rounds. Keeping two cards minus the policy: '
    '${mean.toStringAsFixed(1)} ± ${sqrt(variance / n).toStringAsFixed(1)} '
    'round points (better in $keptWins, worse in $policyWins).',
  );
}

/// The play keeping two cards to make instead of [chosen] (the best by
/// the net's Q), or null when the rule would not change [chosen]: not a
/// lead with the partner's Tichu open, [chosen] keeps two cards, or no
/// play does.
GameAction? _keepingAlternative(
  GameEngineState state,
  SmartAiAgent agent,
  PlayTurnAction chosen,
) {
  final id = agent.playerId;
  final hand = state.hands[id]!;
  if (hand.length - chosen.cards.length >= 2) return null;
  if (state.deck.turn.cards.isNotEmpty) return null;
  final score = state.scoreTracker.state;
  if (score.finishOrder.isNotEmpty) return null;
  final seat = state.players.firstWhere((p) => p.id == id).seat;
  final partner = state.players.firstWhere((p) => p.seat == (seat + 2) % 4);
  if ((score.tichuCalls[partner.id] ?? TichuCall.none) == TichuCall.none) {
    return null;
  }
  final snapshot = simulationEngine.buildSnapshot(state);
  final options = agent.searchableActions(snapshot);
  if (options == null) return null;
  final keeping = [
    for (final t in options.turns)
      if (hand.length - t.cards.length >= 2) t,
  ];
  if (keeping.isEmpty) return null;
  final q = switch (agent.playSelectionStrategy) {
    final PointValuePolicy policy => policy.pointValues(
      snapshot,
      keeping,
      canPass: false,
    ),
    _ => throw StateError('the probe needs a play net'),
  };
  var best = 0;
  for (var i = 1; i < keeping.length; i++) {
    if (q[i] > q[best]) best = i;
  }
  return agent.playActionFor(snapshot, keeping[best]);
}

/// The round result (own points minus the other team's) for the team of
/// [seat] after [action] in a fork of [state], played out by fresh bots.
Future<double> _playOut(
  GameEngineState state,
  GameAction action,
  BotConfig bots,
  int seat,
) async {
  final fork = state.copy();
  simulationEngine.applyAction(fork, action);
  final points = await playOutRoundPoints(fork, {
    for (final p in fork.players) p.id: bots.build(p.id),
  });
  if (points == null) throw StateError('playout stuck');
  final (one, two) = points;
  return seat.isEven ? one - two : two - one;
}

String _cards(List<Card> cards) => cards.map((c) => c.face.name).join(' ');
