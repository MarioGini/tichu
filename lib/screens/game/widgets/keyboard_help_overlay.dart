import 'package:material_ui/material_ui.dart';

/// Keys at the table and what they do.
const keyboardShortcuts = <(String, String)>[
  ('` (key left of 1)', 'Show / hide this help'),
  ('Left / Right', 'Move over your cards'),
  ('Space', 'Select / deselect the card'),
  ('Up / Down', 'Select / deselect the card'),
  ('2–9, 0, J, Q, K, A', 'Select a card of that rank (0 = 10)'),
  ('1', 'Select the Mah Jong'),
  ('Enter', 'Play the selected cards'),
  ('P', 'Pass'),
  ('B', 'Bomb'),
  ('Esc', 'Clear the selection'),
  ('Y / N', 'Grand Tichu: yes / no'),
  ('Space / Enter', 'Schupf: put the card into the next slot'),
  ('Esc', 'Schupf: empty the slots'),
];

/// The [keyboardShortcuts], one per line.
class KeyboardShortcutList extends StatelessWidget {
  const KeyboardShortcutList({
    super.key,
    required this.keysWidth,
    required this.keysStyle,
    required this.actionStyle,
  });

  final double keysWidth;
  final TextStyle? keysStyle;
  final TextStyle? actionStyle;

  @override
  Widget build(BuildContext context) => Column(
    mainAxisSize: MainAxisSize.min,
    children: [
      for (final (keys, action) in keyboardShortcuts)
        Padding(
          padding: const EdgeInsets.symmetric(vertical: 3),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              SizedBox(
                width: keysWidth,
                child: Text(keys, style: keysStyle),
              ),
              Expanded(child: Text(action, style: actionStyle)),
            ],
          ),
        ),
    ],
  );
}

/// See-through list of the keyboard shortcuts over the table. The game
/// stays visible and playable underneath; a click or tap closes it.
class KeyboardHelpOverlay extends StatelessWidget {
  const KeyboardHelpOverlay({super.key, required this.onClose});

  final VoidCallback onClose;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: onClose,
      child: ColoredBox(
        color: Colors.black.withValues(alpha: 0.35),
        child: Center(
          child: SingleChildScrollView(
            padding: const EdgeInsets.all(16),
            child: Container(
              constraints: const BoxConstraints(maxWidth: 460),
              padding: const EdgeInsets.fromLTRB(20, 16, 20, 12),
              decoration: BoxDecoration(
                color: Colors.black.withValues(alpha: 0.6),
                borderRadius: BorderRadius.circular(16),
                border: Border.all(color: Colors.white24),
              ),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    'Keyboard shortcuts',
                    style: theme.textTheme.titleMedium?.copyWith(
                      color: Colors.white,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                  const SizedBox(height: 10),
                  KeyboardShortcutList(
                    keysWidth: 150,
                    keysStyle: theme.textTheme.bodyMedium?.copyWith(
                      color: Colors.amber,
                      fontWeight: FontWeight.w700,
                    ),
                    actionStyle: theme.textTheme.bodyMedium?.copyWith(
                      color: Colors.white,
                    ),
                  ),
                  const SizedBox(height: 8),
                  Text(
                    'Press ` again, Esc or click to close',
                    style: theme.textTheme.labelSmall?.copyWith(
                      color: Colors.white60,
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}
