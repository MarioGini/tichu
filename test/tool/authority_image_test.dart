import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:tichu/agents/shipped_bots.dart';

/// The authority server reads its bots' nets from the image: one that is
/// missing there stops the server at start.
void main() {
  test('the authority image holds the nets of the shipped bots', () {
    final dockerfile = File('Dockerfile').readAsStringSync();
    final ignore = File('.dockerignore').readAsLinesSync();
    for (final net in [
      ShippedBots.playPolicyAsset,
      ShippedBots.schupfNetAsset,
      ShippedBots.tichuActorAsset,
      ShippedBots.grandActorAsset,
    ]) {
      expect(dockerfile, contains(net));
      expect(ignore, contains('!$net'));
    }
  });
}
