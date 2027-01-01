import 'dart:io';
import 'dart:math';

import 'package:flutter_test/flutter_test.dart';
import 'package:tichu/agents/agent_decisions.dart';
import 'package:tichu/agents/endgame_search.dart';
import 'package:tichu/agents/matched_dealer.dart';
import 'package:tichu/agents/nn/belief_model.dart';
import 'package:tichu/agents/nn/feature_encoder.dart';
import 'package:tichu/agents/nn/mlp.dart';
import 'package:tichu/agents/shipped_bots.dart';
import 'package:tichu/game/engine.dart';
import 'package:tichu/game/game_snapshot.dart';
import 'package:tichu/game/game_types.dart';
import 'package:tichu/game/turn/hand.dart';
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
  final engine = GameEngine(random: Random(11));
  final state = engine.createGame(
    gameId: 'dealer_test',
    players: _players,
    targetScore: 100000,
  );
  final agents = [for (var seat = 0; seat < 4; seat++) testBots.build(seat)];
  final out = <GameEngineState>[];
  final todo = {...sizes};
  for (var steps = 0; todo.isNotEmpty && steps < 20000; steps++) {
    if (state.score.roundComplete) {
      engine.startNewRound(state);
      continue;
    }
    final request = AgentDecisions.next(state)!;
    final snap = GameSnapshot.of(state);
    if (request.decision == Decision.turn) {
      final size = state.hands[request.seat].length;
      if (state.hands.every((hand) => hand.isNotEmpty) && todo.remove(size)) {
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
    final dealt = deal(random);
    for (final seat in unseen.others) {
      for (final c in dealt[seat]) {
        final i = index[cardSlot(c)];
        if (i != null) counts[i][unseen.relative(seat)] += 1 / n;
      }
    }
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
            (seat) => unseen.relative(seat) == k && unseen.room[seat] > 0,
          ))
            holders[cardSlot(c)][k] + 1e-3
          else
            0.0,
      ];
      final z = row.reduce((a, b) => a + b);
      return [for (final x in row) x / z];
    }(),
];

