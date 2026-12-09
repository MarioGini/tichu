import 'dart:async';

import 'package:tichu/agents/app_bots.dart';
import 'package:tichu/game/game_match.dart';
import 'package:tichu/game/game_session.dart';
import 'package:tichu/game/game_types.dart';
import 'package:tichu/game/record/game_record_store.dart';
import 'package:tichu/game/record/recording_game_engine.dart';
import 'package:tichu/game/turn/engine/engine_impl.dart';
import 'package:tichu/services/local/local_match_runtime.dart';
import 'package:tichu/services/local/table_authority.dart';
import 'package:tichu/services/multiplayer/multiplayer_backend.dart';
import 'package:tichu/services/peer/joined_games_store.dart';
import 'package:tichu/services/peer/peer_client.dart';
import 'package:tichu/services/peer/peer_host.dart';
import 'package:tichu/services/peer/peer_network.dart';
import 'package:tichu/services/records/default_game_record_store.dart';
import 'package:tichu/services/request_rejected_exception.dart';
import 'package:tichu/services/transport/dto/match_dto.dart' as match_dto;
import 'package:tichu/services/transport/dto/session_dto.dart' as session_dto;

/// The network side of a peer-hosted backend, connected on first use.
class PeerConnection {
  PeerConnection({required this.network, required this.directory});

  final PeerNetwork network;
  final GameDirectory directory;
}

/// Multiplayer where the player who creates a game hosts it: it runs on
/// their device ([TableAuthority]) and the others reach it through a
/// [PeerNetwork]. Solo games never touch the network, so they work offline.
class PeerMultiplayerBackend implements MultiplayerBackend {
  PeerMultiplayerBackend({
    required Future<PeerConnection> Function() connect,
    TableAuthority? authority,
    GameRecordStore? recordStore,
    JoinedGamesStore? joinedGames,
    Duration heartbeatInterval = const Duration(seconds: 10),
    Duration publishDelay = const Duration(seconds: 2),
    Duration requestTimeout = const Duration(seconds: 10),
  }) : _tables = _PeerTables(
         connect: connect,
         authority:
             authority ??
             TableAuthority(
               heartbeatConfig: const HeartbeatConfig(enabled: true),
               runtimeFactory: () => LocalMatchRuntime(
                 engine: RecordingGameEngine(
                   GameEngineImpl(),
                   store: recordStore ?? createDefaultGameRecordStore(),
                   botDescription: AppBots.describe(),
                 ),
               ),
             ),
         joinedGames: joinedGames ?? InMemoryJoinedGamesStore(),
         heartbeatInterval: heartbeatInterval,
         publishDelay: publishDelay,
         requestTimeout: requestTimeout,
       );

  final _PeerTables _tables;

  @override
  String get id => 'peer';

  @override
  String get displayName => 'Online';

  @override
  bool get supportsAutomatedSeats => true;

  @override
  GameSessionService get sessionService => _tables;

  @override
  GameMatchService get matchService => _tables;

  Future<void> dispose() => _tables.dispose();
}

