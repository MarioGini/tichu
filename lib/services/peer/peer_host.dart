import 'dart:async';
import 'dart:convert';

import 'package:tichu/game/game_exceptions.dart';
import 'package:tichu/game/game_session.dart';
import 'package:tichu/game/game_types.dart';
import 'package:tichu/services/local/table_authority.dart';
import 'package:tichu/services/peer/peer_network.dart';
import 'package:tichu/services/request_rejected_exception.dart';
import 'package:tichu/services/transport/dto/match_dto.dart' as match_dto;
import 'package:tichu/services/transport/dto/session_dto.dart' as session_dto;

/// Serves the games this device hosts to the other players' devices.
///
/// Requests arrive in this device's inbox and run on [TableAuthority] as if
/// they came from the authority server; every access token is bound to the
/// device that joined with it, so only that device can use it. A device
/// watching a lobby or match renews its watch every few seconds (that is
/// also its heartbeat), and gets every change of its own view pushed.
///
/// Every app run of one account (e.g. two browser tabs) reads the same
/// inbox, so a host answers only requests for its own games and seats and
/// leaves the rest to the run they belong to.
class PeerHost {
  PeerHost({
    required this._authority,
    required this._network,
    required this._directory,
    this.watchTimeout = const Duration(seconds: 35),
    this.publishInterval = const Duration(seconds: 15),
    this.publishDelay = const Duration(seconds: 2),
    this.pushRepeatDelay = const Duration(milliseconds: 1500),
  }) {
    _inboxSubscription = _network.inbox.listen(_onMessage);
    // Seats taken, bots added, the host leaving: the list shows it at once,
    // not at the next refresh.
    _lobbyChangesSubscription = _authority.lobbyChanges.listen((lobbyId) {
      if (_hostedLobbyIds.contains(lobbyId)) _schedulePublish();
    });
    _sweepTimer = Timer.periodic(
      const Duration(seconds: 5),
      (_) => _expireWatches(),
    );
    _publishTimer = Timer.periodic(
      publishInterval,
      (_) => _schedulePublish(refresh: true),
    );
  }

  /// The auth user id of this device's own players in the games it hosts
  /// (other devices are known by their Supabase user id).
  static const String localAuthUserId = 'this-device';

  final TableAuthority _authority;
  final PeerNetwork _network;
  final GameDirectory _directory;

  /// A watch not renewed for this long ends.
  final Duration watchTimeout;

  /// How often the hosted games are re-registered in the directory.
  final Duration publishInterval;

  /// How old a new lobby is when it is first published.
  final Duration publishDelay;

  /// Messages can be lost, so the last change of a watch is pushed again
  /// this long after it, unless another change follows (the device drops
  /// the copy it already has).
  final Duration pushRepeatDelay;

  late final StreamSubscription<Map<String, dynamic>> _inboxSubscription;
  late final StreamSubscription<String> _lobbyChangesSubscription;
  late final Timer _sweepTimer;
  late final Timer _publishTimer;

  /// Device of each access token handed out to another device.
  final Map<String, String> _peerByAccessToken = {};
  final Map<String, _Forward> _forwards = {};

  /// Join code under which each hosted lobby is in the directory.
  final Map<String, String> _publishedCodes = {};

  /// What each hosted lobby was last published as; a lobby whose listing
  /// did not change is only re-registered by the periodic refresh.
  final Map<String, String> _publishedListings = {};
  bool _refreshDue = true;

  /// Lobbies created on this device, published once they are
  /// [publishDelay] old (a solo game has started by then and is never
  /// published).
  final Set<String> _hostedLobbyIds = {};
  final Map<String, Future<void>> _sendQueues = {};
  int _sequence = 0;
  Timer? _publishDebounce;
  Future<void> _publishing = Future<void>.value();

  /// Starts serving [lobbyId], created on this device.
  void host(String lobbyId) {
    Timer(publishDelay, () {
      _hostedLobbyIds.add(lobbyId);
      _schedulePublish();
    });
  }

