import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:tichu/agents/app_bots.dart';
import 'package:tichu/game/game_session.dart';
import 'package:tichu/profile/game_options.dart';
import 'package:tichu/screens/game/game_screen.dart';
import 'package:tichu/screens/home/widgets/home_dialogs.dart';
import 'package:tichu/screens/home/widgets/home_header.dart';
import 'package:tichu/screens/home/widgets/home_start_panel.dart';
import 'package:tichu/screens/home/widgets/open_games_panel.dart';
import 'package:tichu/screens/lobby/lobby_screen.dart';
import 'package:tichu/screens/observe/observe_screen.dart';
import 'package:tichu/screens/profile/profile_screen.dart';
import 'package:tichu/screens/rules/rules_screen.dart';
import 'package:tichu/services/account/account_service.dart';
import 'package:tichu/services/account/player_account.dart';
import 'package:tichu/services/invite/invite_link.dart';
import 'package:tichu/services/invite/invite_share.dart';
import 'package:tichu/services/multiplayer/multiplayer_backend.dart';
import 'package:tichu/services/multiplayer/solo_match.dart';
import 'package:tichu/services/request_rejected_exception.dart';
import 'package:tichu/widgets/card_widget.dart';

class HomeScreen extends StatefulWidget {
  const HomeScreen({
    super.key,
    this._multiplayerBackend,
    this.accountService,
    this.optionsStore = const SharedPreferencesGameOptionsStore(),
    this.pageUrl,
    this.loadBots = AppBots.load,
  });

  final MultiplayerBackend? _multiplayerBackend;

  /// Remembers this device's player; defaults to [createAccountService].
  final AccountService? accountService;

  /// The in-game options the games start with and save to.
  final GameOptionsStore optionsStore;

  /// The web app's address: invite links point to it, and an invite in it
  /// (`?join=<code>`) is offered on home. Null outside the browser.
  final Uri? pageUrl;

  /// Awaited before a game opens: the bots that may play in it. Defaults
  /// to [AppBots.load], started at startup and usually done by now.
  final Future<void> Function() loadBots;

  @override
  State<HomeScreen> createState() => _HomeScreenState();
}

class _HomeScreenState extends State<HomeScreen> {
  late final MultiplayerBackend _multiplayerBackend =
      widget._multiplayerBackend ?? LocalMultiplayerBackend();
  late final AccountService _accountService =
      widget.accountService ?? createAccountService();
  final TextEditingController _displayNameController = TextEditingController(
    text: PlayerAccount.defaultDisplayName,
  );
  PlayerAccount? _account;
  bool _nameEdited = false;

  /// Whether the player chose a name: then the header shows it, else the
  /// welcome card asks for it. Null while the account loads.
  bool? _nameConfirmed;

  /// The game the page's invite link asks to join, until joined or
  /// dismissed.
  late String? _inviteCode = switch (widget.pageUrl) {
    final page? => joinCodeFromUrl(page),
    null => null,
  };
  Timer? _saveNameTimer;
  // Keeps the start panel (and the name field's focus) alive when the
  // layout switches, e.g. when the on-screen keyboard shrinks the screen
  // below the short-screen breakpoint.
  final GlobalKey _startPanelKey = GlobalKey();
  bool _isBusy = false;
  List<GameLobbyListEntry> _games = const <GameLobbyListEntry>[];

  /// Games the player stepped out of with Back, newest first; they keep
  /// their seat and can go back in.
  final List<YourGame> _yourGames = <YourGame>[];
  Timer? _refreshTimer;

  /// The name as games and the account use it (normalised), or empty.
  String get _displayName {
    final text = _displayNameController.text.trim();
    return text.isEmpty ? '' : normalizeDisplayName(text);
  }

  bool get _canAct => !_isBusy && _displayName.isNotEmpty;

