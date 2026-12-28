import 'package:meta/meta.dart';
import 'package:tichu/game/turn/tichu_data.dart';

/// One play or pass of the current round, with the trick it answered.
///
/// This is public information (every player saw it happen). The bots read
/// hands from it: who played which cards, and what they declined to beat.
@immutable
class RoundLogEntry {
  final int seat;

  /// The play; [TichuTurn.invalid] for a pass.
  final TichuTurn turn;

  /// The top play of the trick before this action (`empty`, `none` or `dog`:
  /// the player was leading).
  final TichuTurn trick;

  /// The seat winning the trick before this action (null when leading).
  final int? trickWinner;

  /// The rank wished for that the player had to honour if they could
  /// (`none`: no active wish).
  final CardFace wish;

  const RoundLogEntry({
    required this.seat,
    required this.turn,
    required this.trick,
    required this.trickWinner,
    this.wish = CardFace.none,
  });

  List<Card> get cards => turn.cards;
  bool get isPass => turn.isInvalid;
}
