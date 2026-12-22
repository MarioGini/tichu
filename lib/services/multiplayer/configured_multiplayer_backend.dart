import 'package:tichu/services/configuration_exception.dart';
import 'package:tichu/services/multiplayer/multiplayer_backend.dart';
import 'package:tichu/services/peer/joined_games_store.dart';
import 'package:tichu/services/peer/peer_multiplayer_backend.dart';
import 'package:tichu/services/peer/supabase_peer_network.dart';
import 'package:tichu/services/supabase/supabase_app_client.dart';

/// The backend `TICHU_BACKEND` names: `peer` (the default when the build
/// has a Supabase project: the creator's device hosts each game) or `local`
/// (this device only; the default without Supabase).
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
    default:
      throw const ConfigurationException(
        'Unknown TICHU_BACKEND value: $backendId. Use peer or local.',
      );
  }
}
