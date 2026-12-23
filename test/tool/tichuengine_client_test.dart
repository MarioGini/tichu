import 'dart:collection';
import 'dart:math';

import 'package:flutter_test/flutter_test.dart';
import 'package:tichu/agents/legal_play_guard.dart';
import 'package:tichu/game/agent_decisions.dart';
import 'package:tichu/game/engine_state.dart';
import 'package:tichu/game/game_actions.dart';
import 'package:tichu/game/game_types.dart';
import 'package:tichu/game/turn/engine/engine_impl.dart';
import 'package:tichu/game/turn/move_generator.dart';
import 'package:tichu/game/turn/tichu_data.dart';

import '../../tool/external/tichuengine_client.dart';

/// A server position whose `hand_cards` must never be read.
class _Hidden extends MapBase<String, Object?> {
  _Hidden(this._inner);
  final Map<String, Object?> _inner;

  @override
  Object? operator [](Object? key) {
    if (key == 'hand_cards') fail("read another seat's hand_cards");
    return _inner[key];
  }

  @override
  void operator []=(String key, Object? value) => _inner[key] = value;
  @override
  void clear() => _inner.clear();
  @override
  Iterable<String> get keys => _inner.keys;
  @override
  Object? remove(Object? key) => _inner.remove(key);
}

Map<String, Object?> _state(int seat, List<List<int>> hands) => {
  'positions': [
    for (var s = 0; s < 4; s++)
      if (s == seat)
        <String, Object?>{
          'hand_cards': hands[s],
          'trade_slate': null,
          'grand_bet': false,
        }
      else
        _Hidden({
          'hand_cards': hands[s],
          'trade_slate': null,
          'grand_bet': false,
        }),
  ],
  'phase': 0,
  'is_trade_phase': false,
  'active_player': 0,
  'grand_phase_state': {
    'first_8s': [for (final h in hands) h.take(8).toList()],
    'grand_bet_choices': [null, false, false, false],
  },
};

void main() {
  final deck = List<int>.generate(56, (i) => i)..shuffle(Random(1));
  final hands = [for (var s = 0; s < 4; s++) deck.sublist(14 * s, 14 * s + 14)];

  for (final seat in [0, 2]) {
    test('seat $seat reads only its own cards', () {
      final state = _state(seat, hands);
      final view = SeatView(seat, {
        'play_state': state,
        'history': [
          {'move': null, 'state': state},
        ],
      });
      expect(view.myHand(), hands[seat]);
      expect(view.myFirstEight(), hands[seat].take(8).toList());
      expect(view.moves(), isEmpty);
      // The shadow game is rebuilt from that view alone.
      final shadow = Shadow(view, Random(2))..build();
      expect(
        shadow.state.hands['p$seat']!.map(idOf).toSet(),
        hands[seat].take(8).toSet(),
      );
    });
  }

  test('rebuilds every position of random rounds as its seat sees them', () {
    for (var seed = 0; seed < 300; seed++) {
      _playRound(Random(seed));
    }
  });

  test('the match score before the hand reaches the AI', () {
    final totals = totalsOf([
      for (final (ns, ew) in [(120, -20), (35, 65)])
        {
          'play_state': {'ns_score': ns, 'ew_score': ew},
        },
    ]);
    expect(totals, (155, 45));
    final state = _state(0, hands);
    final view = SeatView(0, {
      'play_state': state,
      'history': [
        {'move': null, 'state': state},
      ],
    }, totals: totals);
    final score = (Shadow(view, Random(2))..build()).state.scoreTracker.state;
    expect((score.teamOneTotal, score.teamTwoTotal), (155, 45));
  });

  group('moves our engine would not take as they come:', () {
    // Black, blue, green and red of a rank; 3 is the Mah Jong.
    int id(int rank, int color) => 4 + color * 13 + rank - 2;
    final fours = [for (var c = 0; c < 4; c++) id(4, c)];

    for (final dragon in [false, true]) {
      final lead = dragon ? 1 : id(10, 0);
      test(
        'a bomb after the last pass on ${dragon ? 'the Dragon' : 'a 10'}',
        () {
          final state = _shadowAfter([
            _move(1, 1, [lead], dragon ? 15 : 10),
            _move(2, 0),
            _move(3, 0),
            _move(0, 0),
            _move(3, 7, fours, 4),
          ]);
          expect(idsOf(state.deck.turn.cards), fours);
          expect(state.lastPlayedBy, 'p3');
          expect(state.currentPlayerIndex, 0);
          expect(state.pendingDragonGiveBy, isNull);
          // The trick is still open: nobody has its points yet.
          expect(state.scoreTracker.state.teamTwoRound, 0);
        },
      );
    }

    test('a trick winner leading a bomb starts a new trick', () {
      final state = _shadowAfter([
        _move(1, 1, [id(10, 0)], 10),
        _move(2, 0),
        _move(3, 0),
        _move(0, 0),
        _move(1, 7, fours, 4),
        _move(2, 0),
        _move(3, 0),
      ]);
      expect(state.currentPlayerIndex, 0);
      expect(state.scoreTracker.state.teamTwoRound, 10);
    });

    test('a bomb over a wish its player could meet leaves the wish open', () {
      // Seat 0 passed the 9 to seat 2, so no other guess explains the bomb.
      final state = _shadowAfter([
        _move(1, 1, [3], 1),
        _move(1, 11, const [], 0, 9),
        _move(2, 7, fours, 4),
        _move(3, 0),
      ], toPartner: id(9, 0));
      expect(state.deck.wish, CardFace.nine);
      expect(idsOf(state.deck.turn.cards), fours);
      expect(state.currentPlayerIndex, 0);
      expect(idsOf(state.hands['p2']!), contains(id(9, 0)));
    });
  });
}

