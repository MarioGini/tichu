import 'dart:io';
import 'dart:math';

import 'package:flutter_test/flutter_test.dart';
import 'package:tichu/agents/bot_agent.dart';
import 'package:tichu/agents/bot_config.dart';
import 'package:tichu/agents/bot_turn_rules.dart';
import 'package:tichu/agents/card_knowledge.dart';
import 'package:tichu/agents/endgame_search.dart';
import 'package:tichu/agents/leaf_evaluator.dart';
import 'package:tichu/game/agent_decisions.dart';
import 'package:tichu/game/engine.dart';
import 'package:tichu/game/game_actions.dart';
import 'package:tichu/game/game_types.dart';
import 'package:tichu/game/player_agent.dart';
import 'package:tichu/game/turn/engine/engine_impl.dart';
import 'package:tichu/game/turn/tichu_data.dart';
import 'package:tichu/services/local/search_workers_io.dart';

import '../utils/test_bots.dart';

const _search = EndgameSearch(halvingBudget: 24);

const _players = [
  GamePlayer(id: 'p1', name: 'P1', seat: 0, type: PlayerType.automated),
  GamePlayer(id: 'p2', name: 'P2', seat: 1, type: PlayerType.automated),
  GamePlayer(id: 'p3', name: 'P3', seat: 2, type: PlayerType.automated),
  GamePlayer(id: 'p4', name: 'P4', seat: 3, type: PlayerType.automated),
];

/// Rollout bots of [config]; top level, so the closure captures only the
/// config (it is sent to isolates).
PlayerAgent Function(String, int) _rolloutFactory(BotConfig config) =>
    (id, _) => config.build(id);

BotAgent _searchingBot(String id) =>
    testBots.withEndgameSearch(_search).build(id);

/// Plays games of [testBots] and collects on-turn endgame decisions the search
/// applies to (<= 5 cards, >= 2 actions, no finishing move).
(List<GameEngineState>, Future<void> Function()) _endgameStates(
  GameEngine engine,
  int n,
) {
  final out = <GameEngineState>[];
  final state = engine.createGame(
    gameId: 'endgame_test',
    players: _players,
    targetScore: 100000,
  );
  engine.startGame(state);
  final agents = {for (final p in _players) p.id: testBots.build(p.id)};
  var steps = 0;
  Future<void> run() async {
    while (out.length < n && steps++ < 20000) {
      if (state.scoreTracker.state.roundComplete) {
        engine.startNewRound(state);
        continue;
      }
      final request = AgentDecisions.next(engine, state);
      if (request == null) fail('no pending decision');
      final snap = engine.buildSnapshot(state);
      if (request is TurnRequest) {
        final hand = state.hands[request.playerId]!;
        final options = searchableActions(snap, request.playerId);
        if (hand.length <= 5 &&
            options != null &&
            options.turns.length + (options.canPass ? 1 : 0) >= 2 &&
            steps.isEven) {
          out.add(state.copy());
        }
      }
      final action = await AgentDecisions.resolve(
        request,
        agents[request.playerId]!,
        snap,
        state,
      );
      if (action != null) engine.applyAction(state, action);
    }
  }

  return (out, run);
}

/// [state] with the other hands dealt by [dealUnseen].
GameEngineState _redeal(
  GameEngineState state,
  String id,
  Random random, {
  List<List<double>>? holders,
}) {
  final world = state.copy();
  dealUnseen(
    state,
    id,
    random,
    holders: holders,
  ).forEach((other, hand) => world.hands[other] = hand);
  return world;
}

