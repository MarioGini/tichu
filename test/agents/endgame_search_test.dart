import 'dart:io';
import 'dart:math';

import 'package:flutter_test/flutter_test.dart';
import 'package:tichu/agents/agent_decisions.dart';
import 'package:tichu/agents/bot_agent.dart';
import 'package:tichu/agents/bot_config.dart';
import 'package:tichu/agents/bot_turn_rules.dart';
import 'package:tichu/agents/card_knowledge.dart';
import 'package:tichu/agents/endgame_search.dart';
import 'package:tichu/agents/leaf_evaluator.dart';
import 'package:tichu/agents/player_agent.dart';
import 'package:tichu/game/engine.dart';
import 'package:tichu/game/game_actions.dart';
import 'package:tichu/game/game_snapshot.dart';
import 'package:tichu/game/game_types.dart';
import 'package:tichu/game/turn/hand.dart';
import 'package:tichu/game/turn/tichu_data.dart';
import 'package:tichu/services/local/search_workers_io.dart';

import '../utils/cards.dart';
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
AgentFactory _rolloutFactory(BotConfig config) =>
    (seat) => config.build(seat);

BotAgent _searchingBot(int seat) =>
    testBots.withEndgameSearch(_search).build(seat);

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
  final agents = [for (var seat = 0; seat < 4; seat++) testBots.build(seat)];
  var steps = 0;
  Future<void> run() async {
    while (out.length < n && steps++ < 20000) {
      if (state.score.roundComplete) {
        engine.startNewRound(state);
        continue;
      }
      final request = AgentDecisions.next(state);
      if (request == null) fail('no pending decision');
      final snap = GameSnapshot.of(state);
      if (request.decision == Decision.turn) {
        final hand = state.hands[request.seat];
        final options = searchableActions(snap, request.seat);
        if (hand.length <= 5 &&
            options != null &&
            options.turns.length + (options.canPass ? 1 : 0) >= 2 &&
            steps.isEven) {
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
  }

  return (out, run);
}

/// [state] with the other hands dealt by [dealUnseen].
GameEngineState _redeal(
  GameEngineState state,
  int seat,
  Random random, {
  List<List<double>>? holders,
}) {
  final world = state.copy();
  final deal = dealUnseen(state, seat, random, holders: holders);
  for (var other = 0; other < 4; other++) {
    world.hands[other] = deal[other];
  }
  return world;
}

void main() {
  group('EndgameSearcher', () {
    late List<GameEngineState> states;
    late GameEngine engine;

    setUpAll(() async {
      engine = GameEngine(random: Random(7));
      final (out, run) = _endgameStates(engine, 12);
      await run();
      states = out;
      expect(states.length, 12);
    });

    test(
      'returns a legal action, deterministically, without recursion',
      () async {
        var rolloutAgents = 0;
        PlayerAgent factory(int seat) {
          rolloutAgents++;
          // Rollout bots carry a search config too: only the searcher runs a
          // search, and it never calls itself from a rollout.
          return _searchingBot(seat);
        }

        final searcher = EndgameSearcher(rolloutAgent: factory);
        for (final state in states) {
          final seat = state.currentSeat;
          final agent = _searchingBot(seat);
          final snapshot = GameSnapshot.of(state);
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
            agent: _searchingBot(seat),
            chosen: chosen,
          );
          expect(_key(a), _key(b), reason: 'deterministic');

          final options = searchableActions(snapshot, seat)!;
          if (a is PassAction) {
            expect(options.canPass, isTrue);
          } else {
            final cards = Hand((a as PlayTurnAction).cards);
            expect(options.turns.any((t) => Hand(t.cards) == cards), isTrue);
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
        final seat = state.currentSeat;
        final agent = searching.build(seat);
        final chosen = await agent.selectTurn(GameSnapshot.of(state));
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
      final seat = state.currentSeat;
      final seed = EndgameSearcher.searchSeed(state, seat);
      expect(EndgameSearcher.searchSeed(state.copy(), seat), seed);
      // Swapping hidden cards between two other players keeps the seed.
      final swapped = state.copy();
      final others = [
        for (var other = 0; other < 4; other++)
          if (other != seat && swapped.hands[other].isNotEmpty) other,
      ];
      if (others.length >= 2) {
        final [i, j, ...] = others;
        final a = swapped.hands[i];
        final b = swapped.hands[j];
        swapped.hands[i] = a - Hand([a.first]) | Hand([b.first]);
        swapped.hands[j] = b - Hand([b.first]) | Hand([a.first]);
        expect(EndgameSearcher.searchSeed(swapped, seat), seed);
      }
    });

    test('re-deals keep the decider hand and every hand size', () {
      for (final state in states) {
        final seat = state.currentSeat;
        final world = _redeal(state, seat, Random(1));
        expect(world.hands[seat], state.hands[seat]);
        final unseen = <String>[];
        final redealt = <String>[];
        for (var other = 0; other < 4; other++) {
          expect(world.hands[other].length, state.hands[other].length);
          if (other == seat) continue;
          unseen.addAll(state.hands[other].map(_card));
          redealt.addAll(world.hands[other].map(_card));
        }
        expect(redealt..sort(), unseen..sort());
      }
    });

    test('belief re-deals keep the hand sizes and follow the holders', () {
      var withBelief = 0;
      var uniform = 0;
      var trials = 0;
      for (final state in states) {
        final seat = state.currentSeat;
        final partner = (seat + 2) % 4;
        if (state.hands[partner].isEmpty) continue;
        // One unseen card the partner does not hold; the belief says he does.
        final others = [
          for (final opponent in [(seat + 1) % 4, (seat + 3) % 4])
            ...state.hands[opponent],
        ];
        if (others.isEmpty) continue;
        final card = others.first;
        final holders = List.generate(56, (_) => [1 / 3, 1 / 3, 1 / 3]);
        holders[cardSlot(card)] = [0.01, 0.98, 0.01];
        for (var k = 0; k < 20; k++) {
          final world = _redeal(state, seat, Random(k), holders: holders);
          expect(world.hands[seat], state.hands[seat]);
          for (var other = 0; other < 4; other++) {
            expect(world.hands[other].length, state.hands[other].length);
          }
          if (world.hands[partner].any((c) => _card(c) == _card(card))) {
            withBelief++;
          }
          final flat = _redeal(state, seat, Random(k));
          if (flat.hands[partner].any((c) => _card(c) == _card(card))) {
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
        rolloutAgent: (_) {
          fail('no rollout expected');
        },
      );
      final state = engine.createGame(gameId: 'start', players: _players);
      final agent = _searchingBot(0);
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
    ? 'play ${ranks(Hand(a.cards))} ${a.inputWish}'
    : a.runtimeType.toString();
