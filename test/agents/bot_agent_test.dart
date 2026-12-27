import 'package:flutter_test/flutter_test.dart';
import 'package:tichu/agents/bot_agent.dart';
import 'package:tichu/agents/play_policy.dart';
import 'package:tichu/agents/schupf_strategy.dart';
import 'package:tichu/agents/tichu_call_strategy.dart';
import 'package:tichu/game/game_actions.dart';
import 'package:tichu/game/game_snapshot.dart';
import 'package:tichu/game/scoring/score_tracker.dart';
import 'package:tichu/game/turn/tichu_data.dart';

import 'ai_test_fixtures.dart';

/// Plays the first turn it is offered (never passes) and remembers what
/// it was offered.
class _FirstTurnPolicy implements PlayPolicy {
  List<TichuTurn>? offered;
  bool? offeredPass;

  @override
  TichuTurn? selectTurnOrPass(
    GameSnapshot snapshot,
    List<TichuTurn> legalTurns,
    DeckState deck,
    List<Card> hand, {
    required bool canPass,
  }) {
    offered = legalTurns;
    offeredPass = canPass;
    return legalTurns.first;
  }

  @override
  List<double> pointValues(
    GameSnapshot snapshot,
    List<TichuTurn> plays, {
    required bool canPass,
  }) => List.filled(plays.length + (canPass ? 1 : 0), 0);
}

class _CallTichu implements TichuCallStrategy {
  const _CallTichu(this.calls);

  final bool calls;

  @override
  Future<bool> shouldCallGrandTichu(
    GameSnapshot snapshot,
    String playerId,
  ) async => calls;

  @override
  Future<bool> shouldCallTichu(GameSnapshot snapshot, String playerId) async =>
      calls;

  @override
  Future<bool> shouldCallTichuBeforeSchupf(
    GameSnapshot snapshot,
    String playerId,
  ) async => calls;
}

class _FixedSchupf implements SchupfStrategy {
  const _FixedSchupf(this.toLeft, this.toPartner, this.toRight);

  final Card toLeft;
  final Card toPartner;
  final Card toRight;

  @override
  Future<SchupfAction> selectSchupfCards(
    GameSnapshot snapshot,
    String playerId,
  ) async => SchupfAction(
    playerId: playerId,
    toLeft: toLeft,
    toPartner: toPartner,
    toRight: toRight,
  );
}

DeckState _single(CardFace face, {CardFace wish = CardFace.none}) =>
    DeckState(TichuTurn(TurnType.single, [Card(face, CardColor.black)]), wish)
      ..currentWinner = aiTestLeftId;

