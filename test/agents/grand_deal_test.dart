import 'dart:math';

import 'package:flutter_test/flutter_test.dart';
import 'package:tichu/agents/endgame_search.dart';
import 'package:tichu/agents/smart_ai_agent.dart';
import 'package:tichu/game/engine.dart';
import 'package:tichu/game/game_types.dart';
import 'package:tichu/game/turn/engine/engine_impl.dart';
import 'package:tichu/game/turn/tichu_data.dart';

const _players = [
  GamePlayer(id: 'p1', name: 'P1', seat: 0, type: PlayerType.automated),
  GamePlayer(id: 'p2', name: 'P2', seat: 1, type: PlayerType.automated),
  GamePlayer(id: 'p3', name: 'P3', seat: 2, type: PlayerType.automated),
  GamePlayer(id: 'p4', name: 'P4', seat: 3, type: PlayerType.automated),
];

GameEngineState _grandPhase(int seed) =>
    GameEngineImpl(random: Random(seed))
        .createGame(gameId: 'grand', players: _players);

Set<(CardFace, CardColor)> _cards(Iterable<Card> cards) => {
  for (final c in cards) (c.face, c.color),
};

void main() {
  test('a Grand Tichu deal keeps the own cards and deals the rest', () {
    final state = _grandPhase(1);
    final deal = EndgameSearcher.dealBeforeGrand(state, 'p1', Random(5));
    final world = state.copy();
    EndgameSearcher.applyDeal(world, deal);
    expect(world.hands['p1'], state.hands['p1']);
    expect(_cards([for (final h in deal.values) ...h]), hasLength(56));
    for (final p in _players) {
      expect(world.hands[p.id], hasLength(8));
      expect(world.reservedHands[p.id], hasLength(6));
    }
    // The own cards still to come are unknown too.
    expect(
      _cards(world.reservedHands['p1']!),
      isNot(_cards(state.reservedHands['p1']!)),
    );
  });

  test('the deals do not depend on the hidden cards', () {
    final state = _grandPhase(1);
    final other = state.copy();
    EndgameSearcher.applyDeal(
      other,
      EndgameSearcher.dealBeforeGrand(state, 'p1', Random(9)),
    );
    String deal(GameEngineState s) =>
        '${EndgameSearcher.dealBeforeGrand(s, 'p1', Random(5)).map((id, hand) => MapEntry(id, [for (final c in hand) (c.face, c.color)]))}';
    expect(deal(other), deal(state));
  });

  test('every world gives an advantage of the call', () async {
    final advantages = await EndgameSearcher(
      rolloutAgent: (id, _) => SmartAiAgent(id),
    ).grandAdvantages(state: _grandPhase(2), playerId: 'p1', worlds: 4);
    expect(advantages, hasLength(4));
  });
}
