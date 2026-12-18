import 'dart:async';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:tichu/game/bot_names.dart';
import 'package:tichu/game/game_session.dart';
import 'package:tichu/game/game_types.dart';
import 'package:tichu/profile/game_options.dart';
import 'package:tichu/screens/game/game_screen.dart';
import 'package:tichu/screens/lobby/lobby_seats.dart';
import 'package:tichu/screens/lobby/lobby_widgets.dart';
import 'package:tichu/services/invite/invite_link.dart';
import 'package:tichu/services/invite/invite_share.dart';
import 'package:tichu/services/multiplayer/multiplayer_backend.dart';
import 'package:tichu/services/request_rejected_exception.dart';

/// A game's lobby. Pops with the latest [GameLobbySnapshot] when the player
/// steps out with Back (keeping their seat), and with null once they left
/// the game or it started.
class LobbyScreen extends StatefulWidget {
  const LobbyScreen({
    super.key,
    required this.multiplayerBackend,
    required this.sessionHandle,
    this.optionsStore = const SharedPreferencesGameOptionsStore(),
    this.pageUrl,
  });

  final MultiplayerBackend multiplayerBackend;
  final GameSessionHandle sessionHandle;

  /// The in-game options the game starts with and saves to.
  final GameOptionsStore optionsStore;

  /// The web app's address, which invite links point to; null outside the
  /// browser, where invites carry only the code.
  final Uri? pageUrl;

  @override
  State<LobbyScreen> createState() => _LobbyScreenState();
}

class _LobbyScreenState extends State<LobbyScreen> {
  StreamSubscription<GameLobbySnapshot>? _lobbySubscription;
  GameLobbySnapshot? _lobby;
  bool _isBusy = false;
  bool _isOpeningMatch = false;

  GameSessionService get _sessionService =>
      widget.multiplayerBackend.sessionService;

  @override
  void initState() {
    super.initState();
    _lobbySubscription = _sessionService
        .watchLobby(
          widget.sessionHandle.lobbyId,
          accessToken: widget.sessionHandle.accessToken,
        )
        .listen(_handleLobbySnapshot, onError: _handleLobbyError);
  }

  @override
  void dispose() {
    unawaited(_lobbySubscription?.cancel());
    super.dispose();
  }

  void _handleLobbySnapshot(GameLobbySnapshot snapshot) {
    if (!mounted) return;
    setState(() {
      _lobby = snapshot;
    });
    if (snapshot.matchId != null && !_isOpeningMatch) {
      _isOpeningMatch = true;
      unawaited(_openMatch(snapshot));
    }
  }

  void _handleLobbyError(Object error) {
    if (!mounted) return;
    ScaffoldMessenger.of(context)
        .showSnackBar(SnackBar(content: Text('$error')));
    // The lobby is gone for this player (closed, or the seat was lost):
    // back home, where it is no longer among their games.
    if (error is RequestRejectedException) Navigator.of(context).pop();
  }

  Future<void> _openMatch(GameLobbySnapshot lobby) async {
    final matchId = lobby.matchId;
    if (matchId == null || !mounted) return;

    await _lobbySubscription?.cancel();
    final activeHandle = widget.sessionHandle.copyWith(
      seat: _localSeatSnapshot(lobby)?.seat,
      matchId: matchId,
    );
    final options = await widget.optionsStore.load();
    if (!mounted) return;
    await Navigator.of(context).pushReplacement(
      MaterialPageRoute<void>(
        builder: (_) => GameScreen(
          matchService: widget.multiplayerBackend.matchService,
          sessionHandle: activeHandle,
          options: options,
          optionsStore: widget.optionsStore,
        ),
      ),
    );
  }

  Future<void> _copyJoinCode() async {
    final joinCode = _lobby?.joinCode;
    if (joinCode == null) return;
    await Clipboard.setData(ClipboardData(text: joinCode));
    if (!mounted) return;
    ScaffoldMessenger.of(context)
        .showSnackBar(const SnackBar(content: Text('Join code copied.')));
  }

