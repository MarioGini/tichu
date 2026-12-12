import 'package:material_ui/material_ui.dart';
import 'package:tichu/game/game_session.dart';

/// A game the player stepped out of, keeping their seat.
@immutable
class YourGame {
  const YourGame({required this.handle, required this.lobby});

  final GameSessionHandle handle;

  /// The lobby as the player last saw it.
  final GameLobbySnapshot lobby;

  /// Whether [entry] of the open games list is this game (listed by its
  /// lobby id, or by its join code where games are joined by code).
  bool lists(GameLobbyListEntry entry) =>
      entry.lobbyId == lobby.lobbyId || entry.lobbyId == lobby.joinCode;
}

/// The player's own games (to go back into), the public games and one
/// entry for all private games, which are joined by their code.
class OpenGamesPanel extends StatelessWidget {
  const OpenGamesPanel({
    super.key,
    required this.publicGames,
    this.yourGames = const <YourGame>[],
    this.onRejoin,
    required this.canJoin,
    required this.onRefresh,
    required this.onJoin,
    required this.onJoinPrivate,
  });

  final List<GameLobbyListEntry> publicGames;
  final List<YourGame> yourGames;
  final ValueChanged<YourGame>? onRejoin;
  final bool canJoin;
  final VoidCallback onRefresh;
  final ValueChanged<GameLobbyListEntry> onJoin;

  /// Asks for a private game's code and joins it.
  final VoidCallback onJoinPrivate;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return DecoratedBox(
      decoration: BoxDecoration(
        color: Colors.black.withValues(alpha: 0.22),
        borderRadius: BorderRadius.circular(20),
        border: Border.all(color: Colors.white12),
      ),
      child: Column(
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 6, 6, 0),
            child: Row(
              children: [
                const Icon(Icons.public, size: 18, color: Colors.white70),
                const SizedBox(width: 8),
                Text('Open games', style: theme.textTheme.titleMedium),
                const Spacer(),
                IconButton(
                  onPressed: onRefresh,
                  icon: const Icon(Icons.refresh),
                  tooltip: 'Refresh',
                ),
              ],
            ),
          ),
          const Divider(height: 1, color: Colors.white12),
          Expanded(
            child: ListView(
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
              children: [
                for (final game in yourGames) ...[
                  _buildYourGameTile(game),
                  const Divider(height: 1, color: Colors.white12),
                ],
                for (final entry in publicGames) ...[
                  _buildGameTile(entry),
                  const Divider(height: 1, color: Colors.white12),
                ],
                if (publicGames.isEmpty && yourGames.isEmpty) ...[
                  Padding(
                    padding: const EdgeInsets.symmetric(vertical: 20),
                    child: Text(
                      'No open games right now.\nCreate one or play vs AI.',
                      textAlign: TextAlign.center,
                      style: theme.textTheme.bodyMedium?.copyWith(
                        color: Colors.white54,
                      ),
                    ),
                  ),
                  const Divider(height: 1, color: Colors.white12),
                ],
                _buildPrivateTile(),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildYourGameTile(YourGame game) {
    final lobby = game.lobby;
    final seated = lobby.seats
        .where((seat) => seat.state == GameLobbySeatState.occupied)
        .length;
    final code = lobby.joinCode;
    return ListTile(
      contentPadding: const EdgeInsets.symmetric(horizontal: 4, vertical: 4),
      leading: const CircleAvatar(child: Icon(Icons.event_seat)),
      title: Text(lobby.gameName.isNotEmpty ? lobby.gameName : 'Your game'),
      subtitle: Text(
        [
          'Your seat is kept',
          '$seated/${lobby.seats.length} seated',
          if (code != null) 'Code $code',
        ].join(' • '),
      ),
      trailing: FilledButton.tonal(
        onPressed: onRejoin == null ? null : () => onRejoin!(game),
        child: const Text('Rejoin'),
      ),
    );
  }

  Widget _buildGameTile(GameLobbyListEntry entry) {
    final title = entry.gameName.isNotEmpty
        ? entry.gameName
        : "${entry.hostDisplayName}'s Game";
    return ListTile(
      contentPadding: const EdgeInsets.symmetric(horizontal: 4, vertical: 4),
      leading: CircleAvatar(
        child: Text('${entry.occupiedSeats}/${entry.totalSeats}'),
      ),
      title: Text(title),
      subtitle: Text(
        'Host: ${entry.hostDisplayName} • First to ${entry.targetScore}',
      ),
      trailing: FilledButton(
        onPressed: canJoin ? () => onJoin(entry) : null,
        child: const Text('Join'),
      ),
    );
  }

  Widget _buildPrivateTile() => ListTile(
    contentPadding: const EdgeInsets.symmetric(horizontal: 4, vertical: 4),
    leading: const CircleAvatar(child: Icon(Icons.lock_outline)),
    title: const Text('Private game'),
    subtitle: const Text('Join with the code from the host'),
    trailing: FilledButton.tonal(
      onPressed: canJoin ? onJoinPrivate : null,
      child: const Text('Enter code'),
    ),
  );
}