Map<String, Object?> _move(
  int seat,
  int type, [
  List<int> cards = const [],
  int rank = 0,
  int? wish,
]) => {
  'position': seat,
  'combination': {'combination_type': type, 'cards': cards, 'rank': rank},
  'wish_rank': wish,
  'win_trick': false,
};

/// The shadow game of seat 0 after [moves] by seats that hold what they
/// play. Seat 0 passes [toPartner] to seat 2.
GameEngineState _shadowAfter(
  List<Map<String, Object?>> moves, {
  int? toPartner,
}) {
  final played = {
    for (final m in moves)
      ...((m['combination']! as Map)['cards']! as List).cast<int>(),
  };
  // Seat 0 holds low cards nobody needs: no Mah Jong, no wish to meet.
  final free = [
    for (var i = 4; i < 56; i++)
      if (!played.contains(i) && i != toPartner && (i - 4) % 13 != 7) i,
  ]..sort((a, b) => ((a - 4) % 13).compareTo((b - 4) % 13));
  final give = [free[0], toPartner ?? free[1], free[2]];
  final kept = free.sublist(3, 14);
  final received = free.sublist(14, 17);
  Map<String, Object?> state(int phase, List<int> hand) => {
    'positions': [
      {'hand_cards': hand, 'trade_slate': give, 'grand_bet': false},
      for (var s = 1; s < 4; s++)
        _Hidden({
          // Only the card for seat 0 counts; it reads no other.
          'trade_slate': [
            for (var k = 0; k < 3; k++)
              if ((s + k + 1) % 4 == 0) received[s - 1] else -1,
          ],
          'grand_bet': false,
        }),
    ],
    'phase': phase,
    'is_trade_phase': phase == 1,
    'grand_phase_state': {
      'first_8s': [kept.take(8).toList()],
    },
  };
  final before = state(1, [...kept, ...give]);
  final after = state(2, [...kept, ...received]);
  final view = SeatView(0, {
    'play_state': after,
    'history': [
      {'move': null, 'state': before},
      {'move': null, 'state': after},
      for (final m in moves) {'move': m, 'state': after},
    ],
  });
  return (Shadow(view, Random(3))..build()).state;
}

int _seatOf(String id) => int.parse(id.substring(1));

