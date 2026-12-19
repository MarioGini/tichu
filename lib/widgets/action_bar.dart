import 'package:material_ui/material_ui.dart';

class ActionBar extends StatelessWidget {
  const ActionBar({
    super.key,
    required this.showTurnActions,
    required this.showBomb,
    required this.isPlayEnabled,
    required this.isBombEnabled,
    required this.isPassEnabled,
    required this.isPassPreferred,
    required this.showDeclareTichu,
    required this.onPlay,
    required this.onBomb,
    required this.onPass,
    required this.onDeclareTichu,
  });

  final bool showTurnActions;
  final bool showBomb;
  final bool isPlayEnabled;
  final bool isBombEnabled;
  final bool isPassEnabled;
  final bool isPassPreferred;
  final bool showDeclareTichu;
  final VoidCallback onPlay;
  final VoidCallback onBomb;
  final VoidCallback onPass;
  final VoidCallback onDeclareTichu;

  @override
  Widget build(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;
    const shape = StadiumBorder();
    const padding = EdgeInsets.symmetric(horizontal: 16);
    const minSize = Size(0, 42);
    final neutralButtonStyle = OutlinedButton.styleFrom(
      foregroundColor: colorScheme.onSurface,
      side: const BorderSide(color: Colors.white24),
      backgroundColor: Colors.black.withValues(alpha: 0.28),
      shape: shape,
      padding: padding,
      minimumSize: minSize,
    );

    final bomb = showTurnActions && showBomb
        ? _withShortcut(
            'Bomb (B)',
            OutlinedButton.icon(
              onPressed: isBombEnabled ? onBomb : null,
              icon: const Icon(Icons.bolt, size: 18),
              style: neutralButtonStyle.copyWith(
                foregroundColor: WidgetStateProperty.resolveWith(
                  (states) => states.contains(WidgetState.disabled)
                      ? Colors.white38
                      : Colors.deepOrangeAccent.shade100,
                ),
              ),
              label: const Text('Bomb'),
            ),
          )
        : null;

    final tichu = showDeclareTichu
        ? OutlinedButton.icon(
            onPressed: onDeclareTichu,
            icon: const Icon(Icons.local_fire_department, size: 18),
            style: OutlinedButton.styleFrom(
              foregroundColor: colorScheme.secondary,
              side: BorderSide(
                color: colorScheme.secondary.withValues(alpha: 0.6),
              ),
              backgroundColor: colorScheme.secondary.withValues(alpha: 0.14),
              shape: shape,
              padding: padding,
              minimumSize: minSize,
            ),
            label: const Text('Tichu'),
          )
        : null;

    final turnButtons = <Widget>[
      if (showTurnActions) ...[
        _withShortcut(
          'Pass (P)',
          isPassPreferred
              ? ElevatedButton.icon(
                  onPressed: isPassEnabled ? onPass : null,
                  icon: const Icon(Icons.not_interested, size: 18),
                  style: ElevatedButton.styleFrom(
                    shape: shape,
                    padding: padding,
                    minimumSize: minSize,
                  ),
                  label: const Text('Pass'),
                )
              : OutlinedButton.icon(
                  onPressed: isPassEnabled ? onPass : null,
                  icon: const Icon(Icons.not_interested, size: 18),
                  style: neutralButtonStyle,
                  label: const Text('Pass'),
                ),
        ),
        _withShortcut(
          'Play (Enter)',
          FilledButton.icon(
            onPressed: isPlayEnabled ? onPlay : null,
            icon: const Icon(Icons.check_circle, size: 18),
            style: FilledButton.styleFrom(
              backgroundColor: colorScheme.secondary,
              foregroundColor: Colors.black87,
              disabledBackgroundColor: Colors.black.withValues(alpha: 0.28),
              disabledForegroundColor: Colors.white38,
              shape: shape,
              padding: const EdgeInsets.symmetric(horizontal: 22),
              minimumSize: minSize,
              textStyle: Theme.of(context).textTheme.labelLarge
                  ?.copyWith(fontWeight: FontWeight.w800, letterSpacing: 0.8),
            ),
            label: const Text('PLAY'),
          ),
        ),
      ],
    ];

    if (bomb == null && tichu == null && turnButtons.isEmpty) {
      return const SizedBox.shrink();
    }

    return SafeArea(
      top: false,
      bottom: false,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(8, 4, 8, 4),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            // Bomb and Tichu sit in their own row, in the corners above
            // Pass and Play, so a tap meant for those cannot hit them.
            if (bomb != null || tichu != null)
              Row(children: [?bomb, const Spacer(), ?tichu]),
            if (turnButtons.isNotEmpty) ...[
              if (bomb != null || tichu != null) const SizedBox(height: 10),
              FittedBox(
                fit: BoxFit.scaleDown,
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    for (var i = 0; i < turnButtons.length; i++) ...[
                      if (i > 0) const SizedBox(width: 8),
                      turnButtons[i],
                    ],
                  ],
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }

  /// Names the keyboard shortcut of a button when the pointer rests on it.
  Widget _withShortcut(String message, Widget button) => Tooltip(
    message: message,
    waitDuration: const Duration(milliseconds: 600),
    child: button,
  );
}
