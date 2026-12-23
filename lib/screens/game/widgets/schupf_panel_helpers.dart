part of 'schupf_panel.dart';

/// What both panel modes share: the room the panel has, its card limits
/// and gap.
class _PanelFrame {
  const _PanelFrame({
    required this.constraints,
    required this.limits,
    required this.compact,
    required this.gap,
  });

  final BoxConstraints constraints;
  final SchupfCardLimits limits;
  final bool compact;
  final double gap;
}

/// Horizontal padding of [buildSchupfPanelContainer] (12 on each side).
const double _containerPadding = 24;

extension _SchupfPanelLayout on SchupfPanel {
  /// The panel: title, the three slots, the button and the hand row. Text
  /// and buttons take their own height; the slots and the hand share the
  /// rest, each sizing its cards to its share.
  Widget _panel(
    BuildContext context,
    _PanelFrame frame, {
    required int cardCount,
    required String title,
    required List<Widget> targets,
    required Widget button,
    required Widget? handRow,
    String? hint,
  }) {
    final limits = frame.limits;
    // As wide as the cards at their largest, at most the room there is.
    final naturalWidth =
        math.max(
          schupfSlotRowWidth(limits.slotScale),
          schupfHandWidth(cardCount, limits.handScale),
        ) +
        _containerPadding;
    final maxWidth = frame.constraints.maxWidth;
    final panelWidth = maxWidth.isFinite
        ? math.min(naturalWidth, maxWidth)
        : naturalWidth;
    final gap = frame.gap;

    final content = Column(
      mainAxisSize: MainAxisSize.min,
      children: frame.compact
          ? [
              Flexible(
                flex: 45,
                child: _compactTopRow(
                  context,
                  title: title,
                  hint: hint,
                  targets: targets,
                  button: button,
                ),
              ),
              if (handRow != null) ...[
                SizedBox(height: gap + 2),
                Flexible(flex: 55, child: handRow),
              ],
            ]
          : [
              if (header != null) ...[header!, SizedBox(height: gap)],
              _title(context, title),
              SizedBox(height: gap * 2.5),
              Flexible(child: _targetRow(targets)),
              SizedBox(height: gap),
              button,
              if (handRow != null) ...[
                SizedBox(height: gap),
                Flexible(child: handRow),
              ],
            ],
    );

    return buildSchupfPanelContainer(
      panelWidth: panelWidth,
      call: call,
      child: content,
    );
  }
}

Widget _title(BuildContext context, String text) => Text(
  text,
  style: Theme.of(context).textTheme.titleMedium
      ?.copyWith(color: Colors.white, fontWeight: FontWeight.w600),
  maxLines: 1,
  overflow: TextOverflow.ellipsis,
);

/// Short screens: title and button next to the three slots. The slots take
/// the row's height; the title block shrinks if it is taller.
Widget _compactTopRow(
  BuildContext context, {
  required String title,
  required List<Widget> targets,
  required Widget button,
  String? hint,
}) => Row(
  mainAxisSize: MainAxisSize.min,
  children: [
    Flexible(child: targets[0]),
    const SizedBox(width: 10),
    Flexible(child: targets[1]),
    const SizedBox(width: 10),
    Flexible(child: targets[2]),
    const SizedBox(width: 20),
    Flexible(
      flex: 2,
      child: FittedBox(
        fit: BoxFit.scaleDown,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            _title(context, title),
            if (hint != null)
              Text(
                hint,
                style: Theme.of(context).textTheme.labelSmall
                    ?.copyWith(color: Colors.white60),
              ),
            const SizedBox(height: 8),
            button,
          ],
        ),
      ),
    ),
  ],
);

Widget _targetRow(List<Widget> targets) => Row(
  mainAxisAlignment: MainAxisAlignment.center,
  mainAxisSize: MainAxisSize.min,
  children: [
    Flexible(child: targets[0]),
    const SizedBox(width: schupfSlotGap),
    Flexible(child: targets[1]),
    const SizedBox(width: schupfSlotGap),
    Flexible(child: targets[2]),
  ],
);
