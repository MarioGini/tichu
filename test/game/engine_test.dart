import 'dart:math';

import 'package:flutter_test/flutter_test.dart';
import 'package:tichu/game/engine.dart';
import 'package:tichu/game/game_actions.dart';
import 'package:tichu/game/game_exceptions.dart';
import 'package:tichu/game/game_snapshot.dart';
import 'package:tichu/game/game_types.dart';
import 'package:tichu/game/scoring/score_data.dart';
import 'package:tichu/game/scoring/score_state.dart';
import 'package:tichu/game/turn/full_deck.dart';
import 'package:tichu/game/turn/hand.dart';
import 'package:tichu/game/turn/tichu_data.dart';

import '../utils/test_game_fixtures.dart';
import 'engine_test_fixtures.dart';

void main() {
  group('GameEngine.createGame', () {
    test('throws when player count is not four', () {
      final engine = GameEngine();

      expect(
        () => engine.createGame(
          gameId: 'g1',
          players: testPlayers.take(3).toList(),
        ),
        throwsArgumentError,
      );
    });
  });

  group('GameEngine.applyAction guards', () {
    test('requires grand tichu decision during grand tichu phase', () {
      final engine = GameEngine();
      final state = fxState(phase: GamePhase.grandTichu);

      expect(
        () =>
            engine.applyAction(state, const PassAction(playerId: testHumanId)),
        throwsA(isA<IllegalActionException>()),
      );
    });

    test('rejects out-of-turn grand tichu decision', () {
      final engine = GameEngine();
      final state = fxState(phase: GamePhase.grandTichu);

      expect(
        () => engine.applyAction(
          state,
          const GrandTichuDecisionAction(
            playerId: testOpponentLeftId,
            call: false,
          ),
        ),
        throwsA(isA<IllegalActionException>()),
      );
    });

    test('refuses a Grand Tichu call during play', () {
      final state = fxState(phase: GamePhase.play);

      expect(
        () => GameEngine().applyAction(
          state,
          const GrandTichuDecisionAction(playerId: testHumanId, call: true),
        ),
        throwsA(isA<IllegalActionException>()),
      );
      expect(state.score.tichuCalls[0], TichuCall.none);
    });

    test('allows calling tichu during grand tichu phase', () {
      final engine = GameEngine();
      final state = fxState(phase: GamePhase.grandTichu);

      engine.applyAction(state, const CallTichuAction(playerId: testHumanId));

      expect(state.score.tichuCalls[0], TichuCall.tichu);
      expect(state.grandTichuDecisions[0], isFalse);
      expect(state.currentSeat, 1);
    });

    test('requires schupf action during schupf phase', () {
      final engine = GameEngine();
      final state = fxState(phase: GamePhase.schupf);

      expect(
        () =>
            engine.applyAction(state, const PassAction(playerId: testHumanId)),
        throwsA(isA<IllegalActionException>()),
      );
    });

    test('allows tichu call during schupf phase', () {
      final engine = GameEngine();
      final state = fxState(phase: GamePhase.schupf);

      engine.applyAction(state, const CallTichuAction(playerId: testHumanId));

      final tichuCall = state.score.tichuCalls[0];
      expect(tichuCall, TichuCall.tichu);
    });

    test('allows calling tichu off-turn during play', () {
      final engine = GameEngine();
      final state = fxState(phase: GamePhase.play);

      engine.applyAction(
        state,
        const CallTichuAction(playerId: testOpponentPartnerId),
      );

      expect(state.score.tichuCalls[2], TichuCall.tichu);
    });

    test('blocks non dragon action while dragon give is pending', () {
      final engine = GameEngine();
      final state = fxState(phase: GamePhase.play);
      state.pendingDragonGiveBy = 1;

      expect(
        () =>
            engine.applyAction(state, const PassAction(playerId: testHumanId)),
        throwsA(isA<IllegalActionException>()),
      );
    });

    test('rejects out-of-turn non-bomb play', () {
      final engine = GameEngine();
      final state = fxState(
        phase: GamePhase.play,
        deck: DeckState(
          TichuTurn(TurnType.single, [fxCard(CardFace.five, CardColor.black)]),
          CardFace.none,
        ),
      );

      expect(
        () => engine.applyAction(
          state,
          PlayTurnAction(
            playerId: testOpponentLeftId,
            cards: [fxCard(CardFace.six, CardColor.red)],
          ),
        ),
        throwsA(isA<IllegalActionException>()),
      );
    });

    test('rejects actions when round is already complete', () {
      final engine = GameEngine();
      final state = fxState(phase: GamePhase.play);
      state.score = state.score.withRoundEnd(GameEngineState.noCards());

      expect(
        () =>
            engine.applyAction(state, const PassAction(playerId: testHumanId)),
        throwsA(isA<IllegalActionException>()),
      );
    });

    test('blocks actions until human schupf receipts are acknowledged', () {
      final engine = GameEngine();
      final state = fxState(phase: GamePhase.play);
      state.schupfUnread[0] = true;

      expect(
        () =>
            engine.applyAction(state, const PassAction(playerId: testHumanId)),
        throwsA(isA<IllegalActionException>()),
      );

      engine.applyAction(
        state,
        const AcknowledgeSchupfAction(playerId: testHumanId),
      );
      expect(state.schupfUnread[0], isFalse);
    });

    test('allows out-of-turn bomb interruption', () {
      final engine = GameEngine();
      final state = fxState(
        phase: GamePhase.play,
        deck: DeckState(
          TichuTurn(TurnType.single, [fxCard(CardFace.five, CardColor.black)]),
          CardFace.none,
        ),
        hands: [
          [fxCard(CardFace.nine, CardColor.red)],
          [
            fxCard(CardFace.two, CardColor.red),
            fxCard(CardFace.two, CardColor.blue),
            fxCard(CardFace.two, CardColor.green),
            fxCard(CardFace.two, CardColor.black),
          ],
          [fxCard(CardFace.seven, CardColor.red)],
          [fxCard(CardFace.eight, CardColor.red)],
        ],
      );

      engine.applyAction(
        state,
        PlayTurnAction(
          playerId: testOpponentLeftId,
          cards: [
            fxCard(CardFace.two, CardColor.red),
            fxCard(CardFace.two, CardColor.blue),
            fxCard(CardFace.two, CardColor.green),
            fxCard(CardFace.two, CardColor.black),
          ],
        ),
      );

      expect(state.lastPlayedBy, 1);
      expect(state.lastPlayedTurn?.type, TurnType.bomb);
    });
  });

  test('round log records plays and passes with the trick they answered', () {
    final engine = GameEngine();
    final state = fxState(
      phase: GamePhase.play,
      hands: [
        [
          fxCard(CardFace.nine, CardColor.red),
          fxCard(CardFace.two, CardColor.red),
        ],
        [
          fxCard(CardFace.three, CardColor.red),
          fxCard(CardFace.four, CardColor.red),
        ],
        [fxCard(CardFace.king, CardColor.red)],
        [fxCard(CardFace.five, CardColor.red)],
      ],
    );
    engine.applyAction(
      state,
      PlayTurnAction(
        playerId: testHumanId,
        cards: [fxCard(CardFace.nine, CardColor.red)],
      ),
    );
    engine.applyAction(state, const PassAction(playerId: testOpponentLeftId));

    expect(state.roundLog, hasLength(2));
    final lead = state.roundLog[0];
    expect(lead.seat, 0);
    expect(lead.isPass, isFalse);
    expect(lead.trickWinner, isNull);
    final pass = state.roundLog[1];
    expect(pass.seat, 1);
    expect(pass.isPass, isTrue);
    expect(pass.trick.type, TurnType.single);
    expect(pass.trick.value, 9);
    expect(pass.trickWinner, 0);
    // Snapshots carry the log; copies are independent.
    expect(GameSnapshot.of(state).roundLog, hasLength(2));
    final copy = state.copy();
    engine.applyAction(copy, const PassAction(playerId: testOpponentPartnerId));
    expect(copy.roundLog, hasLength(3));
    expect(state.roundLog, hasLength(2));
  });

  group('Grand Tichu decisions', () {
    GameEngineState start() {
      final state = fxState(phase: GamePhase.grandTichu);
      state.reserved.fillRange(
        0,
        4,
        Hand([fxCard(CardFace.six, CardColor.blue)]),
      );
      return state;
    }

    void decide(GameEngineState state, String id, {required bool call}) =>
        GameEngine().applyAction(
          state,
          GrandTichuDecisionAction(playerId: id, call: call),
        );

    test('go around the table, once per player', () {
      final state = start();
      decide(state, testHumanId, call: true);

      expect(state.score.tichuCalls[0], TichuCall.grandTichu);
      expect(state.currentSeat, 1);
      expect(
        () => decide(state, testHumanId, call: false),
        throwsA(isA<IllegalActionException>()),
      );
      expect(state.grandTichuDecisions[0], isTrue);
    });

    test('then everyone gets the other six cards and passes three', () {
      final state = start();
      for (final player in testPlayers) {
        decide(state, player.id, call: false);
      }

      expect(state.hands.map((hand) => hand.length), [2, 2, 2, 2]);
      expect(state.reserved.expand((cards) => cards), isEmpty);
      expect(state.phase, GamePhase.schupf);
      expect(state.schupf, [null, null, null, null]);
    });

    test('allow one Grand Tichu per team', () {
      final state = start();
      decide(state, testHumanId, call: true);
      decide(state, testOpponentLeftId, call: false);
      decide(state, testOpponentPartnerId, call: true);

      expect(state.grandTichuDecisions, [true, false, false, null]);
      expect(state.score.tichuCalls[2], TichuCall.none);
    });
  });

  group('schupf', () {
    GameEngineState start() => fxState(
      phase: GamePhase.schupf,
      currentSeat: 1,
      hands: [
        [
          fxCard(CardFace.mahJong, CardColor.special),
          for (final face in [CardFace.two, CardFace.three, CardFace.four])
            fxCard(face, CardColor.red),
        ],
        [
          for (final face in [
            CardFace.five,
            CardFace.six,
            CardFace.seven,
            CardFace.eight,
          ])
            fxCard(face, CardColor.red),
        ],
        [
          for (final face in [
            CardFace.nine,
            CardFace.ten,
            CardFace.jack,
            CardFace.queen,
          ])
            fxCard(face, CardColor.red),
        ],
        [
          for (final face in [
            CardFace.king,
            CardFace.ace,
            CardFace.two,
            CardFace.three,
          ])
            fxCard(face, CardColor.blue),
        ],
      ],
    );

    SchupfAction firstThree(GameEngineState state, int seat) => SchupfAction(
      playerId: testPlayers[seat].id,
      toLeft: state.hands[seat].cards[0],
      toPartner: state.hands[seat].cards[1],
      toRight: state.hands[seat].cards[2],
    );

    test('a second choice of the same player is ignored', () {
      final engine = GameEngine();
      final state = start();
      final first = firstThree(state, 0);
      final last = state.hands[0].last;
      engine
        ..applyAction(state, first)
        ..applyAction(
          state,
          SchupfAction(
            playerId: testHumanId,
            toLeft: last,
            toPartner: last,
            toRight: last,
          ),
        );

      expect(state.schupf, [first, null, null, null]);
    });

    test('cards not in the hand are refused', () {
      final state = start();

      expect(
        () => GameEngine().applyAction(
          state,
          SchupfAction(
            playerId: testHumanId,
            toLeft: state.hands[0].first,
            toPartner: state.hands[0].first,
            toRight: state.hands[0].last,
          ),
        ),
        throwsA(isA<IllegalActionException>()),
      );
      expect(state.schupf[0], isNull);
    });

    test('moves the cards once all chose; the Mah Jong starts', () {
      final engine = GameEngine();
      final state = start();
      final choices = [for (var s = 0; s < 4; s++) firstThree(state, s)];
      for (final choice in choices) {
        engine.applyAction(state, choice);
      }

      expect(state.phase, GamePhase.play);
      expect(
        state.hands[0],
        unorderedEquals([
          fxCard(CardFace.four, CardColor.red),
          choices[1].toRight,
          choices[2].toPartner,
          choices[3].toLeft,
        ]),
      );
      expect(state.hands.map((hand) => hand.length), [4, 4, 4, 4]);
      // Seat 0 passed the Mah Jong to the left.
      expect(state.currentSeat, 1);
      expect(state.deck.isLead, isTrue);
      expect(state.schupfUnread, [true, true, true, true]);
      expect(state.awaitsPerson, isTrue);
      final receipts = GameSnapshot.of(state).viewOf(0).schupfReceipts;
      expect(
        receipts.map((r) => r.card),
        unorderedEquals(
          state.hands[0] - Hand([fxCard(CardFace.four, CardColor.red)]),
        ),
      );

      engine.applyAction(
        state,
        const AcknowledgeSchupfAction(playerId: testHumanId),
      );
      expect(state.awaitsPerson, isFalse);
      expect(GameSnapshot.of(state).viewOf(0).schupfReceipts, isEmpty);
      expect(state.hands[0], hasLength(4));
    });
  });

  group('plays', () {
    final two = fxCard(CardFace.two, CardColor.red);
    final three = fxCard(CardFace.three, CardColor.red);

    GameEngineState start(List<Card> hand, {DeckState? deck}) => fxState(
      phase: GamePhase.play,
      deck: deck,
      hands: [
        [...hand],
        [fxCard(CardFace.five, CardColor.blue)],
        [fxCard(CardFace.six, CardColor.blue)],
        [fxCard(CardFace.seven, CardColor.blue)],
      ],
    );

    void play(GameEngineState state, List<Card> cards) =>
        GameEngine().applyAction(
          state,
          PlayTurnAction(playerId: testHumanId, cards: cards),
        );

    test('cards not in the hand or no combination are refused', () {
      final state = start([two, three]);
      for (final cards in [
        [fxCard(CardFace.ace, CardColor.black)],
        [two, three],
        <Card>[],
      ]) {
        expect(
          () => play(state, cards),
          throwsA(isA<IllegalActionException>()),
        );
      }
      expect(state.hands[0], [two, three]);
    });

    test('take cards in any order and leave the list alone', () {
      final low = fxCard(CardFace.six, CardColor.red);
      final high = fxCard(CardFace.six, CardColor.blue);
      final state = start([low, high]);
      final cards = List<Card>.unmodifiable([low, high]);
      play(state, cards);

      expect(cards, [low, high]);
      expect(state.deck.turn.type, TurnType.pair);
      expect(state.deck.turn.cards, [high, low]);
      expect(state.roundLog.single.cards, [high, low]);
    });

    test('the Dog gives the lead to the partner', () {
      final dog = fxCard(CardFace.dog, CardColor.special);
      final state = start([dog, two]);
      play(state, [dog]);

      expect(state.currentSeat, 2);
      expect(state.lastPlayedBy, isNull);
      expect(state.deck.isLead, isTrue);
      expect(state.trickPoints, 0);
    });

    test('a wish holds until its rank is played', () {
      final engine = GameEngine();
      final mahJong = fxCard(CardFace.mahJong, CardColor.special);
      final state = start([mahJong, two]);
      engine.applyAction(
        state,
        PlayTurnAction(
          playerId: testHumanId,
          cards: [mahJong],
          inputWish: CardFace.seven,
        ),
      );
      expect(state.deck.wish, CardFace.seven);
      // Seat 1 does not hold a seven.
      engine.applyAction(
        state,
        PlayTurnAction(
          playerId: testOpponentLeftId,
          cards: state.hands[1].cards,
        ),
      );
      expect(state.deck.wish, CardFace.seven);
      engine.applyAction(
        state,
        const PassAction(playerId: testOpponentPartnerId),
      );
      expect(
        () => engine.applyAction(
          state,
          const PassAction(playerId: testOpponentRightId),
        ),
        throwsA(isA<IllegalActionException>()),
      );
      engine.applyAction(
        state,
        PlayTurnAction(
          playerId: testOpponentRightId,
          cards: state.hands[3].cards,
        ),
      );
      expect(state.deck.wish, CardFace.none);
    });

    test('only the Mah Jong wishes, and only for a rank', () {
      final mahJong = fxCard(CardFace.mahJong, CardColor.special);
      for (final (card, wish) in [
        (two, CardFace.seven),
        (mahJong, CardFace.dragon),
      ]) {
        final state = start([mahJong, two]);
        expect(
          () => GameEngine().applyAction(
            state,
            PlayTurnAction(
              playerId: testHumanId,
              cards: [card],
              inputWish: wish,
            ),
          ),
          throwsA(isA<IllegalActionException>()),
        );
      }
    });

    test('a pass on the lead or against the wish is refused', () {
      final five = fxCard(CardFace.five, CardColor.red);
      final bound = start(
        [five, two],
        deck: DeckState(
          TichuTurn(TurnType.single, [fxCard(CardFace.four, CardColor.black)]),
          CardFace.five,
        ),
      )..lastPlayedBy = 1;
      for (final state in [
        start([two]),
        bound,
      ]) {
        expect(
          () => GameEngine().applyAction(
            state,
            const PassAction(playerId: testHumanId),
          ),
          throwsA(isA<IllegalActionException>()),
        );
      }
    });
  });

  group('tricks', () {
    final dragon = fxCard(CardFace.dragon, CardColor.special);
    const pass = PassAction(playerId: testOpponentLeftId);

    /// Seat 1 to answer the trick seat 0 leads with [card].
    GameEngineState trick(Card card, {required List<int> out}) {
      final turn = TichuTurn(TurnType.single, [card]);
      final state =
          fxState(
              phase: GamePhase.play,
              currentSeat: 1,
              deck: DeckState(turn, CardFace.none),
            )
            ..lastPlayedBy = 0
            ..lastPlayedTurn = turn
            ..trickPoints = pointsForCards(Hand([card]));
      for (final seat in out) {
        state.hands[seat] = Hand.empty;
        state.score = state.score.withFinished(seat);
      }
      return state;
    }

    test('go to their winner when the lead comes back', () {
      final state = trick(fxCard(CardFace.ten, CardColor.red), out: [2, 3]);
      GameEngine().applyAction(state, pass);

      expect(state.score.playerRoundPoints, [10, 0, 0, 0]);
      expect(state.trickPoints, 0);
      expect(state.deck.isLead, isTrue);
      expect(state.consecutivePasses, 0);
      expect(state.currentSeat, 0);
    });

    for (final (out, leader) in [
      ([2, 3], 0),
      // The winner is out: the next player leads.
      ([0, 3], 1),
    ]) {
      test('with the Dragon are given away first ($out out)', () {
        final state = trick(dragon, out: out);
        final engine = GameEngine()..applyAction(state, pass);
        if (out.contains(0)) {
          engine.applyAction(
            state,
            const PassAction(playerId: testOpponentPartnerId),
          );
        }

        expect(state.pendingDragonGiveBy, 0);
        expect(state.score.playerRoundPoints, [0, 0, 0, 0]);
        expect(state.deck.isLead, isTrue);
        expect(state.currentSeat, leader);
        expect(
          () => engine.applyAction(
            state,
            const GiveDragonAction(
              playerId: testHumanId,
              targetPlayerId: testOpponentPartnerId,
            ),
          ),
          throwsA(isA<IllegalActionException>()),
          reason: 'only to an opponent',
        );
        engine.applyAction(
          state,
          const GiveDragonAction(
            playerId: testHumanId,
            targetPlayerId: testOpponentRightId,
          ),
        );
        expect(state.pendingDragonGiveBy, isNull);
        expect((state.lastDragonGiveBy, state.lastDragonGiveTo), (0, 3));
        expect(state.score.playerRoundPoints, [0, 0, 0, 25]);
        expect(state.score.roundComplete, isFalse);
      });
    }

    test('no gift without a Dragon trick', () {
      expect(
        () => GameEngine().applyAction(
          fxState(phase: GamePhase.play),
          const GiveDragonAction(
            playerId: testHumanId,
            targetPlayerId: testOpponentLeftId,
          ),
        ),
        throwsA(isA<IllegalActionException>()),
      );
    });
  });

  group('the round ends', () {
    void playLast(GameEngineState state, int seat) => GameEngine().applyAction(
      state,
      PlayTurnAction(
        playerId: testPlayers[seat].id,
        cards: [...state.hands[seat]],
      ),
    );

    test('when only one player has cards left', () {
      final state = fxState(phase: GamePhase.play);
      playLast(state, 0);
      playLast(state, 1);
      expect(state.score.roundComplete, isFalse);
      playLast(state, 2);

      expect(state.score.finishOrder, [0, 1, 2, 3]);
      expect(state.score.roundComplete, isTrue);
      expect(state.score.rounds.single.isMatch, isFalse);
    });

    test('at once when partners go out first and second', () {
      final state = fxState(phase: GamePhase.play);
      playLast(state, 0);
      GameEngine().applyAction(
        state,
        const PassAction(playerId: testOpponentLeftId),
      );
      playLast(state, 2);

      final round = state.score.rounds.single;
      expect(round.isMatch, isTrue);
      expect((state.score.teamOneRound, state.score.teamTwoRound), (200, 0));
      expect((round.teamOneCardPoints, round.teamTwoCardPoints), (0, 0));
    });
  });

  test('the turn goes around the table and skips players who are out', () {
    final state = fxState(phase: GamePhase.play);
    expect([for (var s = 0; s < 4; s++) state.seatAfter(s)], [1, 2, 3, 0]);
    state.hands[1] = Hand.empty;
    state.hands[2] = Hand.empty;
    expect(state.seatAfter(0), 3);
  });

  test('Tichu stays open after a pass, until the first card is played', () {
    final engine = GameEngine();
    final five = fxCard(CardFace.five, CardColor.black);
    final state = fxState(
      phase: GamePhase.play,
      deck: DeckState(TichuTurn(TurnType.single, [five]), CardFace.none),
      hands: [
        [
          fxCard(CardFace.six, CardColor.red),
          fxCard(CardFace.seven, CardColor.red),
        ],
        for (final face in [CardFace.eight, CardFace.nine, CardFace.ten])
          [fxCard(face, CardColor.black), fxCard(face, CardColor.red)],
      ],
    )..lastPlayedBy = 3;
    bool open() => GameSnapshot.of(state).viewOf(0).canCallTichu;
    expect(open(), isTrue);
    engine.applyAction(state, const PassAction(playerId: testHumanId));
    expect(open(), isTrue);
    state.currentSeat = 0;
    engine.applyAction(
      state,
      PlayTurnAction(playerId: testHumanId, cards: [state.hands[0].first]),
    );
    expect(open(), isFalse);
    expect(
      () => engine.applyAction(
        state,
        const CallTichuAction(playerId: testHumanId),
      ),
      throwsA(isA<IllegalActionException>()),
    );
  });

  group('new rounds', () {
    test('deal every card once, eight and six to each player', () {
      final state = GameEngine(random: Random(42))
          .createGame(gameId: 'g1', players: testPlayers);
      expect(state.hands.map((hand) => hand.length), [8, 8, 8, 8]);
      expect(state.reserved.map((cards) => cards.length), [6, 6, 6, 6]);
      expect({
        for (final cards in [...state.hands, ...state.reserved]) ...cards,
      }, fullDeck.toSet());
    });

    test('seat the players whatever their order', () {
      final state = GameEngine().createGame(
        gameId: 'g1',
        players: [...testPlayers.reversed],
      );
      expect(state.players, testPlayers);
    });

    test('forget the last round', () {
      final state = fxState(phase: GamePhase.play)
        ..consecutivePasses = 2
        ..lastPlayedBy = 0
        ..lastPlayedTurn = TichuTurn(TurnType.single, [
          fxCard(CardFace.five, CardColor.red),
        ])
        ..pendingDragonGiveBy = 0
        ..trickPoints = 10
        ..hasPlayed[0] = true;
      state.score = state.score.withFinished(0);

      GameEngine().startNewRound(state);

      expect(state.phase, GamePhase.grandTichu);
      expect(state.consecutivePasses, 0);
      expect(state.lastPlayedBy, isNull);
      expect(state.lastPlayedTurn, isNull);
      expect(state.pendingDragonGiveBy, isNull);
      expect(state.trickPoints, 0);
      expect(state.hasPlayed, isNot(contains(true)));
      expect(state.score.finishOrder, isEmpty);
    });
  });
}
