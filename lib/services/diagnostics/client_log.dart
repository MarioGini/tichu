import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'package:tichu/app_version.dart';
import 'package:tichu/services/supabase/supabase_app_client.dart';

/// Diagnostics from this device about a match, e.g. each auto-pass
/// decision, for finding bugs that only show on a player's device. Each
/// device logs `match-open` when it opens a match, and every entry names
/// the device's build ([appVersion]).
abstract interface class ClientLog {
  void add(
    String kind, {
    required String matchId,
    required String playerId,
    required Map<String, Object?> data,
  });
}

/// Keeps nothing (tests, builds without Supabase).
class NoClientLog implements ClientLog {
  const NoClientLog();

  @override
  void add(
    String kind, {
    required String matchId,
    required String playerId,
    required Map<String, Object?> data,
  }) {}
}

/// Sends entries to `public.tichu_client_logs`
/// (`supabase/migrations/*_tichu_client_logs.sql`) in batches, best effort:
/// a failed upload drops its batch, the game goes on.
class SupabaseClientLog implements ClientLog {
  SupabaseClientLog({
    Future<SupabaseClient> Function()? client,
    this.batchDelay = const Duration(seconds: 3),
  }) : _client = client ?? appSupabaseClient;

  static const table = 'tichu_client_logs';

  final Future<SupabaseClient> Function() _client;
  final Duration batchDelay;
  final List<Map<String, Object?>> _pending = [];
  Timer? _timer;

  @override
  void add(
    String kind, {
    required String matchId,
    required String playerId,
    required Map<String, Object?> data,
  }) {
    _pending.add({
      'match_id': matchId,
      'player_id': playerId,
      'kind': kind,
      'data': {
        ...data,
        'at': DateTime.now().toUtc().toIso8601String(),
        'app': appVersion,
      },
    });
    _timer ??= Timer(batchDelay, () => unawaited(_flush()));
  }

  Future<void> _flush() async {
    _timer = null;
    final rows = List<Map<String, Object?>>.of(_pending);
    _pending.clear();
    if (rows.isEmpty) return;
    try {
      final client = await _client();
      await client.from(table).insert(rows);
    } on Exception catch (error) {
      // Offline, or the table is missing: diagnostics are not worth more.
      debugPrint('Client log not sent: $error');
    }
  }
}

/// The log the app uses: Supabase when the build has a project.
ClientLog createDefaultClientLog() =>
    supabaseConfigured ? SupabaseClientLog() : const NoClientLog();
