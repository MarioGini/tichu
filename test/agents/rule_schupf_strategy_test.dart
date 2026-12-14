import 'dart:math';

import 'package:flutter_test/flutter_test.dart';
import 'package:tichu/agents/bot_config.dart';
import 'package:tichu/agents/endgame_search.dart';
import 'package:tichu/agents/hand_plays.dart';
import 'package:tichu/agents/nn/feature_encoder.dart';
import 'package:tichu/agents/nn/mlp.dart';
import 'package:tichu/agents/partner_convention.dart';
import 'package:tichu/agents/rule_schupf_strategy.dart';
import 'package:tichu/agents/smart_ai_agent.dart';
import 'package:tichu/game/game_types.dart';
import 'package:tichu/game/scoring/score_tracker.dart';
import 'package:tichu/game/turn/tichu_data.dart';
import 'package:tichu/game/turn/utils/bomb_utils.dart';

import 'ai_test_fixtures.dart';

Card _c(CardFace f, [CardColor c = CardColor.black]) => Card(f, c);

const _strategy = RuleSchupfStrategy();
const PartnerConvention _convention = PartnerConvention.twoHighCardsOdd;

/// 14 cards: [extra] plus low filler cards (pairs, no bomb).
List<Card> _hand(List<Card> extra) {
  final filler = [
    for (final f in [
      CardFace.two,
      CardFace.three,
      CardFace.four,
      CardFace.five,
      CardFace.six,
      CardFace.seven,
      CardFace.eight,
      CardFace.nine,
      CardFace.ten,
      CardFace.jack,
      CardFace.queen,
      CardFace.king,
    ])
      // Alternating colours: no straight flush.
      for (final color
          in f.index.isEven
              ? [CardColor.red, CardColor.green]
              : [CardColor.blue, CardColor.black])
        if (!extra.any((c) => c.face == f && c.color == color)) Card(f, color),
  ];
  return [...extra, ...filler.take(14 - extra.length)];
}

List<Card> _deck() => [
  for (final f in CardFace.values)
    if (f != CardFace.none &&
        f != CardFace.mahJong &&
        f != CardFace.dog &&
        f != CardFace.phoenix &&
        f != CardFace.dragon)
      for (final color in [
        CardColor.black,
        CardColor.green,
        CardColor.red,
        CardColor.blue,
      ])
        Card(f, color),
  for (final f in [
    CardFace.mahJong,
    CardFace.dog,
    CardFace.phoenix,
    CardFace.dragon,
  ])
    Card(f, CardColor.special),
];

