import 'dart:async';
import 'dart:convert';

import 'package:tichu/game/game_session.dart';
import 'package:tichu/services/peer/peer_multiplayer_backend.dart';
import 'package:tichu/services/peer/peer_network.dart';

/// Devices in one process: inboxes and a directory, with messages sent as
/// JSON (as over Supabase Realtime) and delivered asynchronously.
class PeerHub {
  final Map<String, InMemoryPeerNetwork> _devices = {};
  final Map<String, _Row> _rows = {};

  /// Devices whose messages are dropped (offline, or a closed app).
  final Set<String> offline = {};

  /// Drops the messages it holds for, as a lossy network does.
  bool Function(String from, String to, Map<String, dynamic> message)? lose;

  Future<void> close() async {
    for (final device in _devices.values) {
      await device.close();
    }
  }

  /// How often a device registered or refreshed a game in the directory.
  int hostCalls = 0;

  /// Every message sent, for checking who got what.
  final List<({String from, String to, Map<String, dynamic> message})> sent =
      [];

  PeerConnection connect(String deviceId) {
    final network = _devices[deviceId] ??= InMemoryPeerNetwork._(
      this,
      deviceId,
    );
    return PeerConnection(
      network: network,
      directory: _InMemoryDirectory(this, deviceId),
    );
  }

  void _deliver(String from, String to, Map<String, dynamic> message) {
    final copy = jsonDecode(
      jsonEncode({...message, 'from': from}),
    ) as Map<String, dynamic>;
    sent.add((from: from, to: to, message: copy));
    if (offline.contains(from) || offline.contains(to)) return;
    if (lose?.call(from, to, copy) ?? false) return;
    final target = _devices[to];
    if (target == null) return;
    scheduleMicrotask(() {
      // A device that closed (e.g. a test's tearDown) gets nothing more.
      if (!target._inbox.isClosed) target._inbox.add(copy);
    });
  }
}

class InMemoryPeerNetwork implements PeerNetwork {
  InMemoryPeerNetwork._(this._hub, this.selfId);

  final PeerHub _hub;
  final StreamController<Map<String, dynamic>> _inbox =
      StreamController<Map<String, dynamic>>.broadcast();

  @override
  final String selfId;

  @override
  Stream<Map<String, dynamic>> get inbox => _inbox.stream;

  @override
  Future<void> get ready => Future<void>.value();

  @override
  Future<void> send(String peerId, Map<String, dynamic> message) async =>
      _hub._deliver(selfId, peerId, message);

  Future<void> close() => _inbox.close();
}

class _Row {
  _Row(this.host, this.listed, this.listing);

  final String host;
  final bool listed;
  final GameLobbyListEntry listing;
}

class _InMemoryDirectory implements GameDirectory {
  _InMemoryDirectory(this._hub, this._self);

  final PeerHub _hub;
  final String _self;

  @override
  Future<bool> host(
    String joinCode, {
    required bool listed,
    required GameLobbyListEntry listing,
  }) async {
    _hub.hostCalls++;
    final row = _hub._rows[joinCode];
    if (row != null && row.host != _self) return false;
    _hub._rows[joinCode] = _Row(_self, listed, listing);
    return true;
  }

  @override
  Future<void> unhost(String joinCode) async {
    if (_hub._rows[joinCode]?.host == _self) _hub._rows.remove(joinCode);
  }

  @override
  Future<String?> findHost(String joinCode) async => _hub._rows[joinCode]?.host;

  @override
  Future<List<ListedGame>> listedGames() async => [
    for (final MapEntry(key: code, value: row) in _hub._rows.entries)
      if (row.listed)
        (
          hostId: row.host,
          game: GameLobbyListEntry(
            lobbyId: code,
            gameName: row.listing.gameName,
            hostDisplayName: row.listing.hostDisplayName,
            targetScore: row.listing.targetScore,
            visibility: row.listing.visibility,
            occupiedSeats: row.listing.occupiedSeats,
          ),
        ),
  ];
}
