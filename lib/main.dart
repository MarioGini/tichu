import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/semantics.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:tichu/agents/app_bots.dart';
import 'package:tichu/screens/home/home_screen.dart';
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
  // In the background: the home screen shows at once, and what plays with
  // the bots awaits them (HomeScreen). Awaited here, the nets' download
  // kept a phone on the loading screen for seconds. A failed download is
  // retried when a game opens, which reports it.
  unawaited(AppBots.load().onError<BotLoadException>((error, stackTrace) {}));

  try {
    final multiplayerBackend = await createConfiguredMultiplayerBackend();
    runApp(MyApp(multiplayerBackend: multiplayerBackend));
  } on Exception catch (error) {
    runApp(_BootstrapErrorApp(error: error));
  }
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
    theme: AppTheme.lightTheme,
    darkTheme: AppTheme.darkTheme,
    themeMode: ThemeMode.dark,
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
    theme: AppTheme.lightTheme,
    darkTheme: AppTheme.darkTheme,
    themeMode: ThemeMode.dark,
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
