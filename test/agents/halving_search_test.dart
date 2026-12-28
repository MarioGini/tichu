import 'dart:async';
import 'dart:io';
import 'dart:math';

import 'package:flutter/foundation.dart' show listEquals;
import 'package:flutter_test/flutter_test.dart';
import 'package:tichu/agents/agent_decisions.dart';
import 'package:tichu/agents/bot_turn_rules.dart';
import 'package:tichu/agents/endgame_search.dart';
import 'package:tichu/agents/halving_search.dart';
import 'package:tichu/agents/leaf_evaluator.dart';
import 'package:tichu/agents/nn/belief_model.dart';
import 'package:tichu/agents/nn/feature_encoder.dart';
import 'package:tichu/agents/nn/mlp.dart';
import 'package:tichu/agents/nn/value_model.dart';
import 'package:tichu/agents/player_agent.dart';
import 'package:tichu/agents/simulation.dart';
import 'package:tichu/game/engine.dart';
import 'package:tichu/game/game_actions.dart';
import 'package:tichu/game/game_snapshot.dart';
import 'package:tichu/game/game_types.dart';
import 'package:tichu/game/turn/hand.dart';

import '../utils/cards.dart';
import '../utils/test_bots.dart';

/// A world evaluator with true action values [truth] plus world noise
/// shared by all actions (the luck of the deal) and a little own noise.
WorldEvaluator _noisy(List<double> truth, {int seed = 1, double luck = 50}) {
  final worlds = <int, double>{};
  return (ws, actions) async => [
    for (final w in ws)
      [
        for (final a in actions)
          truth[a] +
              (worlds[w] ??=
                  (Random(seed * 1000 + w).nextDouble() - 0.5) * luck) +
              (Random(w * 97 + a).nextDouble() - 0.5) * 4,
      ],
  ];
}

/// A bot that reports every turn it is asked for.
class _Counting implements PlayerAgent {
  final PlayerAgent _bot;
  final void Function() _onTurn;

  _Counting(int seat, this._onTurn) : _bot = testBots.build(seat);

  @override
  int get seat => _bot.seat;

  @override
  FutureOr<GameAction> selectAction(GameSnapshot snapshot) {
    _onTurn();
    return _bot.selectAction(snapshot);
  }

  @override
  FutureOr<GameAction> selectTurn(GameSnapshot snapshot) =>
      _bot.selectTurn(snapshot);

  @override
  int selectDragonGive(GameSnapshot snapshot) =>
      _bot.selectDragonGive(snapshot);

  @override
  Future<bool> shouldCallGrandTichu(GameSnapshot snapshot) =>
      _bot.shouldCallGrandTichu(snapshot);

  @override
  FutureOr<bool> shouldCallTichu(GameSnapshot snapshot) =>
      _bot.shouldCallTichu(snapshot);

  @override
  Future<bool> shouldCallTichuBeforeSchupf(GameSnapshot snapshot) =>
      _bot.shouldCallTichuBeforeSchupf(snapshot);

  @override
  Future<SchupfAction> selectSchupfCards(GameSnapshot snapshot) =>
      _bot.selectSchupfCards(snapshot);
}

const _players = [
  GamePlayer(id: 'p1', name: 'P1', seat: 0, type: PlayerType.automated),
  GamePlayer(id: 'p2', name: 'P2', seat: 1, type: PlayerType.automated),
  GamePlayer(id: 'p3', name: 'P3', seat: 2, type: PlayerType.automated),
  GamePlayer(id: 'p4', name: 'P4', seat: 3, type: PlayerType.automated),
];

/// On-turn decisions with at least [minActions] actions from self-play
/// games.
Future<List<GameEngineState>> _states(
  GameEngine engine,
  int n, {
  int minActions = 3,
}) async {
  final out = <GameEngineState>[];
  final state = engine.createGame(
    gameId: 'halving_test',
    players: _players,
    targetScore: 100000,
  );
  final agents = [for (var seat = 0; seat < 4; seat++) testBots.build(seat)];
  for (var steps = 0; out.length < n && steps < 20000; steps++) {
    if (state.score.roundComplete) {
      engine.startNewRound(state);
      continue;
    }
    final request = AgentDecisions.next(state)!;
    final snap = GameSnapshot.of(state);
    if (request.decision == Decision.turn && steps % 3 == 0) {
      final options = searchableActions(snap, request.seat);
      if (options != null &&
          options.turns.length + (options.canPass ? 1 : 0) >= minActions) {
        out.add(state.copy());
      }
    }
    final action = await AgentDecisions.resolve(
      request,
      agents[request.seat],
      snap,
    );
    if (action != null) engine.applyAction(state, action);
  }
  return out;
}

String _key(GameAction a) =>
    a is PlayTurnAction ? ranks(Hand(a.cards)) : a.runtimeType.toString();