  Future<void> dispose() async {
    _sweepTimer.cancel();
    _publishTimer.cancel();
    _publishDebounce?.cancel();
    await _inboxSubscription.cancel();
    await _lobbyChangesSubscription.cancel();
    for (final forward in _forwards.values) {
      await forward.cancel();
    }
    _forwards.clear();
  }

  // ── Requests ─────────────────────────────────────────────────────────────

  void _onMessage(Map<String, dynamic> message) {
    if (message['kind'] != 'request') return;
    final from = message['from'];
    final id = message['id'];
    final action = message['action'];
    final body = message['body'];
    if (from is! String || id is! String || action is! String) return;
    if (body is! Map) return;
    unawaited(_answer(from, id, action, Map<String, dynamic>.from(body)));
  }

  Future<void> _answer(
    String from,
    String id,
    String action,
    Map<String, dynamic> body,
  ) async {
    Map<String, dynamic> response;
    try {
      final result = await _dispatch(from, action, body);
      // Another run of this account serves it.
      if (result == null) return;
      response = {'kind': 'response', 'id': id, 'result': result};
    } on RequestRejectedException catch (error) {
      response = _error(id, 'rejected', error.message);
    } on IllegalActionException catch (error) {
      response = _error(id, 'illegal', error.message);
    } on FormatException catch (error) {
      response = _error(id, 'rejected', error.message);
    }
    _sendTo(from, response);
    _schedulePublish();
  }

  Map<String, dynamic> _error(String id, String type, String message) => {
    'kind': 'response',
    'id': id,
    'error': type,
    'message': message,
  };

  /// The result of [action], or null when it is for a game or seat this
  /// run does not serve.
  Future<Map<String, dynamic>?> _dispatch(
    String from,
    String action,
    Map<String, dynamic> body,
  ) async {
    if (action == 'join-lobby') return _joinLobby(from, body);

    // Every other request uses an access token this device handed to
    // [from] when it joined.
    final accessToken = _string(body, 'accessToken');
    final peer = _peerByAccessToken[accessToken];
    if (peer == null) return null;
    if (peer != from) {
      throw const RequestRejectedException(
        'This seat belongs to another device.',
      );
    }
    switch (action) {
      case 'watch-lobby':
        return _watchLobby(
          from,
          accessToken,
          _string(body, 'lobbyId'),
          _string(body, 'watchId'),
        );
      case 'watch-match':
        return _watchMatch(
          from,
          accessToken,
          _string(body, 'matchId'),
          _string(body, 'watchId'),
        );
      case 'unwatch':
        final key = _string(body, 'key');
        // Only watches of this seat.
        if (key.contains(':$accessToken:')) await _endForward(key);
        return const {};
      case 'claim-seat':
        final typeName = body['type'] ?? PlayerType.human.name;
        final type = PlayerType.values.asNameMap()[typeName];
        if (type == null) {
          throw FormatException('Unknown seat type "$typeName".');
        }
        await _authority.claimSeat(
          _string(body, 'lobbyId'),
          accessToken: accessToken,
          seat: _int(body, 'seat'),
          type: type,
          automatedDisplayName: body['automatedDisplayName'] as String?,
        );
      case 'start-match':
        await _authority.startMatch(
          _string(body, 'lobbyId'),
          accessToken: accessToken,
        );
      case 'leave-lobby':
        await _authority.leaveLobby(
          _string(body, 'lobbyId'),
          accessToken: accessToken,
        );
        await _forget(accessToken);
      case 'submit-action':
        await _authority.submitAction(
          _string(body, 'matchId'),
          match_dto.GameActionSubmissionDto.fromJson(_map(body, 'submission'))
              .toDomain(),
          accessToken: accessToken,
        );
      case 'acknowledge-round-summary':
        await _authority.acknowledgeRoundSummary(
          _string(body, 'matchId'),
          match_dto.RoundSummaryAcknowledgementDto.fromJson(
            _map(body, 'acknowledgement'),
          ).toDomain(),
          accessToken: accessToken,
        );
      case 'leave-match':
        await _authority.leaveMatch(
          _string(body, 'matchId'),
          accessToken: accessToken,
        );
        await _forget(accessToken);
      default:
        throw FormatException('Unknown action "$action".');
    }
    return const {};
  }

