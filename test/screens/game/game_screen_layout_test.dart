import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart' hide Card;
import 'package:tichu/game/game_snapshot.dart';
import 'package:tichu/game/game_types.dart';
import 'package:tichu/game/scoring/score_tracker.dart';
import 'package:tichu/game/turn/tichu_data.dart';
import 'package:tichu/screens/game/game_screen.dart';
import 'package:tichu/screens/game/widgets/schupf_panel.dart';
import 'package:tichu/theme/app_theme.dart';
import 'package:tichu/widgets/card_widget.dart';
import 'package:tichu/widgets/trick_display.dart';

import '../../utils/test_game_fixtures.dart';
import '../../utils/test_game_match_service.dart';

/// Phones (portrait and landscape; 412 wide: a Pixel 7 in the browser,
/// with and without the address bar) and laptop / desktop windows.
const _sizes = <Size>[
  Size(360, 780),
  Size(412, 839),
  Size(780, 360),
  Size(915, 412),
  Size(1366, 768),
  Size(1920, 1080),
];

final List<Card> _fullHand = [
  for (final face in CardFace.ranks) Card(face, CardColor.red),
  Card(CardFace.dragon, CardColor.special),
];

void main() {
  for (final size in _sizes) {
    testWidgets('every phase fits at ${size.width.toInt()}x'
        '${size.height.toInt()}', (tester) async {
      tester.view
        ..physicalSize = size * 2.625
        ..devicePixelRatio = 2.625;
      addTearDown(tester.view.reset);

      /// A fresh game screen showing [snapshot].
      Future<void> show(PlayerSnapshot snapshot) async {
        final backend = FakeGameMatchService();
        await tester.pumpWidget(
          MaterialApp(
            key: UniqueKey(),
            theme: AppTheme.darkTheme,
            home: GameScreen(
              matchService: backend,
              sessionHandle: backend.sessionHandle,
            ),
          ),
        );
        backend.emit(snapshot);
        await tester.pump();
        expect(tester.takeException(), isNull);
        // Every text is drawn in a font the app bundles: a style without a
        // family falls back to whatever the platform has.
        for (final paragraph in tester.renderObjectList<RenderParagraph>(
          find.byType(RichText),
        )) {
          expect(
            paragraph.text.style?.fontFamily,
            anyOf('Roboto', 'MaterialIcons'),
            reason: paragraph.text.toPlainText(),
          );
        }
      }

      void expectCardsOnScreen() {
        for (final element in find.byType(CardWidget).evaluate()) {
          final rect = tester.getRect(find.byWidget(element.widget));
          expect(rect.top, greaterThanOrEqualTo(-0.5), reason: '$rect');
          expect(rect.left, greaterThanOrEqualTo(-0.5), reason: '$rect');
          expect(rect.bottom, lessThanOrEqualTo(size.height + 0.5));
          expect(rect.right, lessThanOrEqualTo(size.width + 0.5));
        }
      }

      final opponentCounts = {
        testOpponentLeftId: _fullHand.length,
        testOpponentPartnerId: _fullHand.length,
        testOpponentRightId: _fullHand.length,
      };

      // Grand Tichu: the first eight cards.
      final eight = _fullHand.take(8).toList();
      await show(
        buildPlayerSnapshot(
          phase: GamePhase.grandTichu,
          currentPlayerId: testHumanId,
          hand: eight,
          opponentCardCounts: {
            for (final id in opponentCounts.keys) id: eight.length,
          },
        ),
      );
      expectCardsOnScreen();

      // Schupf.
      await show(
        buildPlayerSnapshot(
          phase: GamePhase.schupf,
          currentPlayerId: testHumanId,
          hand: _fullHand,
          opponentCardCounts: opponentCounts,
        ),
      );
      expect(
        tester.getRect(find.byType(SchupfPanel)).bottom,
        lessThanOrEqualTo(size.height + 0.5),
      );
      expect(
        tester.getRect(find.text('Schupf')).bottom,
        lessThanOrEqualTo(size.height),
      );
      expectCardsOnScreen();

      // Play, a full hand.
      await show(
        buildPlayerSnapshot(
          currentPlayerId: testHumanId,
          hand: _fullHand,
          canCallTichu: true,
          opponentCardCounts: opponentCounts,
        ),
      );
      expectCardsOnScreen();
      for (final element in find.byType(CardWidget).evaluate()) {
        expect(
          tester.getSize(find.byWidget(element.widget)).height,
          greaterThanOrEqualTo(70),
          reason: 'card too small',
        );
      }
      for (final text in ['PLAY', 'Pass', 'Tichu']) {
        expect(
          tester.getRect(find.text(text)).bottom,
          lessThanOrEqualTo(size.height),
          reason: text,
        );
      }

      // A busy table: a trick, a bot's staged move, calls, a wish.
      final trick = [
        for (final face in [CardFace.five, CardFace.six, CardFace.seven])
          Card(face, CardColor.blue),
        Card(CardFace.eight, CardColor.green),
        Card(CardFace.nine, CardColor.green),
      ];
      await show(
        buildPlayerSnapshot(
          currentPlayerId: testHumanId,
          hand: _fullHand,
          hasBombInHand: true,
          deck: DeckState(TichuTurn(TurnType.straight, trick), CardFace.none),
          lastPlayedBy: testOpponentLeftId,
          trickPoints: 25,
          activeWish: CardFace.king,
          pendingOpponentPlayerId: testOpponentPartnerId,
          pendingOpponentCards: [
            for (final face in [
              CardFace.ten,
              CardFace.jack,
              CardFace.queen,
              CardFace.king,
              CardFace.ace,
            ])
              Card(face, CardColor.red),
          ],
          opponentAwaitingConfirmation: true,
          scoreState: const ScoreState(
            roundNumber: 3,
            teamOneTotal: 340,
            teamTwoTotal: 285,
            teamOneRound: 0,
            teamTwoRound: 0,
            playerRoundPoints: {},
            roundComplete: false,
            targetScore: 1000,
            gameComplete: false,
            winningTeam: null,
            finishOrder: [],
            rounds: [],
            tichuCalls: {
              testHumanId: TichuCall.grandTichu,
              testOpponentLeftId: TichuCall.tichu,
            },
          ),
        ),
      );
      expect(find.text('GRAND'), findsOneWidget);
      expectCardsOnScreen();
      // Staged (pending) partner cards never cover the trick.
      final trickRect = tester.getRect(find.byType(TrickDisplay));
      for (final element in find.byType(CardWidget).evaluate()) {
        final card = (element.widget as CardWidget).card;
        if (card.color != CardColor.red || card.face == CardFace.dragon) {
          continue;
        }
        final rect = tester.getRect(find.byWidget(element.widget));
        if (rect.bottom > size.height * 0.75) continue; // hand cards
        expect(rect.overlaps(trickRect), isFalse, reason: '$card $rect');
      }

      // The match is over.
      await show(
        buildPlayerSnapshot(
          currentPlayerId: testOpponentLeftId,
          hand: const [],
          scoreState: const ScoreState(
            roundNumber: 9,
            teamOneTotal: 1020,
            teamTwoTotal: 640,
            teamOneRound: 0,
            teamTwoRound: 0,
            playerRoundPoints: {},
            roundComplete: false,
            targetScore: 1000,
            gameComplete: true,
            winningTeam: 0,
            finishOrder: [testHumanId, testOpponentLeftId],
            rounds: [],
            tichuCalls: {testHumanId: TichuCall.tichu},
          ),
        ),
      );
      // No result banner on the table: "Continue to score" leads to the
      // summary, which shows the winner.
      expect(find.textContaining('Your team wins'), findsNothing);
      expect(find.text('PLAY'), findsNothing);
    });
  }
}
