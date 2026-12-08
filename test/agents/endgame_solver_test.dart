import 'package:flutter_test/flutter_test.dart';
import 'package:tichu/agents/endgame_solver.dart';
import 'package:tichu/agents/legal_play_guard.dart';
import 'package:tichu/agents/smart_ai_agent.dart';
import 'package:tichu/game/agent_decisions.dart';
import 'package:tichu/game/engine.dart';
import 'package:tichu/game/game_actions.dart';
import 'package:tichu/game/game_types.dart';
import 'package:tichu/game/simulation.dart';
import 'package:tichu/game/turn/engine/engine_impl.dart';
import 'package:tichu/game/turn/move_generator.dart';
import 'package:tichu/game/turn/tichu_data.dart';

const _players = [
  GamePlayer(id: 'p1', name: 'P1', seat: 0, type: PlayerType.automated),
  GamePlayer(id: 'p2', name: 'P2', seat: 1, type: PlayerType.automated),
  GamePlayer(id: 'p3', name: 'P3', seat: 2, type: PlayerType.automated),
  GamePlayer(id: 'p4', name: 'P4', seat: 3, type: PlayerType.automated),
];

/// One-on-one positions (two players of different teams left, at most
/// [maxCards] cards together) from heuristic games.
Future<List<GameEngineState>> _oneOnOne(
  GameEngine engine,
  int n, {
  required int maxCards,
}) async {
  final out = <GameEngineState>[];
  final state = engine.createGame(
    gameId: 'solver_test',
    players: _players,
    targetScore: 100000,
  );
  engine.startGame(state);
  final agents = {for (final p in _players) p.id: SmartAiAgent(p.id)};
  for (var steps = 0; out.length < n && steps < 40000; steps++) {
    if (state.scoreTracker.state.roundComplete) {
      engine.startNewRound(state);
      continue;
    }
    final request = AgentDecisions.next(engine, state);
    if (request == null) fail('no pending decision');
    if (request is TurnRequest &&
        OneOnOneSolver.applies(state, request.playerId, maxCards: maxCards)) {
      out.add(state.copy());
    }
    final action = await AgentDecisions.resolve(
      request,
      agents[request.playerId]!,
      engine.buildSnapshot(state),
      state,
    );
    if (action != null) engine.applyAction(state, action);
  }
  return out;
}

/// Plain minimax over the round points of [team] (no memo, no pruning, no
/// tie-break): the reference for the solver's values.
int _minimax(GameEngineState s, int team) {
  final score = s.scoreTracker.state;
  if (score.roundComplete) {
    final diff = score.teamOneRound - score.teamTwoRound;
    return team == 0 ? diff : -diff;
  }
  final request = AgentDecisions.next(simulationEngine, s)!;
  final id = request.playerId;
  final List<GameAction> options;
  if (request is DragonGiveRequest) {
    options = [
      for (final o in request.opponentIds)
        GiveDragonAction(playerId: id, targetPlayerId: o),
    ];
  } else {
    final hand = List<Card>.from(s.hands[id]!);
    final snap = simulationEngine.buildSnapshot(s);
    options = [
      for (final t in LegalPlayGuard.filterMoveGeneratorTurns(
        deck: s.deck,
        hand: hand,
        moveGeneratorTurns: generateLegalTurns(s.deck, hand),
      ))
        SmartAiAgent(id).playActionFor(snap, t),
      if (LegalPlayGuard.canPass(deck: s.deck, hand: hand))
        PassAction(playerId: id),
    ];
  }
  final maximise = s.players.firstWhere((p) => p.id == id).seat % 2 == team;
  int? best;
  for (final a in options) {
    final child = s.copy();
    simulationEngine.applyAction(child, a);
    final v = _minimax(child, team);
    if (best == null || (maximise ? v > best : v < best)) best = v;
  }
  return best!;
}

