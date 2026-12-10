import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:tichu/game/auto_pass.dart';

/// In-game options dialog for adjusting opponent delay, auto-pass, and sound.
class OptionsDialog extends StatefulWidget {
  const OptionsDialog({
    super.key,
    required this.aiSuggestionEnabled,
    required this.opponentDelay,
    required this.autoPassMode,
    required this.soundEnabled,
    required this.onAiSuggestionChanged,
    required this.onOpponentDelayChanged,
    required this.onAutoPassChanged,
    required this.onSoundChanged,
    this.gameId,
    this.showKeyboardShortcuts = false,
  });

  /// Lists the keyboard shortcuts (on computers with a keyboard).
  final bool showKeyboardShortcuts;

  /// Keys and what they do at the table.
  static const keyboardShortcuts = <(String, String)>[
    ('← →', 'Move over your cards'),
    ('Space', 'Select / deselect the card'),
    ('↑ ↓', 'Select / deselect the card'),
    ('2–9, 0, J, Q, K, A', 'Select a card of that rank (0 = 10)'),
    ('1', 'Select the Mah Jong'),
    ('Enter', 'Play the selected cards'),
    ('P', 'Pass'),
    ('B', 'Bomb'),
    ('Esc', 'Clear the selection'),
    ('Y / N', 'Grand Tichu: yes / no'),
  ];

  /// Id of the running game; its record is stored under this id.
  final String? gameId;

  final bool aiSuggestionEnabled;
  final double opponentDelay;
  final AutoPassMode autoPassMode;
  final bool soundEnabled;
  final ValueChanged<bool> onAiSuggestionChanged;
  final ValueChanged<double> onOpponentDelayChanged;
  final ValueChanged<AutoPassMode> onAutoPassChanged;
  final ValueChanged<bool> onSoundChanged;

  @override
  State<OptionsDialog> createState() => _OptionsDialogState();
}

class _OptionsDialogState extends State<OptionsDialog> {
  late bool _aiSuggestionEnabled;
  late double _opponentDelay;
  late AutoPassMode _autoPassMode;
  late bool _soundEnabled;

  @override
  void initState() {
    super.initState();
    _aiSuggestionEnabled = widget.aiSuggestionEnabled;
    _opponentDelay = widget.opponentDelay;
    _autoPassMode = widget.autoPassMode;
    _soundEnabled = widget.soundEnabled;
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    // Scrolls on short (landscape phone) screens instead of overflowing.
    scrollable: true,
    insetPadding: const EdgeInsets.symmetric(horizontal: 24, vertical: 12),
    title: const Text('Options'),
    content: Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        SwitchListTile(
          value: _aiSuggestionEnabled,
          onChanged: (value) {
            setState(() {
              _aiSuggestionEnabled = value;
            });
            widget.onAiSuggestionChanged(value);
          },
          dense: true,
          contentPadding: EdgeInsets.zero,
          title: const Text('AI move suggestion'),
        ),
        Align(
          alignment: Alignment.centerLeft,
          child: Text(
            'Opponent delay ${_opponentDelay.toStringAsFixed(0)}s',
            style: Theme.of(context).textTheme.labelMedium,
          ),
        ),
        Slider(
          value: _opponentDelay,
          min: 1,
          max: 5,
          divisions: 4,
          label: '${_opponentDelay.toStringAsFixed(0)}s',
          onChanged: (value) {
            setState(() {
              _opponentDelay = value;
            });
            widget.onOpponentDelayChanged(value);
          },
        ),
        Align(
          alignment: Alignment.centerLeft,
          child: Text(
            'Auto-pass',
            style: Theme.of(context).textTheme.labelMedium,
          ),
        ),
        RadioGroup<AutoPassMode>(
          groupValue: _autoPassMode,
          onChanged: (value) {
            if (value == null) return;
            setState(() {
              _autoPassMode = value;
            });
            widget.onAutoPassChanged(value);
          },
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              for (final mode in AutoPassMode.values)
                RadioListTile<AutoPassMode>(
                  value: mode,
                  dense: true,
                  contentPadding: EdgeInsets.zero,
                  title: Text(mode.label),
                  subtitle: Text(mode.description),
                ),
            ],
          ),
        ),
        SwitchListTile(
          value: _soundEnabled,
          onChanged: (value) {
            setState(() {
              _soundEnabled = value;
            });
            widget.onSoundChanged(value);
          },
          dense: true,
          contentPadding: EdgeInsets.zero,
          title: const Text('Sound effects'),
        ),
        if (widget.gameId != null)
          ListTile(
            dense: true,
            contentPadding: EdgeInsets.zero,
            title: const Text('Game ID'),
            subtitle: SelectableText(widget.gameId!),
            trailing: IconButton(
              tooltip: 'Copy game ID',
              icon: const Icon(Icons.copy),
              onPressed: () =>
                  Clipboard.setData(ClipboardData(text: widget.gameId!)),
            ),
          ),
        if (widget.showKeyboardShortcuts)
          ExpansionTile(
            dense: true,
            tilePadding: EdgeInsets.zero,
            title: const Text('Keyboard shortcuts'),
            children: [
              for (final (keys, action) in OptionsDialog.keyboardShortcuts)
                ListTile(
                  dense: true,
                  visualDensity: VisualDensity.compact,
                  contentPadding: EdgeInsets.zero,
                  leading: SizedBox(
                    width: 120,
                    child: Text(
                      keys,
                      style: const TextStyle(fontWeight: FontWeight.w700),
                    ),
                  ),
                  title: Text(action),
                ),
            ],
          ),
      ],
    ),
    actions: [
      TextButton(
        onPressed: () => Navigator.of(context).pop(),
        child: const Text('Close'),
      ),
    ],
  );
}
