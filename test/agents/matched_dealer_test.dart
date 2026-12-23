import 'dart:io';
import 'dart:math';

import 'package:flutter_test/flutter_test.dart';
import 'package:tichu/agents/endgame_search.dart';
import 'package:tichu/agents/matched_dealer.dart';
import 'package:tichu/agents/nn/belief_model.dart';
import 'package:tichu/agents/nn/feature_encoder.dart';
import 'package:tichu/agents/nn/mlp.dart';
import 'package:tichu/agents/shipped_bots.dart';
import 'package:tichu/game/agent_decisions.dart';
import 'package:tichu/game/engine.dart';
import 'package:tichu/game/game_types.dart';
import 'package:tichu/game/turn/engine/engine_impl.dart';
import 'package:tichu/game/turn/tichu_data.dart';

import '../utils/test_bots.dart';

const _players = [
  GamePlayer(id: 'p1', name: 'P1', seat: 0, type: PlayerType.automated),
  GamePlayer(id: 'p2', name: 'P2', seat: 1, type: PlayerType.automated),
  GamePlayer(id: 'p3', name: 'P3', seat: 2, type: PlayerType.automated),
  GamePlayer(id: 'p4', name: 'P4', seat: 3, type: PlayerType.automated),
];

/// On-turn states of self-play games, one per actor hand size in [sizes].
Future<List<GameEngineState>> _states(Set<int> sizes) async {
  final engine = GameEngineImpl(random: Random(11));
  final state = engine.createGame(
    gameId: 'dealer_test',
    players: _players,
    targetScore: 100000,
  );
  engine.startGame(state);
  final agents = {for (final p in _players) p.id: testBots.build(p.id)};
  final out = <GameEngineState>[];
  final todo = {...sizes};
  for (var steps = 0; todo.isNotEmpty && steps < 20000; steps++) {
    if (state.scoreTracker.state.roundComplete) {
      engine.startNewRound(state);
      continue;
    }
    final request = AgentDecisions.next(engine, state)!;
    final snap = engine.buildSnapshot(state);
    if (request is TurnRequest) {
      final size = state.hands[request.playerId]!.length;
      final others = state.players.where(
        (p) => p.id != request.playerId && state.hands[p.id]!.isNotEmpty,
      );
      if (others.length == 3 && todo.remove(size)) out.add(state.copy());
    }
    final action = await AgentDecisions.resolve(
      request,
      agents[request.playerId]!,
      snap,
      state,
    );
    if (action != null) engine.applyAction(state, action);
  }
  return out;
}

/// Each pool card's frequency with each player over [n] deals, `[i][k]`
/// with k the belief's column (0 left, 1 partner, 2 right).
List<List<double>> _frequencies(
  UnseenCards unseen,
  int n,
  Deal Function(Random random) deal,
) {
  final index = {for (final (i, c) in unseen.pool.indexed) cardSlot(c): i};
  final counts = [for (final _ in unseen.pool) List<double>.filled(3, 0)];
  final random = Random(5);
  for (var t = 0; t < n; t++) {
    deal(random).forEach((id, hand) {
      for (final c in hand) {
        final i = index[cardSlot(c)];
        if (i != null) counts[i][unseen.relative[id]!] += 1 / n;
      }
    });
  }
  return counts;
}

/// The belief for each pool card over the players with room, normalized.
List<List<double>> _belief(UnseenCards unseen, List<List<double>> holders) => [
  for (final c in unseen.pool)
    () {
      final row = [
        for (var k = 0; k < 3; k++)
          if (unseen.others.any(
            (id) => unseen.relative[id] == k && unseen.room[id]! > 0,
          ))
            holders[cardSlot(c)][k] + 1e-3
          else
            0.0,
      ];
      final z = row.reduce((a, b) => a + b);
      return [for (final x in row) x / z];
    }(),
];

/// The dealer's target in the belief's columns.
List<List<double>> _target(MatchedDealer dealer) {
  final ids = [
    for (final id in dealer.unseen.others)
      if (dealer.unseen.room[id]! > 0) id,
  ];
  return [
    for (final row in dealer.target)
      () {
        final out = [0.0, 0.0, 0.0];
        for (final (j, id) in ids.indexed) {
          out[dealer.unseen.relative[id]!] = row[j];
        }
        return out;
      }(),
  ];
}

