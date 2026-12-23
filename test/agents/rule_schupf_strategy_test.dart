import 'dart:math';

import 'package:flutter_test/flutter_test.dart';
import 'package:tichu/agents/bot_config.dart';
import 'package:tichu/agents/endgame_search.dart';
import 'package:tichu/agents/nn/feature_encoder.dart';
import 'package:tichu/agents/nn/mlp.dart';
import 'package:tichu/agents/partner_convention.dart';
import 'package:tichu/agents/rule_schupf_strategy.dart';
import 'package:tichu/game/game_actions.dart';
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
    for (final f in CardFace.ranks.take(12))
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

/// Whether [pass] keeps 2+HC Odd: with no high card left after the cards for
/// the opponents an even card for the partner, with one that card, with more
/// an odd one.
bool _conforms(List<Card> hand, SchupfAction pass) {
  final high =
      PartnerConvention.highCards(hand) -
      PartnerConvention.highCards([pass.toLeft, pass.toRight]);
  final card = pass.toPartner;
  if (high == 1) return PartnerConvention.isHighCard(card);
  return !PartnerConvention.isHighCard(card) &&
      PartnerConvention.isOdd(card) == (high >= 2);
}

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

    test('a human partner gets the same pass as a bot', () async {
      final players = [
        for (final p in aiTestPlayers)
          GamePlayer(
            id: p.id,
            name: p.name,
            seat: p.seat,
            type: p.id == aiTestPartnerId ? PlayerType.human : p.type,
          ),
      ];
      Future<CardFace> toPartner(List<CardFace> faces) async =>
          (await _strategy.selectSchupfCards(
            aiSnapshot(
              myHand: [for (final f in faces) _c(f)],
              players: players,
            ),
            aiTestSelfId,
          )).toPartner.face;
      const low = [CardFace.two, CardFace.three, CardFace.queen, CardFace.king];
      expect(await toPartner([CardFace.phoenix, ...low]), CardFace.phoenix);
      expect(await toPartner(low), CardFace.queen);
      expect(
        await toPartner([
          CardFace.ace,
          CardFace.dragon,
          CardFace.seven,
          ...low,
        ]),
        isIn([CardFace.king, CardFace.seven]),
      );
    });
  });

  group('RuleSchupfStrategy, opponents', () {
    test('the two lowest cards, by the pass order', () async {
      final hand = [
        for (final (i, f)
            in CardFace.ranks.where((f) => f != CardFace.four).indexed)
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
      final ok = _conforms(hand, pass);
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
    const search = EndgameSearch(maxCards: 14, halvingBudget: 8);
    final rule = BotConfig(play: play, ruleSchupf: true, endgameSearch: search);
    expect(rule.convention, _convention);
    final agent = rule.build(aiTestSelfId);
    expect(agent.schupfStrategy, isA<RuleSchupfStrategy>());
    expect(agent.endgameSearch!.partnerConvention, _convention);
    final net = BotConfig(play: play, endgameSearch: search);
    expect(net.convention, PartnerConvention.none);
    expect(
      net.build(aiTestSelfId).endgameSearch!.partnerConvention,
      PartnerConvention.none,
    );
  });
}
