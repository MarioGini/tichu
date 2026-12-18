import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:tichu/app_version.dart';
import 'package:tichu/profile/game_history.dart';
import 'package:tichu/profile/game_history_store.dart';
import 'package:tichu/screens/profile/rename_dialog.dart';
import 'package:tichu/services/account/player_account.dart';
import 'package:tichu/widgets/game_gradient_background.dart';
import 'package:tichu/widgets/player_initial.dart';

/// The player's profile: name, guest account and stats of the games played
/// on this device.
class ProfileScreen extends StatefulWidget {
  const ProfileScreen({
    super.key,
    this.account,
    this.onRename,
    this.historyStore,
  });

  /// This device's player, when loaded.
  final PlayerAccount? account;

  /// Saves a new name and gives the account with it; without it the name
  /// cannot be changed here.
  final Future<PlayerAccount?> Function(String name)? onRename;

  /// Defaults to [SharedPreferencesGameHistoryStore].
  final GameHistoryStore? historyStore;

  @override
  State<ProfileScreen> createState() => _ProfileScreenState();
}

class _ProfileScreenState extends State<ProfileScreen> {
  late final GameHistoryStore _store =
      widget.historyStore ?? SharedPreferencesGameHistoryStore();
  late PlayerAccount? _account = widget.account;
  List<GameHistoryEntry>? _games;
  String? _loadError;

  @override
  void initState() {
    super.initState();
    unawaited(_load());
  }

  Future<void> _load() async {
    try {
      final games = await _store.load();
      if (mounted) setState(() => _games = games);
    } on Exception catch (error) {
      if (mounted) setState(() => _loadError = '$error');
    }
  }

  Future<void> _rename(
    Future<PlayerAccount?> Function(String name) onRename,
  ) async {
    final name = await showDialog<String>(
      context: context,
      builder: (_) => RenameDialog(
        name: _account?.displayName ?? PlayerAccount.defaultDisplayName,
      ),
    );
    if (name == null) return;
    final account = await onRename(name);
    if (mounted && account != null) setState(() => _account = account);
  }

  Future<void> _confirmClear() async {
    final clear = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Reset stats?'),
        content: const Text('This forgets every game played on this device.'),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(context).pop(true),
            child: const Text('Reset'),
          ),
        ],
      ),
    );
    if (clear != true) return;
    try {
      await _store.clear();
    } on Exception catch (error) {
      if (mounted) setState(() => _loadError = '$error');
      return;
    }
    await _load();
  }

  @override
  Widget build(BuildContext context) {
    final games = _games;
    return Scaffold(
      appBar: AppBar(
        title: const Text('Profile'),
        backgroundColor: Colors.transparent,
        actions: [
          const _BuildInfo(),
          if (games != null && games.isNotEmpty)
            IconButton(
              tooltip: 'Reset stats',
              onPressed: () => unawaited(_confirmClear()),
              icon: const Icon(Icons.delete_outline),
            ),
        ],
      ),
      extendBodyBehindAppBar: true,
      body: GameGradientBackground(
        child: SafeArea(
          child: Center(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 640),
              child: switch ((games, _loadError)) {
                (_, final String error) => Center(
                  child: Text('Could not load your games: $error'),
                ),
                (null, _) => const Center(child: CircularProgressIndicator()),
                (final List<GameHistoryEntry> games, _) => _ProfileBody(
                  account: _account,
                  onRename: switch (widget.onRename) {
                    final onRename? => () => unawaited(_rename(onRename)),
                    null => null,
                  },
                  games: games,
                ),
              },
            ),
          ),
        ),
      ),
    );
  }
}

/// Header and stats above the past games. The games scroll in their own
/// list so the page keeps its size however many games there are; on short
/// screens the whole page scrolls and the games list keeps a fixed height.
class _ProfileBody extends StatelessWidget {
  const _ProfileBody({
    required this.account,
    required this.onRename,
    required this.games,
  });

  final PlayerAccount? account;
  final VoidCallback? onRename;
  final List<GameHistoryEntry> games;

  /// Below this height the header and stats leave too little room for the
  /// games, so the page scrolls as a whole.
  static const _minSplitHeight = 560.0;

  /// The games list's height when the whole page scrolls.
  static const _compactGamesHeight = 320.0;

