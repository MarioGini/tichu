import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart' hide Card;
import 'package:tichu/game/game_types.dart';
import 'package:tichu/game/turn/tichu_data.dart';
import 'package:tichu/screens/game/game_screen.dart';

import '../../utils/test_game_fixtures.dart';
import '../../utils/test_game_match_service.dart';

/// The two first-party formats: phones (portrait and landscape) and
/// laptop / desktop windows.
const _sizes = <Size>[
  Size(360, 780),
  Size(393, 852),
  Size(430, 932),
  Size(780, 360),
  Size(852, 393),
  Size(932, 430),
  Size(1280, 800),
  Size(1366, 768),
  Size(1920, 1080),
];

final List<Card> _fullHand = [
  for (final face in CardFace.values.where(
    (face) =>
        face.index >= CardFace.two.index && face.index <= CardFace.ace.index,
  ))
    Card(face, CardColor.red),
  Card(CardFace.dragon, CardColor.special),
];

/// Loads Roboto from the Flutter SDK: with the test font (Ahem) text is
/// shorter than on a device and a panel that overflows by a few pixels
/// still passes.
Future<void> _loadRoboto() async {
  final fonts =
      '${Platform.environment['FLUTTER_ROOT']}/bin/cache/artifacts/'
      'material_fonts';
  final loader = FontLoader('Roboto')
    ..addFont(
      Future.value(
        ByteData.sublistView(
          File('$fonts/Roboto-Regular.ttf').readAsBytesSync(),
        ),
      ),
    );
  await loader.load();
}

void main() {
  setUpAll(_loadRoboto);

  for (final size in _sizes) {
    for (final phase in GamePhase.values) {
      testWidgets('${phase.name} fits a full hand at ${size.width.toInt()}x'
          '${size.height.toInt()}', (tester) async {
        await tester.binding.setSurfaceSize(size);
        addTearDown(() => tester.binding.setSurfaceSize(null));
        final backend = FakeGameMatchService();
        await tester.pumpWidget(
          MaterialApp(
            home: GameScreen(
              matchService: backend,
              sessionHandle: backend.sessionHandle,
            ),
          ),
        );
        final hand = phase == GamePhase.grandTichu
            ? _fullHand.take(8).toList()
            : _fullHand;
        backend.emit(
          buildPlayerSnapshot(
            phase: phase,
            currentPlayerId: testHumanId,
            hand: hand,
            opponentCardCounts: {
              testOpponentLeftId: hand.length,
              testOpponentPartnerId: hand.length,
              testOpponentRightId: hand.length,
            },
          ),
        );
        await tester.pump();

        expect(tester.takeException(), isNull);
      });
    }
  }
}
