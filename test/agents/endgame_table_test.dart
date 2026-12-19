import 'dart:math';

import 'package:flutter_test/flutter_test.dart';
import 'package:tichu/agents/endgame_table.dart';
import 'package:tichu/agents/legal_play_guard.dart';
import 'package:tichu/agents/smart_ai_agent.dart';
import 'package:tichu/game/agent_decisions.dart';
import 'package:tichu/game/engine.dart';
import 'package:tichu/game/game_actions.dart';
import 'package:tichu/game/game_types.dart';
import 'package:tichu/game/simulation.dart';
import 'package:tichu/game/turn/engine/engine_impl.dart';
import 'package:tichu/game/turn/find_turn.dart';
import 'package:tichu/game/turn/move_generator.dart';
import 'package:tichu/game/turn/tichu_data.dart';

const _players = [
  GamePlayer(id: 'p1', name: 'P1', seat: 0, type: PlayerType.automated),
  GamePlayer(id: 'p2', name: 'P2', seat: 1, type: PlayerType.automated),
  GamePlayer(id: 'p3', name: 'P3', seat: 2, type: PlayerType.automated),
  GamePlayer(id: 'p4', name: 'P4', seat: 3, type: PlayerType.automated),
];

const List<CardColor> _suits = [
  CardColor.black,
  CardColor.green,
  CardColor.red,
  CardColor.blue,
];

List<Card> _deck() => [
  for (final f in CardFace.ranks)
    for (final c in _suits) Card(f, c),
  Card(CardFace.mahJong, CardColor.special),
  Card(CardFace.dog, CardColor.special),
  Card(CardFace.phoenix, CardColor.special),
  Card(CardFace.dragon, CardColor.special),
];

CardFace _faceOf(int rank) => CardFace.ranks[rank - 2];

String _show(List<Card> cards) => [
  for (final c in cards)
    if (c.face.isRank) '${rankLabel(c.face)}${c.color.index}' else c.face.name,
].join(' ');

/// The combinations the rules allow for [cards] (two or more), read with
/// the engine's classifier: natural cards as they are; with the Phoenix,
/// for every rank 2..A it can stand for, what the cards make with a natural
/// card of that rank (in a suit that makes no straight flush), never a
/// bomb. Keys `type:value`.
Set<String> _ruleReadings(List<Card> cards) {
  if (cards.any((c) => c.face == CardFace.dragon || c.face == CardFace.dog)) {
    return const {};
  }
  final naturals = [
    for (final c in cards)
      if (c.face != CardFace.phoenix) c,
  ];
  String? read(List<Card> cs) {
    final t = getTurn(List<Card>.of(cs));
    if (t.type == TurnType.none) return null;
    return '${t.type.name}:${t.value}';
  }

  if (naturals.length == cards.length) {
    return {?read(cards)};
  }
  final out = <String>{};
  final uniform =
      naturals.isNotEmpty &&
      naturals.every((c) => c.color == naturals.first.color);
  final suit = uniform && naturals.first.color == CardColor.black
      ? CardColor.green
      : CardColor.black;
  for (var v = 2; v <= 14; v++) {
    final r = read([...naturals, Card(_faceOf(v), suit)]);
    if (r != null && !r.startsWith('bomb')) out.add(r);
  }
  return out;
}

