import 'dart:math';

import 'package:flutter_test/flutter_test.dart';
import 'package:tichu/agents/agent_decisions.dart';
import 'package:tichu/agents/endgame_search.dart';
import 'package:tichu/agents/partner_convention.dart';
import 'package:tichu/game/engine.dart';
import 'package:tichu/game/game_actions.dart';
import 'package:tichu/game/game_snapshot.dart';
import 'package:tichu/game/game_types.dart';
import 'package:tichu/game/round_log.dart';
import 'package:tichu/game/scoring/score_state.dart';
import 'package:tichu/game/turn/find_turn.dart';
import 'package:tichu/game/turn/hand.dart';
import 'package:tichu/game/turn/tichu_data.dart';

import '../utils/test_bots.dart';

Card _c(CardFace f, [CardColor c = CardColor.black]) => Card(f, c);

const PartnerConvention _convention = PartnerConvention.twoHighCardsOdd;

void main() {
  test('odd cards: 3, 5, ..., K, the Mah Jong and the Dog', () {
    expect(
      [
        for (final face in CardFace.values)
          if (PartnerConvention.isOdd(Card(face, CardColor.special))) face,
      ],
      [
        CardFace.mahJong,
        CardFace.three,
        CardFace.five,
        CardFace.seven,
        CardFace.nine,
        CardFace.jack,
        CardFace.king,
        CardFace.dog,
      ],
    );
  });

  group('2+HC Odd', () {
    test('promises', () {
      expect(_convention.promise(_c(CardFace.king)), HighCardPromise.twoOrMore);
      expect(_convention.promise(_c(CardFace.ten)), HighCardPromise.zero);
      expect(_convention.promise(_c(CardFace.ace)), HighCardPromise.zero);
      expect(
        PartnerConvention.none.promise(_c(CardFace.king)),
        HighCardPromise.none,
      );
      expect(PartnerConvention.keeps(HighCardPromise.twoOrMore, 1), isFalse);
      expect(PartnerConvention.keeps(HighCardPromise.zero, 0), isTrue);
    });
    test('off when the team called Grand Tichu', () {
      expect(
        _convention.appliesTo(TichuCall.none, TichuCall.grandTichu),
        isFalse,
      );
      expect(_convention.appliesTo(TichuCall.tichu, TichuCall.none), isTrue);
    });
  });

  test('a promise broken by played cards cannot be read', () {
    expect(PartnerConvention.keepsSoFar(HighCardPromise.zero, 1), isFalse);
    expect(PartnerConvention.keepsSoFar(HighCardPromise.twoOrMore, 0), isTrue);
  });

  test('search worlds keep the partner promise', () async {
    final engine = GameEngine(random: Random(5));
    const players = [
      GamePlayer(id: 'p1', name: 'P1', seat: 0, type: PlayerType.automated),
      GamePlayer(id: 'p2', name: 'P2', seat: 1, type: PlayerType.automated),
      GamePlayer(id: 'p3', name: 'P3', seat: 2, type: PlayerType.automated),
      GamePlayer(id: 'p4', name: 'P4', seat: 3, type: PlayerType.automated),
    ];
    final state = engine.createGame(gameId: 'conv', players: players);
    final agents = [for (final p in players) testBots.build(p.seat)];
    while (true) {
      final request = AgentDecisions.next(state)!;
      if (request.decision == Decision.turn) break;
      final action = await AgentDecisions.resolve(
        request,
        agents[request.seat],
        GameSnapshot.of(state),
      );
      if (action != null) engine.applyAction(state, action);
    }
    // A player whose team called no Grand Tichu (the convention is off
    // otherwise); their partner passed them an odd card: 2+ high cards.
    final calls = state.score.tichuCalls;
    bool grand(int seat) => calls[seat] == TichuCall.grandTichu;
    final actor = players.firstWhere(
      (p) => !grand(p.seat) && !grand((p.seat + 2) % 4),
    );
    final partner = (actor.seat + 2) % 4;
    final real = state.schupf[partner]!;
    state.schupf[partner] = SchupfAction(
      playerId: players[partner].id,
      toLeft: real.toLeft,
      toPartner: _c(CardFace.three, CardColor.green),
      toRight: real.toRight,
    );
    final accept = conventionAccept(state, actor.seat, _convention)!;
    final gift = PartnerConvention.isHighCard(
      state.schupf[actor.seat]!.toPartner,
    );
    final random = Random(1);
    var kept = 0;
    for (var i = 0; i < 40; i++) {
      final deal = dealUnseen(state, actor.seat, random, accept: accept);
      final high = PartnerConvention.highCards(deal[partner]) - (gift ? 1 : 0);
      expect(accept(deal), high >= 2);
      if (high >= 2) kept++;
    }
    // Rejection sampling almost always finds such a deal.
    expect(kept, greaterThan(36));
    expect(
      () => dealUnseen(state, actor.seat, random, accept: accept, tries: 0),
      throwsArgumentError,
    );
    // Partner promised 0 high cards but already played one (an opponent
    // passed it): the promise cannot be read, so no filter.
    state.schupf[partner] = SchupfAction(
      playerId: players[partner].id,
      toLeft: real.toLeft,
      toPartner: _c(CardFace.two, CardColor.green),
      toRight: real.toRight,
    );
    final roundLog = state.roundLog;
    roundLog.add(
      RoundLogEntry(
        seat: partner,
        turn: getTurn([_c(CardFace.ace, CardColor.blue)]),
        trick: TichuTurn.of(TurnType.empty, Hand.empty, 0),
        trickWinner: null,
      ),
    );
    expect(conventionAccept(state, actor.seat, _convention), isNull);
    roundLog.removeLast();
    // An even card promises none: the worlds give the partner none (bar
    // the one the actor passed them).
    final none = conventionAccept(state, actor.seat, _convention)!;
    var noneKept = 0;
    for (var i = 0; i < 40; i++) {
      final deal = dealUnseen(state, actor.seat, random, accept: none);
      final high = PartnerConvention.highCards(deal[partner]) - (gift ? 1 : 0);
      if (high == 0) noneKept++;
    }
    expect(noneKept, greaterThan(36));
    // A human partner does not know the convention: no promise.
    final withHuman = state.copy();
    final bot = withHuman.players[partner];
    withHuman.players[partner] = GamePlayer(
      id: bot.id,
      name: bot.name,
      seat: bot.seat,
      type: PlayerType.human,
    );
    expect(conventionAccept(withHuman, actor.seat, _convention), isNull);
    // A Grand Tichu call in the team switches the convention off.
    state.score = state.score.withCall(partner, TichuCall.grandTichu);
    expect(conventionAccept(state, actor.seat, _convention), isNull);
    expect(conventionAccept(state, actor.seat, PartnerConvention.none), isNull);
  });
}