/// Plays a random round, written down as the site sends it, and rebuilds it
/// from seats 0 and 2 at each of their turns.
void _playRound(Random random) {
  final engine = GameEngineImpl(random: random);
  final state = engine.createGame(
    gameId: 'g',
    players: [
      for (var s = 0; s < 4; s++)
        GamePlayer(id: 'p$s', name: '$s', seat: s, type: PlayerType.automated),
    ],
  );
  engine.startGame(state);
  List<int> ids(Iterable<Card> cards) => [for (final c in cards) idOf(c)];
  final first8 = [for (var s = 0; s < 4; s++) ids(state.hands['p$s']!)];
  final slates = List<List<int>?>.filled(4, null);
  final history = <Map<String, Object?>>[];
  var hands = <List<int>>[];

  Map<String, Object?> server(int seat, int phase, {bool trade = false}) => {
    'positions': [
      for (var s = 0; s < 4; s++)
        if (s == seat)
          <String, Object?>{
            'hand_cards': hands[s],
            'trade_slate': slates[s],
            'grand_bet': false,
          }
        else
          _Hidden({'trade_slate': slates[s], 'grand_bet': false}),
    ],
    'phase': phase,
    'is_trade_phase': trade,
    'grand_phase_state': {'first_8s': first8},
  };
  void move(int seat, int type, List<int> cards, int rank, [int? wish]) =>
      history.add({
        'move': {
          'position': seat,
          'combination': {
            'combination_type': type,
            'cards': cards,
            'rank': rank,
          },
          'wish_rank': wish,
          'win_trick': false,
        },
      });

  late List<List<int>> dealt;
  late List<List<int>> exchanged;
  while (!state.scoreTracker.state.roundComplete) {
    final request = AgentDecisions.next(engine, state)!;
    final id = request.playerId;
    final seat = _seatOf(id);
    switch (request) {
      case GrandTichuRequest():
        engine.applyAction(
          state,
          GrandTichuDecisionAction(playerId: id, call: false),
        );
        dealt = [for (var s = 0; s < 4; s++) ids(state.hands['p$s']!)];
      case SchupfRequest():
        final cards = List.of(state.hands[id]!)..shuffle(random);
        slates[seat] = ids(cards.take(3));
        engine.applyAction(
          state,
          SchupfAction(
            playerId: id,
            toLeft: cards[0],
            toPartner: cards[1],
            toRight: cards[2],
          ),
        );
        exchanged = [for (var s = 0; s < 4; s++) ids(state.hands['p$s']!)];
      case SchupfReceiptRequest():
        engine.applyAction(state, AcknowledgeSchupfAction(playerId: id));
      case PreSchupfTichuRequest():
        fail('never asked');
      case DragonGiveRequest(:final opponentIds):
        final to = opponentIds[random.nextInt(2) % opponentIds.length];
        history.add({
          'move': {
            'position': seat,
            'combination': {
              'combination_type': 10,
              'cards': <int>[],
              'rank': 0,
            },
            'give_dragon_pos': _seatOf(to),
          },
        });
        engine.applyAction(
          state,
          GiveDragonAction(playerId: id, targetPlayerId: to),
        );
      case TurnRequest():
        if (seat.isEven) {
          hands = dealt;
          final before = server(seat, 1, trade: true);
          hands = exchanged;
          final after = server(seat, 2);
          hands = [for (var s = 0; s < 4; s++) ids(state.hands['p$s']!)];
          final view = SeatView(seat, {
            'play_state': server(seat, 2),
            'history': [
              {'move': null, 'state': before},
              {'move': null, 'state': after},
              for (final m in history) {...m, 'state': after},
            ],
          });
          _expectSame(Shadow(view, random)..build(), state, seat);
        }
        final deck = state.deck;
        final hand = state.hands[id]!;
        final canPass = LegalPlayGuard.canPass(deck: deck, hand: hand);
        final legal = LegalPlayGuard.filterMoveGeneratorTurns(
          deck: deck,
          hand: hand,
          moveGeneratorTurns: generateLegalTurns(deck, List.of(hand)),
        );
        if (canPass && (legal.isEmpty || random.nextInt(3) == 0)) {
          move(seat, 0, const [], 0);
          engine.applyAction(state, PassAction(playerId: id));
        } else {
          final turn = legal[random.nextInt(legal.length)];
          final wish = turn.cards.any((c) => c.face == CardFace.mahJong)
              ? random.nextInt(13) + 2
              : null;
          move(
            seat,
            typeOf(turn),
            idsOf(turn.cards),
            rankOf(turn, state.deck.turn),
          );
          if (wish != null) move(seat, 11, const [], 0, wish);
          engine.applyAction(
            state,
            PlayTurnAction(
              playerId: id,
              cards: List.of(turn.cards),
              inputWish: wish == null
                  ? CardFace.none
                  : cardOf(4 + wish - 2).face,
            ),
          );
        }
    }
  }
}

void _expectSame(Shadow shadow, GameEngineState truth, int seat) {
  final got = shadow.state;
  expect(got.currentPlayerIndex, truth.currentPlayerIndex);
  expect(idsOf(got.hands['p$seat']!), idsOf(truth.hands['p$seat']!));
  for (final p in truth.players) {
    expect(got.hands[p.id]!.length, truth.hands[p.id]!.length);
  }
  expect(idsOf(got.deck.turn.cards), idsOf(truth.deck.turn.cards));
  expect(got.deck.turn.value, truth.deck.turn.value);
  expect(got.deck.wish, truth.deck.wish);
  expect(got.roundLog.length, truth.roundLog.length);
}