void main() {
  group('EndgameSearcher', () {
    late List<GameEngineState> states;
    late GameEngine engine;

    setUpAll(() async {
      engine = GameEngineImpl(random: Random(7));
      final (out, run) = _endgameStates(engine, 12);
      await run();
      states = out;
      expect(states.length, 12);
    });

    test(
      'returns a legal action, deterministically, without recursion',
      () async {
        var rolloutAgents = 0;
        PlayerAgent factory(String id, int _) {
          rolloutAgents++;
          // Rollout bots carry a search config too: only the searcher runs a
          // search, and it never calls itself from a rollout.
          return _searchingBot(id);
        }

        final searcher = EndgameSearcher(rolloutAgent: factory);
        for (final state in states) {
          final id = state.players[state.currentPlayerIndex].id;
          final agent = _searchingBot(id);
          final snapshot = engine.buildSnapshot(state);
          final chosen = await agent.selectTurn(snapshot);
          final before = searcher.searches;
          final a = await searcher.refine(
            state: state,
            agent: agent,
            chosen: chosen,
          );
          expect(searcher.searches, before + 1);
          final b = await EndgameSearcher(rolloutAgent: factory).refine(
            state: state.copy(),
            agent: _searchingBot(id),
            chosen: chosen,
          );
          expect(_key(a), _key(b), reason: 'deterministic');

          final options = searchableActions(snapshot, id)!;
          if (a is PassAction) {
            expect(options.canPass, isTrue);
          } else {
            final key = EndgameSearcher.slotKey((a as PlayTurnAction).cards);
            expect(
              options.turns.any((t) => EndgameSearcher.slotKey(t.cards) == key),
              isTrue,
            );
          }
          // The engine accepts it.
          engine.applyAction(state.copy(), a);
        }
        expect(rolloutAgents, greaterThan(0));
        // At most the budget per searched decision, four fresh bots each.
        expect(
          rolloutAgents,
          lessThanOrEqualTo(2 * states.length * _search.halvingBudget * 4),
        );
      },
    );

    /// Serial and worker-isolate searches with [search] (and [value])
    /// refine the first states to the same moves.
    Future<void> expectWorkersMatch(
      EndgameSearch search, {
      LeafEvaluator? value,
    }) async {
      final config = BotConfig(
        play: LoadedNet.fromBytes(
          File('assets/bots/tichu_q_ppo3.safetensors').readAsBytesSync(),
        ),
        simdInference: true,
      );
      final searching = config.withEndgameSearch(search);
      final serial = EndgameSearcher(
        rolloutAgent: _rolloutFactory(config),
        value: value,
      );
      final workers = IsolateRolloutWorkers(
        _rolloutFactory(config),
        3,
        value: value,
      );
      addTearDown(workers.close);
      final parallel = EndgameSearcher(
        rolloutAgent: _rolloutFactory(config),
        value: value,
        workers: workers,
      );
      for (final state in states.take(4)) {
        final id = state.players[state.currentPlayerIndex].id;
        final agent = searching.build(id);
        final chosen = await agent.selectTurn(engine.buildSnapshot(state));
        final a = await serial.refine(
          state: state.copy(),
          agent: agent,
          chosen: chosen,
        );
        final b = await parallel.refine(
          state: state.copy(),
          agent: agent,
          chosen: chosen,
        );
        expect(_key(b), _key(a));
      }
      expect(parallel.rollouts, serial.rollouts);
      expect(serial.rollouts, greaterThan(0));
    }

    test(
      'worker isolates give the same moves',
      () => expectWorkersMatch(_search),
    );

    test(
      'halving, net prior and value transformer: workers give the same moves',
      () => expectWorkersMatch(
        _search.copyWith(priorWeight: 1, minZ: 1, leafAfter: 4),
        value: loadLeafEvaluator(
          File('test/fixtures/value_transformer_test_net.safetensors')
              .readAsBytesSync(),
        ),
      ),
    );

    test('the seed depends only on what the decider knows', () {
      final state = states.first;
      final id = state.players[state.currentPlayerIndex].id;
      final seed = EndgameSearcher.searchSeed(state, id);
      expect(EndgameSearcher.searchSeed(state.copy(), id), seed);
      // Swapping hidden cards between two other players keeps the seed.
      final swapped = state.copy();
      final others = [
        for (final p in swapped.players)
          if (p.id != id && swapped.hands[p.id]!.isNotEmpty) p.id,
      ];
      if (others.length >= 2) {
        final a = swapped.hands[others[0]]!;
        final b = swapped.hands[others[1]]!;
        final t = a.first;
        a[0] = b.first;
        b[0] = t;
        expect(EndgameSearcher.searchSeed(swapped, id), seed);
      }
    });

    test('re-deals keep the decider hand and every hand size', () {
      for (final state in states) {
        final id = state.players[state.currentPlayerIndex].id;
        final world = _redeal(state, id, Random(1));
        expect(world.hands[id], state.hands[id]);
        final unseen = <String>[];
        final redealt = <String>[];
        for (final p in state.players) {
          expect(world.hands[p.id]!.length, state.hands[p.id]!.length);
          if (p.id == id) continue;
          unseen.addAll(state.hands[p.id]!.map(_card));
          redealt.addAll(world.hands[p.id]!.map(_card));
        }
        expect(redealt..sort(), unseen..sort());
      }
    });

    test('belief re-deals keep the hand sizes and follow the holders', () {
      var withBelief = 0;
      var uniform = 0;
      var trials = 0;
      for (final state in states) {
        final id = state.players[state.currentPlayerIndex].id;
        final me = state.players.firstWhere((p) => p.id == id);
        final partner = state.players
            .firstWhere((p) => p.seat == (me.seat + 2) % 4)
            .id;
        if (state.hands[partner]!.isEmpty) continue;
        // One unseen card the partner does not hold; the belief says he does.
        final others = [
          for (final p in state.players)
            if (p.id != id && p.id != partner) ...state.hands[p.id]!,
        ];
        if (others.isEmpty) continue;
        final card = others.first;
        final holders = List.generate(56, (_) => [1 / 3, 1 / 3, 1 / 3]);
        holders[cardSlot(card)] = [0.01, 0.98, 0.01];
        for (var k = 0; k < 20; k++) {
          final world = _redeal(state, id, Random(k), holders: holders);
          expect(world.hands[id], state.hands[id]);
          for (final p in state.players) {
            expect(world.hands[p.id]!.length, state.hands[p.id]!.length);
          }
          if (world.hands[partner]!.any((c) => _card(c) == _card(card))) {
            withBelief++;
          }
          final flat = _redeal(state, id, Random(k));
          if (flat.hands[partner]!.any((c) => _card(c) == _card(card))) {
            uniform++;
          }
          trials++;
        }
      }
      expect(trials, greaterThan(0));
      expect(withBelief, greaterThan(uniform + trials ~/ 5));
    });

    test('skips decisions outside the endgame', () async {
      final searcher = EndgameSearcher(
        rolloutAgent: (id, _) {
          fail('no rollout expected');
        },
      );
      final state = engine.createGame(gameId: 'start', players: _players);
      engine.startGame(state);
      final agent = _searchingBot('p1');
      const chosen = PassAction(playerId: 'p1');
      expect(
        await searcher.refine(state: state, agent: agent, chosen: chosen),
        same(chosen),
      );
      expect(searcher.searches, 0);
    });
  });
}

String _card(Card c) => '${c.face.name}-${c.color.name}';

String _key(GameAction a) => a is PlayTurnAction
    ? 'play ${EndgameSearcher.slotKey(a.cards)} ${a.inputWish}'
    : a.runtimeType.toString();
