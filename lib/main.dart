import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/semantics.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:tichu/screens/home/home_screen.dart';
import 'package:tichu/services/local/app_bots.dart';
import 'package:tichu/services/multiplayer/configured_multiplayer_backend.dart';
import 'package:tichu/services/multiplayer/multiplayer_backend.dart';
import 'package:tichu/theme/app_theme.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  LicenseRegistry.addLicense(_robotoLicense);
  // Opt-in for browser automation (Playwright), which finds widgets through
  // the semantics tree: --dart-define=TICHU_SEMANTICS=true
  if (const bool.fromEnvironment('TICHU_SEMANTICS')) {
    SemanticsBinding.instance.ensureSemantics();
  }
  try {
    final multiplayerBackend = await createConfiguredMultiplayerBackend();
    runApp(MyApp(multiplayerBackend: multiplayerBackend));
  } on Exception catch (error) {
    runApp(_BootstrapErrorApp(error: error));
  }

  // In the background, and only once the home screen shows: on a phone the
  // nets' download and parsing would delay it. What plays with the bots
  // awaits them (HomeScreen). A failed download is retried when a game
  // opens, which reports it.
  await WidgetsBinding.instance.waitUntilFirstFrameRasterized;
  unawaited(AppBots.load().onError<BotLoadException>((error, stackTrace) {}));
}

/// The bundled font's license, for the licenses page.
Stream<LicenseEntry> _robotoLicense() async* {
  final text = await rootBundle.loadString('assets/fonts/Roboto_LICENSE.txt');
  yield LicenseEntryWithLineBreaks(const ['Roboto'], text);
}

class MyApp extends StatelessWidget {
  const MyApp({super.key, this._multiplayerBackend});

  final MultiplayerBackend? _multiplayerBackend;

  @override
  Widget build(BuildContext context) => MaterialApp(
    title: 'Tichu',
    debugShowCheckedModeBanner: false,
    theme: AppTheme.darkTheme,
    home: HomeScreen(
      multiplayerBackend: _multiplayerBackend,
      // The browser's address: invite links point to it and may carry one.
      pageUrl: kIsWeb ? Uri.base : null,
    ),
  );
}

class _BootstrapErrorApp extends StatelessWidget {
  const _BootstrapErrorApp({required this.error});

  final Object error;

  @override
  Widget build(BuildContext context) => MaterialApp(
    title: 'Tichu',
    debugShowCheckedModeBanner: false,
    theme: AppTheme.darkTheme,
    home: Scaffold(
      body: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 560),
          child: Card(
            margin: const EdgeInsets.all(24),
            child: Padding(
              padding: const EdgeInsets.all(24),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  const Icon(Icons.error_outline, size: 48),
                  const SizedBox(height: 16),
                  Text(
                    'Multiplayer backend failed to initialize.',
                    style: Theme.of(context).textTheme.titleLarge,
                    textAlign: TextAlign.center,
                  ),
                  const SizedBox(height: 12),
                  Text(
                    '$error',
                    style: Theme.of(context).textTheme.bodyMedium,
                    textAlign: TextAlign.center,
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    ),
  );
}
