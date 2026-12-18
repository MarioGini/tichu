import 'package:material_ui/material_ui.dart';
import 'package:tichu/widgets/player_initial.dart';

/// The top bar of home: the title, the player's name (tap to change it),
/// the rules and the profile button.
class HomeHeader extends StatelessWidget {
  const HomeHeader({
    super.key,
    required this.name,
    required this.onRename,
    required this.onRules,
    required this.onProfile,
  });

  /// The player's name, or null while it is not chosen yet (the welcome
  /// card asks for it then).
  final String? name;
  final VoidCallback onRename;

  /// Opens how to play.
  final VoidCallback onRules;
  final VoidCallback onProfile;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Row(
      children: [
        Padding(
          padding: const EdgeInsets.only(left: 4),
          child: Text(
            'TICHU',
            style: theme.textTheme.headlineMedium?.copyWith(
              color: Colors.white,
              fontWeight: FontWeight.w900,
              letterSpacing: 6,
            ),
          ),
        ),
        const SizedBox(width: 12),
        Expanded(
          child: Align(
            alignment: Alignment.centerRight,
            child: switch (name) {
              final name? => _NameChip(name: name, onTap: onRename),
              null => const SizedBox.shrink(),
            },
          ),
        ),
        IconButton(
          tooltip: 'How to play',
          onPressed: onRules,
          icon: const Icon(Icons.help_outline, size: 28),
        ),
        IconButton(
          tooltip: 'Profile & stats',
          onPressed: onProfile,
          icon: const Icon(Icons.account_circle_outlined, size: 30),
        ),
      ],
    );
  }
}

/// The player's name with an edit hint; tapping it renames the player.
class _NameChip extends StatelessWidget {
  const _NameChip({required this.name, required this.onTap});

  final String name;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Tooltip(
      message: 'Change name',
      child: Material(
        color: Colors.black.withValues(alpha: 0.22),
        shape: const StadiumBorder(side: BorderSide(color: Colors.white12)),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: onTap,
          child: Padding(
            padding: const EdgeInsets.fromLTRB(4, 4, 12, 4),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                CircleAvatar(
                  radius: 14,
                  backgroundColor: theme.colorScheme.secondary,
                  foregroundColor: Colors.black87,
                  child: Text(
                    playerInitial(name),
                    style: const TextStyle(
                      fontSize: 13,
                      fontWeight: FontWeight.w800,
                    ),
                  ),
                ),
                const SizedBox(width: 8),
                Flexible(
                  child: Text(
                    name,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: theme.textTheme.titleSmall?.copyWith(
                      color: Colors.white,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
                const SizedBox(width: 6),
                const Icon(
                  Icons.edit_outlined,
                  size: 16,
                  color: Colors.white70,
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
