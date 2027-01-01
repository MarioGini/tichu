import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tichu/agents/shipped_bots.dart';
import 'package:tichu/game/engine.dart';
import 'package:tichu/game/game_actions.dart';
import 'package:tichu/game/game_types.dart';
import 'package:tichu/services/local/app_bots.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('games open before the nets of the search are there, and search '
      'once they are', () async {
    // The value net arrives when the test lets it.
    final arrives = Completer<void>();
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMessageHandler('flutter/assets', (message) async {
          final asset = String.fromCharCodes(Uint8List.sublistView(message!));
          if (asset == ShippedBots.valueAsset) await arrives.future;
          return ByteData.sublistView(File(asset).readAsBytesSync());
        });

    await AppBots.load();
    expect(AppBots.search(), isNull);
    expect(AppBots.describe(), contains('endgame search once loaded'));

    final runtime = AppBots.matchRuntime(engine: GameEngine());
    await runtime.setAutomatedActionDelay(Duration.zero);
    final id = await runtime.createGame([
      for (var seat = 0; seat < 4; seat++)
        GamePlayer(
          id: 'p$seat',
          name: '$seat',
          seat: seat,
          type: PlayerType.automated,
        ),
    ]);
    Future<void> next() => runtime.submitAction(
      id,
      const ConfirmOpponentTurnAction(playerId: 'p0'),
    );

    // Bots play without the search meanwhile ...
    await runtime.startGame(id);
    await next();
    await next();
    expect(AppBots.search(), isNull);

    // ... and the same game goes on with it.
    arrives.complete();
    await AppBots.loadSearch();
    expect(AppBots.search(), isNotNull);
    expect(AppBots.describe(), contains(ShippedBots.valueAsset));
    await next();
    await next();
    await runtime.disposeGame(id);
  });
}