void main() {
  late _FirstTurnPolicy policy;
  late BotAgent agent;

  setUp(() {
    policy = _FirstTurnPolicy();
    agent = BotAgent(aiTestSelfId, playPolicy: policy);
  });

  group('Tichu calls', () {
    BotAgent caller({required bool calls}) => BotAgent(
      aiTestSelfId,
      playPolicy: policy,
      tichuCallStrategy: _CallTichu(calls),
    );

    test('calls with its first card when the strategy wants it', () async {
      final action = await caller(calls: true).selectAction(
        aiSnapshot(
          myHand: aiDefaultHand(),
          canCallTichuByPlayer: {aiTestSelfId: true},
        ),
      );
      expect(action, isA<CallTichuAction>());
    });

    test('plays when the call is no longer open', () async {
      final action = await caller(calls: true).selectAction(
        aiSnapshot(
          myHand: aiDefaultHand(),
          canCallTichuByPlayer: {aiTestSelfId: false},
        ),
      );
      expect(action, isA<PlayTurnAction>());
    });

    test('plays when the strategy declines', () async {
      final action = await caller(calls: false).selectAction(
        aiSnapshot(
          myHand: aiDefaultHand(),
          canCallTichuByPlayer: {aiTestSelfId: true},
        ),
      );
      expect(action, isA<PlayTurnAction>());
    });

    for (final call in [TichuCall.tichu, TichuCall.grandTichu]) {
      test('never calls after the partner called ${call.name}', () async {
        final snapshot = aiSnapshot(
          myHand: aiDefaultHand(),
          canCallTichuByPlayer: {aiTestSelfId: true},
          tichuCalls: {aiTestPartnerId: call},
        );
        final bot = caller(calls: true);
        expect(await bot.selectAction(snapshot), isA<PlayTurnAction>());
        expect(await bot.shouldCallGrandTichu(snapshot), isFalse);
        expect(await bot.shouldCallTichuBeforeSchupf(snapshot), isFalse);
      });
    }
  });

  group('turns', () {
    test(
      'passes without asking the policy when nothing beats the trick',
      () async {
        final action = await agent.selectTurn(
          aiSnapshot(
            myHand: [Card(CardFace.two, CardColor.red)],
            deck: _single(CardFace.ace),
          ),
        );
        expect(action, isA<PassAction>());
        expect(policy.offered, isNull);
      },
    );

    test('offers only the plays that fulfil the wish', () async {
      await agent.selectTurn(
        aiSnapshot(
          myHand: [
            Card(CardFace.seven, CardColor.red),
            Card(CardFace.ten, CardColor.blue),
            Card(CardFace.king, CardColor.green),
          ],
          deck: _single(CardFace.five, wish: CardFace.seven),
        ),
      );
      expect(policy.offered, isNotEmpty);
      for (final turn in policy.offered!) {
        expect(turn.cards.any((c) => c.face == CardFace.seven), isTrue);
      }
      expect(policy.offeredPass, isFalse);
    });

    test('offers only the finishing plays when it can go out', () async {
      final hand = [
        Card(CardFace.nine, CardColor.red),
        Card(CardFace.nine, CardColor.blue),
      ];
      await agent.selectTurn(aiSnapshot(myHand: hand));
      expect(policy.offered, hasLength(1));
      expect(policy.offered!.single.cards, hasLength(2));
      expect(policy.offeredPass, isFalse);
    });

    test('never goes out ahead of a partner who called Tichu', () async {
      final action = await agent.selectTurn(
        aiSnapshot(
          myHand: [Card(CardFace.six, CardColor.red)],
          deck: _single(CardFace.five),
          otherHands: {
            aiTestPartnerId: [Card(CardFace.ace, CardColor.red)],
          },
          tichuCalls: {aiTestPartnerId: TichuCall.tichu},
        ),
      );
      expect(action, isA<PassAction>());
      expect(policy.offered, isNull);
    });

    test('leads anything but its last cards while the partner Tichu is '
        'open', () async {
      final hand = [
        Card(CardFace.six, CardColor.red),
        Card(CardFace.six, CardColor.blue),
        Card(CardFace.nine, CardColor.green),
      ];
      await agent.selectTurn(
        aiSnapshot(
          myHand: hand,
          otherHands: {
            aiTestPartnerId: [Card(CardFace.ace, CardColor.red)],
          },
          tichuCalls: {aiTestPartnerId: TichuCall.tichu},
        ),
      );
      expect(policy.offered, isNotEmpty);
      expect(policy.offered!.every((t) => t.cards.length < 3), isTrue);
    });

    test('hands the engine the turn it chose', () async {
      final action = await agent.selectTurn(
        aiSnapshot(myHand: [Card(CardFace.two, CardColor.red)]),
      ) as PlayTurnAction;
      expect(action.turn?.type, TurnType.single);
      expect(action.turn?.cards, action.cards);
    });

    test('leaves the Dog for the engine to read', () async {
      final action = await agent.selectTurn(
        aiSnapshot(myHand: [Card(CardFace.dog, CardColor.special)]),
      ) as PlayTurnAction;
      expect(action.turn, isNull);
    });
  });

  test('wishes for the card it schupfed to the next player', () async {
    final schupfed = Card(CardFace.seven, CardColor.red);
    final bot = BotAgent(
      aiTestSelfId,
      playPolicy: policy,
      schupfStrategy: _FixedSchupf(
        schupfed,
        Card(CardFace.three, CardColor.green),
        Card(CardFace.two, CardColor.black),
      ),
    );
    await bot.selectSchupfCards(
      aiSnapshot(
        myHand: [
          schupfed,
          Card(CardFace.three, CardColor.green),
          Card(CardFace.two, CardColor.black),
          Card(CardFace.mahJong, CardColor.special),
        ],
      ),
    );

    // The Mah Jong is the only card left, so it is played with a wish; the
    // left opponent still holds the seven.
    final action = await bot.selectTurn(
      aiSnapshot(
        myHand: [Card(CardFace.mahJong, CardColor.special)],
        otherHands: {
          aiTestLeftId: [schupfed, ...aiDefaultHand()],
        },
      ),
    );
    expect((action as PlayTurnAction).inputWish, CardFace.seven);
  });
}
