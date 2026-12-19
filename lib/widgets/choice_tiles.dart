import 'package:material_ui/material_ui.dart';

/// One option of [ChoiceTiles].
class Choice<T> {
  const Choice({required this.value, required this.label, this.icon});

  final T value;
  final String label;
  final IconData? icon;
}

/// A row of mutually exclusive options as equal tiles: every tile has the
/// same size and shape, selected or not; only the colours mark the choice.
class ChoiceTiles<T> extends StatelessWidget {
  const ChoiceTiles({
    super.key,
    required this.options,
    required this.selected,
    required this.onSelected,
    this.height = 48,
  });

  static const double _gap = 8;
  static final BorderRadius _radius = BorderRadius.circular(12);

  final List<Choice<T>> options;
  final T selected;
  final ValueChanged<T> onSelected;

  /// The height of every tile.
  final double height;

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
    Choice<T> option,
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
          child: Container(
            height: height,
            padding: const EdgeInsets.symmetric(horizontal: 8),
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
