import 'package:flutter_test/flutter_test.dart';
import 'package:tichu/agents/play_tactics_policy.dart';
import 'package:tichu/agents/table_relationships.dart';
import 'package:tichu/game/game_actions.dart';
import 'package:tichu/game/scoring/score_tracker.dart';
import 'package:tichu/game/turn/tichu_data.dart';

import 'ai_test_fixtures.dart';

void main() {
  const policy = PlayTacticsPolicy();

  group('PlayTacticsPolicy', () {
    test('selectPartnerFinishLead chooses lowest non-dragon single', () {
      final snapshot = aiSnapshot(
        myHand: aiDefaultHand(),
        tichuCalls: {aiTestPartnerId: TichuCall.tichu},
        otherHands: {
          aiTestLeftId: aiDefaultHand(),
          aiTestPartnerId: [Card(CardFace.ace, CardColor.red)],
          aiTestRightId: aiDefaultHand(),
        },
      );
      final legalTurns = [
        TichuTurn(TurnType.single, [Card(CardFace.dragon, CardColor.special)]),
        TichuTurn(TurnType.single, [Card(CardFace.five, CardColor.red)]),
      ];

      final selected = policy.selectPartnerFinishLead(
        snapshot: snapshot,
        legalTurns: legalTurns,
        isLeading: true,
        table: TableRelationships(snapshot, aiTestSelfId),
      );

      expect(selected, isNotNull);
      expect(selected!.cards.first.face, CardFace.five);
    });

    group('selectPartnerSupportPass', () {
      final king = TichuTurn(TurnType.single, [
        Card(CardFace.king, CardColor.red),
      ]);
      final aceTen = [
        Card(CardFace.ace, CardColor.red),
        Card(CardFace.ten, CardColor.blue),
      ];
      const partnerTichu = {aiTestPartnerId: TichuCall.tichu};

      PassAction? supportPass(
        TichuTurn trick, {
        String winner = aiTestPartnerId,
        List<Card>? hand,
        Map<String, TichuCall> calls = partnerTichu,
        CardFace wish = CardFace.none,
        List<Card>? partnerHand,
      }) {
        final deck = DeckState(trick, wish)..currentWinner = winner;
        final snapshot = aiSnapshot(
          myHand: hand ?? aceTen,
          deck: deck,
          tichuCalls: calls,
          otherHands: {aiTestPartnerId: ?partnerHand},
          lastPlayedBy: winner,
          lastPlayedTurn: trick,
        );
        return policy.selectPartnerSupportPass(
          playerId: aiTestSelfId,
          snapshot: snapshot,
          deck: deck,
          hand: snapshot.hands[aiTestSelfId]!,
          table: TableRelationships(snapshot, aiTestSelfId),
        );
      }

      test("passes on the calling partner's high single or pair", () {
        expect(supportPass(king), isA<PassAction>());
        final tens = TichuTurn(TurnType.pair, [
          Card(CardFace.ten, CardColor.red),
          Card(CardFace.ten, CardColor.blue),
        ]);
        expect(supportPass(tens), isA<PassAction>());
      });

      test('not when an opponent holds the trick', () {
        expect(supportPass(king, winner: aiTestLeftId), isNull);
      });

      test('not when I called Tichu too', () {
        expect(
          supportPass(
            king,
            calls: {...partnerTichu, aiTestSelfId: TichuCall.tichu},
          ),
          isNull,
        );
      });

      test('not when the partner is out', () {
        expect(supportPass(king, partnerHand: const []), isNull);
      });

      test('not when I must meet the wish', () {
        expect(supportPass(king, wish: CardFace.ace), isNull);
      });
    });

    test(
      'selectPartnerGrandTichuDogLead returns dog when leading after own win',
      () {
        final snapshot = aiSnapshot(
          myHand: [
            Card(CardFace.dog, CardColor.special),
            Card(CardFace.five, CardColor.red),
          ],
          tichuCalls: {aiTestPartnerId: TichuCall.grandTichu},
          lastPlayedBy: aiTestSelfId,
        );
        final legalTurns = [
          TichuTurn(TurnType.dog, [Card(CardFace.dog, CardColor.special)]),
          TichuTurn(TurnType.single, [Card(CardFace.five, CardColor.red)]),
        ];

        final selected = policy.selectPartnerGrandTichuDogLead(
          playerId: aiTestSelfId,
          snapshot: snapshot,
          legalTurns: legalTurns,
          isLeading: true,
          table: TableRelationships(snapshot, aiTestSelfId),
        );

        expect(selected, isNotNull);
        expect(selected!.type, TurnType.dog);
      },
    );

    test('selectEarlyDogLead returns dog when leading', () {
      final legalTurns = [
        TichuTurn(TurnType.dog, [Card(CardFace.dog, CardColor.special)]),
        TichuTurn(TurnType.single, [Card(CardFace.five, CardColor.red)]),
      ];

      final selected = policy.selectEarlyDogLead(
        legalTurns: legalTurns,
        isLeading: true,
      );

      expect(selected, isNotNull);
      expect(selected!.type, TurnType.dog);
    });

    test('selectSingletonResponse prefers lowest true singleton', () {
      final hand = [
        Card(CardFace.five, CardColor.red),
        Card(CardFace.eight, CardColor.red),
        Card(CardFace.eight, CardColor.blue),
        Card(CardFace.king, CardColor.green),
      ];
      final deck = DeckState(
        TichuTurn(TurnType.single, [Card(CardFace.three, CardColor.black)]),
        CardFace.none,
      );
      final legalTurns = [
        TichuTurn(TurnType.single, [Card(CardFace.five, CardColor.red)]),
        TichuTurn(TurnType.single, [Card(CardFace.eight, CardColor.red)]),
        TichuTurn(TurnType.single, [Card(CardFace.eight, CardColor.blue)]),
        TichuTurn(TurnType.single, [Card(CardFace.king, CardColor.green)]),
      ];

      final selected = policy.selectSingletonResponse(
        legalTurns: legalTurns,
        deck: deck,
        hand: hand,
      );

      expect(selected, isNotNull);
      expect(selected!.cards.first.face, CardFace.five);
    });

    test('filterWishValidPlays enforces mahjong wish constraint', () {
      final deck = DeckState(
        TichuTurn(TurnType.single, [Card(CardFace.five, CardColor.red)]),
        CardFace.seven,
      );
      final hand = [
        Card(CardFace.seven, CardColor.red),
        Card(CardFace.king, CardColor.blue),
      ];
      final legalTurns = [
        TichuTurn(TurnType.single, [Card(CardFace.seven, CardColor.red)]),
        TichuTurn(TurnType.single, [Card(CardFace.king, CardColor.blue)]),
      ];

      final valid = policy.filterWishValidPlays(
        deck: deck,
        legalTurns: legalTurns,
        hand: hand,
      );

      expect(valid, hasLength(1));
      expect(valid.first.cards.first.face, CardFace.seven);
    });
  });
}
