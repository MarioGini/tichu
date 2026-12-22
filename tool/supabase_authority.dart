import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:supabase/supabase.dart';
import 'package:tichu/agents/bot_config.dart';
import 'package:tichu/agents/nn/schupf_net.dart';
import 'package:tichu/agents/nn/tichu_call_actor.dart';
import 'package:tichu/agents/shipped_bots.dart';
import 'package:tichu/game/record/game_record_store.dart';
import 'package:tichu/game/record/recording_game_engine.dart';
import 'package:tichu/game/turn/engine/engine_impl.dart';
import 'package:tichu/services/local/local_match_runtime.dart';
import 'package:tichu/services/local/table_authority.dart';
import 'package:tichu/services/records/file_game_record_store.dart';
import 'package:tichu/services/supabase/postgres_game_record_store.dart';
import 'package:tichu/services/supabase/supabase_authority_server.dart';
import 'package:tichu/services/supabase/supabase_projection_schema_bootstrap.dart';
import 'package:tichu/services/supabase/supabase_table_projection_store.dart';

Future<void> main(List<String> args) async {
  if (args.contains('--help') || args.contains('-h')) {
    stdout.writeln(_usage);
    return;
  }

  final host = _readStringArg(
    args,
    '--host',
    fallback:
        Platform.environment['TICHU_SUPABASE_AUTHORITY_HOST'] ?? '127.0.0.1',
  );
  final port = int.parse(
    _readStringArg(
      args,
      '--port',
      fallback: Platform.environment['TICHU_SUPABASE_AUTHORITY_PORT'] ?? '8081',
    ),
  );
  final proxySecret = _readOptionalStringArg(
    args,
    '--proxy-secret',
    fallback: Platform.environment['TICHU_AUTHORITY_PROXY_SECRET'],
  );

  final supabaseUrl = Platform.environment['SUPABASE_URL'];
  final supabaseServiceRoleKey =
      Platform.environment['SUPABASE_SERVICE_ROLE_KEY'];
  final supabaseDbUrl = Platform.environment['SUPABASE_DB_URL'];

  final projectionStore = await _createProjectionStore(
    supabaseUrl: supabaseUrl,
    supabaseServiceRoleKey: supabaseServiceRoleKey,
    supabaseDbUrl: supabaseDbUrl,
  );

  // Every match is recorded (see GameRecord) under its match id.
  final recordStore = _createRecordStore(supabaseDbUrl: supabaseDbUrl);

  // The shipped bots without their search (the server has no cores to
  // spare): the nets from the working directory, as in the image.
  Uint8List asset(String path) => File(path).readAsBytesSync();
  final bots = ShippedBots.config(
    play: LoadedNet.fromBytes(asset(ShippedBots.playPolicyAsset)),
    schupfNet: SchupfNet(
      LoadedNet.fromBytes(asset(ShippedBots.schupfNetAsset)).network,
    ),
    tichuActor: TichuCallActor.fromBytes(asset(ShippedBots.tichuActorAsset)),
    grandActor: TichuCallActor.fromBytes(asset(ShippedBots.grandActorAsset)),
    search: null,
  );
  final tableService = TableAuthority(
    runtimeFactory: () => LocalMatchRuntime(
      engine: RecordingGameEngine(GameEngineImpl(), store: recordStore),
      agentFactory: bots.build,
    ),
    projectionStore: projectionStore,
    heartbeatConfig: const HeartbeatConfig(enabled: true),
  );

  final authorityServer = SupabaseAuthorityServer(
    proxySecret: proxySecret,
    tableService: tableService,
  );
  final server = await authorityServer.listen(address: host, port: port);

  stdout.writeln(
    'Tichu Supabase authority listening on '
    'http://${server.address.address}:${server.port}',
  );

  // Both subscriptions are cancelled again: one left listening keeps the
  // process alive after shutdown (`docker stop` sends SIGTERM).
  final stop = Completer<void>();
  final signals = [
    for (final signal in [ProcessSignal.sigint, ProcessSignal.sigterm])
      signal.watch().listen((_) {
        if (!stop.isCompleted) stop.complete();
      }),
  ];
  await stop.future;
  for (final subscription in signals) {
    await subscription.cancel();
  }

  stdout.writeln('Shutting down authority server.');
  tableService.dispose();
  await authorityServer.close(force: true);
}

Future<SupabaseTableProjectionStore?> _createProjectionStore({
  required String? supabaseUrl,
  required String? supabaseServiceRoleKey,
  required String? supabaseDbUrl,
}) async {
  if (supabaseUrl == null ||
      supabaseUrl.isEmpty ||
      supabaseServiceRoleKey == null ||
      supabaseServiceRoleKey.isEmpty) {
    return null;
  }

  if (supabaseDbUrl == null || supabaseDbUrl.isEmpty) {
    throw StateError(
      'SUPABASE_DB_URL is required when Postgres projection writes are enabled.',
    );
  }

  await SupabaseProjectionSchemaBootstrap(databaseUrl: supabaseDbUrl)
      .ensureReady();

  return SupabaseTableProjectionStore(
    client: SupabaseClient(supabaseUrl, supabaseServiceRoleKey),
  );
}

GameRecordStore _createRecordStore({required String? supabaseDbUrl}) =>
    (supabaseDbUrl == null || supabaseDbUrl.isEmpty)
    ? FileGameRecordStore.defaultLocation()
    : PostgresGameRecordStore(databaseUrl: supabaseDbUrl);

String _readStringArg(
  List<String> args,
  String flag, {
  required String fallback,
}) => _readOptionalStringArg(args, flag, fallback: fallback) ?? fallback;

String? _readOptionalStringArg(
  List<String> args,
  String flag, {
  String? fallback,
}) {
  final flagIndex = args.indexOf(flag);
  if (flagIndex == -1) {
    return fallback;
  }
  if (flagIndex + 1 >= args.length) {
    throw ArgumentError('Missing value for $flag');
  }
  return args[flagIndex + 1];
}

const String _usage = '''
Run the local Tichu authority process used behind Supabase Edge Functions.

Usage:
  dart run tool/supabase_authority.dart [--host HOST] [--port PORT] [--proxy-secret SECRET]

Environment:
  TICHU_SUPABASE_AUTHORITY_HOST   Default host (default: 127.0.0.1)
  TICHU_SUPABASE_AUTHORITY_PORT   Default port (default: 8081)
  TICHU_AUTHORITY_PROXY_SECRET    Optional shared secret expected in x-tichu-proxy-secret
  SUPABASE_URL                    Optional Supabase project URL for Postgres projection writes
  SUPABASE_SERVICE_ROLE_KEY       Optional service-role key used by the authority to upsert view rows
  SUPABASE_DB_URL                 Direct Postgres URL used to bootstrap projection schema, RLS,
                                  and durable lobby/action-log persistence
''';