  Future<Map<String, dynamic>?> _joinLobby(
    String from,
    Map<String, dynamic> body,
  ) async {
    final request = session_dto.JoinGameLobbyRequestDto.fromJson(
      _map(body, 'request'),
    ).toDomain();
    // Only the games this device publishes can be joined from outside.
    if (!_publishedCodes.containsValue(request.joinCode)) return null;
    final handle = await _authority.joinLobbyForAuthUser(
      request,
      authUserId: from,
    );
    _peerByAccessToken[handle.accessToken] = from;
    return session_dto.GameSessionHandleDto.fromDomain(handle).toJson();
  }

  // ── Watches ──────────────────────────────────────────────────────────────

  Future<Map<String, dynamic>> _watchLobby(
    String from,
    String accessToken,
    String lobbyId,
    String watchId,
  ) async {
    await _authority.sendHeartbeat(lobbyId, accessToken: accessToken);
    return _renew(
      from,
      'lobby:$lobbyId:$accessToken:$watchId',
      () => _authority
          .watchLobby(lobbyId, accessToken: accessToken)
          .map(
            (snapshot) =>
                session_dto.GameLobbySnapshotDto.fromDomain(snapshot).toJson(),
          ),
    );
  }

  Future<Map<String, dynamic>> _watchMatch(
    String from,
    String accessToken,
    String matchId,
    String watchId,
  ) async {
    await _authority.sendMatchHeartbeat(matchId, accessToken: accessToken);
    return _renew(
      from,
      'match:$matchId:$accessToken:$watchId',
      () => _authority
          .watchMatch(matchId, accessToken: accessToken)
          .map((view) => match_dto.GameMatchViewDto.fromDomain(view).toJson()),
    );
  }

  /// Starts or renews the watch [key] of [peer] and answers with its
  /// current value; every later value is pushed.
  Future<Map<String, dynamic>> _renew(
    String peer,
    String key,
    Stream<Map<String, dynamic>> Function() source,
  ) async {
    final forward = _forwards[key] ??= _Forward.listen(
      source(),
      onValue: (value) {
        final seq = ++_sequence;
        _sendPush(peer, key, seq, 'value', value);
        _forwards[key]?.repeatLater(
          pushRepeatDelay,
          () => _sendPush(peer, key, seq, 'value', value),
        );
      },
      onDone: () {
        _forwards.remove(key);
        _push(peer, key, 'closed', null);
      },
    );
    forward.renewedAt = DateTime.now();
    final Map<String, dynamic> current;
    try {
      current = await forward.current;
    } on Exception {
      // E.g. the lobby closed: no watch to keep.
      await _endForward(key);
      rethrow;
    }
    return {'key': key, 'seq': ++_sequence, 'value': current};
  }

  void _push(String peer, String key, String type, Object? value) =>
      _sendPush(peer, key, ++_sequence, type, value);

  void _sendPush(
    String peer,
    String key,
    int seq,
    String type,
    Object? value,
  ) => _sendTo(peer, {
    'kind': 'push',
    'key': key,
    'seq': seq,
    'type': type,
    'value': value,
  });

  void _expireWatches() {
    final now = DateTime.now();
    for (final entry in _forwards.entries.toList()) {
      if (now.difference(entry.value.renewedAt) > watchTimeout) {
        unawaited(_endForward(entry.key));
      }
    }
  }

  Future<void> _endForward(String key) async {
    await _forwards.remove(key)?.cancel();
  }

  /// Ends the watches of [accessToken], which left.
  Future<void> _forget(String accessToken) async {
    for (final key in _forwards.keys.toList()) {
      if (key.contains(':$accessToken:')) await _endForward(key);
    }
  }

  /// Sends to [peer] in order: a later view never overtakes an earlier one.
  void _sendTo(String peer, Map<String, dynamic> message) {
    final previous = _sendQueues[peer] ?? Future<void>.value();
    final next = previous.then((_) async {
      try {
        await _network.send(peer, message);
      } on Exception {
        // Lost: the peer renews its watches and retries its request.
      }
    });
    _sendQueues[peer] = next;
  }