(double, double) _error(List<List<double>> a, List<List<double>> b) {
  var sum = 0.0;
  var worst = 0.0;
  var count = 0;
  for (var i = 0; i < a.length; i++) {
    for (var k = 0; k < 3; k++) {
      final d = (a[i][k] - b[i][k]).abs();
      sum += d;
      worst = max(worst, d);
      count++;
    }
  }
  return (sum / count, worst);
}

void main() {
  late List<GameEngineState> states;
  late BeliefModel belief;

  setUpAll(() async {
    states = await _states({14, 12, 10, 8, 6, 4});
    expect(states, hasLength(6));
    belief = BeliefModel.fromSafetensorsBytes(
      File(ShippedBots.beliefAsset).readAsBytesSync(),
    );
  });

  test('the fit keeps the hand sizes and matches the target exactly', () {
    for (final state in states) {
      final id = state.players[state.currentPlayerIndex].id;
      final holders = belief.holderProbabilities(
        GameEngineImpl().buildSnapshot(state),
        id,
      );
      final dealer = MatchedDealer(state, id, holders);
      expect(dealer.fitError, lessThan(1e-3));
      final target = _target(dealer);
      for (final row in target) {
        expect(row.reduce((a, b) => a + b), closeTo(1, 1e-9));
      }
      for (final other in dealer.unseen.others) {
        final k = dealer.unseen.relative[other]!;
        expect(
          target.fold<double>(0, (s, row) => s + row[k]),
          closeTo(dealer.unseen.room[other]!, 1e-6),
        );
      }
      final (mean, worst) = _error([
        for (final row in dealer.marginals())
          () {
            final out = [0.0, 0.0, 0.0];
            final ids = [
              for (final o in dealer.unseen.others)
                if (dealer.unseen.room[o]! > 0) o,
            ];
            for (final (j, o) in ids.indexed) {
              out[dealer.unseen.relative[o]!] = row[j];
            }
            return out;
          }(),
      ], target);
      expect(mean, lessThan(1e-4));
      expect(worst, lessThan(1e-3));
      final random = Random(3);
      for (var t = 0; t < 50; t++) {
        final deal = dealUnseen(state, id, random, dealer: dealer);
        final dealt = <String>[];
        final unseen = <String>[];
        for (final p in state.players) {
          if (p.id == id) {
            expect(deal.containsKey(id), isFalse);
            continue;
          }
          expect(
            deal[p.id] ?? const <Card>[],
            hasLength(state.hands[p.id]!.length),
          );
          dealt.addAll((deal[p.id] ?? const <Card>[]).map(_name));
          unseen.addAll(state.hands[p.id]!.map(_name));
        }
        expect(dealt..sort(), unseen..sort());
      }
    }
  });

  test('the same seed deals the same worlds', () {
    final state = states.first;
    final id = state.players[state.currentPlayerIndex].id;
    final holders = belief.holderProbabilities(
      GameEngineImpl().buildSnapshot(state),
      id,
    );
    final a = MatchedDealer(state, id, holders).deal(Random(9));
    final b = MatchedDealer(state.copy(), id, holders).deal(Random(9));
    for (final id in a.keys) {
      expect(a[id]!.map(_name), b[id]!.map(_name));
    }
  });

  test('matched deals follow the fitted belief, sequential ones do not', () {
    // Measured (30000 deals, mean / worst |frequency - target| over the
    // pool cards and players): sequential 0.007-0.018 / 0.020-0.060,
    // matched 0.002 / 0.005-0.010 (sampling noise), both measured with
    // belief v1, whose own marginals missed the hand sizes by up to 1.4
    // cards per player (0.013-0.057 / 0.03-0.11 from the raw belief).
    const n = 10000;
    final rows = <String>[];
    var seqTarget = 0.0;
    var matchedTarget = 0.0;
    for (final state in states) {
      final id = state.players[state.currentPlayerIndex].id;
      final holders = belief.holderProbabilities(
        GameEngineImpl().buildSnapshot(state),
        id,
      );
      final dealer = MatchedDealer(state, id, holders);
      final unseen = dealer.unseen;
      final target = _target(dealer);
      final matched = _frequencies(unseen, n, dealer.deal);
      final seq = _frequencies(
        unseen,
        n,
        (r) => dealUnseen(state, id, r, holders: holders),
      );
      final (st, stw) = _error(seq, target);
      final (mt, mtw) = _error(matched, target);
      final (bt, btw) = _error(_belief(unseen, holders), target);
      rows.add(
        'hand ${state.hands[id]!.length} pool ${unseen.pool.length}: '
        'sequential ${st.toStringAsFixed(3)}/${stw.toStringAsFixed(3)} '
        'matched ${mt.toStringAsFixed(3)}/${mtw.toStringAsFixed(3)} '
        'belief ${bt.toStringAsFixed(3)}/${btw.toStringAsFixed(3)}',
      );
      seqTarget += st;
      matchedTarget += mt;
      // Noise of 10000 deals: about 0.004 per frequency on average.
      expect(mt, lessThan(0.006));
      expect(mtw, lessThan(0.025));
    }
    printOnFailure(rows.join('\n'));
    expect(seqTarget, greaterThan(2 * matchedTarget));
  });

  test('handStructure finds bombs and counts high cards', () {
    Card c(CardFace face, CardColor colour) => Card(face, colour);
    final four = [
      for (final colour in [
        CardColor.black,
        CardColor.blue,
        CardColor.green,
        CardColor.red,
      ])
        c(CardFace.seven, colour),
      c(CardFace.ace, CardColor.red),
      Card(CardFace.dragon, CardColor.special),
    ];
    expect(handStructure(four), (true, false, 2));
    final flush = [
      for (final face in [
        CardFace.ten,
        CardFace.jack,
        CardFace.queen,
        CardFace.king,
        CardFace.ace,
      ])
        c(face, CardColor.green),
      Card(CardFace.phoenix, CardColor.special),
    ];
    expect(handStructure(flush), (false, true, 2));
    expect(handStructure(flush.sublist(1)), (false, false, 2));
    expect(
      handStructure([...flush.sublist(0, 4), c(CardFace.ace, CardColor.red)]),
      (false, false, 1),
    );
  });

  test('the structure filter moves the features to the heads', () {
    // Heads that a tilted deal distribution realizes (the dealer's deals
    // weighted by 3^(partner's high cards) and x4 for a four of a kind on
    // the left), so the features are consistent with each other: the
    // accepted deals follow them.
    final state = states.first;
    final id = state.players[state.currentPlayerIndex].id;
    final holders = belief.holderProbabilities(
      GameEngineImpl().buildSnapshot(state),
      id,
    );
    final dealer = MatchedDealer(state, id, holders);
    final rel = dealer.unseen.relative;
    double tilt(Deal deal) {
      var w = 1.0;
      deal.forEach((o, hand) {
        final (four, _, high) = handStructure(hand);
        if (rel[o] == 1) w *= pow(3, high);
        if (rel[o] == 0 && four) w *= 4;
      });
      return w;
    }

    final random = Random(8);
    final pool = [for (var t = 0; t < 20000; t++) dealer.deal(random)];
    final weights = [for (final d in pool) tilt(d)];
    final target = _weighted(dealer, pool, weights);
    final structure = BeliefStructure(
      fourOfAKind: target.$1,
      straightFlush: target.$2,
      highCards: target.$3,
    );
    // Many probes: with 1024 the factors' sampling noise alone can move a
    // feature by 0.07.
    final filter = StructureFilter(dealer, structure, Random(2), probes: 16384);
    expect(filter.acceptance, greaterThan(0.05));
    const n = 4000;
    final before = _features(dealer, n, dealer.deal, random);
    final after = _features(
      dealer,
      n,
      (r) => dealUnseen(
        state,
        id,
        r,
        dealer: dealer,
        accept: filter.accept,
        tries: 10000,
      ),
      random,
    );
    printOnFailure('target $target\nbefore $before\nafter $after');
    double distance((List<double>, List<double>, List<List<double>>) a) {
      var d = 0.0;
      for (var k = 0; k < 3; k++) {
        d = max(d, (a.$1[k] - target.$1[k]).abs());
        for (var v = 0; v < 7; v++) {
          d = max(d, (a.$3[k][v] - target.$3[k][v]).abs());
        }
      }
      return d;
    }

    expect(distance(before), greaterThan(0.1));
    expect(distance(after), lessThan(0.03));
  });

  test('heads equal to the dealer rates leave the deals alone', () {
    final state = states[2];
    final id = state.players[state.currentPlayerIndex].id;
    final holders = belief.holderProbabilities(
      GameEngineImpl().buildSnapshot(state),
      id,
    );
    final dealer = MatchedDealer(state, id, holders);
    final (four, flush, high) = _features(dealer, 4000, dealer.deal, Random(4));
    final filter = StructureFilter(
      dealer,
      BeliefStructure(fourOfAKind: four, straightFlush: flush, highCards: high),
      Random(2),
      probes: 1024,
    );
    expect(filter.acceptance, greaterThan(0.5));
  });

  test('whole hands fill every hand and keep the cards passed on', () {
    final belief = BeliefModel.fromSafetensorsBytes(
      File(ShippedBots.beliefAsset).readAsBytesSync(),
    );
    for (final state in states) {
      final id = state.players[state.currentPlayerIndex].id;
      final unseen = UnseenCards.of(state, id);
      final snapshot = GameEngineImpl().buildSnapshot(state);
      final dealer = belief.handDealer!(snapshot, id, unseen);
      final hidden = {
        ...unseen.pool.map(cardSlot),
        for (final cards in unseen.pinned.values) ...cards.map(cardSlot),
      };
      final random = Random(1);
      for (var i = 0; i < 20; i++) {
        final deal = dealer.deal(random);
        expect({for (final hand in deal.values) ...hand.map(cardSlot)}, hidden);
        expect(deal.keys, unorderedEquals(unseen.others));
        for (final MapEntry(key: other, value: hand) in deal.entries) {
          expect(hand, hasLength(state.hands[other]!.length));
          expect(hand, containsAll(unseen.pinned[other] ?? const <Card>[]));
        }
      }
    }
  });

  test('a belief net with structure heads predicts them', () {
    final state = states.first;
    final id = state.players[state.currentPlayerIndex].id;
    final snapshot = GameEngineImpl().buildSnapshot(state);
    final plain = BeliefModel(
      Mlp(layerSizes: [stateFeatureCount, 8, 56 * 3], seed: 1),
    );
    expect(plain.hasStructure, isFalse);
    expect(plain.predict(snapshot, id).$2, isNull);
    final heads = BeliefModel(
      Mlp(
        layerSizes: [
          stateFeatureCount,
          8,
          56 * 3 + BeliefStructure.outputCount,
        ],
        seed: 1,
      ),
    );
    expect(heads.hasStructure, isTrue);
    final (holders, structure) = heads.predict(snapshot, id);
    expect(holders, hasLength(56));
    expect(structure, isNotNull);
    for (var k = 0; k < 3; k++) {
      expect(structure!.fourOfAKind[k], inInclusiveRange(0, 1));
      expect(structure.straightFlush[k], inInclusiveRange(0, 1));
      expect(structure.highCards[k], hasLength(7));
      expect(structure.highCards[k].reduce((a, b) => a + b), closeTo(1, 1e-6));
    }
  });
}

