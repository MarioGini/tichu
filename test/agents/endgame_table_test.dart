import 'dart:math';

import 'package:flutter_test/flutter_test.dart';
import 'package:tichu/agents/endgame_table.dart';
import 'package:tichu/agents/legal_play_guard.dart';
import 'package:tichu/game/agent_decisions.dart';
import 'package:tichu/game/engine.dart';
import 'package:tichu/game/game_actions.dart';
import 'package:tichu/game/game_exceptions.dart';
import 'package:tichu/game/game_types.dart';
import 'package:tichu/game/simulation.dart';
import 'package:tichu/game/turn/engine/engine_impl.dart';
import 'package:tichu/game/turn/find_turn.dart';
import 'package:tichu/game/turn/move_generator.dart';
import 'package:tichu/game/turn/tichu_data.dart';
import 'package:tichu/game/turn/turn_handler.dart';

import '../utils/test_bots.dart';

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

const List<CardFace> _specials = [
  CardFace.mahJong,
  CardFace.dog,
  CardFace.phoenix,
  CardFace.dragon,
];

CardFace _faceOf(int rank) => CardFace.ranks[rank - 2];

String _show(List<Card> cards) => [
  for (final c in cards)
    if (c.face.isRank) '${rankLabel(c.face)}${c.color.index}' else c.face.name,
].join(' ');

/// The combinations the rules allow for [cards] (two or more), read with
/// the engine's classifier: natural cards as they are; with the Phoenix,
/// for every rank 2..A it can stand for, what the cards make with a natural
/// card of that rank (in a suit not held in that rank that makes no
/// straight flush), never a bomb. Keys `type:value`.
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
  for (var v = 2; v <= 14; v++) {
    final face = _faceOf(v);
    final suit = _suits.where(
      (s) =>
          !(uniform && s == naturals.first.color) &&
          !naturals.any((c) => c.face == face && c.color == s),
    );
    if (suit.isEmpty) continue;
    final r = read([...naturals, Card(face, suit.first)]);
    if (r != null && !r.startsWith('bomb')) out.add(r);
  }
  return out;
}