/// [rows] of the dealer in the belief's columns.
List<List<double>> _columns(MatchedDealer dealer, List<List<double>> rows) {
  final seats = [
    for (final seat in dealer.unseen.others)
      if (dealer.unseen.room[seat] > 0) seat,
  ];
  return [
    for (final row in rows)
      () {
        final out = [0.0, 0.0, 0.0];
        for (final (j, seat) in seats.indexed) {
          out[dealer.unseen.relative(seat)] = row[j];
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
      final seat = state.currentSeat;
      final holders = belief.holderProbabilities(GameSnapshot.of(state), seat);
      final dealer = MatchedDealer(state, seat, holders);
      expect(dealer.fitError, lessThan(1e-3));
      final target = _columns(dealer, dealer.target);
      for (final row in target) {
        expect(row.reduce((a, b) => a + b), closeTo(1, 1e-9));
      }
      for (final other in dealer.unseen.others) {
        final k = dealer.unseen.relative(other);
        expect(
          target.fold<double>(0, (s, row) => s + row[k]),
          closeTo(dealer.unseen.room[other], 1e-6),
        );
      }
      final marginals = _columns(dealer, dealer.marginals());
      final (mean, worst) = _error(marginals, target);
      expect(mean, lessThan(1e-4));
      expect(worst, lessThan(1e-3));
      final random = Random(3);
      for (var t = 0; t < 50; t++) {
        final deal = dealUnseen(state, seat, random, dealer: dealer);
        final dealt = <String>[];
        final unseen = <String>[];
        expect(deal[seat], state.hands[seat]);
        for (var other = 0; other < 4; other++) {
          if (other == seat) continue;
          expect(deal[other], hasLength(state.hands[other].length));
          dealt.addAll(deal[other].map(_name));
          unseen.addAll(state.hands[other].map(_name));
        }
        expect(dealt..sort(), unseen..sort());
      }
    }
  });

  test('the same seed deals the same worlds', () {
    final state = states.first;
    final seat = state.currentSeat;
    final holders = belief.holderProbabilities(GameSnapshot.of(state), seat);
    final a = MatchedDealer(state, seat, holders).deal(Random(9));
    final b = MatchedDealer(state.copy(), seat, holders).deal(Random(9));
    for (var other = 0; other < 4; other++) {
      expect(a[other].map(_name), b[other].map(_name));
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
      final seat = state.currentSeat;
      final holders = belief.holderProbabilities(GameSnapshot.of(state), seat);
      final dealer = MatchedDealer(state, seat, holders);
      final unseen = dealer.unseen;
      final target = _columns(dealer, dealer.target);
      final matched = _frequencies(unseen, n, dealer.deal);
      final seq = _frequencies(
        unseen,
        n,
        (r) => dealUnseen(state, seat, r, holders: holders),
      );
      final (st, stw) = _error(seq, target);
      final (mt, mtw) = _error(matched, target);
      final (bt, btw) = _error(_belief(unseen, holders), target);
      rows.add(
        'hand ${state.hands[seat].length} pool ${unseen.pool.length}: '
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
    expect(handStructure(Hand(four)), (true, false, 2));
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
    expect(handStructure(Hand(flush)), (false, true, 2));
    expect(handStructure(Hand(flush.skip(1))), (false, false, 2));
    expect(
      handStructure(Hand([...flush.take(4), c(CardFace.ace, CardColor.red)])),
      (false, false, 1),
    );
  });

  test('the structure filter moves the features to the heads', () {
    // Heads that a tilted deal distribution realizes (the dealer's deals
    // weighted by 3^(partner's high cards) and x4 for a four of a kind on
    // the left), so the features are consistent with each other: the
    // accepted deals follow them.
    final state = states.first;
    final seat = state.currentSeat;
    final holders = belief.holderProbabilities(GameSnapshot.of(state), seat);
    final dealer = MatchedDealer(state, seat, holders);
    double tilt(Deal deal) {
      var w = 1.0;
      for (final other in dealer.unseen.others) {
        final (four, _, high) = handStructure(deal[other]);
        final relative = dealer.unseen.relative(other);
        if (relative == 1) w *= pow(3, high);
        if (relative == 0 && four) w *= 4;
      }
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
        seat,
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
    final seat = state.currentSeat;
    final holders = belief.holderProbabilities(GameSnapshot.of(state), seat);
    final dealer = MatchedDealer(state, seat, holders);
    final (four, flush, high) = _features(
      dealer,
      20000,
      dealer.deal,
      Random(4),
    );
    final filter = StructureFilter(
      dealer,
      BeliefStructure(fourOfAKind: four, straightFlush: flush, highCards: high),
      Random(2),
      // Fewer probes leave noise in the rates of rare bombs, and with it
      // factors away from 1.
      probes: 16384,
    );
    expect(filter.acceptance, greaterThan(0.5));
  });

  test('whole hands fill every hand and keep the cards passed on', () {
    final belief = BeliefModel.fromSafetensorsBytes(
      File(ShippedBots.beliefAsset).readAsBytesSync(),
    );
    for (final state in states) {
      final seat = state.currentSeat;
      final unseen = UnseenCards.of(state, seat);
      final snapshot = GameSnapshot.of(state);
      final dealer = belief.handDealer!(snapshot, seat, unseen);
      final hidden = {
        ...unseen.pool.map(cardSlot),
        for (final other in unseen.others) ...unseen.known[other].map(cardSlot),
      };
      final random = Random(1);
      for (var i = 0; i < 20; i++) {
        final deal = dealer.deal(random);
        expect(deal[seat], state.hands[seat]);
        expect({
          for (final other in unseen.others) ...deal[other].map(cardSlot),
        }, hidden);
        for (final other in unseen.others) {
          expect(deal[other], hasLength(state.hands[other].length));
          expect(deal[other], containsAll(unseen.known[other]));
        }
      }
    }
  });

  test('a belief net with structure heads predicts them', () {
    final state = states.first;
    final seat = state.currentSeat;
    final snapshot = GameSnapshot.of(state);
    final plain = BeliefModel(
      Mlp(layerSizes: [stateFeatureCount, 8, 56 * 3], seed: 1),
    );
    expect(plain.hasStructure, isFalse);
    expect(plain.predict(snapshot, seat).$2, isNull);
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
    final (holders, structure) = heads.predict(snapshot, seat);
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
    final dealt = deal(random);
    for (final seat in dealer.unseen.others) {
      final k = dealer.unseen.relative(seat);
      final (f, s, h) = handStructure(dealt[seat]);
      if (f) four[k] += 1 / n;
      if (s) flush[k] += 1 / n;
      high[k][h] += 1 / n;
    }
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
    for (final seat in dealer.unseen.others) {
      final k = dealer.unseen.relative(seat);
      final (f, s, h) = handStructure(deal[seat]);
      if (f) four[k] += w;
      if (s) flush[k] += w;
      high[k][h] += w;
    }
  }
  return (four, flush, high);
}
