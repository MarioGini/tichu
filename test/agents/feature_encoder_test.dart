import 'package:flutter_test/flutter_test.dart';
import 'package:tichu/agents/nn/feature_encoder.dart';
import 'package:tichu/game/game_actions.dart';
import 'package:tichu/game/round_log.dart';
import 'package:tichu/game/scoring/score_state.dart';
import 'package:tichu/game/turn/tichu_data.dart';

import 'ai_test_fixtures.dart';

import 'feature_encoder_fixtures.dart';

void main() {
  test('vector sizes', () {
    final snap = aiSnapshot(
      myHand: [c(CardFace.two)],
      otherHands: {
        aiLeft: [c(CardFace.three)],
        aiPartner: [c(CardFace.four)],
        aiRight: [c(CardFace.five)],
      },
    );
    final enc = FeatureEncoder(snapshot: snap, seat: aiSelf);
    expect(enc.stateFeatures.length, stateFeatureCount);
    expect(
      enc.actionFeatures(TichuTurn(TurnType.single, [c(CardFace.two)])).length,
      actionFeatureCount,
    );
  });

  test('hand / played / unseen bitmaps are complementary', () {
    final snap = aiSnapshot(
      myHand: [
        c(CardFace.ace, CardColor.red),
        c(CardFace.dragon, CardColor.special),
      ],
      otherHands: {
        aiLeft: [c(CardFace.ace, CardColor.blue)],
        aiPartner: [c(CardFace.phoenix, CardColor.special)],
        aiRight: [c(CardFace.two, CardColor.green)],
      },
    );
    final f = encodeStateFeatures(snapshot: snap, seat: aiSelf);
    final redAce = cardSlot(c(CardFace.ace, CardColor.red));
    final blueAce = cardSlot(c(CardFace.ace, CardColor.blue));
    expect(f[slot('hand', redAce)], 1.0);
    expect(f[slot('hand', 55)], 1.0); // dragon
    expect(f[slot('played', redAce)], 0.0);
    expect(f[slot('played', blueAce)], 0.0); // still in left's hand
    // Black and green aces are out of play.
    expect(f[slot('played', cardSlot(c(CardFace.ace)))], 1.0);
    // Unseen aces: only the blue one (1/4); phoenix unseen; dragon mine.
    expect(f[slot('unseen', 12)], 0.25);
    expect(f[slot('unseen', 15)], 1.0);
    expect(f[slot('unseen', 16)], 0.0);
  });

  test('seat features distinguish partner from opponents', () {
    final snap = aiSnapshot(
      myHand: List.generate(5, (i) => c(CardFace.values[2 + i])),
      otherHands: {
        aiLeft: [c(CardFace.king, CardColor.red)],
        aiPartner: [
          c(CardFace.queen, CardColor.red),
          c(CardFace.queen, CardColor.blue),
        ],
        aiRight: const [],
      },
      finishOrder: const [aiRight],
      tichuCalls: const {aiRight: TichuCall.tichu},
    );
    final f = encodeStateFeatures(snapshot: snap, seat: aiSelf);
    expect(f[slot('seats', 0)], 1 / 14); // left card count
    expect(f[slot('seats', 1)], 1.0); // left has one card
    expect(f[slot('seats', 9)], 2 / 14); // partner card count
    expect(f[slot('seats', 9 + 1)], 0.0);
    expect(f[slot('seats', 18 + 3)], 1.0); // right finished
    expect(f[slot('seats', 18 + 4)], 1.0); // right finished first
    expect(f[slot('seats', 18 + 5)], 1.0); // right called tichu
    expect(f[slot('self', 7)], 1.0); // opponent team finished first
  });

  test('action: hand-after shape and bomb breaking', () {
    final mine = [
      c(CardFace.seven),
      c(CardFace.seven, CardColor.green),
      c(CardFace.seven, CardColor.red),
      c(CardFace.seven, CardColor.blue),
      c(CardFace.three),
    ];
    final snap = aiSnapshot(
      myHand: mine,
      otherHands: {
        aiLeft: [c(CardFace.ace, CardColor.red)],
        aiPartner: [c(CardFace.two, CardColor.red)],
        aiRight: [c(CardFace.four, CardColor.red)],
      },
    );
    final enc = FeatureEncoder(snapshot: snap, seat: aiSelf);

    final pairOfSevens = enc.actionFeatures(
      TichuTurn(TurnType.pair, [mine[0], mine[1]]),
    );
    expect(pairOfSevens[2], 1.0); // type_pair
    expect(pairOfSevens[22], 1.0); // breaks_bomb
    expect(pairOfSevens[23 + 5], 0.5); // two sevens in histogram
    expect(pairOfSevens[40], 3 / 14); // three cards left

    final three = enc.actionFeatures(TichuTurn(TurnType.single, [mine[4]]));
    expect(three[22], 0.0); // bomb intact
    expect(three[21], 0.0); // ace of left beats a three
    expect(three[41 + 3], 0.5); // one bomb remains (bombs / 2)

    final bomb = enc.actionFeatures(
      TichuTurn(TurnType.bomb, mine.sublist(0, 4)),
    );
    expect(bomb[7], 1.0);
    expect(bomb[22], 0.0);

    final pass = enc.actionFeatures(
      TichuTurn(TurnType.none, const []),
      isPass: true,
    );
    expect(pass[0], 1.0);
    expect(pass[40], 5 / 14);
  });

  test('action: unbeatable single and overtaking partner', () {
    final deck = DeckState(
      TichuTurn(TurnType.single, [c(CardFace.ten, CardColor.green)]),
      CardFace.none,
    );
    final mine = [c(CardFace.ace, CardColor.red), c(CardFace.jack)];
    final snap = aiSnapshot(
      myHand: mine,
      deck: deck,
      lastPlayedBy: aiPartner,
      trickPoints: 10,
      otherHands: {
        aiLeft: [c(CardFace.king, CardColor.red)],
        aiPartner: [c(CardFace.two, CardColor.red)],
        aiRight: [c(CardFace.four, CardColor.red)],
      },
    );
    final enc = FeatureEncoder(snapshot: snap, seat: aiSelf);
    final f = enc.stateFeatures;
    expect(f[slot('trick', 1)], 1.0); // single on table
    expect(f[slot('trick', 10)], 0.2); // 10 points
    expect(f[slot('trick', 13)], 1.0); // partner is winning

    final ace = enc.actionFeatures(TichuTurn(TurnType.single, [mine[0]]));
    expect(ace[18], 1.0); // overtakes partner
    expect(ace[21], 1.0); // nothing unseen beats it (no dragon/phoenix out)
    final jack = enc.actionFeatures(TichuTurn(TurnType.single, [mine[1]]));
    expect(jack[21], 0.0); // king of left beats it
  });

  test('graded beatability of an action (v9)', () {
    final mine = [
      c(CardFace.ace, CardColor.red),
      c(CardFace.jack),
      c(CardFace.three),
    ];
    final snap = aiSnapshot(
      myHand: mine,
      otherHands: {
        aiLeft: [c(CardFace.king, CardColor.red), c(CardFace.two)],
        aiPartner: [c(CardFace.two, CardColor.red)],
        aiRight: [c(CardFace.four, CardColor.red)],
      },
    );
    final enc = FeatureEncoder(snapshot: snap, seat: aiSelf);
    // Unseen: K, 2, 2, 4. Only the king beats the jack.
    final jack = enc.actionFeatures(TichuTurn(TurnType.single, [mine[1]]));
    expect(jack[actionBeatOffset], closeTo(1 / 16, 1e-9));
    expect(jack[actionBeatOffset + 1], closeTo(1 / 4, 1e-9));
    expect(jack[actionBeatOffset + 2], 1.0); // left holds 2 cards
    expect(jack[actionBeatOffset + 3], 1.0); // right holds 1 card
    // K, 4 beat the three (the twos do not).
    final three = enc.actionFeatures(TichuTurn(TurnType.single, [mine[2]]));
    expect(three[actionBeatOffset], closeTo(2 / 16, 1e-9));
    expect(three[actionBeatOffset + 1], closeTo(2 / 4, 1e-9));
    // Nothing beats the ace: all four zero.
    final ace = enc.actionFeatures(TichuTurn(TurnType.single, [mine[0]]));
    expect(ace.sublist(actionBeatOffset), [0.0, 0.0, 0.0, 0.0]);
  });

  test('HandShape detects straights with phoenix and full houses', () {
    List<int> slots(List<Card> cards) => [
      for (final card in cards) cardSlot(card),
    ];
    final straight = HandShape.fromSlots(
      slots([
        c(CardFace.three),
        c(CardFace.four),
        c(CardFace.six),
        c(CardFace.seven),
        c(CardFace.phoenix, CardColor.special),
      ]),
    );
    expect(straight.hasStraight, isTrue);
    expect(straight.longestRun, 5);
    expect(straight.estPlays, 1);

    final fullHouse = HandShape.fromSlots(
      slots([
        c(CardFace.nine),
        c(CardFace.nine, CardColor.red),
        c(CardFace.nine, CardColor.blue),
        c(CardFace.king),
        c(CardFace.king, CardColor.red),
      ]),
    );
    expect(fullHouse.triplets, 1);
    expect(fullHouse.pairs, 1);
    expect(fullHouse.estPlays, 1);
  });

  group('deterministic beatability', () {
    FeatureEncoder encoderFor(List<Card> mine, Map<int, List<Card>> others) =>
        FeatureEncoder(
          snapshot: aiSnapshot(myHand: mine, otherHands: others),
          seat: aiSelf,
        );

    test('single ace is beatable while dragon or phoenix is out', () {
      final ace = c(CardFace.ace, CardColor.red);
      final withDragon = encoderFor(
        [ace],
        {
          aiLeft: [c(CardFace.dragon, CardColor.special)],
          aiPartner: [c(CardFace.two)],
          aiRight: [c(CardFace.three)],
        },
      ).actionFeatures(TichuTurn(TurnType.single, [ace]));
      expect(withDragon[21], 0.0);

      final withPhoenix = encoderFor(
        [ace],
        {
          aiLeft: [c(CardFace.phoenix, CardColor.special)],
          aiPartner: [c(CardFace.two)],
          aiRight: [c(CardFace.three)],
        },
      ).actionFeatures(TichuTurn(TurnType.single, [ace]));
      expect(withPhoenix[21], 0.0);
    });

    test('pair of kings: beaten by two unseen aces or ace + phoenix', () {
      final kings = [c(CardFace.king), c(CardFace.king, CardColor.red)];
      final play = TichuTurn(TurnType.pair, kings);

      final oneAce = encoderFor(kings, {
        aiLeft: [c(CardFace.ace)],
        aiPartner: [c(CardFace.two)],
        aiRight: [c(CardFace.three)],
      }).actionFeatures(play);
      expect(oneAce[21], 1.0);

      final acePlusPhoenix = encoderFor(kings, {
        aiLeft: [c(CardFace.ace)],
        aiPartner: [c(CardFace.phoenix, CardColor.special)],
        aiRight: [c(CardFace.three)],
      }).actionFeatures(play);
      expect(acePlusPhoenix[21], 0.0);
    });

    test('bombs are ignored: dragon stays unbeatable with a bomb out', () {
      final dragon = c(CardFace.dragon, CardColor.special);
      final quadNines = [
        for (final color in [
          CardColor.black,
          CardColor.green,
          CardColor.red,
          CardColor.blue,
        ])
          c(CardFace.nine, color),
      ];
      final snap = aiSnapshot(
        myHand: [dragon],
        otherHands: {
          aiLeft: quadNines,
          aiPartner: [c(CardFace.two)],
          aiRight: [c(CardFace.three)],
        },
      );
      final enc = FeatureEncoder(snapshot: snap, seat: aiSelf);
      expect(enc.actionFeatures(TichuTurn(TurnType.single, [dragon]))[21], 1.0);
      expect(enc.stateFeatures[slot('self', 14)], 1.0); // bomb possible
    });
  });

  test('history: cards played and passes on opponents per player', () {
    RoundLogEntry play(int seat, List<Card> cards) => RoundLogEntry(
      seat: seat,
      cards: cards,
      trickType: TurnType.empty,
      trickValue: 0,
      trickWinner: null,
    );
    RoundLogEntry pass(int seat, TurnType type, double value, int winner) =>
        RoundLogEntry(
          seat: seat,
          cards: const [],
          trickType: type,
          trickValue: value,
          trickWinner: winner,
        );
    final snap = aiSnapshot(
      myHand: [c(CardFace.two)],
      otherHands: {
        aiLeft: [c(CardFace.three)],
        aiPartner: [c(CardFace.four)],
        aiRight: [c(CardFace.five)],
      },
      roundLog: [
        play(aiLeft, [c(CardFace.king), c(CardFace.king, CardColor.red)]),
        play(aiLeft, [c(CardFace.dragon, CardColor.special)]),
        // Left passes on my (an opponent's) queen and on a pair of nines.
        pass(aiLeft, TurnType.single, 12, aiSelf),
        pass(aiLeft, TurnType.single, 10, aiRight),
        pass(aiLeft, TurnType.pair, 9, aiSelf),
        // Partner passes on left's ace: an opponent's trick.
        pass(aiPartner, TurnType.single, 14, aiLeft),
        // Right passes on left's (its partner's) trick: no evidence.
        pass(aiRight, TurnType.single, 3, aiLeft),
      ],
    );
    final f = encodeStateFeatures(snapshot: snap, seat: aiSelf);
    // Left (block 0): two kings, the dragon.
    expect(f[slot('history', 11)], 0.5);
    expect(f[slot('history', 16)], 1.0);
    expect(f[slot('history', 17)], 1.0);
    expect(f[slot('history', 18)], closeTo(12 / 15, 1e-9));
    expect(f[slot('history', 19)], 1.0);
    expect(f[slot('history', 20)], closeTo(9 / 15, 1e-9));
    expect(f[slot('history', 21)], closeTo(2 / 5, 1e-9));
    // Partner (block 1): passed on an ace.
    expect(f[slot('history', 22 + 18)], closeTo(14 / 15, 1e-9));
    // Right (block 2): its partner's trick is no evidence.
    expect(f[slot('history', 44 + 17)], 0.0);
    expect(f[slot('history', 44 + 21)], 0.0);
  });

  test('received: schupf card per sender as a rank one-hot', () {
    SchupfAction pass(int seat, Card toLeft, Card toPartner, Card toRight) =>
        SchupfAction(
          playerId: 'ai-$seat',
          toLeft: toLeft,
          toPartner: toPartner,
          toRight: toRight,
        );
    final snap = aiSnapshot(
      myHand: [c(CardFace.two), c(CardFace.ace, CardColor.red)],
      otherHands: {
        aiLeft: [c(CardFace.three)],
        aiPartner: [c(CardFace.four)],
        aiRight: [c(CardFace.five)],
      },
      schupf: {
        // Left (seat 1) passes to me (seat 0) as its right.
        aiLeft: pass(
          aiLeft,
          c(CardFace.nine),
          c(CardFace.ten),
          c(CardFace.two),
        ),
        aiPartner: pass(
          aiPartner,
          c(CardFace.king),
          c(CardFace.ace, CardColor.red),
          c(CardFace.queen),
        ),
        // Right (seat 3) passes to me as its left.
        aiRight: pass(
          aiRight,
          c(CardFace.dragon, CardColor.special),
          c(CardFace.six),
          c(CardFace.seven),
        ),
        aiSelf: pass(
          aiSelf,
          c(CardFace.eight),
          c(CardFace.jack),
          c(CardFace.three),
        ),
      },
    );
    final f = encodeStateFeatures(snapshot: snap, seat: aiSelf);
    final got = [
      for (var i = 0; i < receivedRankFeatureCount; i++)
        if (f[slot('received', i)] != 0) (i, f[slot('received', i)]),
    ];
    expect(got, [(0, 1.0), (17 + 12, 1.0), (34 + 16, 1.0)]);

    // No exchange known: nothing is encoded.
    final none = aiSnapshot(myHand: [c(CardFace.two)]);
    final g = encodeStateFeatures(snapshot: none, seat: aiSelf);
    for (var i = 0; i < receivedRankFeatureCount; i++) {
      expect(g[slot('received', i)], 0.0);
    }
  });

  test('passed: my schupf card per receiver while it is still held', () {
    final dragon = c(CardFace.dragon, CardColor.special);
    final eight = c(CardFace.eight);
    final three = c(CardFace.three, CardColor.red);
    SchupfAction mine(Card toLeft, Card toPartner) => SchupfAction(
      playerId: 'ai-0',
      toLeft: toLeft,
      toPartner: toPartner,
      toRight: three,
    );
    final snap = aiSnapshot(
      myHand: [c(CardFace.two), c(CardFace.ace, CardColor.red)],
      otherHands: {
        aiLeft: [eight, c(CardFace.nine)],
        aiPartner: [dragon, c(CardFace.four)],
        // The three I passed to the right has been played.
        aiRight: [c(CardFace.five)],
      },
      schupf: {aiSelf: mine(eight, dragon)},
    );
    final f = encodeStateFeatures(snapshot: snap, seat: aiSelf);
    final got = [
      for (var i = 0; i < passedRankFeatureCount; i++)
        if (f[slot('passed', i)] != 0) (i, f[slot('passed', i)]),
    ];
    // Left: rank 8 (class 6); partner: Dragon (class 16); right: played.
    expect(got, [(6, 1.0), (17 + 16, 1.0)]);

    final none = aiSnapshot(myHand: [c(CardFace.two)]);
    final g = encodeStateFeatures(snapshot: none, seat: aiSelf);
    for (var i = 0; i < passedRankFeatureCount; i++) {
      expect(g[slot('passed', i)], 0.0);
    }
  });

  group('partner signal', () {
    final ace = c(CardFace.ace);
    final redAce = c(CardFace.ace, CardColor.red);
    final dragon = c(CardFace.dragon, CardColor.special);

    SchupfAction pass(int seat, Card toPartner) => SchupfAction(
      playerId: 'ai-$seat',
      toLeft: c(CardFace.two, CardColor.green),
      toPartner: toPartner,
      toRight: c(CardFace.three, CardColor.green),
    );

    /// The group after the partner passed [fromPartner] and played [played].
    List<double> signal(
      Card fromPartner, {
      List<Card> played = const [],
      Card? gift,
      Map<int, TichuCall> tichuCalls = const {},
    }) {
      final snap = aiSnapshot(
        myHand: [c(CardFace.two), fromPartner],
        otherHands: {
          aiLeft: [c(CardFace.three)],
          aiPartner: [c(CardFace.four)],
          aiRight: [c(CardFace.five)],
        },
        tichuCalls: tichuCalls,
        roundLog: [
          for (final card in played)
            RoundLogEntry(
              seat: aiPartner,
              cards: [card],
              trickType: TurnType.none,
              trickValue: 0,
              trickWinner: null,
            ),
        ],
        schupf: {
          aiPartner: pass(aiPartner, fromPartner),
          aiSelf: pass(aiSelf, gift ?? c(CardFace.six)),
        },
      );
      return encodeStateFeatures(snapshot: snap, seat: aiSelf).sublist(
        partnerSignalOffset,
        partnerSignalOffset + partnerSignalFeatureCount,
      );
    }

    test('an even or a high card: none kept', () {
      expect(signal(c(CardFace.eight)), [1, 0, 0]);
      expect(signal(ace), [1, 0, 0]);
    });

    test('an odd card: two kept, fewer held as they are played', () {
      final seven = c(CardFace.seven);
      expect(signal(seven), [0, 1, 1]);
      expect(signal(seven, played: [ace]), [0, 1, 0.5]);
      expect(signal(seven, played: [ace, redAce, dragon]), [0, 1, 0]);
    });

    test('my gift is not one of the two', () {
      final seven = c(CardFace.seven);
      expect(signal(seven, gift: ace, played: [ace]), [0, 1, 1]);
      expect(signal(seven, gift: ace, played: [ace, dragon]), [0, 1, 0.5]);
    });

    test('off after a Grand Tichu of the team only', () {
      final seven = c(CardFace.seven);
      const grand = TichuCall.grandTichu;
      expect(signal(seven, tichuCalls: {aiPartner: grand}), [0, 0, 0]);
      expect(signal(seven, tichuCalls: {aiSelf: grand}), [0, 0, 0]);
      expect(signal(seven, tichuCalls: {aiLeft: grand}), [0, 1, 1]);
    });
  });

  test('claim: state and after-action features', () {
    // Pair of kings + a five; no ace / Phoenix unseen except one ace.
    final kings = [c(CardFace.king), c(CardFace.king, CardColor.red)];
    final five = c(CardFace.five);
    final snap = aiSnapshot(
      myHand: [...kings, five],
      otherHands: {
        aiLeft: [c(CardFace.ace)],
        aiPartner: [c(CardFace.nine)],
        aiRight: [c(CardFace.nine, CardColor.red)],
      },
    );
    final enc = FeatureEncoder(snapshot: snap, seat: aiSelf);
    final f = enc.stateFeatures;
    // KK unbeatable, 5 beatable: claimable.
    expect(f[slot('claim', 0)], 0.25);
    expect(f[slot('claim', 1)], 1 / 7);
    expect(f[slot('claim', 2)], 1.0);

    const o = actionClaimOffset;
    // Playing the five leaves KK: no beatable combination left.
    final afterFive = enc.actionFeatures(TichuTurn(TurnType.single, [five]));
    expect(afterFive.sublist(o, o + 3), [0.0, 1 / 7, 1.0]);
    // Breaking the kings leaves K + 5: two beatable singles.
    final afterKing = enc.actionFeatures(
      TichuTurn(TurnType.single, [kings.first]),
    );
    expect(afterKing.sublist(o, o + 3), [0.5, 0.0, 0.0]);
    // Pass: the hand as it is.
    final pass = enc.actionFeatures(
      TichuTurn(TurnType.none, const []),
      isPass: true,
    );
    expect(pass.sublist(o, o + 3), [0.25, 1 / 7, 1.0]);
  });
}
