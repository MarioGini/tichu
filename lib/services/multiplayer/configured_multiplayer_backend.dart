import 'package:tichu/services/configuration_exception.dart';
import 'package:tichu/services/multiplayer/multiplayer_backend.dart';
import 'package:tichu/services/peer/joined_games_store.dart';
import 'package:tichu/services/peer/peer_multiplayer_backend.dart';
import 'package:tichu/services/peer/supabase_peer_network.dart';
import 'package:tichu/services/supabase/supabase_app_client.dart';
import 'package:tichu/services/supabase/supabase_multiplayer_backend.dart';

/// The backend `TICHU_BACKEND` names: `peer` (the default when the build
/// has a Supabase project: the creator's device hosts each game), `local`
/// (this device only; the default without Supabase) or `supabase` (the
/// authority server behind the Edge Function).
Future<MultiplayerBackend> createConfiguredMultiplayerBackend() async {
  const backendId = String.fromEnvironment('TICHU_BACKEND');

  switch (backendId.isEmpty
      ? (supabaseConfigured ? 'peer' : 'local')
      : backendId) {
    case 'local':
      return LocalMultiplayerBackend();
    case 'peer':
      return PeerMultiplayerBackend(
        joinedGames: const SharedPreferencesJoinedGamesStore(),
        connect: () async {
          final client = await appSupabaseClient();
          return PeerConnection(
            network: await SupabasePeerNetwork.connect(client),
            directory: SupabaseGameDirectory(client),
          );
        },
      );
    case 'supabase':
      final config = SupabaseMultiplayerConfig.fromEnvironment();
      final client = await appSupabaseClient();
      return SupabaseMultiplayerBackend(config: config, client: client);
    default:
      throw const ConfigurationException(
        'Unknown TICHU_BACKEND value: $backendId. Use peer, local or supabase.',
      );
  }
}
