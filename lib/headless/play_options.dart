import 'dart:typed_data';

import 'package:tichu/agents/bot_plays.dart';
import 'package:tichu/agents/nn/feature_encoder.dart';
import 'package:tichu/game/game_actions.dart';
import 'package:tichu/game/game_snapshot.dart';
import 'package:tichu/game/turn/legal_plays.dart';
import 'package:tichu/game/turn/tichu_data.dart';

/// What a player may do at their turn, in the order the play net scores it:
/// the turns, then the pass.
class PlayOptions {
  const PlayOptions(this.turns, {required this.canPass});

  /// Every action a bot considers for the player at [seat].
  factory PlayOptions.legal(GameSnapshot snapshot, int seat) {
    final hand = snapshot.hands[seat];
    final turns = botPlays(snapshot.deck, hand);
    return PlayOptions(turns, canPass: mayPass(snapshot.deck, hand));
  }

  final List<TichuTurn> turns;
  final bool canPass;

  int get count => turns.length + (canPass ? 1 : 0);

  /// The action features of every option.
  List<Float64List> features(FeatureEncoder encoder) => [
    for (final turn in turns) encoder.actionFeatures(turn),
    if (canPass) encoder.actionFeatures(TichuTurn.invalid, isPass: true),
  ];

  /// The option [action] takes, -1 when the play net has none for it: the
  /// move generator offers only the longest straight-flush bomb, not its
  /// shorter parts.
  int indexOf(GameAction action) => switch (action) {
    PassAction() => canPass ? turns.length : -1,
    PlayTurnAction(:final turn) => turnIndexOf(turns, turn),
    _ => -1,
  };
}

/// The index in [turns] of [turn], else of the same class; -1 when the play
/// net has no such action. The cards alone do not tell: 5 6 7 8 and the Phoenix
/// are a straight to the 9 or to the 8.
int turnIndexOf(List<TichuTurn> turns, TichuTurn turn) {
  final i = turns.indexOf(turn);
  if (i >= 0) return i;
  final cls = _classKey(turn);
  return turns.indexWhere((t) => _classKey(t) == cls);
}

/// What the play net tells apart: the move generator offers one
/// representative per combination (type, rank, the ranks of its cards
/// other than the Phoenix, Phoenix or not), whatever its suits. The ranks
/// tell full houses with the same triplet apart.
String _classKey(TichuTurn turn) =>
    '${turn.type.name}|${turn.value}|'
    '${turn.hand.hasPhoenix}|'
    '${([for (final c in turn.cards)
      if (c.face != CardFace.phoenix) c.face.index]..sort()).join(',')}';
