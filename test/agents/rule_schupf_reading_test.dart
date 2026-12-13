import 'dart:math';

import 'package:flutter_test/flutter_test.dart';
import 'package:tichu/agents/endgame_search.dart';
import 'package:tichu/agents/partner_convention.dart';
import 'package:tichu/agents/rule_schupf_reading.dart';
import 'package:tichu/agents/rule_schupf_strategy.dart';
import 'package:tichu/agents/smart_ai_agent.dart';
import 'package:tichu/game/agent_decisions.dart';
import 'package:tichu/game/game_types.dart';
import 'package:tichu/game/turn/engine/engine_impl.dart';

const _players = [
  GamePlayer(id: 'p1', name: 'P1', seat: 0, type: PlayerType.automated),
  GamePlayer(id: 'p2', name: 'P2', seat: 1, type: PlayerType.automated),
  GamePlayer(id: 'p3', name: 'P3', seat: 2, type: PlayerType.automated),
  GamePlayer(id: 'p4', name: 'P4', seat: 3, type: PlayerType.automated),
];

void main() {
  test('rule bots: the true deal fits their passes, random deals less '
      'often (the slack calibration)', () async {
    final agents = {
      for (final p in _players)
        p.id: SmartAiAgent(p.id, schupfStrategy: const RuleSchupfStrategy()),
    };
    final random = Random(3);
    var decisions = 0;
    var trueKept = 0;
    var randomDeals = 0;
    var countAccepted = 0;
    var ruleAccepted = 0;
    for (var g = 0; g < 60; g++) {
      final engine = GameEngineImpl(random: Random(g));
      final state = engine.createGame(gameId: 'r$g', players: _players);
      engine.startGame(state);
      var turns = 0;
      while (!state.scoreTracker.state.roundComplete) {
        final request = AgentDecisions.next(engine, state)!;
        if (request is TurnRequest && turns++ % 8 == 0) {
          final actor = request.playerId;
          final count = conventionAccept(
            state,
            actor,
            PartnerConvention.twoHighCardsOdd,
          );
          final rule = bothAccept(
            count,
            ruleSchupfAccept(state, actor, RuleSchupfReading.table),
          );
          final truth = {
            for (final p in _players)
              if (p.id != actor) p.id: state.hands[p.id]!,
          };
          decisions++;
          if (rule == null || rule(truth)) trueKept++;
          for (var i = 0; i < 20; i++) {
            final deal = dealUnseen(state, actor, random);
            randomDeals++;
            if (count == null || count(deal)) countAccepted++;
            if (rule == null || rule(deal)) ruleAccepted++;
          }
        }
        final action = await AgentDecisions.resolve(
          request,
          agents[request.playerId]!,
          engine.buildSnapshot(state),
          state,
        );
        if (action != null) engine.applyAction(state, action);
      }
    }
    // 300 rounds: 99.7 % (partner slack 1, opponents 2); these 60: 98.6 %.
    expect(trueKept, greaterThanOrEqualTo(decisions * 0.98));
    // The rule's pattern rejects deals the high-card count alone keeps
    // (300 rounds: 69.6 % accepted against 75.4 %).
    expect(ruleAccepted, lessThan(countAccepted * 0.96));
    expect(ruleAccepted, lessThan(randomDeals));
  });

  test('reads no human and nothing without a reading', () async {
    final engine = GameEngineImpl(random: Random(1));
    final humans = [
      for (final p in _players)
        GamePlayer(
          id: p.id,
          name: p.name,
          seat: p.seat,
          type: PlayerType.human,
        ),
    ];
    final state = engine.createGame(gameId: 'h', players: humans);
    engine.startGame(state);
    final agents = {
      for (final p in humans)
        p.id: SmartAiAgent(p.id, schupfStrategy: const RuleSchupfStrategy()),
    };
    while (true) {
      final request = AgentDecisions.next(engine, state)!;
      if (request is TurnRequest) break;
      final action = await AgentDecisions.resolve(
        request,
        agents[request.playerId]!,
        engine.buildSnapshot(state),
        state,
      );
      if (action != null) engine.applyAction(state, action);
    }
    expect(ruleSchupfAccept(state, 'p1', RuleSchupfReading.table), isNull);
    // The oracle's world is the true deal.
    final truth = trueDeal(state, 'p1');
    expect(truth.keys, unorderedEquals(['p2', 'p3', 'p4']));
    for (final id in truth.keys) {
      expect(truth[id], state.hands[id]);
    }
    expect(ruleSchupfAccept(state, 'p1', RuleSchupfReading.none), isNull);
  });
}
