import 'package:material_ui/material_ui.dart';
import 'package:tichu/screens/home/widgets/special_cards_fan.dart';
import 'package:tichu/widgets/player_initial.dart';

/// The top bar of home: the title with the special cards, the player's
/// name (tap to change it), the rules and the profile button.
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

  /// Below this width (phones) the cards are drawn smaller and the name
  /// chip shows only the initial.
  static const _compactWidth = 420.0;

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, constraints) =>
        _build(context, compact: constraints.maxWidth < _compactWidth),
  );

  Widget _build(BuildContext context, {required bool compact}) {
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
        const SizedBox(width: 4),
        SpecialCardsFan(cardHeight: compact ? 30 : 40),
        Expanded(
          child: Align(
            alignment: Alignment.centerRight,
            child: switch (name) {
              final name? => _NameChip(
                name: name,
                showName: !compact,
                onTap: onRename,
              ),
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
  const _NameChip({
    required this.name,
    required this.showName,
    required this.onTap,
  });

  final String name;

  /// False on narrow screens: only the initial, with an edit badge.
  final bool showName;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final avatar = CircleAvatar(
      radius: 14,
      backgroundColor: theme.colorScheme.secondary,
      foregroundColor: Colors.black87,
      child: Text(
        playerInitial(name),
        style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w800),
      ),
    );
    if (!showName) {
      return Tooltip(
        message: 'Change name',
        child: Semantics(
          label: name,
          child: InkResponse(
            onTap: onTap,
            radius: 22,
            child: Padding(
              padding: const EdgeInsets.all(6),
              child: Badge(
                backgroundColor: Colors.black87,
                offset: const Offset(2, 18),
                label: const Icon(Icons.edit, size: 9, color: Colors.white),
                padding: const EdgeInsets.all(2),
                child: avatar,
              ),
            ),
          ),
        ),
      );
    }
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
                avatar,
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
