part of 'schupf_panel.dart';

/// Receipt mode: the three received cards and the rest of the hand.
extension _SchupfReceiptView on SchupfPanel {
  Widget _buildReceipt(
    BuildContext context,
    _PanelFrame frame,
    SchupfReceiptMode m,
  ) {
    final receiptByDirection = {
      for (final receipt in m.receipts) receipt.direction: receipt,
    };
    final filteredHand = <Card>[];
    final hiddenCards = List<Card>.from(m.schupfSentCards)
      ..addAll(m.receipts.map((receipt) => receipt.card));
    for (final card in hand) {
      final hiddenIndex = hiddenCards.indexOf(card);
      if (hiddenIndex >= 0) {
        hiddenCards.removeAt(hiddenIndex);
      } else {
        filteredHand.add(card);
      }
    }

    Widget buildTarget({
      required String label,
      required SchupfReceipt? receipt,
    }) => SchupfTargetBox(
      label: label,
      maxCardScale: frame.limits.slotScale,
      labelGap: frame.gap,
      content: (scale) => receipt == null
          ? const Icon(Icons.hourglass_empty, color: Colors.white38, size: 24)
          : CardWidget(
              card: receipt.card,
              isSelected: false,
              compact: true,
              scale: scale,
            ),
    );

    final receiptTargets = [
      buildTarget(
        label: 'Left',
        receipt: receiptByDirection[SchupfDirection.right],
      ),
      buildTarget(
        label: 'Partner',
        receipt: receiptByDirection[SchupfDirection.partner],
      ),
      buildTarget(
        label: 'Right',
        receipt: receiptByDirection[SchupfDirection.left],
      ),
    ];
    final playButton = ElevatedButton.icon(
      onPressed: m.schupfAckPending || m.receipts.isEmpty
          ? null
          : m.onAcknowledge,
      icon: const Icon(Icons.check_circle_outline),
      label: const Text('PLAY'),
    );

    return _panel(
      context,
      frame,
      cardCount: filteredHand.length,
      title: 'Schupf received',
      targets: receiptTargets,
      button: playButton,
      handRow: filteredHand.isEmpty
          ? null
          : SchupfHandRow(
              cardCount: filteredHand.length,
              maxScale: frame.limits.handScale,
              itemBuilder: (context, index, scale) => CardWidget(
                card: filteredHand[index],
                isSelected: false,
                compact: true,
                scale: scale,
              ),
            ),
    );
  }
}
