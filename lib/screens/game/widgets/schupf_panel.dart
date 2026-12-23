import 'dart:math' as math;

import 'package:material_ui/material_ui.dart' hide Card;

import 'package:tichu/game/game_types.dart';
import 'package:tichu/game/scoring/score_state.dart';
import 'package:tichu/game/turn/tichu_data.dart';
import 'package:tichu/screens/game/schupf_selection.dart';
import 'package:tichu/screens/game/widgets/schupf_layout.dart';
import 'package:tichu/widgets/card_widget.dart';

part 'schupf_panel_helpers.dart';
part 'schupf_receipt_view.dart';

// ── Mode sealed hierarchy ──────────────────────────────────────────────

/// Determines whether the panel shows the selection UI or receipt UI.
sealed class SchupfPanelMode {
  const SchupfPanelMode();
}

/// Selection mode: the player picks cards to schupf.
class SchupfSelectionMode extends SchupfPanelMode {
  const SchupfSelectionMode({
    required this.selection,
    required this.onSetSlot,
    required this.onClearSlot,
    required this.onSubmit,
    this.schupfCursorIndex,
  });

  final SchupfSelection selection;
  final void Function(SchupfSlot slot, Card card) onSetSlot;
  final void Function(SchupfSlot slot) onClearSlot;
  final VoidCallback? onSubmit;
  final int? schupfCursorIndex;
}

/// Receipt mode: the player views received cards and acknowledges.
class SchupfReceiptMode extends SchupfPanelMode {
  const SchupfReceiptMode({
    required this.schupfSentCards,
    required this.receipts,
    required this.onAcknowledge,
    required this.schupfAckPending,
  });

  final List<Card> schupfSentCards;
  final List<SchupfReceipt> receipts;
  final VoidCallback onAcknowledge;
  final bool schupfAckPending;
}

// ── SchupfPanel ────────────────────────────────────────────────────────

/// Unified schupf panel for both card selection and receipt display.
class SchupfPanel extends StatelessWidget {
  const SchupfPanel({
    super.key,
    required this.hand,
    required this.mode,
    this.header,
    this.call = TichuCall.none,
  });

  final List<Card> hand;
  final SchupfPanelMode mode;
  final Widget? header;

  /// The player's call, outlined around the panel.
  final TichuCall call;

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, constraints) {
      final totalHeight = constraints.maxHeight.isFinite
          ? constraints.maxHeight
          : null;
      // Short, wide (landscape phone): title and button go next to the
      // slots instead of above and below them.
      final compact =
          totalHeight != null &&
          totalHeight < 330 &&
          constraints.maxWidth > totalHeight * 1.5;
      final large =
          !compact && totalHeight != null && constraints.maxWidth > totalHeight;
      final frame = _PanelFrame(
        constraints: constraints,
        limits: schupfCardLimits(large: large),
        compact: compact,
        gap: totalHeight == null ? 4.0 : (totalHeight * 0.01).clamp(0.0, 4.0),
      );

      return switch (mode) {
        final SchupfSelectionMode m => _buildSelection(context, frame, m),
        final SchupfReceiptMode m => _buildReceipt(context, frame, m),
      };
    },
  );

  // ── Selection mode ─────────────────────────────────────────────────

  Widget _buildSelection(
    BuildContext context,
    _PanelFrame frame,
    SchupfSelectionMode m,
  ) {
    final available = m.selection.available(hand);

    Widget target(String label, SchupfSlot slot) {
      final value = m.selection[slot];
      return DragTarget<Card>(
        onAcceptWithDetails: (details) => m.onSetSlot(slot, details.data),
        builder: (context, candidateData, rejectedData) => SchupfTargetBox(
          label: label,
          maxCardScale: frame.limits.slotScale,
          labelGap: frame.gap,
          content: (scale) => value == null
              ? const Icon(
                  Icons.add_circle_outline,
                  color: Colors.white38,
                  size: 26,
                )
              : CardWidget(
                  card: value,
                  isSelected: false,
                  compact: true,
                  scale: scale,
                ),
          onTap: value == null ? null : () => m.onClearSlot(slot),
          isActive: candidateData.isNotEmpty,
        ),
      );
    }

    final targets = [
      target('Left', SchupfSlot.right),
      target('Partner', SchupfSlot.partner),
      target('Right', SchupfSlot.left),
    ];
    final schupfButton = ElevatedButton.icon(
      onPressed: m.selection.isComplete ? m.onSubmit : null,
      icon: const Icon(Icons.swap_horiz),
      style: ElevatedButton.styleFrom(
        side: BorderSide(
          color: Theme.of(context).colorScheme.outlineVariant,
          width: 0.6,
        ),
      ),
      label: const Text('Schupf'),
    );

    void quickAssign(Card card) {
      final slot = m.selection.nextFreeSlot;
      if (slot != null) m.onSetSlot(slot, card);
    }

    final handRow = SchupfHandRow(
      cardCount: available.length,
      maxScale: frame.limits.handScale,
      itemBuilder: (context, index, scale) {
        final card = available[index];
        // A single tap moves the card into the next free slot; dragging
        // onto a specific slot still works.
        Widget buildCard() => GestureDetector(
          onTap: () => quickAssign(card),
          child: CardWidget(
            card: card,
            isSelected: m.schupfCursorIndex == index,
            compact: true,
            scale: scale,
          ),
        );

        return Draggable<Card>(
          data: card,
          feedback: Material(
            color: Colors.transparent,
            child: CardWidget(
              card: card,
              isSelected: false,
              compact: true,
              scale: scale,
            ),
          ),
          childWhenDragging: Opacity(opacity: 0.4, child: buildCard()),
          child: buildCard(),
        );
      },
    );

    return _panel(
      context,
      frame,
      cardCount: available.length,
      title: 'Schupf your cards',
      hint: 'Tap cards to pass them',
      targets: targets,
      button: schupfButton,
      handRow: handRow,
    );
  }
}