  @override
  void initState() {
    super.initState();
    unawaited(_loadAccount());
    unawaited(_refreshGames());
    // The bots of the games started from here pass as the options say.
    unawaited(
      widget.optionsStore.load().then(
        (options) => AppBots.schupf = options.botSchupf,
      ),
    );
    // The cards load while the player is on home, so the first deal (a
    // game or Watch AI) shows them at once. precacheImage reads
    // MediaQuery, which initState may not use yet.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) unawaited(CardWidget.precacheCardAssets(context));
    });
    // Only while home is on top, not under a running lobby or game.
    _refreshTimer = Timer.periodic(const Duration(seconds: 3), (_) {
      if (ModalRoute.of(context)?.isCurrent ?? true) unawaited(_refreshGames());
    });
  }

  @override
  void dispose() {
    _refreshTimer?.cancel();
    if (_saveNameTimer?.isActive ?? false) {
      _saveNameTimer!.cancel();
      unawaited(_saveName());
    }
    _displayNameController.dispose();
    super.dispose();
  }

  Future<void> _loadAccount() async {
    try {
      final account = await _accountService.load();
      if (!mounted) return;
      setState(() {
        _account = account;
        // Typing before the account loaded wins over the stored name.
        if (!_nameEdited) _displayNameController.text = account.displayName;
        // The default name means the player never chose one.
        _nameConfirmed ??=
            account.displayName != PlayerAccount.defaultDisplayName;
      });
    } on Exception catch (_) {
      // No storage (e.g. in tests): ask for the name, play on with it.
      if (mounted) setState(() => _nameConfirmed ??= false);
    }
  }

  /// The player goes on with the name in the field: it is saved now and
  /// the welcome card gives way to the name in the header.
  void _confirmName() {
    if (_displayName.isEmpty) return;
    if (_saveNameTimer?.isActive ?? false) {
      _saveNameTimer!.cancel();
      unawaited(_saveName());
    }
    if (_nameConfirmed != true) setState(() => _nameConfirmed = true);
  }

  /// Renamed on the profile: games use the new name from now on.
  Future<PlayerAccount?> _rename(String name) async {
    _saveNameTimer?.cancel();
    setState(() {
      _nameEdited = true;
      _displayNameController.text = normalizeDisplayName(name);
    });
    await _saveName();
    return _account;
  }

  Future<void> _openProfile() => Navigator.of(context).push(
    MaterialPageRoute<void>(
      builder: (_) => ProfileScreen(account: _account, onRename: _rename),
    ),
  );

  void _onNameChanged(String _) {
    _nameEdited = true;
    setState(() {});
    _saveNameTimer?.cancel();
    _saveNameTimer = Timer(const Duration(milliseconds: 600), _saveName);
  }

  Future<void> _saveName() async {
    if (_displayName.isEmpty) return;
    try {
      final account = await _accountService.updateDisplayName(_displayName);
      if (mounted) setState(() => _account = account);
    } on Exception catch (_) {}
  }

  Future<void> _refreshGames() async {
    try {
      final games = await _multiplayerBackend.sessionService.listGames();
      if (mounted) {
        setState(() {
          _games = games;
        });
      }
    } on Exception catch (_) {}
  }

  Future<void> _showCreateGameDialog() async {
    if (!_canAct) return;
    _confirmName();

    final result = await showDialog<CreateGameResult>(
      context: context,
      builder: (context) => CreateGameDialog(displayName: _displayName),
    );
    if (result == null || !mounted) return;

    await _runBusyAction(() async {
      final handle = await _multiplayerBackend.sessionService.createLobby(
        CreateGameLobbyRequest(
          displayName: _displayName,
          gameName: result.gameName,
          targetScore: result.targetScore,
          visibility: result.visibility,
        ),
      );
      await _openLobby(handle);
    });
  }

  Future<void> _showJoinPrivateDialog() async {
    if (!_canAct) return;
    _confirmName();

    final code = await showDialog<String>(
      context: context,
      builder: (context) => const JoinPrivateDialog(),
    );
    if (code == null || code.isEmpty || !mounted) return;
    await _joinWithCode(code);
  }

  Future<void> _joinWithCode(String code) => _runBusyAction(() async {
    final handle = await _multiplayerBackend.sessionService.joinLobby(
      JoinGameLobbyRequest(joinCode: code, displayName: _displayName),
    );
    await _openLobby(handle);
  });

  /// Joins the game of the page's invite link.
  Future<void> _acceptInvite() async {
    final code = _inviteCode;
    if (code == null || !_canAct) return;
    _confirmName();
    _dismissInvite();
    await _joinWithCode(code);
  }

  void _dismissInvite() {
    clearInviteFromAddressBar();
    setState(() => _inviteCode = null);
  }

  Future<void> _joinGame(GameLobbyListEntry entry) async {
    if (!_canAct) return;
    _confirmName();
    await _runBusyAction(() async {
      final handle = await _multiplayerBackend.sessionService.joinLobby(
        JoinGameLobbyRequest(
          joinCode: entry.lobbyId,
          displayName: _displayName,
        ),
      );
      await _openLobby(handle);
    });
    // E.g. the game filled up meanwhile: show the list as it is now.
    unawaited(_refreshGames());
  }

  /// Joins the public game closest to starting (most seats taken), or
  /// opens a new public game when none has a free seat.
  Future<void> _quickMatch() async {
    if (!_canAct) return;
    _confirmName();
    final sessions = _multiplayerBackend.sessionService;
    await _runBusyAction(() async {
      final games = await sessions.listGames();
      final candidates = [
        for (final game in games)
          if (!game.isFull && !_yourGames.any((own) => own.lists(game))) game,
      ]..sort((a, b) => b.occupiedSeats.compareTo(a.occupiedSeats));
      for (final game in candidates) {
        final GameSessionHandle handle;
        try {
          handle = await sessions.joinLobby(
            JoinGameLobbyRequest(
              joinCode: game.lobbyId,
              displayName: _displayName,
            ),
          );
        } on RequestRejectedException {
          // Filled up or started meanwhile: try the next one.
          continue;
        }
        await _openLobby(handle);
        return;
      }
      await _openLobby(
        await sessions.createLobby(
          CreateGameLobbyRequest(displayName: _displayName),
        ),
      );
    });
    unawaited(_refreshGames());
  }

  Future<void> _playSolo() async {
    if (!_canAct) return;
    _confirmName();
    await _runBusyAction(() async {
      final options = await widget.optionsStore.load();
      AppBots.schupf = options.botSchupf;
      final handle = await startSoloMatch(
        _multiplayerBackend,
        displayName: _displayName,
      );
      if (!mounted) return;
      await Navigator.of(context).push(
        MaterialPageRoute<void>(
          builder: (_) => GameScreen(
            matchService: _multiplayerBackend.matchService,
            sessionHandle: handle,
            options: options,
            optionsStore: widget.optionsStore,
          ),
        ),
      );
    });
  }

  Future<void> _observe() async {
    if (_isBusy) return;
    await _runBusyAction(() async {
      if (!mounted) return;
      await Navigator.of(context)
          .push(MaterialPageRoute<void>(builder: (_) => const ObserveScreen()));
    });
  }

  Future<void> _openLobby(GameSessionHandle sessionHandle) async {
    if (!mounted) return;
    final lobby = await Navigator.of(context).push(
      MaterialPageRoute<GameLobbySnapshot>(
        builder: (_) => LobbyScreen(
          multiplayerBackend: _multiplayerBackend,
          sessionHandle: sessionHandle,
          optionsStore: widget.optionsStore,
          pageUrl: widget.pageUrl,
        ),
      ),
    );
    if (!mounted) return;
    setState(() {
      _yourGames.removeWhere((g) => g.handle.lobbyId == sessionHandle.lobbyId);
      if (lobby != null) {
        _yourGames.insert(0, YourGame(handle: sessionHandle, lobby: lobby));
      }
    });
    unawaited(_refreshGames());
  }

  Future<void> _rejoin(YourGame game) async {
    if (_isBusy) return;
    await _runBusyAction(() => _openLobby(game.handle));
  }

  /// Runs [action], which may start a game, so first waits for the bots
  /// ([HomeScreen.loadBots]).
  Future<void> _runBusyAction(Future<void> Function() action) async {
    setState(() {
      _isBusy = true;
    });
    try {
      await widget.loadBots();
      await action();
    } on Exception catch (error) {
      if (!mounted) return;
      ScaffoldMessenger.of(context)
          .showSnackBar(SnackBar(content: Text('$error')));
    } finally {
      if (mounted) {
        setState(() {
          _isBusy = false;
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    body: DecoratedBox(
      decoration: const BoxDecoration(
        gradient: RadialGradient(
          center: Alignment(0, -0.4),
          radius: 1.3,
          colors: [Color(0xFF1C7A50), Color(0xFF0F5D3D), Color(0xFF07301F)],
          stops: [0, 0.55, 1],
        ),
      ),
      child: SafeArea(
        child: LayoutBuilder(
          builder: (context, constraints) {
            final wide =
                constraints.maxWidth > constraints.maxHeight &&
                constraints.maxWidth >= 640;
            final header = HomeHeader(
              name: _nameConfirmed == true ? _displayName : null,
              onRules: () => Navigator.of(context).push(
                MaterialPageRoute<void>(builder: (_) => const RulesScreen()),
              ),
              onProfile: () => unawaited(_openProfile()),
            );
            final start = HomeStartPanel(
              key: _startPanelKey,
              showWelcome: _nameConfirmed == false,
              inviteCode: _inviteCode,
              onAcceptInvite: () => unawaited(_acceptInvite()),
              onDismissInvite: _dismissInvite,
              nameController: _displayNameController,
              onNameChanged: _onNameChanged,
              onNameSubmitted: _confirmName,
              showSolo: _multiplayerBackend.supportsAutomatedSeats,
              canAct: _canAct,
              isBusy: _isBusy,
              onQuickMatch: () => unawaited(_quickMatch()),
              onPlaySolo: () => unawaited(_playSolo()),
              onObserve: () => unawaited(_observe()),
              onCreate: () => unawaited(_showCreateGameDialog()),
              onJoinWithCode: () => unawaited(_showJoinPrivateDialog()),
            );
            final games = OpenGamesPanel(
              publicGames: [
                for (final game in _games)
                  if (!_yourGames.any((own) => own.lists(game))) game,
              ],
              yourGames: _yourGames,
              onRejoin: (game) => unawaited(_rejoin(game)),
              canJoin: _canAct,
              onRefresh: () => unawaited(_refreshGames()),
              onJoin: (entry) => unawaited(_joinGame(entry)),
            );
            if (wide) {
              // Landscape: header across, start actions left, games right.
              return Center(
                child: ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 1000),
                  child: Padding(
                    padding: const EdgeInsets.fromLTRB(16, 8, 16, 12),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        header,
                        const SizedBox(height: 12),
                        Expanded(
                          child: Row(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Expanded(
                                child: SingleChildScrollView(child: start),
                              ),
                              const SizedBox(width: 16),
                              Expanded(
                                child: Align(
                                  alignment: Alignment.topCenter,
                                  child: games,
                                ),
                              ),
                            ],
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              );
            }
            const padding = EdgeInsets.fromLTRB(16, 8, 16, 16);
            final Widget content;
            if (constraints.maxHeight < 560) {
              // Short screens: scroll, the games list below a fixed height.
              content = SingleChildScrollView(
                padding: padding,
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    header,
                    const SizedBox(height: 12),
                    start,
                    const SizedBox(height: 16),
                    ConstrainedBox(
                      constraints: const BoxConstraints(maxHeight: 280),
                      child: games,
                    ),
                  ],
                ),
              );
            } else {
              content = Padding(
                padding: padding,
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    header,
                    const SizedBox(height: 12),
                    start,
                    const SizedBox(height: 16),
                    Flexible(child: games),
                  ],
                ),
              );
            }
            return Center(
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 560),
                child: content,
              ),
            );
          },
        ),
      ),
    ),
  );
}