/// A one-on-one endgame built directly: [nT] and [nC] cards for the
/// players still in the round (one of them with the Mah Jong when
/// [mahJong]), the rest of the deck in the four players' tricks, the leader
/// to play. With [wish], the Mah Jong is played and a rank one of the two
/// hands holds is wished. [lead] and [answer], when given, are the hands
/// of the leader and the other player.
GameEngineState _synthetic(
  GameEngine engine,
  Random rng, {
  required int nT,
  required int nC,
  int bombs = 0,
  bool tichu = false,
  String? heldBy,
  bool mahJong = false,
  bool wish = false,
  List<Card>? lead,
  List<Card>? answer,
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
  final fixed = [...?lead, ...?answer];
  final deck = _deck()
    ..removeWhere((x) => x.face == CardFace.mahJong || fixed.contains(x))
    ..shuffle(rng);
  final tHand = <Card>[];
  final cHand = <Card>[];
  if (mahJong) {
    (rng.nextBool() ? tHand : cHand).add(
      Card(CardFace.mahJong, CardColor.special),
    );
  }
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
  if (!mahJong && !fixed.any((c) => c.face == CardFace.mahJong)) {
    deck.add(Card(CardFace.mahJong, CardColor.special));
  }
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
  final ranks = [
    for (final c in [...tHand, ...cHand])
      if (c.face.isRank) c.face,
  ];
  final wished = wish && ranks.isNotEmpty
      ? ranks[rng.nextInt(ranks.length)]
      : CardFace.none;
  if (trick.isEmpty) {
    state.deck = DeckState(TichuTurn(TurnType.empty, const []), wished);
    final leader = rng.nextBool() ? t : c;
    if (lead != null) {
      state.hands[leader] = List.of(lead);
      state.hands[leader == t ? c : t] = List.of(answer!);
    }
    state.currentPlayerIndex = _players.indexWhere((p) => p.id == leader);
    return state;
  }
  final holder = heldBy == 'f' ? f : s;
  final turn = getTurn(List<Card>.of(trick));
  state.deck = DeckState(turn, wished);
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

/// One-on-one positions from self-play games (mid-trick roots, tricks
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
  final agents = {for (final p in _players) p.id: testBots.build(p.id)};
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

/// Plain minimax on the engine: every legal action, both Dragon targets;
/// the round points of [team] minus the opponents'. With [memo], states
/// already solved are looked up by their whole engine state ([_stateKey]),
/// independent of the table's key.
int _minimax(GameEngineState s, int team, [Map<String, int>? memo]) {
  final score = s.scoreTracker.state;
  if (score.roundComplete) {
    final diff = score.teamOneRound - score.teamTwoRound;
    return team == 0 ? diff : -diff;
  }
  final key = memo == null ? null : _stateKey(s);
  final known = memo?[key];
  if (known != null) return known;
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
    final v = _minimax(child, team, memo);
    if (best == null || (maximise ? v > best : v < best)) best = v;
  }
  if (key != null) memo![key] = best!;
  return best!;
}

/// The distinct [cards] as a bit set.
int _cardSet(List<Card> cards) {
  var set = 0;
  for (final c in cards) {
    // Special cards share the bits above the 4 x 13 ranked ones.
    set |= c.face.isRank
        ? 1 << ((c.value.toInt() - 2) * 4 + c.color.index)
        : 1 << (52 + _specials.indexOf(c.face));
  }
  return set;
}

/// Everything of [s] the rest of the round depends on.
String _stateKey(GameEngineState s) {
  final score = s.scoreTracker.state;
  return [
    for (final p in s.players) _cardSet(s.hands[p.id]!),
    '${s.deck.turn.type.name}:${s.deck.turn.value}',
    _cardSet(s.deck.turn.cards),
    s.deck.wish.index,
    s.currentPlayerIndex,
    s.lastPlayedBy,
    _cardSet(s.currentTrickCards),
    s.consecutivePasses,
    s.finishedPlayers.join(','),
    s.pendingDragonGiveBy,
    s.pendingDragonGiveTargets.join(','),
    for (final p in s.players) score.playerRoundPoints[p.id] ?? 0,
    score.finishOrder.join(','),
  ].join('|');
}

// A lone Phoenix's value is the trick's (the engine sets it), so it is
// left out.
String _key(GameAction a) => switch (a) {
  PlayTurnAction(:final cards, :final inputWish) =>
    '${_show([...cards]..sort(compareCards))}'
        '${cards.length == 1 && cards.single.face == CardFace.phoenix ? '' : '@${getTurn(List<Card>.of(cards)).value}'}'
        '${inputWish == CardFace.none ? '' : ' wish ${inputWish.name}'}',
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
      // The Mah Jong in straights, with and without the Phoenix.
      [
        Card(CardFace.mahJong, CardColor.special),
        for (var r = 2; r <= 6; r++) Card(_faceOf(r), _suits[r % 4]),
        Card(CardFace.eight, CardColor.red),
        Card(CardFace.phoenix, CardColor.special),
        Card(CardFace.two, CardColor.blue),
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
        _synthetic(
          engine,
          rng,
          nT: 7,
          nC: 7,
          bombs: i % 3,
          mahJong: i % 4 == 1,
          wish: i % 4 == 2,
        ),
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
    // The Mah Jong in a hand, a wish to obey.
    for (var i = 0; i < 80; i++) {
      states.add(
        _synthetic(
          engine,
          rng,
          nT: 1 + rng.nextInt(4),
          nC: 1 + rng.nextInt(4),
          bombs: i % 3,
          mahJong: i.isEven,
          wish: i.isOdd,
          heldBy: i % 4 == 3 ? 'f' : null,
        ),
      );
    }
    // Mid-trick roots: a lead already played.
    for (var i = 0; i < 60; i++) {
      final s = _synthetic(
        engine,
        rng,
        nT: 2 + rng.nextInt(3),
        nC: 2 + rng.nextInt(3),
        bombs: i % 3,
        mahJong: i % 3 == 1,
        wish: i % 3 == 2,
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
    final memo = <String, int>{};
    var compared = 0;
    for (final s in states) {
      final id = s.players[s.currentPlayerIndex].id;
      if (!EndgameTable.applies(s, id)) continue;
      final solved = EndgameTable().solve(s, id)!;
      final team = s.players.firstWhere((p) => p.id == id).seat % 2;
      memo.clear();
      for (final (:action, :value) in solved) {
        final child = s.copy();
        simulationEngine.applyAction(child, action);
        expect(
          value,
          _minimax(child, team, memo),
          reason: '${_show(s.hands[id]!)} ${_key(action)}',
        );
        compared++;
      }
    }
    expect(compared, greaterThan(500));
  });

  test('larger positions with the Mah Jong match the engine', () {
    // Long enough for the wish to change the play several leads later
    // (the table must key positions by the wish).
    final rng = Random(6);
    final memo = <String, int>{};
    var compared = 0;
    final states = [
      // The Mah Jong straight nobody can beat: a wish for the King, which
      // only the leader holds, stays live for the leads after it (T or C
      // leading, in all seats).
      for (var i = 0; i < 6; i++)
        _synthetic(
          engine,
          rng,
          nT: 0,
          nC: 0,
          lead: [
            Card(CardFace.nine, CardColor.red),
            Card(CardFace.king, CardColor.red),
            Card(CardFace.mahJong, CardColor.special),
            for (var r = 2; r <= 5; r++) Card(_faceOf(r), _suits[r % 4]),
          ],
          answer: [
            Card(CardFace.nine, CardColor.black),
            Card(CardFace.phoenix, CardColor.special),
          ],
        ),
      for (var i = 0; i < 12; i++)
        _synthetic(
          engine,
          rng,
          nT: 4 + rng.nextInt(2),
          nC: 4 + rng.nextInt(2),
          bombs: i % 3,
          mahJong: true,
        ),
    ];
    for (final s in states) {
      final id = s.players[s.currentPlayerIndex].id;
      final team = s.players.firstWhere((p) => p.id == id).seat % 2;
      memo.clear();
      for (final (:action, :value) in EndgameTable().solve(s, id)!) {
        final child = s.copy();
        simulationEngine.applyAction(child, action);
        expect(
          value,
          _minimax(child, team, memo),
          reason: '${_show(s.hands[id]!)} ${_key(action)}',
        );
        compared++;
      }
    }
    expect(compared, greaterThan(100));
  });

  test('the table bounds hold: 8-card positions match the engine', () {
    // Lead positions are searched with narrow windows and their bounds
    // reused later: a bound stored as exact, or the wrong bound, shows in a
    // few positions of this size (smaller ones rarely reach a lead twice).
    final rng = Random(8);
    final memo = <String, int>{};
    var compared = 0;
    for (var i = 0; i < 100; i++) {
      final s = _synthetic(
        engine,
        rng,
        nT: 4,
        nC: 4,
        mahJong: i % 3 == 0,
        wish: i % 3 == 1,
        bombs: i % 3,
        heldBy: i % 5 == 4 ? 'f' : null,
      );
      final id = s.players[s.currentPlayerIndex].id;
      final team = s.players.firstWhere((p) => p.id == id).seat % 2;
      memo.clear();
      for (final (:action, :value) in EndgameTable().solve(s, id)!) {
        final child = s.copy();
        simulationEngine.applyAction(child, action);
        expect(
          value,
          _minimax(child, team, memo),
          reason: '${_show(s.hands[id]!)} ${_key(action)}',
        );
        compared++;
      }
    }
    expect(compared, greaterThan(500));
  });

  test('best is an optimal action of solve, the preferred one if it is', () {
    final rng = Random(10);
    for (var i = 0; i < 60; i++) {
      final n = 6 + rng.nextInt(9);
      final s = _synthetic(
        engine,
        rng,
        nT: n ~/ 2,
        nC: n - n ~/ 2,
        bombs: i % 3,
        mahJong: i % 3 == 1,
        wish: i % 3 == 2,
        heldBy: i % 4 == 3 ? 's' : null,
      );
      final id = s.players[s.currentPlayerIndex].id;
      final all = EndgameTable().solve(s, id)!;
      final top = all.map((v) => v.value).reduce(max);
      int valueOf(GameAction a) =>
          all.firstWhere((v) => _key(v.action) == _key(a)).value;
      final plain = EndgameTable().best(s, id)!;
      expect(plain.value, top);
      expect(valueOf(plain.action), top);
      final pick = all[rng.nextInt(all.length)].action;
      final preferred = EndgameTable().best(
        s,
        id,
        prefer: (a) => _key(a) == _key(pick),
      )!;
      expect(preferred.value, top);
      expect(valueOf(preferred.action), top);
      expect(_key(preferred.action) == _key(pick), valueOf(pick) == top);
    }
  });

  test('cards of a rank stay apart when a straight flush needs one', () {
    // The search plays the cards of a rank in hand order only when suits
    // cannot matter: here a spare card of a rank of the straight flush
    // must be played rather than the bomb's.
    Card card(int rank, int suit) =>
        Card(_faceOf(rank), CardColor.values[suit]);
    final positions = [
      (
        lead: [card(7, 1), card(7, 0), card(11, 1)],
        answer: [
          for (var r = 6; r <= 10; r++) card(r, 2),
          card(4, 0),
          card(10, 3),
        ],
      ),
      (
        lead: [
          for (var r = 3; r <= 7; r++) card(r, 1),
          card(6, 3),
          card(7, 3),
          card(14, 3),
        ],
        answer: [card(13, 0), card(6, 0)],
      ),
    ];
    final rng = Random(11);
    var compared = 0;
    for (final (:lead, :answer) in positions) {
      for (var i = 0; i < 4; i++) {
        final s = _synthetic(
          engine,
          rng,
          nT: 0,
          nC: 0,
          lead: lead,
          answer: answer,
        );
        final id = s.players[s.currentPlayerIndex].id;
        final team = s.players.firstWhere((p) => p.id == id).seat % 2;
        final memo = <String, int>{};
        for (final (:action, :value) in EndgameTable().solve(s, id)!) {
          final child = s.copy();
          simulationEngine.applyAction(child, action);
          expect(
            value,
            _minimax(child, team, memo),
            reason: '${_show(lead)} ${_key(action)}',
          );
          compared++;
        }
      }
    }
    expect(compared, greaterThan(50));
  });

  test('the Phoenix does not fulfil the wish', () {
    // 3 4 5 6 and the Phoenix as the wished seven, a natural seven held.
    final s = _synthetic(
      engine,
      Random(7),
      nT: 0,
      nC: 0,
      lead: [
        for (var r = 3; r <= 7; r++) Card(_faceOf(r), _suits[r % 4]),
        Card(CardFace.phoenix, CardColor.special),
      ],
      answer: [Card(CardFace.seven, CardColor.red)],
    );
    s.deck = DeckState(s.deck.turn, CardFace.seven);
    final id = s.players[s.currentPlayerIndex].id;
    final legal = EndgameTable.legalActions(s, id);
    expect(
      legal.every(
        (a) => (a as PlayTurnAction).cards.any((c) => c.face == CardFace.seven),
      ),
      isTrue,
    );
    final straight = PlayTurnAction(
      playerId: id,
      cards: [
        for (var r = 3; r <= 6; r++) Card(_faceOf(r), _suits[r % 4]),
        const Card.phoenix(7),
      ],
    );
    expect(legal.map(_key), isNot(contains(_key(straight))));
    expect(
      () => simulationEngine.applyAction(s.copy(), straight),
      throwsA(isA<IllegalActionException>()),
    );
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

  test('the legal actions are exactly the ones the engine accepts', () {
    final rng = Random(5);
    var wishes = 0;
    for (var i = 0; i < 300; i++) {
      final s = _synthetic(
        engine,
        rng,
        nT: 2 + rng.nextInt(7),
        nC: 2 + rng.nextInt(7),
        bombs: i % 3,
        mahJong: i % 3 == 1,
        wish: i % 3 == 2,
        heldBy: i % 4 == 0 ? 's' : null,
      );
      final id = s.players[s.currentPlayerIndex].id;
      expect(EndgameTable.applies(s, id), isTrue);
      final hand = s.hands[id]!;
      final legal = {for (final a in EndgameTable.legalActions(s, id)) _key(a)};
      if (s.deck.wish != CardFace.none &&
          hand.any((c) => c.face == s.deck.wish)) {
        wishes++;
      }
      // Every combination the hand makes (complete, see above), with every
      // wish when it holds the Mah Jong, and the pass.
      final candidates = <GameAction>[
        PassAction(playerId: id),
        for (final combo in combinationsOf(hand))
          for (final w in [
            CardFace.none,
            if (combo.cards.any((c) => c.face == CardFace.mahJong))
              ...CardFace.ranks,
          ])
            PlayTurnAction(playerId: id, cards: combo.cards, inputWish: w),
      ];
      for (final a in candidates) {
        final child = s.copy();
        if (legal.contains(_key(a))) {
          simulationEngine.applyAction(child, a);
        } else {
          expect(
            () => simulationEngine.applyAction(child, a),
            throwsA(isA<IllegalActionException>()),
            reason:
                '${_show(hand)} on ${_show(s.deck.turn.cards)} '
                'wish ${s.deck.wish.name}: ${_key(a)}',
          );
        }
      }
    }
    expect(wishes, greaterThan(50));
  });

  test('the Phoenix alone takes the value it has on the trick', () {
    final rng = Random(7);
    var checked = 0;
    for (var i = 0; i < 600; i++) {
      final s = _synthetic(
        engine,
        rng,
        nT: 2 + rng.nextInt(5),
        nC: 2 + rng.nextInt(5),
        heldBy: i.isEven ? 's' : 'f',
      );
      final id = s.players[s.currentPlayerIndex].id;
      if (!s.hands[id]!.any((c) => c.face == CardFace.phoenix)) continue;
      final solved = [for (final e in EndgameTable().solve(s, id)!) e.action];
      for (final a in [...EndgameTable.legalActions(s, id), ...solved]) {
        if (a is! PlayTurnAction) continue;
        // What the headless driver checks: the cards as given beat the
        // trick.
        expect(
          validTurn(s.deck.turn, getTurn(List<Card>.of(a.cards))),
          isTrue,
          reason: '${_show(a.cards)} on ${_show(s.deck.turn.cards)}',
        );
        if (a.cards.length == 1 &&
            a.cards.single.face == CardFace.phoenix &&
            s.deck.turn.cards.isNotEmpty) {
          checked++;
        }
      }
    }
    expect(checked, greaterThan(20));
  });
}