  @override
  Widget build(BuildContext context) {
    final top = [
      _ProfileHeader(account: account, onRename: onRename),
      const SizedBox(height: 16),
      if (games.isEmpty)
        const _EmptyHistory()
      else ...[
        _StatsGrid(stats: ProfileStats.of(games)),
        const SizedBox(height: 20),
        Text('Recent games', style: Theme.of(context).textTheme.titleMedium),
        const SizedBox(height: 8),
      ],
    ];
    if (games.isEmpty) {
      return ListView(padding: const EdgeInsets.all(16), children: top);
    }
    final list = _GameList(games: games);
    return LayoutBuilder(
      builder: (context, constraints) =>
          constraints.maxHeight >= _minSplitHeight
          ? Padding(
              padding: const EdgeInsets.fromLTRB(16, 16, 16, 0),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  ...top,
                  Expanded(child: list),
                ],
              ),
            )
          : ListView(
              padding: const EdgeInsets.all(16),
              children: [
                ...top,
                SizedBox(height: _compactGamesHeight, child: list),
              ],
            ),
    );
  }
}

/// The past games, newest first, in a list of their own.
class _GameList extends StatelessWidget {
  const _GameList({required this.games});

  final List<GameHistoryEntry> games;

  @override
  Widget build(BuildContext context) => ClipRRect(
    borderRadius: BorderRadius.circular(12),
    child: Scrollbar(
      child: ListView.builder(
        padding: const EdgeInsets.only(bottom: 8),
        itemCount: games.length,
        itemBuilder: (context, index) => _GameTile(game: games[index]),
      ),
    ),
  );
}

class _ProfileHeader extends StatelessWidget {
  const _ProfileHeader({required this.account, required this.onRename});

  final PlayerAccount? account;

  /// Changes the name; null when it cannot be changed here.
  final VoidCallback? onRename;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final account = this.account;
    final name = account?.displayName ?? PlayerAccount.defaultDisplayName;
    return Row(
      children: [
        CircleAvatar(
          radius: 28,
          backgroundColor: theme.colorScheme.secondary,
          foregroundColor: Colors.black87,
          child: Text(
            playerInitial(name),
            style: const TextStyle(fontSize: 24, fontWeight: FontWeight.w800),
          ),
        ),
        const SizedBox(width: 14),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(name, style: theme.textTheme.titleLarge),
              if (account != null)
                Text(
                  account.isAnonymous
                      ? 'Guest account ${account.shortId} · stats kept on '
                            'this device'
                      : 'Account ${account.shortId}',
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: Colors.white60,
                  ),
                ),
            ],
          ),
        ),
        if (onRename case final onRename?)
          IconButton(
            tooltip: 'Change name',
            onPressed: onRename,
            icon: const Icon(Icons.edit_outlined),
          ),
      ],
    );
  }
}

/// Which build of the app this is ([appBuildLabel]), e.g. to see that a
/// device runs the latest deploy.
class _BuildInfo extends StatelessWidget {
  const _BuildInfo();

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.symmetric(horizontal: 8),
    child: Center(
      child: Text(
        'App build $appBuildLabel',
        style: Theme.of(context).textTheme.bodySmall
            ?.copyWith(color: Colors.white38),
      ),
    ),
  );
}

class _EmptyHistory extends StatelessWidget {
  const _EmptyHistory();

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.symmetric(vertical: 48),
    child: Column(
      children: [
        const Icon(Icons.history, size: 48, color: Colors.white38),
        const SizedBox(height: 12),
        Text(
          'No games yet. Finish a round and your stats show up here.',
          textAlign: TextAlign.center,
          style: Theme.of(context).textTheme.bodyMedium
              ?.copyWith(color: Colors.white70),
        ),
      ],
    ),
  );
}

String _percent(int part, int whole) =>
    whole == 0 ? '–' : '${(100 * part / whole).round()} %';

class _StatsGrid extends StatelessWidget {
  const _StatsGrid({required this.stats});

  final ProfileStats stats;

