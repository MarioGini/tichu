import 'package:material_ui/material_ui.dart';
import 'package:tichu/profile/game_history.dart';

/// The welcome card (until the player chose a name), the play / create /
/// join buttons, the Watch AI link and a short stats strip.
class HomeStartPanel extends StatelessWidget {
  const HomeStartPanel({
    super.key,
    required this.showWelcome,
    required this.nameController,
    required this.onNameChanged,
    required this.onNameSubmitted,
    required this.showSolo,
    required this.canAct,
    required this.isBusy,
    required this.onPlaySolo,
    required this.onObserve,
    required this.onCreate,
    required this.onJoinWithCode,
    this.stats,
    required this.onStats,
  });

  /// Whether to ask for the player's name (first launch).
  final bool showWelcome;
  final TextEditingController nameController;
  final ValueChanged<String> onNameChanged;

  /// The player confirmed the name in the welcome card (ignored while it
  /// is empty).
  final VoidCallback onNameSubmitted;
  final bool showSolo;
  final bool canAct;
  final bool isBusy;
  final VoidCallback onPlaySolo;
  final VoidCallback onObserve;
  final VoidCallback onCreate;
  final VoidCallback onJoinWithCode;

  /// The player's totals; null hides the strip (no games played yet).
  final ProfileStats? stats;

  /// Opens the profile with all stats.
  final VoidCallback onStats;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (showWelcome) ...[
          _WelcomeCard(
            controller: nameController,
            onChanged: onNameChanged,
            onSubmitted: onNameSubmitted,
          ),
          const SizedBox(height: 16),
        ],
        if (showSolo) ...[
          FilledButton.icon(
            onPressed: canAct ? onPlaySolo : null,
            style: FilledButton.styleFrom(
              backgroundColor: colorScheme.secondary,
              foregroundColor: Colors.black87,
              minimumSize: const Size.fromHeight(56),
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(16),
              ),
              textStyle: theme.textTheme.labelLarge?.copyWith(
                fontSize: 17,
                fontWeight: FontWeight.w800,
              ),
            ),
            icon: isBusy
                ? const SizedBox.square(
                    dimension: 20,
                    child: CircularProgressIndicator(strokeWidth: 2.5),
                  )
                : const Icon(Icons.smart_toy_outlined),
            label: const Text('Play vs AI'),
          ),
          const SizedBox(height: 10),
        ],
        Row(
          children: [
            Expanded(
              child: OutlinedButton.icon(
                onPressed: canAct ? onCreate : null,
                style: _secondaryButtonStyle,
                icon: const Icon(Icons.add_circle_outline),
                label: const Text('Create game'),
              ),
            ),
            const SizedBox(width: 10),
            Expanded(
              child: OutlinedButton.icon(
                onPressed: canAct ? onJoinWithCode : null,
                style: _secondaryButtonStyle,
                icon: const Icon(Icons.pin_outlined),
                label: const Text('Join with code'),
              ),
            ),
          ],
        ),
        if (showSolo)
          Padding(
            padding: const EdgeInsets.only(top: 4),
            child: Center(
              child: TextButton.icon(
                onPressed: isBusy ? null : onObserve,
                style: TextButton.styleFrom(foregroundColor: Colors.white70),
                icon: const Icon(Icons.visibility_outlined, size: 18),
                label: const Text('Watch AI play'),
              ),
            ),
          ),
        if (stats case final stats?) ...[
          const SizedBox(height: 8),
          _StatsStrip(stats: stats, onTap: onStats),
        ],
      ],
    );
  }

  ButtonStyle get _secondaryButtonStyle => OutlinedButton.styleFrom(
    foregroundColor: Colors.white,
    backgroundColor: Colors.black.withValues(alpha: 0.18),
    side: const BorderSide(color: Colors.white24),
    minimumSize: const Size.fromHeight(48),
    padding: const EdgeInsets.symmetric(horizontal: 10),
    shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
  );
}

/// Asks a new player for the name the other players see.
class _WelcomeCard extends StatelessWidget {
  const _WelcomeCard({
    required this.controller,
    required this.onChanged,
    required this.onSubmitted,
  });

  final TextEditingController controller;
  final ValueChanged<String> onChanged;
  final VoidCallback onSubmitted;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final empty = controller.text.trim().isEmpty;
    return DecoratedBox(
      decoration: BoxDecoration(
        color: Colors.black.withValues(alpha: 0.22),
        borderRadius: BorderRadius.circular(20),
        border: Border.all(color: Colors.white12),
      ),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 14, 16, 16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(
              'Welcome!',
              style: theme.textTheme.titleMedium?.copyWith(
                color: Colors.white,
                fontWeight: FontWeight.w700,
              ),
            ),
            const SizedBox(height: 2),
            Text(
              'Choose the name other players will see.',
              style: theme.textTheme.bodyMedium?.copyWith(
                color: Colors.white70,
              ),
            ),
            const SizedBox(height: 12),
            TextField(
              controller: controller,
              onChanged: onChanged,
              // The parent ignores an empty name.
              onSubmitted: (_) => onSubmitted(),
              textInputAction: TextInputAction.done,
              maxLength: 24,
              decoration: InputDecoration(
                labelText: 'Your name',
                counterText: '',
                errorText: empty ? 'Enter a name to play' : null,
                prefixIcon: const Icon(Icons.person_outline),
                suffixIcon: IconButton(
                  tooltip: 'Done',
                  onPressed: empty ? null : onSubmitted,
                  icon: const Icon(Icons.check),
                ),
                isDense: true,
                filled: true,
                fillColor: Colors.black.withValues(alpha: 0.2),
                border: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(14),
                  borderSide: BorderSide.none,
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

String _percent(int part, int whole) =>
    whole == 0 ? '–' : '${(100 * part / whole).round()} %';

/// Three headline numbers of the player's stats; tapping opens the profile.
class _StatsStrip extends StatelessWidget {
  const _StatsStrip({required this.stats, required this.onTap});

  final ProfileStats stats;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final items = [
      ('Games won', '${stats.gamesWon} / ${stats.gamesFinished}'),
      ('Win rate', _percent(stats.gamesWon, stats.gamesFinished)),
      ('Tichu made', '${stats.tichuMade} / ${stats.tichuCalled}'),
    ];
    return Material(
      color: Colors.black.withValues(alpha: 0.22),
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(16),
        side: const BorderSide(color: Colors.white12),
      ),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(12, 10, 4, 10),
          child: Row(
            children: [
              for (final (label, value) in items)
                Expanded(
                  child: Column(
                    children: [
                      Text(
                        value,
                        maxLines: 1,
                        style: theme.textTheme.titleMedium?.copyWith(
                          color: Colors.white,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                      Text(
                        label,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: Colors.white60,
                        ),
                      ),
                    ],
                  ),
                ),
              const Icon(Icons.chevron_right, color: Colors.white54),
            ],
          ),
        ),
      ),
    );
  }
}
