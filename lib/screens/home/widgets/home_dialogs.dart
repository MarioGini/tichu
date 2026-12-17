import 'package:material_ui/material_ui.dart';
import 'package:tichu/game/game_session.dart';

/// What the create-game dialog returns.
class CreateGameResult {
  final String gameName;
  final int targetScore;
  final GameLobbyVisibility visibility;

  const CreateGameResult({
    required this.gameName,
    required this.targetScore,
    required this.visibility,
  });
}

class CreateGameDialog extends StatefulWidget {
  const CreateGameDialog({super.key, required this.displayName});

  final String displayName;

  @override
  State<CreateGameDialog> createState() => _CreateGameDialogState();
}

class _CreateGameDialogState extends State<CreateGameDialog> {
  static const List<int> _scoreOptions = [500, 1000, 1500, 2000];

  late final TextEditingController _gameNameController = TextEditingController(
    text: "${widget.displayName}'s Game",
  );
  int _targetScore = 1000;
  GameLobbyVisibility _visibility = GameLobbyVisibility.public;

  @override
  void dispose() {
    _gameNameController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final sliderValue = _scoreOptions.indexOf(_targetScore).toDouble();

    return AlertDialog(
      title: const Text('Create Game'),
      content: SizedBox(
        width: 400,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              TextField(
                controller: _gameNameController,
                decoration: const InputDecoration(
                  labelText: 'Game name',
                  hintText: 'Name your game',
                ),
              ),
              const SizedBox(height: 20),
              Text('Visibility', style: Theme.of(context).textTheme.titleSmall),
              const SizedBox(height: 8),
              _ChoiceTiles<GameLobbyVisibility>(
                options: const [
                  _Choice(
                    value: GameLobbyVisibility.public,
                    label: 'Public',
                    icon: Icons.public,
                  ),
                  _Choice(
                    value: GameLobbyVisibility.private,
                    label: 'Private',
                    icon: Icons.lock_outlined,
                  ),
                ],
                selected: _visibility,
                onSelected: (value) => setState(() => _visibility = value),
              ),
              if (_visibility == GameLobbyVisibility.private)
                Padding(
                  padding: const EdgeInsets.only(top: 8),
                  child: Text(
                    'Private games need the join code to enter.',
                    style: Theme.of(context).textTheme.bodySmall,
                  ),
                ),
              const SizedBox(height: 20),
              Text(
                'Match length',
                style: Theme.of(context).textTheme.titleSmall,
              ),
              const SizedBox(height: 4),
              Text('First team to $_targetScore points'),
              Slider(
                value: sliderValue,
                max: (_scoreOptions.length - 1).toDouble(),
                divisions: _scoreOptions.length - 1,
                label: '$_targetScore',
                onChanged: (value) {
                  setState(() {
                    _targetScore = _scoreOptions[value.round()];
                  });
                },
              ),
            ],
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('Cancel'),
        ),
        FilledButton(
          onPressed: () {
            Navigator.of(context).pop(
              CreateGameResult(
                gameName: _gameNameController.text.trim(),
                targetScore: _targetScore,
                visibility: _visibility,
              ),
            );
          },
          child: const Text('Create'),
        ),
      ],
    );
  }
}

/// One option of [_ChoiceTiles].
class _Choice<T> {
  const _Choice({required this.value, required this.label, this.icon});

  final T value;
  final String label;
  final IconData? icon;
}

/// A row of mutually exclusive options as equal tiles: every tile has the
/// same size and shape, selected or not; only the colours mark the choice.
class _ChoiceTiles<T> extends StatelessWidget {
  const _ChoiceTiles({
    required this.options,
    required this.selected,
    required this.onSelected,
  });

  static const double _height = 48;
  static const double _gap = 8;
  static final BorderRadius _radius = BorderRadius.circular(12);

  final List<_Choice<T>> options;
  final T selected;
  final ValueChanged<T> onSelected;

  @override
  Widget build(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;
    final textStyle = Theme.of(context).textTheme.labelLarge;
    return Row(
      spacing: _gap,
      children: [
        for (final option in options)
          Expanded(child: _tile(option, colorScheme, textStyle)),
      ],
    );
  }

  Widget _tile(
    _Choice<T> option,
    ColorScheme colorScheme,
    TextStyle? textStyle,
  ) {
    final isSelected = option.value == selected;
    final foreground = isSelected
        ? colorScheme.onSecondaryContainer
        : colorScheme.onSurface;
    return Semantics(
      selected: isSelected,
      inMutuallyExclusiveGroup: true,
      button: true,
      child: Material(
        color: isSelected
            ? colorScheme.secondaryContainer
            : colorScheme.surfaceContainerHighest.withValues(alpha: 0.4),
        shape: RoundedRectangleBorder(
          borderRadius: _radius,
          side: BorderSide(
            color: isSelected ? colorScheme.secondary : colorScheme.outline,
            // Same width either way so the tiles never change size.
            width: 1.5,
          ),
        ),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: () => onSelected(option.value),
          child: SizedBox(
            height: _height,
            child: Row(
              mainAxisAlignment: MainAxisAlignment.center,
              spacing: 8,
              children: [
                if (option.icon case final icon?)
                  Icon(icon, size: 18, color: foreground),
                Flexible(
                  child: Text(
                    option.label,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: textStyle?.copyWith(color: foreground),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class JoinPrivateDialog extends StatefulWidget {
  const JoinPrivateDialog({super.key});

  @override
  State<JoinPrivateDialog> createState() => _JoinPrivateDialogState();
}

class _JoinPrivateDialogState extends State<JoinPrivateDialog> {
  final TextEditingController _codeController = TextEditingController();

  @override
  void dispose() {
    _codeController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    title: const Text('Join Private Game'),
    content: TextField(
      controller: _codeController,
      keyboardType: TextInputType.number,
      decoration: const InputDecoration(
        labelText: 'Join code',
        hintText: 'Enter the 5-digit game code',
      ),
    ),
    actions: [
      TextButton(
        onPressed: () => Navigator.of(context).pop(),
        child: const Text('Cancel'),
      ),
      FilledButton(
        onPressed: () {
          final code = _codeController.text.trim();
          Navigator.of(context).pop(code);
        },
        child: const Text('Join'),
      ),
    ],
  );
}

/// Changes the player's name; pops the new (trimmed, non-empty) name.
class RenameDialog extends StatefulWidget {
  const RenameDialog({super.key, required this.name});

  /// The current name, to start from.
  final String name;

  @override
  State<RenameDialog> createState() => _RenameDialogState();
}

class _RenameDialogState extends State<RenameDialog> {
  late final TextEditingController _controller = TextEditingController(
    text: widget.name,
  );

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  String get _name => _controller.text.trim();

  void _save() {
    if (_name.isNotEmpty) Navigator.of(context).pop(_name);
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    title: const Text('Your name'),
    content: TextField(
      controller: _controller,
      autofocus: true,
      maxLength: 24,
      textInputAction: TextInputAction.done,
      onChanged: (_) => setState(() {}),
      onSubmitted: (_) => _save(),
      decoration: const InputDecoration(
        helperText: 'The name other players see',
        counterText: '',
      ),
    ),
    actions: [
      TextButton(
        onPressed: () => Navigator.of(context).pop(),
        child: const Text('Cancel'),
      ),
      FilledButton(
        onPressed: _name.isEmpty ? null : _save,
        child: const Text('Save'),
      ),
    ],
  );
}