  @override
  Widget build(BuildContext context) {
    final diff = stats.pointDiffPerRound;
    final tiles = <(String, String, String?)>[
      (
        'Games won',
        '${stats.gamesWon} / ${stats.gamesFinished}',
        stats.gamesUnfinished == 0
            ? null
            : '${stats.gamesUnfinished} not finished',
      ),
      ('Win rate', _percent(stats.gamesWon, stats.gamesFinished), null),
      ('Rounds played', '${stats.roundsPlayed}', null),
      (
        'Points / round',
        diff == null ? '–' : '${diff >= 0 ? '+' : ''}${diff.round()}',
        'your team minus theirs',
      ),
      (
        'Tichu made',
        '${stats.tichuMade} / ${stats.tichuCalled}',
        _percent(stats.tichuMade, stats.tichuCalled),
      ),
      (
        'Grand Tichu made',
        '${stats.grandTichuMade} / ${stats.grandTichuCalled}',
        _percent(stats.grandTichuMade, stats.grandTichuCalled),
      ),
      (
        'Out first',
        '${stats.wentOutFirst}',
        _percent(stats.wentOutFirst, stats.roundsPlayed),
      ),
      (
        'Double wins',
        '${stats.doubleWins}',
        '${stats.doubleLosses} against you',
      ),
    ];
    return LayoutBuilder(
      builder: (context, constraints) {
        final columns = constraints.maxWidth >= 520 ? 4 : 2;
        const gap = 8.0;
        final width = (constraints.maxWidth - gap * (columns - 1)) / columns;
        return Wrap(
          spacing: gap,
          runSpacing: gap,
          children: [
            for (final (label, value, detail) in tiles)
              SizedBox(
                width: width,
                child: _StatTile(label: label, value: value, detail: detail),
              ),
          ],
        );
      },
    );
  }
}

class _StatTile extends StatelessWidget {
  const _StatTile({required this.label, required this.value, this.detail});

  final String label;
  final String value;
  final String? detail;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return DecoratedBox(
      decoration: BoxDecoration(
        color: Colors.black.withValues(alpha: 0.22),
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: Colors.white12),
      ),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(12, 10, 12, 10),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              label,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: theme.textTheme.bodySmall?.copyWith(color: Colors.white60),
            ),
            const SizedBox(height: 2),
            Text(
              value,
              style: theme.textTheme.titleLarge?.copyWith(
                fontWeight: FontWeight.w800,
              ),
            ),
            Text(
              detail ?? '',
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: theme.textTheme.bodySmall?.copyWith(color: Colors.white54),
            ),
          ],
        ),
      ),
    );
  }
}

class _GameTile extends StatelessWidget {
  const _GameTile({required this.game});

  final GameHistoryEntry game;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final (label, color) = switch ((game.complete, game.won)) {
      (false, _) => ('Left', Colors.white38),
      (true, true) => ('Won', const Color(0xFF6FD08C)),
      (true, false) => ('Lost', const Color(0xFFE57373)),
      (true, null) => ('Tie', Colors.amber),
    };
    final local = game.startedAt.toLocal();
    final date =
        '${local.day}.${local.month}.${local.year} '
        '${local.hour.toString().padLeft(2, '0')}:'
        '${local.minute.toString().padLeft(2, '0')}';
    final partner = game.partnerName.isEmpty ? '' : 'with ${game.partnerName}';
    final against = game.opponentNames.isEmpty
        ? ''
        : ' vs ${game.opponentNames.join(' & ')}';
    return Card(
      color: Colors.black.withValues(alpha: 0.2),
      margin: const EdgeInsets.only(bottom: 8),
      child: ListTile(
        leading: Container(
          width: 48,
          padding: const EdgeInsets.symmetric(vertical: 4),
          decoration: BoxDecoration(
            color: color.withValues(alpha: 0.2),
            borderRadius: BorderRadius.circular(8),
          ),
          child: Text(
            label,
            textAlign: TextAlign.center,
            style: TextStyle(color: color, fontWeight: FontWeight.w800),
          ),
        ),
        title: Text(
          '${game.ourScore} : ${game.theirScore}',
          style: theme.textTheme.titleMedium?.copyWith(
            fontWeight: FontWeight.w700,
          ),
        ),
        subtitle: Text(
          '${game.vsAi ? 'vs AI' : 'Online'} · $date · '
          '${game.rounds.length} '
          '${game.rounds.length == 1 ? 'round' : 'rounds'}\n'
          '$partner$against',
          maxLines: 2,
          overflow: TextOverflow.ellipsis,
        ),
        isThreeLine: true,
      ),
    );
  }
}
