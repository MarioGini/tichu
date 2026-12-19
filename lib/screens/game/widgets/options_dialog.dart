import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:tichu/agents/bot_schupf.dart';
import 'package:tichu/game/auto_pass.dart';
import 'package:tichu/screens/game/widgets/keyboard_help_overlay.dart';
import 'package:tichu/widgets/choice_tiles.dart';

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
  bool _gameIdCopied = false;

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
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Dialog(
      insetPadding: const EdgeInsets.symmetric(horizontal: 24, vertical: 12),
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: _width),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            // The header stays put while the settings scroll on short
            // (landscape phone) screens.
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 8, 8, 0),
              child: Row(
                children: [
                  Expanded(
                    child: Text('Options', style: theme.textTheme.titleLarge),
                  ),
                  IconButton(
                    tooltip: 'Close',
                    icon: const Icon(Icons.close),
                    onPressed: () => Navigator.of(context).pop(),
                  ),
                ],
              ),
            ),
            Flexible(
              child: SingleChildScrollView(
                padding: const EdgeInsets.fromLTRB(20, 0, 20, 16),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    _switch(
                      label: 'AI move suggestion',
                      icon: Icons.lightbulb_outline,
                      value: _aiSuggestionEnabled,
                      onChanged: (value) {
                        setState(() => _aiSuggestionEnabled = value);
                        widget.onAiSuggestionChanged(value);
                      },
                    ),
                    _switch(
                      label: 'Sound effects',
                      icon: Icons.volume_up_outlined,
                      value: _soundEnabled,
                      onChanged: (value) {
                        setState(() => _soundEnabled = value);
                        widget.onSoundChanged(value);
                      },
                    ),
                    const SizedBox(height: _sectionGap),
                    _header(
                      'Opponent delay',
                      trailing: '${_opponentDelay.toStringAsFixed(0)} s',
                    ),
                    Slider(
                      value: _opponentDelay,
                      min: 1,
                      max: 5,
                      divisions: 4,
                      padding: const EdgeInsets.symmetric(vertical: 12),
                      label: '${_opponentDelay.toStringAsFixed(0)} s',
                      onChanged: (value) {
                        setState(() => _opponentDelay = value);
                        widget.onOpponentDelayChanged(value);
                      },
                    ),
                    const SizedBox(height: _sectionGap - 12),
                    _header('Auto-pass'),
                    const SizedBox(height: 8),
                    ChoiceTiles<AutoPassMode>(
                      height: _tileHeight,
                      options: [
                        for (final mode in AutoPassMode.values)
                          Choice(value: mode, label: mode.label),
                      ],
                      selected: _autoPassMode,
                      onSelected: (value) {
                        setState(() => _autoPassMode = value);
                        widget.onAutoPassChanged(value);
                      },
                    ),
                    _description(_autoPassMode.description),
                    const SizedBox(height: _sectionGap),
                    _header('Bot schupf', trailing: 'from the next game'),
                    const SizedBox(height: 8),
                    ChoiceTiles<BotSchupf>(
                      height: _tileHeight,
                      options: [
                        for (final schupf in BotSchupf.values)
                          Choice(value: schupf, label: schupf.label),
                      ],
                      selected: _botSchupf,
                      onSelected: (value) {
                        setState(() => _botSchupf = value);
                        widget.onBotSchupfChanged(value);
                      },
                    ),
                    _description(_botSchupf.description),
                    if (widget.gameId != null ||
                        widget.showKeyboardShortcuts) ...[
                      const SizedBox(height: 12),
                      const Divider(height: 1),
                    ],
                    if (widget.gameId case final gameId?) _gameIdRow(gameId),
                    if (widget.showKeyboardShortcuts) _keyboardShortcuts(),
                  ],
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  static const double _width = 360;
  static const double _sectionGap = 16;
  static const double _tileHeight = 40;

  Widget _switch({
    required String label,
    required IconData icon,
    required bool value,
    required ValueChanged<bool> onChanged,
  }) => SwitchListTile(
    value: value,
    onChanged: onChanged,
    dense: true,
    visualDensity: VisualDensity.compact,
    contentPadding: EdgeInsets.zero,
    secondary: Icon(icon, size: 20),
    title: Text(label, style: Theme.of(context).textTheme.bodyMedium),
  );

  /// A section title, with an optional note or value at the right.
  Widget _header(String title, {String? trailing}) {
    final textTheme = Theme.of(context).textTheme;
    return Row(
      crossAxisAlignment: CrossAxisAlignment.baseline,
      textBaseline: TextBaseline.alphabetic,
      children: [
        Expanded(child: Text(title, style: textTheme.titleSmall)),
        if (trailing != null)
          Text(
            trailing,
            style: textTheme.bodySmall?.copyWith(
              color: Theme.of(context).colorScheme.onSurfaceVariant,
            ),
          ),
      ],
    );
  }

  /// What the selected choice above does.
  Widget _description(String text) {
    final theme = Theme.of(context);
    return Padding(
      padding: const EdgeInsets.only(top: 6, left: 2, right: 2),
      child: Text(
        text,
        style: theme.textTheme.bodySmall?.copyWith(
          color: theme.colorScheme.onSurfaceVariant,
        ),
      ),
    );
  }

  Widget _gameIdRow(String gameId) {
    final theme = Theme.of(context);
    return Row(
      children: [
        Text('Game ID', style: theme.textTheme.titleSmall),
        const SizedBox(width: 12),
        Expanded(
          child: SelectableText(
            gameId,
            maxLines: 1,
            style: theme.textTheme.bodySmall?.copyWith(
              color: theme.colorScheme.onSurfaceVariant,
              fontFeatures: const [FontFeature.tabularFigures()],
            ),
          ),
        ),
        IconButton(
          tooltip: _gameIdCopied ? 'Copied' : 'Copy game ID',
          visualDensity: VisualDensity.compact,
          iconSize: 18,
          icon: Icon(_gameIdCopied ? Icons.check : Icons.copy),
          onPressed: () async {
            await Clipboard.setData(ClipboardData(text: gameId));
            if (!mounted) return;
            setState(() => _gameIdCopied = true);
          },
        ),
      ],
    );
  }

  Widget _keyboardShortcuts() {
    final theme = Theme.of(context);
    return Theme(
      // No divider lines above and below the expanded tile.
      data: theme.copyWith(dividerColor: Colors.transparent),
      child: ExpansionTile(
        dense: true,
        visualDensity: VisualDensity.compact,
        tilePadding: EdgeInsets.zero,
        childrenPadding: const EdgeInsets.only(bottom: 4),
        title: Text('Keyboard shortcuts', style: theme.textTheme.titleSmall),
        children: [
          for (final (keys, action) in keyboardShortcuts)
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 3),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  SizedBox(
                    width: 130,
                    child: Text(
                      keys,
                      style: theme.textTheme.bodySmall?.copyWith(
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                  ),
                  Expanded(
                    child: Text(action, style: theme.textTheme.bodySmall),
                  ),
                ],
              ),
            ),
        ],
      ),
    );
  }
}
