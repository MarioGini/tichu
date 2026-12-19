import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:tichu/agents/bot_schupf.dart';
import 'package:tichu/game/auto_pass.dart';
import 'package:tichu/screens/game/widgets/keyboard_help_overlay.dart';

/// In-game options dialog for adjusting opponent delay, auto-pass, sound and
/// how the bots pass at the schupf.
class OptionsDialog extends StatefulWidget {
  const OptionsDialog({
    super.key,
    required this.aiSuggestionEnabled,
    required this.opponentDelay,
    required this.autoPassMode,
    required this.soundEnabled,
    required this.botSchupf,
    required this.onAiSuggestionChanged,
    required this.onOpponentDelayChanged,
    required this.onAutoPassChanged,
    required this.onSoundChanged,
    required this.onBotSchupfChanged,
    this.gameId,
    this.showKeyboardShortcuts = false,
  });

  /// Lists the keyboard shortcuts (on computers with a keyboard).
  final bool showKeyboardShortcuts;

  /// Id of the running game; its record is stored under this id.
  final String? gameId;

  final bool aiSuggestionEnabled;
  final double opponentDelay;
  final AutoPassMode autoPassMode;
  final bool soundEnabled;

  /// How the bots pass at the schupf; a change applies from the next game.
  final BotSchupf botSchupf;
  final ValueChanged<bool> onAiSuggestionChanged;
  final ValueChanged<double> onOpponentDelayChanged;
  final ValueChanged<AutoPassMode> onAutoPassChanged;
  final ValueChanged<bool> onSoundChanged;
  final ValueChanged<BotSchupf> onBotSchupfChanged;

  @override
  State<OptionsDialog> createState() => _OptionsDialogState();
}

class _OptionsDialogState extends State<OptionsDialog> {
  late bool _aiSuggestionEnabled;
  late double _opponentDelay;
  late AutoPassMode _autoPassMode;
  late bool _soundEnabled;
  late BotSchupf _botSchupf;

  @override
  void initState() {
    super.initState();
    _aiSuggestionEnabled = widget.aiSuggestionEnabled;
    _opponentDelay = widget.opponentDelay;
    _autoPassMode = widget.autoPassMode;
    _soundEnabled = widget.soundEnabled;
    _botSchupf = widget.botSchupf;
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
        Align(
          alignment: Alignment.centerLeft,
          child: Text(
            'Bot schupf (from the next game)',
            style: Theme.of(context).textTheme.labelMedium,
          ),
        ),
        RadioGroup<BotSchupf>(
          groupValue: _botSchupf,
          onChanged: (value) {
            if (value == null) return;
            setState(() {
              _botSchupf = value;
            });
            widget.onBotSchupfChanged(value);
          },
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              for (final schupf in BotSchupf.values)
                RadioListTile<BotSchupf>(
                  value: schupf,
                  dense: true,
                  contentPadding: EdgeInsets.zero,
                  title: Text(schupf.label),
                  subtitle: Text(schupf.description),
                ),
            ],
          ),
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
              for (final (keys, action) in keyboardShortcuts)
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