  // ── Directory ────────────────────────────────────────────────────────────

  /// Publishes the hosted lobbies whose listing changed, or all of them
  /// with [refresh] (the directory forgets games not refreshed for a while).
  void _schedulePublish({bool refresh = false}) {
    if (refresh) _refreshDue = true;
    _publishDebounce?.cancel();
    _publishDebounce = Timer(const Duration(milliseconds: 300), () {
      _publishing = _publishing.then((_) => _publish());
    });
  }

  /// Registers the lobbies others can join or are playing in, and removes
  /// the rest. Network failures wait for the next round.
  Future<void> _publish() async {
    final refresh = _refreshDue;
    _refreshDue = false;
    for (final lobbyId in _hostedLobbyIds.toList()) {
      final info = _authority.hostedLobbyInfo(lobbyId);
      final open = info?.state == GameLobbyState.assembling;
      final hasGuests =
          info != null && info.authUserIds.any((id) => id != localAuthUserId);
      try {
        if (info == null || (!open && !hasGuests)) {
          _hostedLobbyIds.remove(lobbyId);
          _publishedListings.remove(lobbyId);
          final code = _publishedCodes.remove(lobbyId);
          if (code != null) await _directory.unhost(code);
          continue;
        }
        // A full game cannot be joined, so it is not listed until a seat
        // opens again.
        final listed =
            open &&
            info.listing.visibility == GameLobbyVisibility.public &&
            !info.listing.isFull;
        final listing = jsonEncode([
          info.joinCode,
          listed,
          session_dto.GameLobbyListEntryDto.fromDomain(info.listing).toJson(),
        ]);
        if (!refresh && _publishedListings[lobbyId] == listing) continue;
        final previousCode = _publishedCodes[lobbyId];
        if (previousCode != null && previousCode != info.joinCode) {
          await _directory.unhost(previousCode);
        }
        var code = info.joinCode;
        while (!await _directory.host(
          code,
          listed: listed,
          listing: info.listing,
        )) {
          code = _authority.changeJoinCode(lobbyId);
        }
        _publishedCodes[lobbyId] = code;
        _publishedListings[lobbyId] = listing;
      } on Exception {
        // Offline: the next round tries again.
      }
    }
  }

  // ── Body fields ──────────────────────────────────────────────────────────

  String _string(Map<String, dynamic> body, String key) {
    final value = body[key];
    if (value is String && value.isNotEmpty) return value;
    throw FormatException('Missing "$key".');
  }

  int _int(Map<String, dynamic> body, String key) {
    final value = body[key];
    if (value is int) return value;
    throw FormatException('Missing "$key".');
  }

  Map<String, dynamic> _map(Map<String, dynamic> body, String key) {
    final value = body[key];
    if (value is Map) return Map<String, dynamic>.from(value);
    throw FormatException('Missing "$key".');
  }
}

/// One watch of a remote device: the stream it follows and its latest value.
class _Forward {
  _Forward.listen(
    Stream<Map<String, dynamic>> source, {
    required void Function(Map<String, dynamic> value) onValue,
    required void Function() onDone,
  }) {
    _subscription = source.listen(
      (value) {
        final isFirst = !_first.isCompleted;
        _latest = value;
        if (isFirst) {
          _first.complete();
        } else {
          onValue(value);
        }
      },
      onError: (Object error) {
        if (!_first.isCompleted) _first.completeError(error);
      },
      onDone: onDone,
    );
  }

  late final StreamSubscription<Map<String, dynamic>> _subscription;
  final Completer<void> _first = Completer<void>();
  Map<String, dynamic>? _latest;
  Timer? _repeat;
  DateTime renewedAt = DateTime.now();

  /// Runs [send] after [delay] unless called again before.
  void repeatLater(Duration delay, void Function() send) {
    _repeat?.cancel();
    _repeat = Timer(delay, send);
  }

  Future<void> cancel() {
    _repeat?.cancel();
    return _subscription.cancel();
  }

  /// The latest value, once there is one.
  Future<Map<String, dynamic>> get current async {
    await _first.future;
    return _latest!;
  }
}
