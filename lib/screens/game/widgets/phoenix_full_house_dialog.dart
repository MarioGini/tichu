import 'package:material_ui/material_ui.dart' hide Card;

import 'package:tichu/game/turn/tichu_data.dart';

/// Asks which pair the Phoenix joins in a full house of two pairs and the
/// Phoenix (K K 5 5 + Phoenix: K K K 5 5 or 5 5 5 K K). Pops the chosen
/// play, or null on cancel.
class PhoenixFullHouseDialog extends StatelessWidget {
  const PhoenixFullHouseDialog({super.key, required this.readings});

  /// The plays to choose from, the higher one first.
  final List<TichuTurn> readings;

  @override
  Widget build(BuildContext context) => SimpleDialog(
    title: const Text('Phoenix in the full house'),
    children: [
      for (final turn in readings)
        SimpleDialogOption(
          onPressed: () => Navigator.of(context).pop(turn),
          child: Text(describe(turn)),
        ),
      SimpleDialogOption(
        onPressed: () => Navigator.of(context).pop(),
        child: const Text('Cancel'),
      ),
    ],
  );

  /// "K K K 5 5 (Phoenix as K)".
  static String describe(TichuTurn turn) {
    final values = [for (final card in turn.cards) card.value];
    final phoenix = turn.cards
        .firstWhere((card) => card.face == CardFace.phoenix)
        .value;
    final triple = values.firstWhere(
      (v) => values.where((w) => w == v).length == 3,
    );
    final pair = values.firstWhere((v) => v != triple);
    final ranks = [triple, triple, triple, pair, pair].map(_rank).join(' ');
    return '$ranks (Phoenix as ${_rank(phoenix)})';
  }

  static String _rank(double value) => switch (value.toInt()) {
    11 => 'J',
    12 => 'Q',
    13 => 'K',
    14 => 'A',
    final v => '$v',
  };
}
