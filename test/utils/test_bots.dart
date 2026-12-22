import 'dart:io';

import 'package:tichu/agents/bot_config.dart';
import 'package:tichu/agents/shipped_bots.dart';
import 'package:tichu/game/engine.dart';
import 'package:tichu/services/local/local_match_runtime.dart';

/// The bots of tests: the shipped play net without its search, read once
/// from the assets.
final BotConfig testBots = BotConfig(
  play: LoadedNet.fromBytes(
    File(ShippedBots.playPolicyAsset).readAsBytesSync(),
  ),
);

/// A match runtime on [engine] with [testBots].
LocalMatchRuntime testRuntime({GameEngine? engine}) =>
    LocalMatchRuntime(engine: engine, agentFactory: testBots.build);