String _name(Card c) => '${c.face.name}-${c.color.name}';

/// Per belief column: the share of [n] deals in which that player holds a
/// four of a kind, a straight flush, and the distribution of their
/// high-card count.
(List<double>, List<double>, List<List<double>>) _features(
  MatchedDealer dealer,
  int n,
  Deal Function(Random random) deal,
  Random random,
) {
  final four = [0.0, 0.0, 0.0];
  final flush = [0.0, 0.0, 0.0];
  final high = [for (var k = 0; k < 3; k++) List<double>.filled(7, 0)];
  for (var t = 0; t < n; t++) {
    deal(random).forEach((id, hand) {
      final k = dealer.unseen.relative[id]!;
      final (f, s, h) = handStructure(hand);
      if (f) four[k] += 1 / n;
      if (s) flush[k] += 1 / n;
      high[k][h] += 1 / n;
    });
  }
  return (four, flush, high);
}

/// [_features] of [deals] weighted by [weights].
(List<double>, List<double>, List<List<double>>) _weighted(
  MatchedDealer dealer,
  List<Deal> deals,
  List<double> weights,
) {
  final total = weights.reduce((a, b) => a + b);
  final four = [0.0, 0.0, 0.0];
  final flush = [0.0, 0.0, 0.0];
  final high = [for (var k = 0; k < 3; k++) List<double>.filled(7, 0)];
  for (final (i, deal) in deals.indexed) {
    final w = weights[i] / total;
    deal.forEach((id, hand) {
      final k = dealer.unseen.relative[id]!;
      final (f, s, h) = handStructure(hand);
      if (f) four[k] += w;
      if (s) flush[k] += w;
      high[k][h] += w;
    });
  }
  return (four, flush, high);
}