void main() {
  group('sequentialHalving', () {
    test('finds the best action and keeps the budget', () async {
      final truth = <double>[0, 3, -10, 25, 1, -4, 8, 2];
      final r = await sequentialHalving(
        count: truth.length,
        incumbent: 0,
        budget: 120,
        evaluate: _noisy(truth),
        margin: 5,
      );
      expect(r.pick, 3);
      expect(r.advantage, closeTo(25, 3));
      expect(r.evaluations, lessThanOrEqualTo(120));
      // The final pair got most of the worlds.
      expect(r.samples[3], greaterThan(r.samples[2]));
      expect(r.samples[0], r.samples[3]);
    });

    test('keeps the incumbent without a clear gain', () async {
      final truth = <double>[10, 12, 4, -3];
      final r = await sequentialHalving(
        count: truth.length,
        incumbent: 0,
        budget: 64,
        evaluate: _noisy(truth),
        margin: 5,
      );
      expect(r.pick, 0);
    });

    test('paired worlds cancel the luck of the deal', () async {
      // World luck +-500 would swamp a 6-point gain without pairing.
      final r = await sequentialHalving(
        count: 2,
        incumbent: 1,
        budget: 40,
        evaluate: _noisy([6, 0], luck: 1000),
        margin: 3,
        minZ: 2,
      );
      expect(r.pick, 0);
      expect(r.standardError, lessThan(2));
    });

    test('the prior breaks near-ties toward the net', () async {
      // Two challengers with equal true value; the prior keeps 2.
      final truth = <double>[0, 20, 20, -5];
      final r = await sequentialHalving(
        count: truth.length,
        incumbent: 0,
        budget: 24,
        evaluate: _noisy(truth, luck: 0),
        prior: [0, 0, 10, 0],
        priorWeight: 1,
      );
      expect(r.pick, 2);
      expect(r.means[1], isNotNull);
    });

    test('standardised scores: mean 0, deviation 1, zeros when equal', () {
      final z = standardizedScores([3, 7, -2, 12]);
      final mean = z.reduce((a, b) => a + b) / z.length;
      final variance =
          z.map((x) => (x - mean) * (x - mean)).reduce((a, b) => a + b) /
          z.length;
      expect(mean, closeTo(0, 1e-12));
      expect(variance, closeTo(1, 1e-12));
      expect(z[3], greaterThan(z[1]));
      expect(standardizedScores([5, 5, 5]), [0, 0, 0]);
      expect(standardizedScores(const []), isEmpty);
    });

    test("a standardised prior ignores the net's scale and offset", () async {
      // Random decisions: the net's scores times a constant (a PPO net's
      // logits x temperature as it trains) plus an offset give the same
      // pick and the same worlds per action.
      final random = Random(7);
      // Decisions where the prior changed the worlds per action.
      var priorMattered = 0;
      for (var d = 0; d < 40; d++) {
        final count = 2 + random.nextInt(10);
        final truth = [
          for (var a = 0; a < count; a++) random.nextDouble() * 40 - 20,
        ];
        final prior = [
          for (var a = 0; a < count; a++) random.nextDouble() * 30 - 15,
        ];
        Future<HalvingResult> search(double scale, double offset) =>
            sequentialHalving(
              count: count,
              incumbent: d % count,
              budget: 56,
              evaluate: _noisy(truth, seed: d),
              prior: [for (final p in prior) scale * p + offset],
              priorWeight: 15,
              priorScale: PriorScale.standardized,
              minZ: 1,
            );
        final base = await search(1, 0);
        final plain = await sequentialHalving(
          count: count,
          incumbent: d % count,
          budget: 56,
          evaluate: _noisy(truth, seed: d),
          minZ: 1,
        );
        if (!listEquals(plain.samples, base.samples)) priorMattered++;
        for (final (scale, offset) in const [
          (0.1, 0.0),
          (2.5, 0.0),
          (45.0, 0.0),
          (3.0, -120.0),
        ]) {
          final other = await search(scale, offset);
          expect(other.pick, base.pick, reason: 'decision $d x $scale');
          expect(other.samples, base.samples, reason: 'decision $d x $scale');
        }
      }
      expect(priorMattered, greaterThan(5));
    });

    test(
      'a prior read as points leans on the net as its scores grow',
      () async {
        // Challenger 1 is truly best, but the net ranks it last. With the
        // scores as points, growing them drops 1 in the first round; the
        // standardised prior keeps it whatever the scale.
        final truth = <double>[0, 30, 8, 6, 4, 2, 0, -2];
        final prior = <double>[0, -1, 1, 1, 1, 1, 1, 1];
        Future<int> pick(double scale, PriorScale priorScale) async =>
            (await sequentialHalving(
              count: truth.length,
              incumbent: 0,
              budget: 56,
              evaluate: _noisy(truth, luck: 0),
              prior: [for (final p in prior) scale * p],
              priorWeight: priorScale == PriorScale.points ? 1 : 5,
              priorScale: priorScale,
            )).pick;
        expect(await pick(1, PriorScale.points), 1);
        expect(await pick(40, PriorScale.points), isNot(1));
        for (final scale in const [1.0, 40.0]) {
          expect(await pick(scale, PriorScale.standardized), 1);
        }
      },
    );
  });

  group('EndgameSearcher with halving', () {
    late List<GameEngineState> states;
    late GameEngine engine;

    setUpAll(() async {
      engine = GameEngine(random: Random(11));
      states = await _states(engine, 6);
      expect(states.length, 6);
    });

    Future<void> checkLegalAndDeterministic(
      EndgameSearch config, {
      LeafEvaluator? value,
      BeliefModel? belief,
    }) async {
      final searcher = EndgameSearcher(
        rolloutAgent: testBots.build,
        value: value,
        belief: belief,
      );
      for (final state in states) {
        final seat = state.currentSeat;
        final agent = testBots.withEndgameSearch(config).build(seat);
        final snapshot = GameSnapshot.of(state);
        final chosen = await agent.selectTurn(snapshot);
        final a = await searcher.refine(
          state: state,
          agent: agent,
          chosen: chosen,
        );
        final b =
            await EndgameSearcher(
              rolloutAgent: testBots.build,
              value: value,
              belief: belief,
            ).refine(
              state: state.copy(),
              agent: testBots.withEndgameSearch(config).build(seat),
              chosen: chosen,
            );
        expect(_key(a), _key(b), reason: 'deterministic');
        simulationEngine.applyAction(state.copy(), a);
      }
      expect(searcher.searches, states.length);
      expect(searcher.rollouts, lessThanOrEqualTo(states.length * 24));
    }

    test('sharing answers between playouts does not change them', () async {
      for (final state in states) {
        final seat = state.currentSeat;
        final options = searchableActions(GameSnapshot.of(state), seat)!;
        final agent = testBots.build(seat);
        final actions = [
          for (final turn in options.turns.take(4))
            agent.playActionFor(GameSnapshot.of(state), turn),
        ];
        final random = Random(5);
        final deals = [
          for (var w = 0; w < 6; w++) dealUnseen(state, seat, random),
        ];
        // The same worlds twice: the second half is all known.
        deals.addAll([...deals]);
        var asked = 0;
        Future<List<List<double>>> leads({required bool random}) {
          asked = 0;
          return EndgameSearcher.rollOutWorlds(
            state,
            deals,
            actions,
            (seat) => _Counting(seat, () => asked++),
            randomAgents: random,
          );
        }

        final fresh = await leads(random: true);
        final freshAsked = asked;
        expect(await leads(random: false), fresh);
        expect(asked, lessThanOrEqualTo(freshAsked ~/ 2));
      }
    });

    test('full rollouts: legal, deterministic, within budget', () async {
      await checkLegalAndDeterministic(
        const EndgameSearch(maxCards: 14, maxActions: 10, halvingBudget: 24),
      );
    });

    test('truncated rollouts with a value net', () async {
      await checkLegalAndDeterministic(
        const EndgameSearch(
          maxCards: 14,
          maxActions: 10,
          halvingBudget: 24,
          leafAfter: 4,
          beliefWorlds: true,
        ),
        value: MlpLeafEvaluator(
          ValueModel(
            Mlp(layerSizes: [valueFeatureCount, 8, valueOutputCount], seed: 5),
          ),
        ),
      );
    });

    test('matched belief worlds: legal, deterministic', () async {
      await checkLegalAndDeterministic(
        const EndgameSearch(
          maxCards: 14,
          maxActions: 10,
          halvingBudget: 24,
          beliefWorlds: true,
          sampler: WorldSampler.matched,
        ),
        belief: BeliefModel(
          Mlp(layerSizes: [stateFeatureCount, 8, 56 * 3], seed: 4),
        ),
      );
    });

    test('structured belief worlds: legal, deterministic', () async {
      await checkLegalAndDeterministic(
        const EndgameSearch(
          maxCards: 14,
          maxActions: 10,
          halvingBudget: 24,
          beliefWorlds: true,
          sampler: WorldSampler.structured,
        ),
        belief: BeliefModel(
          Mlp(
            layerSizes: [
              stateFeatureCount,
              8,
              56 * 3 + BeliefStructure.outputCount,
            ],
            seed: 4,
          ),
        ),
      );
    });

    test('truncated rollouts with the value transformer', () async {
      await checkLegalAndDeterministic(
        const EndgameSearch(
          maxCards: 14,
          maxActions: 10,
          halvingBudget: 24,
          leafAfter: 4,
        ),
        value: loadLeafEvaluator(
          File('test/fixtures/value_transformer_test_net.safetensors')
              .readAsBytesSync(),
        ),
      );
    });
  });

  test('a playout to a leaf stops at a turn of the running round', () async {
    final engine = GameEngine(random: Random(3));
    final state = (await _states(engine, 1, minActions: 1)).single;
    final agents = [for (var seat = 0; seat < 4; seat++) testBots.build(seat)];
    final leaf = state.copy();
    await playOutToLeaf(leaf, agents, leafAfter: 2);
    expect(leaf.score.roundComplete, isFalse);
    expect(leaf.roundLog.length, state.roundLog.length + 2);
    expect(leaf.hands[leaf.currentSeat], isNotEmpty);
    final full = state.copy();
    final lead = await playOutRound(full, agents);
    expect(full.score.roundComplete, isTrue);
    expect(lead, full.score.teamOneRound - full.score.teamTwoRound);
  });
}
