import 'dart:async';

import 'package:supabase_flutter/supabase_flutter.dart';
import 'package:tichu/game/game_session.dart';
import 'package:tichu/services/peer/peer_network.dart';
import 'package:tichu/services/transport/dto/session_dto.dart' as session_dto;

const _inboxPrefix = 'tichu-inbox:';
const _messageEvent = 'msg';

/// [PeerNetwork] over Supabase Realtime: the inbox is the private broadcast
/// topic `tichu-inbox:<auth user id>`, which the realtime policies of the
/// `tichu_hosted_games` migration let only its owner receive.
class SupabasePeerNetwork implements PeerNetwork {
  SupabasePeerNetwork._(this._client) : selfId = _client.auth.currentUser!.id {
    _subscribe();
  }

  /// How long to wait before joining the inbox again after a refused join,
  /// which Realtime does not retry by itself (it does retry timeouts and
  /// dropped connections).
  static const _resubscribeDelay = Duration(seconds: 5);

  void _subscribe() {
    _inboxChannel = _client
        .channel(
          '$_inboxPrefix$selfId',
          opts: const RealtimeChannelConfig(private: true),
        )
        .onBroadcast(
          event: _messageEvent,
          // The broadcast envelope: {type, event, payload}.
          callback: (envelope) {
            final message = envelope['payload'];
            if (message is Map) _inbox.add(Map<String, dynamic>.from(message));
          },
        )
        .subscribe((status, _) {
          switch (status) {
            case RealtimeSubscribeStatus.subscribed:
              _resubscribe?.cancel();
              _resubscribe = null;
              if (!_ready.isCompleted) _ready.complete();
            case RealtimeSubscribeStatus.channelError:
              _resubscribe ??= Timer(
                _resubscribeDelay,
                () => unawaited(_joinAgain()),
              );
            case RealtimeSubscribeStatus.timedOut:
            case RealtimeSubscribeStatus.closed:
              break;
          }
        });
  }

  Future<void> _joinAgain() async {
    _resubscribe = null;
    if (_disposed) return;
    await _client.removeChannel(_inboxChannel);
    // E.g. refused for an expired token: join with the current one.
    await _client.realtime.setAuth(_client.auth.currentSession?.accessToken);
    if (!_disposed) _subscribe();
  }

  /// Opens the inbox of the signed-in user of [client].
  static Future<SupabasePeerNetwork> connect(SupabaseClient client) async {
    // The private inbox is joined with the user's token: hand it to
    // Realtime now rather than when the client's auth listener runs.
    await client.realtime.setAuth(client.auth.currentSession?.accessToken);
    return SupabasePeerNetwork._(client);
  }

  final SupabaseClient _client;
  late RealtimeChannel _inboxChannel;
  Timer? _resubscribe;
  bool _disposed = false;
  final StreamController<Map<String, dynamic>> _inbox =
      StreamController<Map<String, dynamic>>.broadcast();
  final Completer<void> _ready = Completer<void>();
  final Map<String, RealtimeChannel> _outboxes = {};

  @override
  final String selfId;

  @override
  Stream<Map<String, dynamic>> get inbox => _inbox.stream;

  @override
  Future<void> get ready => _ready.future;

  @override
  Future<void> send(String peerId, Map<String, dynamic> message) =>
      (_outboxes[peerId] ??= _client.channel(
        '$_inboxPrefix$peerId',
        opts: const RealtimeChannelConfig(private: true),
      )).httpSend(event: _messageEvent, payload: message);

  Future<void> dispose() async {
    _disposed = true;
    _resubscribe?.cancel();
    await _client.removeChannel(_inboxChannel);
    for (final outbox in _outboxes.values) {
      await _client.removeChannel(outbox);
    }
    await _inbox.close();
  }
}

/// [GameDirectory] in the `tichu_hosted_games` table.
class SupabaseGameDirectory implements GameDirectory {
  const SupabaseGameDirectory(this._client);

  final SupabaseClient _client;

  @override
  Future<bool> host(
    String joinCode, {
    required bool listed,
    required GameLobbyListEntry listing,
  }) async {
    final result = await _client.rpc<bool>(
      'tichu_host_game',
      params: {
        'p_join_code': joinCode,
        'p_is_public': listed,
        'p_listing': session_dto.GameLobbyListEntryDto.fromDomain(listing)
            .toJson(),
      },
    );
    return result;
  }

  @override
  Future<void> unhost(String joinCode) =>
      _client.rpc<void>('tichu_unhost_game', params: {'p_join_code': joinCode});

  @override
  Future<String?> findHost(String joinCode) => _client.rpc<String?>(
    'tichu_find_hosted_game',
    params: {'p_join_code': joinCode},
  );

  @override
  Future<List<ListedGame>> listedGames() async {
    // Row-level security returns only the live public games.
    final rows = await _client
        .from('tichu_hosted_games')
        .select('join_code, host_user_id, listing')
        .order('updated_at', ascending: false)
        .limit(50);
    return [
      for (final row in rows)
        (
          hostId: row['host_user_id'] as String,
          game: _withJoinCode(
            session_dto.GameLobbyListEntryDto.fromJson(
              Map<String, dynamic>.from(row['listing'] as Map),
            ).toDomain(),
            row['join_code'] as String,
          ),
        ),
    ];
  }

  GameLobbyListEntry _withJoinCode(GameLobbyListEntry entry, String code) =>
      GameLobbyListEntry(
        lobbyId: code,
        gameName: entry.gameName,
        hostDisplayName: entry.hostDisplayName,
        targetScore: entry.targetScore,
        visibility: entry.visibility,
        occupiedSeats: entry.occupiedSeats,
        totalSeats: entry.totalSeats,
      );
}