void main() {
  group('RuleSchupfStrategy, 2+HC Odd to the partner', () {
    test('one high card: passes it', () async {
      final hand = [
        _c(CardFace.ace),
        _c(CardFace.two),
        _c(CardFace.three),
        _c(CardFace.queen),
        _c(CardFace.king),
      ];
      final pass = await _strategy.selectSchupfCards(
        aiSnapshot(myHand: hand),
        aiTestSelfId,
      );
      expect(pass.toPartner.face, CardFace.ace);
      expect(_convention.promise(pass.toPartner), HighCardPromise.zero);
    });

    test('no high card: passes the highest even card', () async {
      final hand = [
        _c(CardFace.two),
        _c(CardFace.three),
        _c(CardFace.six),
        _c(CardFace.queen),
        _c(CardFace.king),
      ];
      final pass = await _strategy.selectSchupfCards(
        aiSnapshot(myHand: hand),
        aiTestSelfId,
      );
      expect(pass.toPartner.face, CardFace.queen);
      expect(_convention.promise(pass.toPartner), HighCardPromise.zero);
    });

    test('two high cards: passes the highest odd card', () async {
      // Not a Tichu hand (it does not go out first).
      final hand = [
        _c(CardFace.ace),
        _c(CardFace.dragon, CardColor.special),
        _c(CardFace.two),
        _c(CardFace.three),
        _c(CardFace.four),
        _c(CardFace.six),
        _c(CardFace.eight),
        _c(CardFace.queen),
        _c(CardFace.king),
      ];
      final pass = await _strategy.selectSchupfCards(
        aiSnapshot(myHand: hand),
        aiTestSelfId,
      );
      expect(pass.toPartner.face, CardFace.king);
      expect(_convention.promise(pass.toPartner), HighCardPromise.twoOrMore);
    });

    test('a hand that goes out first passes the Dog', () async {
      final hand = [
        _c(CardFace.ace),
        _c(CardFace.ace, CardColor.red),
        _c(CardFace.dragon, CardColor.special),
        _c(CardFace.phoenix, CardColor.special),
        _c(CardFace.dog, CardColor.special),
        _c(CardFace.two),
        _c(CardFace.three),
        _c(CardFace.king),
      ];
      final pass = await _strategy.selectSchupfCards(
        aiSnapshot(myHand: hand, tichuCalls: {aiTestSelfId: TichuCall.tichu}),
        aiTestSelfId,
      );
      expect(pass.toPartner.face, CardFace.dog);
      expect(_convention.promise(pass.toPartner), HighCardPromise.twoOrMore);
    });

    test('a Grand Tichu partner gets the strongest card', () async {
      final hand = [
        _c(CardFace.ace),
        _c(CardFace.dragon, CardColor.special),
        _c(CardFace.two),
        _c(CardFace.three),
        _c(CardFace.king),
      ];
      final pass = await _strategy.selectSchupfCards(
        aiSnapshot(
          myHand: hand,
          tichuCalls: {aiTestPartnerId: TichuCall.grandTichu},
        ),
        aiTestSelfId,
      );
      expect(pass.toPartner.face, CardFace.dragon);
    });

    test('a human partner gets the highest normal card, no signal', () async {
      final hand = [
        _c(CardFace.ace),
        _c(CardFace.two),
        _c(CardFace.three),
        _c(CardFace.queen),
        _c(CardFace.king),
      ];
      final players = [
        for (final p in aiTestPlayers)
          if (p.id == aiTestPartnerId)
            GamePlayer(
              id: p.id,
              name: p.name,
              seat: p.seat,
              type: PlayerType.human,
            )
          else
            p,
      ];
      final pass = await _strategy.selectSchupfCards(
        aiSnapshot(myHand: hand, players: players),
        aiTestSelfId,
      );
      expect(pass.toPartner.face, CardFace.king);
    });
  });

  group('RuleSchupfStrategy, opponents', () {
    test('the two lowest cards, by the pass order', () async {
      final hand = [
        for (final (i, f) in [
          CardFace.two,
          CardFace.three,
          CardFace.five,
          CardFace.six,
          CardFace.seven,
          CardFace.eight,
          CardFace.nine,
          CardFace.ten,
          CardFace.jack,
          CardFace.queen,
          CardFace.king,
          CardFace.ace,
        ].indexed)
          Card(f, CardColor.values[i % 4]),
      ];
      final pass = await _strategy.selectSchupfCards(
        aiSnapshot(myHand: hand),
        aiTestSelfId,
      );
      expect(pass.toLeft.face, CardFace.three);
      expect(pass.toRight.face, CardFace.two);
    });

    test("left and right by Fuegi's order 3 5 7 9 J K A Q 10 8 6 4 2", () {
      (CardFace, CardFace) order(CardFace a, CardFace b) {
        final (l, r) = RuleSchupfStrategy.leftRight(_c(a), _c(b));
        return (l.face, r.face);
      }

      // Two odd cards: the higher right.
      expect(order(CardFace.three, CardFace.five), (
        CardFace.three,
        CardFace.five,
      ));
      // Two even cards: the lower right.
      expect(order(CardFace.two, CardFace.four), (CardFace.four, CardFace.two));
      // An odd and an even card: the even one right.
      expect(order(CardFace.four, CardFace.three), (
        CardFace.three,
        CardFace.four,
      ));
      // Jacks and Kings odd, Aces and Queens even.
      expect(order(CardFace.queen, CardFace.jack), (
        CardFace.jack,
        CardFace.queen,
      ));
      expect(order(CardFace.ace, CardFace.king), (CardFace.king, CardFace.ace));
    });

    test('a split pair: the later suit alphabetically goes right', () {
      final black = _c(CardFace.two);
      final red = _c(CardFace.two, CardColor.red);
      final green = _c(CardFace.two, CardColor.green);
      final blue = _c(CardFace.two, CardColor.blue);
      expect(RuleSchupfStrategy.leftRight(red, black), (black, red));
      expect(RuleSchupfStrategy.leftRight(green, red), (green, red));
      expect(RuleSchupfStrategy.leftRight(blue, green), (blue, green));
      expect(RuleSchupfStrategy.leftRight(black, blue), (black, blue));
    });

    test('an opponent who called Tichu gets the Dog', () async {
      final hand = _hand([
        _c(CardFace.dog, CardColor.special),
        _c(CardFace.two),
        _c(CardFace.ace),
      ]);
      final pass = await _strategy.selectSchupfCards(
        aiSnapshot(myHand: hand, tichuCalls: {aiTestRightId: TichuCall.tichu}),
        aiTestSelfId,
      );
      expect(pass.toRight.face, CardFace.dog);
      expect(pass.toLeft.face, CardFace.two);
    });

    test('keeps a bomb', () async {
      final hand = _hand([
        for (final color in [
          CardColor.black,
          CardColor.blue,
          CardColor.red,
          CardColor.green,
        ])
          Card(CardFace.two, color),
        _c(CardFace.ace),
      ]);
      final pass = await _strategy.selectSchupfCards(
        aiSnapshot(myHand: hand),
        aiTestSelfId,
      );
      for (final card in [pass.toLeft, pass.toPartner, pass.toRight]) {
        expect(card.face, isNot(CardFace.two));
      }
    });
  });

  test('a Tichu caller keeps the hand that needs the fewest plays', () async {
    // D 222 5 77 TTT Q AAA: passing 2, 5, 2 by rank alone breaks the
    // triple 2s and keeps 5 plays. Keeping two 2s for AAA-22 and TTT-77
    // goes out in 3: Dragon and the two full houses.
    final hand = [
      _c(CardFace.dragon, CardColor.special),
      _c(CardFace.two),
      _c(CardFace.two, CardColor.blue),
      _c(CardFace.two, CardColor.red),
      _c(CardFace.five),
      _c(CardFace.seven),
      _c(CardFace.seven, CardColor.blue),
      _c(CardFace.ten),
      _c(CardFace.ten, CardColor.blue),
      _c(CardFace.ten, CardColor.red),
      _c(CardFace.queen),
      _c(CardFace.ace),
      _c(CardFace.ace, CardColor.blue),
      _c(CardFace.ace, CardColor.red),
    ];
    final pass = await _strategy.selectSchupfCards(
      aiSnapshot(myHand: hand, tichuCalls: {aiTestSelfId: TichuCall.tichu}),
      aiTestSelfId,
    );
    final gone = {pass.toLeft, pass.toPartner, pass.toRight};
    final kept = hand.where((c) => !gone.contains(c));
    expect(HandPlays.of(kept)[0], 3);
    expect(
      _convention.conforms(
        hand,
        pass.toPartner,
        toOpponents: [pass.toLeft, pass.toRight],
      ),
      isTrue,
    );
    for (final card in [pass.toLeft, pass.toRight]) {
      expect(PartnerConvention.isHighCard(card), isFalse);
    }
  });

  test('random hands: valid passes that keep the promise', () async {
    final random = Random(7);
    var conforming = 0;
    var brokenBombs = 0;
    const deals = 2000;
    for (var i = 0; i < deals; i++) {
      final hand = (_deck()..shuffle(random)).take(14).toList();
      final pass = await _strategy.selectSchupfCards(
        aiSnapshot(myHand: hand),
        aiTestSelfId,
      );
      final cards = [pass.toLeft, pass.toPartner, pass.toRight];
      expect(cards.toSet().length, 3);
      expect(cards.every(hand.contains), isTrue);
      for (final card in [pass.toLeft, pass.toRight]) {
        expect(PartnerConvention.isHighCard(card), isFalse);
        expect(card.face, isNot(CardFace.mahJong));
      }
      final kept = [...hand]..removeWhere(cards.contains);
      if (hasBombInHand(hand) && !hasBombInHand(kept)) brokenBombs++;
      final ok = _convention.conforms(
        hand,
        pass.toPartner,
        toOpponents: [pass.toLeft, pass.toRight],
      );
      if (ok) conforming++;
      // What the partner reads is what the passer kept.
      final highKept =
          PartnerConvention.highCards(hand) -
          (PartnerConvention.isHighCard(pass.toPartner) ? 1 : 0);
      if (ok) {
        expect(
          PartnerConvention.keeps(
            _convention.promise(pass.toPartner),
            highKept,
          ),
          isTrue,
        );
      }
    }
    // Only a hand without any card of the right parity breaks it.
    expect(conforming, greaterThan(deals * 0.99));
    // Only a lone high card of a straight flush is passed out of a bomb.
    expect(brokenBombs, lessThan(deals * 0.002));
  });

  test('the rule schupf makes the search read the promise', () {
    final play = LoadedNet(
      Mlp(layerSizes: [totalFeatureCount, 4, 1], seed: 1),
      0,
      1,
    );
    const search = EndgameSearch(maxCards: 14);
    final rule = BotConfig(play: play, ruleSchupf: true, endgameSearch: search);
    expect(rule.convention, _convention);
    final agent = rule.build(aiTestSelfId) as SmartAiAgent;
    expect(agent.schupfStrategy, isA<RuleSchupfStrategy>());
    expect(agent.endgameSearch!.partnerConvention, _convention);
    final net = BotConfig(play: play, endgameSearch: search);
    expect(net.convention, PartnerConvention.none);
    expect(
      (net.build(
        aiTestSelfId,
      ) as SmartAiAgent).endgameSearch!.partnerConvention,
      PartnerConvention.none,
    );
  });
}