final class _PeerTables
    implements
        GameSessionService,
        GameMatchService,
        AdjustableAutomatedActionDelay {
  _PeerTables({
    required this._connect,
    required this._authority,
    required this._joinedGames,
    required this._heartbeatInterval,
    required this._publishDelay,
    required this._requestTimeout,
  });

  final Future<PeerConnection> Function() _connect;
  final TableAuthority _authority;
  final JoinedGamesStore _joinedGames;
  final Duration _heartbeatInterval;
  final Duration _publishDelay;
  final Duration _requestTimeout;
  Future<_Online>? _online;

  /// Games created here and not yet handed to the host, because this device
  /// was not online yet; retried until it is.
  final Set<String> _unhostedLobbyIds = {};
  Timer? _hostRetry;
  static const _hostRetryInterval = Duration(seconds: 15);

  /// Host device of each lobby and match this device joined elsewhere.
  final Map<String, String> _hostByLobby = {};
  final Map<String, String> _hostByMatch = {};

  /// Join code of each lobby this device joined elsewhere.
  final Map<String, String> _codeByLobby = {};

  /// At most this many joined games are remembered, the newest first.
  static const _maxJoinedGames = 5;

  /// Connects on first use; a failure is retried on the next call.
  Future<_Online> _goOnline() => _online ??= _connect()
      .then((connection) {
        final online = _Online(
          connection,
          _authority,
          publishDelay: _publishDelay,
          requestTimeout: _requestTimeout,
        );
        _hostAll(online);
        return online;
      })
      .catchError((Object error, StackTrace stackTrace) {
        _online = null;
        Error.throwWithStackTrace(error, stackTrace);
      });

  Future<void> dispose() async {
    _hostRetry?.cancel();
    final online = _online;
    _online = null;
    if (online != null) await (await online).dispose();
    _authority.dispose();
  }

  // ── Lobby ────────────────────────────────────────────────────────────────

  @override
  Future<GameSessionHandle> createLobby(CreateGameLobbyRequest request) async {
    final handle = await _authority.createLobbyForAuthUser(
      request,
      authUserId: PeerHost.localAuthUserId,
    );
    // Published in the background: a solo game must not wait for (or
    // fail without) the network.
    _unhostedLobbyIds.add(handle.lobbyId);
    unawaited(_hostUnhosted());
    return handle;
  }

  void _hostAll(_Online online) {
    _hostRetry?.cancel();
    _unhostedLobbyIds
      ..forEach(online.host.host)
      ..clear();
  }

  /// Hands the games created here to the host once this device is online,
  /// retrying while it is not.
  Future<void> _hostUnhosted() async {
    _hostRetry?.cancel();
    try {
      _hostAll(await _goOnline());
    } on Exception {
      _hostRetry = Timer(_hostRetryInterval, () => unawaited(_hostUnhosted()));
    }
  }

  @override
  Future<GameSessionHandle> joinLobby(JoinGameLobbyRequest request) async {
    final code = request.joinCode.trim();
    if (_authority.hasJoinCode(code)) {
      // A game of this device, also offline: back into one's own seat.
      return _authority.joinLobbyForAuthUser(
        request,
        authUserId: PeerHost.localAuthUserId,
      );
    }
    final online = await _goOnline();
    final host = await online.directory.findHost(code);
    if (host == null) {
      await _forgetJoined(code);
      throw RequestRejectedException('No open game has the code $code.');
    }
    if (host == online.network.selfId) {
      // Hosted by this account, but not by this run of the app: by one
      // before a page reload (that game ended with it), or by another tab.
      throw RequestRejectedException(
        'Game $code is hosted by this account elsewhere (another tab, or '
        'this app before it restarted); it cannot be joined from here.',
      );
    }
    final Map<String, dynamic> result;
    try {
      result = await online.client.request(host, 'join-lobby', {
        'request': session_dto.JoinGameLobbyRequestDto.fromDomain(
          JoinGameLobbyRequest(
            joinCode: code,
            displayName: request.displayName,
            preferredTeam: request.preferredTeam,
          ),
        ).toJson(),
      });
    } on RequestRejectedException {
      // E.g. the match started without this seat: nothing to go back to.
      await _forgetJoined(code);
      rethrow;
    }
    final handle = session_dto.GameSessionHandleDto.fromJson(result).toDomain();
    _hostByLobby[handle.lobbyId] = host;
    _codeByLobby[handle.lobbyId] = code;
    final matchId = handle.matchId;
    if (matchId != null) _hostByMatch[matchId] = host;
    return handle;
  }

  /// The listed games, without those this user's account still has listed
  /// from an earlier run of this app (e.g. before a page reload): their
  /// game ended with that run, and its own code cannot be joined from here.
  /// The games this device joined elsewhere and has not left come first,
  /// also once they started, so the player can go back into them.
  @override
  Future<List<GameLobbyListEntry>> listGames() async {
    final online = await _goOnline();
    final listed = [
      for (final (:hostId, :game) in await online.directory.listedGames())
        if (hostId != online.network.selfId ||
            _authority.hasJoinCode(game.lobbyId))
          game,
    ];
    final joined = <GameLobbyListEntry>[];
    for (final game in await _joinedGames.load()) {
      final host = await online.directory.findHost(game.lobbyId);
      if (host == null || host == online.network.selfId) {
        await _forgetJoined(game.lobbyId);
      } else {
        joined.add(
          listed.where((g) => g.lobbyId == game.lobbyId).firstOrNull ?? game,
        );
      }
    }
    return [
      ...joined,
      for (final game in listed)
        if (!joined.any((g) => g.lobbyId == game.lobbyId)) game,
    ];
  }

  /// Remembers the game of [snapshot], joined elsewhere with [code].
  Future<void> _rememberJoined(String code, GameLobbySnapshot snapshot) async {
    final host = snapshot.seats
        .where((seat) => seat.playerId == snapshot.hostPlayerId)
        .firstOrNull;
    final entry = GameLobbyListEntry(
      lobbyId: code,
      gameName: snapshot.gameName,
      hostDisplayName: host?.displayName ?? '',
      targetScore: snapshot.targetScore,
      visibility: snapshot.visibility,
      occupiedSeats: snapshot.seats
          .where((seat) => seat.state != GameLobbySeatState.open)
          .length,
      totalSeats: snapshot.seats.length,
    );
    final games = await _joinedGames.load();
    if (games.firstOrNull case final first? when _sameListing(first, entry)) {
      return;
    }
    await _joinedGames.save(
      [
        entry,
        ...games.where((g) => g.lobbyId != code),
      ].take(_maxJoinedGames).toList(),
    );
  }

  Future<void> _forgetJoined(String code) async {
    final games = await _joinedGames.load();
    if (!games.any((g) => g.lobbyId == code)) return;
    await _joinedGames.save([
      for (final game in games)
        if (game.lobbyId != code) game,
    ]);
  }

  static bool _sameListing(GameLobbyListEntry a, GameLobbyListEntry b) =>
      a.lobbyId == b.lobbyId &&
      a.gameName == b.gameName &&
      a.hostDisplayName == b.hostDisplayName &&
      a.targetScore == b.targetScore &&
      a.visibility == b.visibility &&
      a.occupiedSeats == b.occupiedSeats &&
      a.totalSeats == b.totalSeats;

  @override
  Stream<GameLobbySnapshot> watchLobby(
    String lobbyId, {
    required String accessToken,
  }) {
    final host = _hostByLobby[lobbyId];
    if (host == null) {
      return _withHeartbeat(
        _authority.watchLobby(lobbyId, accessToken: accessToken),
        () => _authority.sendHeartbeat(lobbyId, accessToken: accessToken),
      );
    }
    return _remoteWatch(
      host,
      key: 'lobby:$lobbyId:$accessToken',
      action: 'watch-lobby',
      body: {'lobbyId': lobbyId, 'accessToken': accessToken},
    ).map((json) {
      final snapshot = session_dto.GameLobbySnapshotDto.fromJson(json)
          .toDomain();
      final matchId = snapshot.matchId;
      if (matchId != null) _hostByMatch[matchId] = host;
      final code = _codeByLobby[lobbyId];
      if (code != null) unawaited(_rememberJoined(code, snapshot));
      return snapshot;
    });
  }

  @override
  Future<void> claimSeat(
    String lobbyId, {
    required String accessToken,
    required int seat,
    PlayerType type = PlayerType.human,
    String? automatedDisplayName,
  }) async {
    final host = _hostByLobby[lobbyId];
    if (host == null) {
      return _authority.claimSeat(
        lobbyId,
        accessToken: accessToken,
        seat: seat,
        type: type,
        automatedDisplayName: automatedDisplayName,
      );
    }
    await _remote(host, 'claim-seat', {
      'lobbyId': lobbyId,
      'accessToken': accessToken,
      'seat': seat,
      'type': type.name,
      'automatedDisplayName': automatedDisplayName,
    });
  }

  @override
  Future<void> setReadyState(
    String lobbyId, {
    required String accessToken,
    required bool isReady,
  }) async {
    final host = _hostByLobby[lobbyId];
    if (host == null) {
      return _authority.setReadyState(
        lobbyId,
        accessToken: accessToken,
        isReady: isReady,
      );
    }
    await _remote(host, 'set-ready-state', {
      'lobbyId': lobbyId,
      'accessToken': accessToken,
      'isReady': isReady,
    });
  }

  @override
  Future<void> startMatch(String lobbyId, {required String accessToken}) async {
    final host = _hostByLobby[lobbyId];
    if (host == null) {
      return _authority.startMatch(lobbyId, accessToken: accessToken);
    }
    await _remote(host, 'start-match', {
      'lobbyId': lobbyId,
      'accessToken': accessToken,
    });
  }

  @override
  Future<void> leaveLobby(String lobbyId, {required String accessToken}) async {
    final host = _hostByLobby[lobbyId];
    if (host == null) {
      final state = _authority.hostedLobbyInfo(lobbyId)?.state;
      if (state == GameLobbyState.assembling ||
          state == GameLobbyState.readyCheck) {
        // The game runs on this device, so it ends when its player leaves
        // before the start: handing it to a guest would leave it hanging
        // on a device nobody plays on.
        return _authority.closeLobby(lobbyId);
      }
      return _authority.leaveLobby(lobbyId, accessToken: accessToken);
    }
    await _remote(host, 'leave-lobby', {
      'lobbyId': lobbyId,
      'accessToken': accessToken,
    });
    _hostByLobby.remove(lobbyId);
    final code = _codeByLobby.remove(lobbyId);
    if (code != null) await _forgetJoined(code);
  }

  @override
  Future<void> sendHeartbeat(String lobbyId, {required String accessToken}) {
    final host = _hostByLobby[lobbyId];
    if (host == null) {
      return _authority.sendHeartbeat(lobbyId, accessToken: accessToken);
    }
    // Watching the lobby renews it, which is the heartbeat.
    return Future<void>.value();
  }

  // ── Match ────────────────────────────────────────────────────────────────

  @override
  Stream<GameMatchView> watchMatch(
    String matchId, {
    required String accessToken,
  }) {
    final host = _hostByMatch[matchId];
    if (host == null) {
      return _withHeartbeat(
        _authority.watchMatch(matchId, accessToken: accessToken),
        () => _authority.sendMatchHeartbeat(matchId, accessToken: accessToken),
      );
    }
    return _remoteWatch(
      host,
      key: 'match:$matchId:$accessToken',
      action: 'watch-match',
      body: {'matchId': matchId, 'accessToken': accessToken},
    ).map((json) => match_dto.GameMatchViewDto.fromJson(json).toDomain());
  }

  @override
  Stream<GameMatchConnectionSnapshot> watchConnection(
    String matchId, {
    required String accessToken,
  }) {
    if (!_hostByMatch.containsKey(matchId)) {
      return _authority.watchConnection(matchId, accessToken: accessToken);
    }
    // The remote match view stream reports a host that stops answering.
    return Stream.value(
      const GameMatchConnectionSnapshot(state: GameMatchConnectionState.live),
    );
  }

  @override
  Future<void> submitAction(
    String matchId,
    GameActionSubmission submission, {
    required String accessToken,
  }) async {
    final host = _hostByMatch[matchId];
    if (host == null) {
      return _authority.submitAction(
        matchId,
        submission,
        accessToken: accessToken,
      );
    }
    await _remote(host, 'submit-action', {
      'matchId': matchId,
      'accessToken': accessToken,
      'submission': match_dto.GameActionSubmissionDto.fromDomain(submission)
          .toJson(),
    });
  }

  @override
  Future<void> acknowledgeRoundSummary(
    String matchId,
    RoundSummaryAcknowledgement acknowledgement, {
    required String accessToken,
  }) async {
    final host = _hostByMatch[matchId];
    if (host == null) {
      return _authority.acknowledgeRoundSummary(
        matchId,
        acknowledgement,
        accessToken: accessToken,
      );
    }
    await _remote(host, 'acknowledge-round-summary', {
      'matchId': matchId,
      'accessToken': accessToken,
      'acknowledgement': match_dto.RoundSummaryAcknowledgementDto.fromDomain(
        acknowledgement,
      ).toJson(),
    });
  }

  @override
  Future<void> leaveMatch(String matchId, {required String accessToken}) async {
    final host = _hostByMatch[matchId];
    if (host == null) {
      return _authority.leaveMatch(matchId, accessToken: accessToken);
    }
    await _remote(host, 'leave-match', {
      'matchId': matchId,
      'accessToken': accessToken,
    });
  }

  /// Only the host's bots play, so only the host sets their pace.
  @override
  Future<void> setMatchAutomatedActionDelay(
    String matchId, {
    required String accessToken,
    required Duration delay,
  }) async {
    if (_hostByMatch.containsKey(matchId)) return;
    await _authority.setMatchAutomatedActionDelay(
      matchId,
      accessToken: accessToken,
      delay: delay,
    );
  }

  // ── Helpers ──────────────────────────────────────────────────────────────

  Future<void> _remote(
    String host,
    String action,
    Map<String, dynamic> body,
  ) async {
    final online = await _goOnline();
    await online.client.request(host, action, body);
  }

  Stream<Map<String, dynamic>> _remoteWatch(
    String host, {
    required String key,
    required String action,
    required Map<String, dynamic> body,
  }) async* {
    final online = await _goOnline();
    yield* online.client.watch(host, key: key, action: action, body: body);
  }

  /// Mirrors [source] and sends [heartbeat] while it is listened to, so the
  /// host's own player counts as present in its game.
  Stream<T> _withHeartbeat<T>(
    Stream<T> source,
    Future<void> Function() heartbeat,
  ) {
    Timer? timer;
    StreamSubscription<T>? subscription;
    late final StreamController<T> controller;
    Future<void> beat() =>
        heartbeat().catchError((Object _) {}, test: (e) => e is Exception);
    controller = StreamController<T>(
      onListen: () {
        unawaited(beat());
        timer = Timer.periodic(_heartbeatInterval, (_) => unawaited(beat()));
        subscription = source.listen(
          controller.add,
          onError: controller.addError,
          onDone: controller.close,
        );
      },
      onCancel: () async {
        timer?.cancel();
        await subscription?.cancel();
      },
    );
    return controller.stream;
  }
}

/// This device online: its host serves its games, its client reaches others.
class _Online {
  _Online(
    PeerConnection connection,
    TableAuthority authority, {
    required Duration publishDelay,
    required Duration requestTimeout,
  }) : network = connection.network,
       directory = connection.directory,
       host = PeerHost(
         authority: authority,
         network: connection.network,
         directory: connection.directory,
         publishDelay: publishDelay,
       ),
       client = PeerClient(connection.network, timeout: requestTimeout);

  final PeerNetwork network;
  final GameDirectory directory;
  final PeerHost host;
  final PeerClient client;

  Future<void> dispose() async {
    await host.dispose();
    await client.dispose();
  }
}
