import 'package:tichu/game/game_snapshot.dart';
import 'package:tichu/game/game_types.dart';
import 'package:tichu/game/turn/full_deck.dart';
import 'package:tichu/game/turn/hand.dart';
import 'package:tichu/game/turn/tichu_data.dart';

/// Exact, public card knowledge for one player at one point of a round.
///
/// Every card is either in my hand, already played (visible to everyone),
/// or *unseen* (somewhere in the other three hands). In the play phase the
/// played set equals the complement of all hands in the snapshot, so this is
/// deterministic and leaks nothing about who holds which unseen card.
/// Requires a full-information [GameSnapshot] (local engine / headless); in
/// other phases nothing is tracked and every query answers conservatively.
///
/// Shared by the hand-written strategies and the NN feature encoder. Use
/// [CardKnowledge.of], which keeps the last instance.
class CardKnowledge {
  final int seat;

  /// False outside the play phase: then nothing is [unseen] and
  /// [canBeBeaten] is always true.
  final bool isTracking;

  /// The cards in the other three hands.
  final Hand unseen;

  static const int slotCount = 56;
  static const int mahJongSlot = 52;
  static const int dogSlot = 53;
  static const int phoenixSlot = 54;
  static const int dragonSlot = 55;

  /// The last instance built and its snapshot ([CardKnowledge.of]).
  static GameSnapshot? _lastSnapshot;
  static CardKnowledge? _last;

  /// The knowledge of [seat] in [snapshot]. The last one is kept: a
  /// decision asks several times in a row (features, wish, call).
  /// Snapshots do not change while they are read, so the analysis holds.
  factory CardKnowledge.of(GameSnapshot snapshot, int seat) {
    final last = _last;
    if (last != null &&
        identical(_lastSnapshot, snapshot) &&
        last.seat == seat) {
      return last;
    }
    _lastSnapshot = snapshot;
    return _last = CardKnowledge.fromSnapshot(snapshot, seat);
  }

  CardKnowledge.fromSnapshot(GameSnapshot snapshot, this.seat)
    : isTracking = snapshot.phase == GamePhase.play,
      unseen = snapshot.phase == GamePhase.play
          ? snapshot.hands[(seat + 1) % 4] |
                snapshot.hands[(seat + 2) % 4] |
                snapshot.hands[(seat + 3) % 4]
          : Hand.empty;

  /// Whether the unseen cards can form a non-bomb play that beats [play].
  ///
  /// Bombs are deliberately ignored: the bomb threat always exists and is
  /// rare. Examples: a single ace cannot be beaten once dragon and phoenix
  /// are out; a pair of kings once no two aces (or ace + phoenix) remain.
  /// Conservative (`true`) when not tracking.
  bool canBeBeaten(TichuTurn play) {
    if (!isTracking || play.cards.isEmpty) return true;
    if (play.type != TurnType.fullHouse) return beaterCount(play) > 0;
    return unseen.valuesOf(play.type, 5) & _above(play.value) != 0;
  }

  /// How many distinct non-bomb plays of the unseen cards beat [play]: for
  /// a single the unseen higher cards (Phoenix and Dragon included), for
  /// other types the higher values the unseen cards can form ([Hand.valuesOf]).
  /// A graded [canBeBeaten] (0 = unbeatable), except that a full house
  /// counts higher triplets without checking for a pair to go with them.
  int beaterCount(TichuTurn play) {
    final above = _above(play.value);
    switch (play.type) {
      case TurnType.single:
        if (play.cards.first.face == CardFace.dog) return 0;
        const dragonAndPhoenix = 3 << 15;
        var n = play.cards.first.face == CardFace.dragon
            ? 0
            : bitCount(unseen.suit(4) & dragonAndPhoenix);
        for (var color = 0; color < 4; color++) {
          n += bitCount(unseen.suit(color) & above);
        }
        return n;
      case TurnType.fullHouse:
        return bitCount(unseen.valuesOf(TurnType.triplet, 3) & above);
      case _:
        return bitCount(unseen.valuesOf(play.type, play.cards.length) & above);
    }
  }

  /// The bits of the ranks above [value].
  static int _above(double value) =>
      value < 0 ? 0x7fff : 0x7fff & ~((1 << (value.floor() + 1)) - 1);
}

/// Card slot in a 56-wide bitmap: `color*13 + (rank-2)` for normal cards
/// (black, green, red, blue; ranks 2..A), then 52 mahjong, 53 dog,
/// 54 phoenix, 55 dragon. -1 for an invalid card.
int cardSlot(Card card) {
  final face = card.face.index;
  if (face > _two - 1 && face <= _ace) {
    if (card.color == CardColor.special) return -1;
    return card.color.index * 13 + face - _two;
  }
  return _specialSlots[face];
}

final List<Card> _bySlot = [...fullDeck]
  ..sort((a, b) => cardSlot(a) - cardSlot(b));

/// The card at [slot] ([cardSlot]).
Card cardOfSlot(int slot) => _bySlot[slot];

/// Indices of [CardFace.two] and [CardFace.ace]: a rank's index is its value.
const int _two = 2;
const int _ace = 14;

/// [cardSlot] of the faces without a colour, by index (-1: none).
const List<int> _specialSlots = [
  -1, // none
  CardKnowledge.mahJongSlot,
  -1, -1, -1, -1, -1, -1, -1, -1, -1, -1, -1, -1, -1, // the ranks
  CardKnowledge.dragonSlot,
  CardKnowledge.phoenixSlot,
  CardKnowledge.dogSlot,
];

/// Natural rank: 2..14 for normal cards, 1 for mahjong, 0 otherwise.
int faceRank(CardFace face) => face.index <= _ace ? face.index : 0;