  /// Opens the share sheet with the invite where there is one, else
  /// copies the invite.
  Future<void> _invite() async {
    final joinCode = _lobby?.joinCode;
    if (joinCode == null) return;
    final message = inviteMessage(joinCode, page: widget.pageUrl);
    if (shareInvite(text: message)) return;
    await Clipboard.setData(ClipboardData(text: message));
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(
          widget.pageUrl == null
              ? 'Invite copied: send it to your friends.'
              : 'Invite link copied: send it to your friends.',
        ),
      ),
    );
  }

  Future<void> _claimSeat(int seat) async {
    await _runLobbyAction(() async {
      await _sessionService.claimSeat(
        widget.sessionHandle.lobbyId,
        accessToken: widget.sessionHandle.accessToken,
        seat: seat,
      );
    });
  }

  Future<void> _fillOpenSeatsWithBots() async {
    final lobby = _lobby;
    if (lobby == null) return;
    final openSeats = <GameLobbySeatSnapshot>[
      for (final seat in lobby.seats)
        if (seat.state == GameLobbySeatState.open) seat,
    ];
    if (openSeats.isEmpty) return;

    // Seated players keep their names; new bots take the next free ones.
    final taken = [for (final seat in lobby.seats) seat.displayName];
    await _runLobbyAction(() async {
      for (final seat in openSeats) {
        await _sessionService.claimSeat(
          widget.sessionHandle.lobbyId,
          accessToken: widget.sessionHandle.accessToken,
          seat: seat.seat,
          type: PlayerType.automated,
          automatedDisplayName: _takeBotName(taken),
        );
      }
    });
  }

  static String _takeBotName(List<String?> taken) {
    final name = nextBotName(taken);
    taken.add(name);
    return name;
  }

  Future<void> _startMatch() async {
    await _runLobbyAction(() async {
      await _sessionService.startMatch(
        widget.sessionHandle.lobbyId,
        accessToken: widget.sessionHandle.accessToken,
      );
    });
  }

  /// Back keeps the seat: the screen returns the lobby, which home lists
  /// among the player's games to come back to. Before the lobby has loaded
  /// there is nothing to list, so Back then gives up the seat.
  void _goBack() {
    final lobby = _lobby;
    if (lobby == null) {
      unawaited(_leaveLobby());
    } else {
      Navigator.of(context).pop(lobby);
    }
  }

  /// Gives up the seat. Leaves the screen even when the server refuses
  /// (e.g. the lobby is gone after a restart) or another lobby action is
  /// still running.
  Future<void> _leaveLobby() async {
    try {
      await _sessionService.leaveLobby(
        widget.sessionHandle.lobbyId,
        accessToken: widget.sessionHandle.accessToken,
      );
    } on Exception catch (_) {
      // Nothing left to leave.
    }
    if (mounted) Navigator.of(context).pop();
  }

  Future<void> _runLobbyAction(Future<void> Function() action) async {
    if (_isBusy) return;
    setState(() {
      _isBusy = true;
    });
    try {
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

  String _inviteHint(GameLobbySnapshot lobby) {
    final isPrivate = lobby.visibility == GameLobbyVisibility.private;
    if (widget.multiplayerBackend.supportsAutomatedSeats) {
      return isPrivate
          ? 'Invite friends with the link or code, '
                'or fill the empty seats with bots.'
          : 'Invite friends, let others join from the open games list, '
                'or fill the empty seats with bots.';
    }
    return isPrivate
        ? 'Open another client on the same backend and join with this code.'
        : 'Open another client on the same backend and join from the '
              'open games list.';
  }

  GameLobbySeatSnapshot? _localSeatSnapshot(GameLobbySnapshot lobby) {
    for (final seat in lobby.seats) {
      if (seat.playerId == widget.sessionHandle.playerId) {
        return seat;
      }
    }
    return null;
  }

  @override
  Widget build(BuildContext context) {
    final lobby = _lobby;
    final localSeat = lobby == null ? null : _localSeatSnapshot(lobby);
    final hasOpenSeats =
        lobby != null &&
        lobby.seats.any((seat) => seat.state == GameLobbySeatState.open);
    final size = MediaQuery.sizeOf(context);
    final shortScreen = size.height < 500;

    // Back returns the lobby to home (a plain pop would return null, which
    // home reads as "left").
    return PopScope<GameLobbySnapshot>(
      canPop: false,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) _goBack();
      },
      child: Scaffold(
        appBar: AppBar(
          toolbarHeight: shortScreen ? 44 : null,
          backgroundColor: const Color(0xFF0B4A30),
          title: Text(
            lobby?.gameName.isNotEmpty == true ? lobby!.gameName : 'Game Lobby',
          ),
        ),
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
            top: false,
            child: lobby == null
                ? const Center(child: CircularProgressIndicator())
                : Center(
                    child: ConstrainedBox(
                      constraints: const BoxConstraints(maxWidth: 960),
                      child: Column(
                        children: [
                          Expanded(
                            child: SingleChildScrollView(
                              padding: const EdgeInsets.fromLTRB(12, 10, 12, 8),
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.stretch,
                                children: [
                                  LobbyHeader(
                                    lobby: lobby,
                                    localSeat: localSeat,
                                    onCopyJoinCode: _copyJoinCode,
                                    onInvite: () => unawaited(_invite()),
                                  ),
                                  const SizedBox(height: 10),
                                  LobbySeatGrid(
                                    seats: lobby.seats,
                                    localPlayerId:
                                        widget.sessionHandle.playerId,
                                    onClaim: _isBusy
                                        ? null
                                        : (seat) => unawaited(_claimSeat(seat)),
                                  ),
                                  const SizedBox(height: 10),
                                  Text(
                                    _inviteHint(lobby),
                                    style: Theme.of(context).textTheme.bodySmall
                                        ?.copyWith(color: Colors.white60),
                                    textAlign: TextAlign.center,
                                  ),
                                ],
                              ),
                            ),
                          ),
                          LobbyActionBar(
                            lobby: lobby,
                            hasOpenSeats: hasOpenSeats,
                            supportsBots: widget
                                .multiplayerBackend
                                .supportsAutomatedSeats,
                            isBusy: _isBusy,
                            onLeave: () => unawaited(_leaveLobby()),
                            onFillWithBots: () =>
                                unawaited(_fillOpenSeatsWithBots()),
                            onStart: () => unawaited(_startMatch()),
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
}