/// A one-on-one endgame built directly: [nT] and [nC] cards for the
/// players still in the round, the rest of the deck (with the Mah Jong) in
/// the four players' tricks, the leader to play.
GameEngineState _synthetic(
  GameEngine engine,
  Random rng, {
  required int nT,
  required int nC,
  int bombs = 0,
  bool tichu = false,
  String? heldBy,
}) {
  final state = engine.createGame(
    gameId: 'table_${rng.nextInt(1 << 30)}',
    players: _players,
    targetScore: 100000,
  );
  engine.startGame(state);
  state.phase = GamePhase.play;
  for (final p in _players) {
    state.hands[p.id] = [];
  }
  final fSeat = rng.nextInt(4);
  final sSeat = (fSeat + 1 + 2 * rng.nextInt(2)) % 4;
  final f = _players[fSeat].id;
  final s = _players[sSeat].id;
  final t = _players[(fSeat + 2) % 4].id;
  final c = _players[(sSeat + 2) % 4].id;
  final deck = _deck()
    ..removeWhere((x) => x.face == CardFace.mahJong)
    ..shuffle(rng);
  final tHand = <Card>[];
  final cHand = <Card>[];
  for (var k = 0; k < bombs; k++) {
    final hand = bombs == 2
        ? (k == 0 ? tHand : cHand)
        : (rng.nextBool() ? tHand : cHand);
    final room = (hand == tHand ? nT : nC) - hand.length;
    if (room >= 5 && rng.nextBool()) {
      final suit = _suits[rng.nextInt(4)];
      final low = 2 + rng.nextInt(9);
      final run = [
        for (var r = low; r < low + 5; r++)
          deck.where((x) => x.face == _faceOf(r) && x.color == suit),
      ];
      if (run.every((cards) => cards.isNotEmpty)) {
        for (final cards in run) {
          final card = cards.single;
          deck.remove(card);
          hand.add(card);
        }
      }
    } else if (room >= 4) {
      final face = _faceOf(2 + rng.nextInt(13));
      final quad = deck.where((x) => x.face == face).toList();
      if (quad.length == 4) {
        deck.removeWhere((x) => x.face == face);
        hand.addAll(quad);
      }
    }
  }
  while (tHand.length < nT) {
    tHand.add(deck.removeLast());
  }
  while (cHand.length < nC) {
    cHand.add(deck.removeLast());
  }
  state.hands[t] = tHand;
  state.hands[c] = cHand;
  // A trick left on the table by F or S, who went out with it.
  final trick = <Card>[];
  if (heldBy != null) {
    final card = deck.firstWhere((x) => x.face.isRank);
    deck.remove(card);
    trick.add(card);
    final pair = deck.where((x) => x.face == card.face).toList();
    if (pair.isNotEmpty && rng.nextBool()) {
      deck.remove(pair.first);
      trick.add(pair.first);
    }
  }
  deck.add(Card(CardFace.mahJong, CardColor.special));
  for (final card in deck) {
    state.scoreTracker.recordTrick(_players[rng.nextInt(4)].id, [card]);
  }
  if (tichu) {
    state.scoreTracker.recordTichuCall(
      [f, s, t, c][rng.nextInt(4)],
      isGrand: false,
    );
  }
  state.scoreTracker
    ..recordPlayerFinished(f, const [])
    ..recordPlayerFinished(s, const []);
  state.finishedPlayers.addAll([f, s]);
  if (trick.isEmpty) {
    state.deck = DeckState(TichuTurn(TurnType.empty, const []), CardFace.none);
    final leader = rng.nextBool() ? t : c;
    state.currentPlayerIndex = _players.indexWhere((p) => p.id == leader);
    return state;
  }
  final holder = heldBy == 'f' ? f : s;
  final turn = getTurn(List<Card>.of(trick));
  state.deck = DeckState(turn, CardFace.none);
  state.lastPlayedBy = holder;
  state.lastPlayedTurn = turn;
  state.currentTrickCards.addAll(trick);
  // The next player still in the round answers (engine: nextActiveIndex).
  var next = (_players.indexWhere((p) => p.id == holder) + 1) % 4;
  while (state.finishedPlayers.contains(_players[next].id)) {
    next = (next + 1) % 4;
  }
  state.currentPlayerIndex = next;
  return state;
}

