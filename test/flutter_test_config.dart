import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:tichu/services/local/app_bots.dart';

import 'utils/test_bots.dart';

/// Where `flutter test` puts the app's assets, its FontManifest included.
const _testAssets = 'build/unit_test_assets';

/// Runs before every test file: loads the fonts the app bundles (its
/// FontManifest: Roboto and the Material icons), so widget tests lay text
/// out with the app's own metrics instead of the test font; and gives the
/// app the bots of [testBots] (the app loads its own before a game opens,
/// `HomeScreen.loadBots`; tests open games directly).
///
/// Read from disk rather than through rootBundle: that needs the test
/// binding, which would replace dart:io's HttpClient (with one that answers
/// 400) in the tests that talk to a local server too.
Future<void> testExecutable(FutureOr<void> Function() testMain) async {
  await _loadAppFonts();
  AppBots.current = testBots;
  await testMain();
}

Future<void> _loadAppFonts() async {
  final manifest = jsonDecode(
    File('$_testAssets/FontManifest.json').readAsStringSync(),
  ) as List<dynamic>;
  for (final entry in manifest.cast<Map<String, dynamic>>()) {
    final loader = FontLoader(entry['family'] as String);
    for (final font
        in (entry['fonts'] as List<dynamic>).cast<Map<String, dynamic>>()) {
      final bytes = File('$_testAssets/${font['asset']}').readAsBytesSync();
      loader.addFont(Future.value(ByteData.sublistView(bytes)));
    }
    await loader.load();
  }
}
