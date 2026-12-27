import 'dart:typed_data';

import 'package:tichu/agents/nn/feature_encoder.dart';
import 'package:tichu/game/game_actions.dart';
import 'package:tichu/game/game_snapshot.dart';
import 'package:tichu/game/turn/find_turn.dart';
import 'package:tichu/game/turn/move_generator.dart';
import 'package:tichu/game/turn/rules.dart';
import 'package:tichu/game/turn/tichu_data.dart';

/// What a player may do at their turn, in the order the play net scores it:
/// the turns, then the pass.
class PlayOptions {
  const PlayOptions(this.turns, {required this.canPass});

  /// Every legal action of the player at [seat].
  factory PlayOptions.legal(GameSnapshot snapshot, int seat) {
    final hand = snapshot.hands[seat];
    return PlayOptions(
      generateLegalTurns(snapshot.deck, hand),
      canPass: mayPass(snapshot.deck, hand),
    );
  }

  final List<TichuTurn> turns;
  final bool canPass;

  int get count => turns.length + (canPass ? 1 : 0);

  /// The action features of every option.
  List<Float64List> features(FeatureEncoder encoder) => [
    for (final turn in turns) encoder.actionFeatures(turn),
    if (canPass)
      encoder.actionFeatures(TichuTurn(TurnType.none, const []), isPass: true),
  ];

  /// The option [action] takes, -1 when the play net has none for it: the
  /// move generator offers only the longest straight-flush bomb, not its
  /// shorter parts.
  int indexOf(GameAction action) => switch (action) {
    PassAction() => canPass ? turns.length : -1,
    PlayTurnAction(:final cards) => turnIndexOf(turns, cards),
    _ => -1,
  };
}

/// The index in [turns] of the legal turn that plays [cards]: the same
/// cards, else their class; -1 when the play net has no such action.
int turnIndexOf(List<TichuTurn> turns, List<Card> cards) {
  final exact = _cardKey(cards);
  final i = turns.indexWhere((t) => _cardKey(t.cards) == exact);
  if (i >= 0) return i;
  final cls = _classKey(getTurn(cards));
  return turns.indexWhere((t) => _classKey(t) == cls);
}

/// Order-independent identity of a card set (the Phoenix by its slot, so
/// its assigned value does not matter).
String _cardKey(List<Card> cards) =>
    ([for (final c in cards) cardSlot(c)]..sort()).join(',');

/// What the play net tells apart: the move generator offers one
/// representative per combination (type, rank, the ranks of its cards
/// other than the Phoenix, Phoenix or not), whatever its suits. The ranks
/// tell full houses with the same triplet apart.
String _classKey(TichuTurn turn) =>
    '${turn.type.name}|${turn.value}|'
    '${holdsFace(turn.cards, CardFace.phoenix)}|'
    '${([for (final c in turn.cards)
      if (c.face != CardFace.phoenix) c.face.index]..sort()).join(',')}';