void main() {
  final engine = GameEngineImpl();
  SmartAiAgent bot(String id, int _) => SmartAiAgent(id);

  test('the solved move has the best exact value of all moves', () async {
    final states = await _oneOnOne(engine, 12, maxCards: 8);
    expect(states, isNotEmpty);
    for (final s in states) {
      final me = s.players[s.currentPlayerIndex].id;
      final solver = OneOnOneSolver(agentFor: bot);
      final solved = await solver.solve(s, me);
      expect(solved, isNotNull);
      final snap = engine.buildSnapshot(s);
      final options = SmartAiAgent(me).searchableActions(snap);
      if (options == null) continue; // forced or finishing move
      final actions = <GameAction>[
        for (final t in options.turns) SmartAiAgent(me).playActionFor(snap, t),
        if (options.canPass) PassAction(playerId: me),
      ];
      final values = await OneOnOneSolver(agentFor: bot).values(s, me, actions);
      final best = values.whereType<int>().fold<int>(
        -1 << 30,
        (a, b) => a > b ? a : b,
      );
      expect(solved!.value, best);
    }
  });

  test('the pruned search has the plain minimax values', () async {
    final states = await _oneOnOne(engine, 30, maxCards: 6);
    expect(states, isNotEmpty);
    for (final s in states) {
      final me = s.players[s.currentPlayerIndex];
      final solved = await OneOnOneSolver(agentFor: bot).solve(s, me.id);
      expect(solved!.value, _minimax(s, me.seat % 2));
    }
  });

  test('memoised and plain minimax agree', () async {
    final states = await _oneOnOne(engine, 8, maxCards: 6);
    expect(states, isNotEmpty);
    for (final s in states) {
      final me = s.players[s.currentPlayerIndex].id;
      final a = await OneOnOneSolver(agentFor: bot).solve(s, me);
      final b = await OneOnOneSolver(
        agentFor: bot,
        memoize: false,
        nodeBudget: 1 << 30,
      ).solve(s, me);
      expect(a?.value, b?.value);
    }
  });

  /// A lead in a one-on-one endgame from a heuristic game, with the two
  /// hands replaced by [mine] and [theirs].
  Future<({GameEngineState state, String me})> lead(
    List<Card> mine,
    List<Card> theirs,
  ) async {
    final s = (await _oneOnOne(
      engine,
      40,
      maxCards: 28,
    )).firstWhere((s) => s.deck.turn.type == TurnType.empty);
    final me = s.players[s.currentPlayerIndex];
    final opp = s.players.firstWhere(
      (p) => p.seat % 2 != me.seat % 2 && s.hands[p.id]!.isNotEmpty,
    );
    s.hands[me.id] = mine;
    s.hands[opp.id] = theirs;
    return (state: s, me: me.id);
  }

  test('plays a pair together when that is as good', () async {
    // K K 3 against a lone 9: the pair, the single Kings and the 3 last all
    // win the same points (the 3 first loses); the pair takes two plays.
    final p = await lead(
      [
        Card(CardFace.king, CardColor.black),
        Card(CardFace.king, CardColor.red),
        Card(CardFace.three, CardColor.green),
      ],
      [Card(CardFace.nine, CardColor.blue)],
    );
    final solved = await OneOnOneSolver(agentFor: bot).solve(p.state, p.me);
    final action = solved!.action as PlayTurnAction;
    expect(action.cards.map((c) => c.face), [CardFace.king, CardFace.king]);
  });

  test('does not break up a straight when that is as good', () async {
    // 3-7 straight and a King against a lone 2: every line wins, the
    // straight and the King take two plays, any single of the straight more.
    final p = await lead(
      [
        Card(CardFace.three, CardColor.black),
        Card(CardFace.four, CardColor.green),
        Card(CardFace.five, CardColor.red),
        Card(CardFace.six, CardColor.blue),
        Card(CardFace.seven, CardColor.black),
        Card(CardFace.king, CardColor.red),
      ],
      [Card(CardFace.two, CardColor.blue)],
    );
    final solved = await OneOnOneSolver(agentFor: bot).solve(p.state, p.me);
    final cards = (solved!.action as PlayTurnAction).cards;
    expect(
      cards.length == 5 || cards.single.face == CardFace.king,
      isTrue,
      reason: 'led $cards',
    );
  });

  test('keeps the Phoenix and goes out last when that scores more', () async {
    // One-on-one: Q (whose partner went out first) holds only the Phoenix,
    // P leads a 2 and keeps a 3. Q passing goes out last: the Phoenix (-25)
    // goes to P's team. Q playing the Phoenix goes out: Q's team takes the
    // trick (-25) and P's tricks (p points, P is then last). Passing is
    // worth 50 - 2p more, so it is right while P holds under 25 points.
    final states = await _oneOnOne(engine, 400, maxCards: 28);
    final s = states.firstWhere((s) {
      if (s.deck.turn.type != TurnType.empty) return false;
      final pl = s.players[s.currentPlayerIndex];
      final first = s.scoreTracker.state.finishOrder.first;
      final firstSeat = s.players.firstWhere((x) => x.id == first).seat;
      return firstSeat % 2 != pl.seat % 2 &&
          (s.scoreTracker.state.playerRoundPoints[pl.id] ?? 0) < 25;
    });
    final pl = s.players[s.currentPlayerIndex];
    final q = s.players.firstWhere(
      (x) => x.seat % 2 != pl.seat % 2 && s.hands[x.id]!.isNotEmpty,
    );
    final points = s.scoreTracker.state.playerRoundPoints[pl.id] ?? 0;
    final two = Card(CardFace.two, CardColor.black);
    s.hands[pl.id] = [two, Card(CardFace.three, CardColor.green)];
    s.hands[q.id] = [Card(CardFace.phoenix, CardColor.special)];
    s.deck = DeckState(TichuTurn(TurnType.empty, const []), CardFace.none);
    engine.applyAction(s, PlayTurnAction(playerId: pl.id, cards: [two]));

    final phoenix = PlayTurnAction(
      playerId: q.id,
      cards: [Card(CardFace.phoenix, CardColor.special)],
    );
    final values = await OneOnOneSolver(agentFor: bot)
        .values(s, q.id, [PassAction(playerId: q.id), phoenix]);
    expect(values[0]! - values[1]!, 50 - 2 * points);
    final solved = await OneOnOneSolver(agentFor: bot).solve(s, q.id);
    expect(solved!.action, isA<PassAction>());
  });

  test('applies only to one-on-one positions of the player to move', () async {
    final state = engine.createGame(gameId: 'solver_start', players: _players);
    engine.startGame(state);
    expect(OneOnOneSolver.applies(state, 'p1'), isFalse);
  });
}