/// One-on-one positions from heuristic games (mid-trick roots, tricks
/// held by players already out), at most [maxCards] cards.
Future<List<GameEngineState>> _fromGames(
  GameEngine engine,
  int n, {
  required int maxCards,
}) async {
  final out = <GameEngineState>[];
  var state = engine.createGame(
    gameId: 'table_games',
    players: _players,
    targetScore: 100000,
  );
  engine.startGame(state);
  final agents = {for (final p in _players) p.id: SmartAiAgent(p.id)};
  var round = -1;
  for (var steps = 0; out.length < n && steps < 200000; steps++) {
    final score = state.scoreTracker.state;
    if (score.roundComplete) {
      if (score.gameComplete) {
        state = engine.createGame(
          gameId: 'table_games_$steps',
          players: _players,
          targetScore: 100000,
        );
        engine.startGame(state);
      } else {
        engine.startNewRound(state);
      }
      continue;
    }
    final request = AgentDecisions.next(engine, state)!;
    if (request is TurnRequest &&
        score.roundNumber != round &&
        EndgameTable.applies(state, request.playerId, maxCards: maxCards)) {
      round = score.roundNumber;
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

/// Plain minimax on the engine: every legal action, both Dragon targets,
/// no table; the round points of [team] minus the opponents'.
int _minimax(GameEngineState s, int team) {
  final score = s.scoreTracker.state;
  if (score.roundComplete) {
    final diff = score.teamOneRound - score.teamTwoRound;
    return team == 0 ? diff : -diff;
  }
  final request = AgentDecisions.next(simulationEngine, s)!;
  final id = request.playerId;
  final options = switch (request) {
    DragonGiveRequest(:final opponentIds) => [
      for (final o in opponentIds)
        GiveDragonAction(playerId: id, targetPlayerId: o),
    ],
    TurnRequest() => EndgameTable.legalActions(s, id),
    _ => throw StateError('unexpected $request'),
  };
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

String _key(GameAction a) => switch (a) {
  PlayTurnAction(:final cards) =>
    '${_show([...cards]..sort(compareCards))}'
        '@${getTurn(List<Card>.of(cards)).value}',
  PassAction() => 'pass',
  _ => '$a',
};

void main() {
  final engine = GameEngineImpl();

  test('the combinations of a hand are exactly the ones of the rules', () {
    final rng = Random(1);
    final hands = <List<Card>>[
      // A straight flush, a quad, the Phoenix, the Dragon and the Dog.
      [
        for (var r = 5; r <= 9; r++) Card(_faceOf(r), CardColor.red),
        for (final c in [CardColor.black, CardColor.green, CardColor.blue])
          Card(CardFace.seven, c),
        Card(CardFace.phoenix, CardColor.special),
        Card(CardFace.dragon, CardColor.special),
        Card(CardFace.dog, CardColor.special),
      ],
      // Pairs for pair straights and full houses with the Phoenix.
      [
        for (final r in [3, 3, 4, 4, 5, 6, 6, 6])
          Card(_faceOf(r), _suits[rng.nextInt(4)]),
        Card(CardFace.phoenix, CardColor.special),
      ],
      for (var i = 0; i < 6; i++)
        (_deck()
              ..removeWhere((c) => c.face == CardFace.mahJong)
              ..shuffle(rng))
            .take(10)
            .toList(),
    ];
    for (final hand in hands) {
      // Distinct cards (the second hand may repeat one by chance).
      final cards = <Card>[];
      for (final c in hand) {
        if (!cards.contains(c)) cards.add(c);
      }
      final table = <String, Set<String>>{};
      for (final combo in combinationsOf(cards)) {
        final natural = [
          for (final c in combo.cards)
            if (c.face == CardFace.phoenix)
              Card(CardFace.phoenix, CardColor.special)
            else
              c,
        ]..sort(compareCards);
        final reading = combo.value == null
            ? 'phoenix'
            : '${combo.kind.name}:${combo.value}';
        expect(
          (table[_show(natural)] ??= {}).add(reading),
          isTrue,
          reason: 'duplicate ${_show(natural)} $reading',
        );
        // The engine reads the action's cards the same way.
        if (combo.value != null) {
          final t = getTurn(List<Card>.of(combo.cards));
          expect('${t.type.name}:${t.value}', reading, reason: _show(natural));
        }
      }
      for (var mask = 1; mask < (1 << cards.length); mask++) {
        final subset = [
          for (var i = 0; i < cards.length; i++)
            if (mask & (1 << i) != 0) cards[i],
        ]..sort(compareCards);
        final Set<String> expected;
        if (subset.length == 1) {
          final c = subset.single;
          expected = {
            switch (c.face) {
              CardFace.phoenix => 'phoenix',
              CardFace.dog => 'dog:1.0',
              _ => 'single:${c.value}',
            },
          };
        } else {
          expected = _ruleReadings(subset);
        }
        expect(
          table[_show(subset)] ?? const <String>{},
          expected,
          reason: _show(subset),
        );
      }
    }
  });

  test("the bots' moves are among the legal actions", () async {
    final rng = Random(2);
    final states = [
      ...await _fromGames(engine, 40, maxCards: 20),
      for (var i = 0; i < 40; i++)
        _synthetic(engine, rng, nT: 7, nC: 7, bombs: i % 3),
    ];
    for (final s in states) {
      final id = s.players[s.currentPlayerIndex].id;
      final hand = s.hands[id]!;
      final legal = {for (final a in EndgameTable.legalActions(s, id)) _key(a)};
      for (final t in LegalPlayGuard.filterMoveGeneratorTurns(
        deck: s.deck,
        hand: List<Card>.of(hand),
        moveGeneratorTurns: generateLegalTurns(s.deck, List<Card>.of(hand)),
      )) {
        final key =
            t.cards.length == 1 && t.cards.single.face == CardFace.phoenix
            ? _key(
                PlayTurnAction(
                  playerId: id,
                  cards: [Card(CardFace.phoenix, CardColor.special)],
                ),
              )
            : _key(PlayTurnAction(playerId: id, cards: t.cards));
        expect(legal, contains(key), reason: _show(hand));
      }
    }
  });

  test('every solved value is the plain minimax value on the engine', () async {
    final rng = Random(3);
    final states = <GameEngineState>[
      ...await _fromGames(engine, 25, maxCards: 7),
      for (var i = 0; i < 120; i++)
        _synthetic(
          engine,
          rng,
          nT: 1 + rng.nextInt(4),
          nC: 1 + rng.nextInt(4),
          bombs: i % 3,
          tichu: i % 5 == 0,
        ),
      // Bombs in both hands; tricks left by a player who went out.
      for (var i = 0; i < 60; i++)
        _synthetic(
          engine,
          rng,
          nT: 4 + rng.nextInt(2),
          nC: 4 + rng.nextInt(2),
          bombs: 2,
        ),
      for (var i = 0; i < 60; i++)
        _synthetic(
          engine,
          rng,
          nT: 1 + rng.nextInt(4),
          nC: 1 + rng.nextInt(4),
          bombs: i % 2,
          heldBy: i.isEven ? 'f' : 's',
        ),
    ];
    // Mid-trick roots: a lead already played.
    for (var i = 0; i < 40; i++) {
      final s = _synthetic(
        engine,
        rng,
        nT: 2 + rng.nextInt(3),
        nC: 2 + rng.nextInt(3),
        bombs: i % 3,
      );
      final id = s.players[s.currentPlayerIndex].id;
      final options = EndgameTable.legalActions(s, id)
        ..removeWhere(
          (a) =>
              a is PlayTurnAction &&
              (a.cards.length == s.hands[id]!.length ||
                  a.cards.first.face == CardFace.dog),
        );
      if (options.isEmpty) continue;
      simulationEngine.applyAction(s, options[rng.nextInt(options.length)]);
      states.add(s);
    }
    var compared = 0;
    for (final s in states) {
      final id = s.players[s.currentPlayerIndex].id;
      if (!EndgameTable.applies(s, id)) continue;
      final solved = EndgameTable().solve(s, id)!;
      final team = s.players.firstWhere((p) => p.id == id).seat % 2;
      for (final (:action, :value) in solved) {
        final child = s.copy();
        simulationEngine.applyAction(child, action);
        expect(
          value,
          _minimax(child, team),
          reason: '${_show(s.hands[id]!)} ${_key(action)}',
        );
        compared++;
      }
    }
    expect(compared, greaterThan(300));
  });

  test('the Dragon gift to the player still in the round is best', () {
    final rng = Random(4);
    var gifts = 0;
    var goingOut = 0;
    for (var i = 0; i < 20000 && (gifts < 40 || goingOut < 10); i++) {
      final s = _synthetic(
        engine,
        rng,
        nT: 1 + rng.nextInt(4),
        nC: 1 + rng.nextInt(4),
      );
      final id = s.players[s.currentPlayerIndex].id;
      final dragon = s.hands[id]!.where((c) => c.face == CardFace.dragon);
      if (dragon.isEmpty) continue;
      final out = s.hands[id]!.length == 1;
      if (!out && gifts >= 40) continue;
      simulationEngine.applyAction(
        s,
        PlayTurnAction(playerId: id, cards: [dragon.single]),
      );
      if (!out) {
        final other = s.players[s.currentPlayerIndex].id;
        simulationEngine.applyAction(s, PassAction(playerId: other));
      }
      expect(s.pendingDragonGiveBy, id);
      final team = s.players.firstWhere((p) => p.id == id).seat % 2;
      final rule = EndgameTable.dragonGift(s, id)!;
      int valueOf(String target) {
        final child = s.copy();
        simulationEngine.applyAction(
          child,
          GiveDragonAction(playerId: id, targetPlayerId: target),
        );
        return _minimax(child, team);
      }

      final best = s.pendingDragonGiveTargets.map(valueOf).reduce(max);
      expect(valueOf(rule.targetPlayerId), best);
      if (out) {
        goingOut++;
      } else {
        gifts++;
      }
    }
    expect(gifts, 40);
    expect(goingOut, 10);
  });

  test('applies only without the Mah Jong or a wish to obey', () {
    final rng = Random(5);
    final s = _synthetic(engine, rng, nT: 3, nC: 3);
    final id = s.players[s.currentPlayerIndex].id;
    expect(EndgameTable.applies(s, id), isTrue);
    final held = s.hands[id]!.firstWhere((c) => c.face.isRank).face;
    s.deck = DeckState(s.deck.turn, held);
    expect(EndgameTable.applies(s, id), isFalse);
    s.deck = DeckState(s.deck.turn, CardFace.none);
    s.hands[id]!.add(Card(CardFace.mahJong, CardColor.special));
    expect(EndgameTable.applies(s, id), isFalse);
  });
}
