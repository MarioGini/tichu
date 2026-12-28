import 'package:tichu/game/turn/find_turn.dart';
import 'package:tichu/game/turn/hand.dart';
import 'package:tichu/game/turn/rules.dart';
import 'package:tichu/game/turn/tichu_data.dart';

/// Every legal play of [hand] on [deck]'s trick: each choice of cards, and
/// each rank the Phoenix can stand for in them. Made one by one as they are
/// asked for: a lead can have many thousands.
Iterable<TichuTurn> legalPlays(DeckState deck, Hand hand) {
  final plays = _playsOn(deck.turn, hand);
  return mustPlayWish(deck, hand)
      ? plays.where((play) => play.hand.holds(deck.wish))
      : plays;
}

/// Whether the wish on [deck] binds [hand]: it can play the wished rank on
/// the trick.
bool mustPlayWish(DeckState deck, Hand hand) {
  final wish = deck.wish;
  if (!hand.holds(wish)) return false;
  final top = deck.turn;
  bool fulfils(TichuTurn play) => play.hand.holds(wish) && beats(play, top);
  return beats(TichuTurn.empty, top) ||
      switch (top.type) {
        // Nearly every trick: no need to make the plays.
        TurnType.single || TurnType.pair || TurnType.triplet =>
          Card.getValue(wish) > top.value &&
              hand.count(wish) + (hand.hasPhoenix ? 1 : 0) >= top.length,
        final type => _playsOf(type, hand, top).any(fulfils),
      } ||
      hand.hasBomb && _playsOf(TurnType.bomb, hand, top).any(fulfils);
}

/// Whether a player with [hand] may pass on [deck]: not on a lead, nor when
/// the wish binds them.
bool mayPass(DeckState deck, Hand hand) =>
    !deck.isLead && !mustPlayWish(deck, hand);

/// The plays of [hand] that beat [top], whatever the wish.
Iterable<TichuTurn> _playsOn(TichuTurn top, Hand hand) sync* {
  final lead = beats(TichuTurn.empty, top);
  for (final type in lead ? TurnType.values : {top.type, TurnType.bomb}) {
    yield* _playsOf(type, hand, top).where((play) => beats(play, top));
  }
}

/// The plays of [type] that [hand] makes, of [top]'s length when that is of
/// the same type; some may be too low to beat it.
Iterable<TichuTurn> _playsOf(TurnType type, Hand hand, TichuTurn top) sync* {
  /// The plays with [n] cards of each rank of a run of at least [least].
  Iterable<TichuTurn> runs(int n, int lowest, int least) sync* {
    final only = top.type == type ? top.length ~/ n : null;
    for (var length = only ?? least; length <= (only ?? 14); length++) {
      for (var low = lowest; low + length <= 15; low++) {
        yield* _choices(hand, [
          for (var v = low; v < low + length; v++) (v, n),
        ]);
      }
    }
  }

  switch (type) {
    case TurnType.single:
      for (final card in hand) {
        final played = card.face == CardFace.phoenix ? phoenixOn(top) : card;
        if (played != null && card.face != CardFace.dog) {
          yield singleTurn(played);
        }
      }
    case TurnType.dog:
      if (hand.hasDog) yield singleTurn(cardOf(CardFace.dog.index, 4));
    case TurnType.pair || TurnType.triplet:
      final n = type == TurnType.pair ? 2 : 3;
      for (var v = 2; v <= 14; v++) {
        yield* _choices(hand, [(v, n)]);
      }
    case TurnType.fullHouse:
      for (var t = 2; t <= 14; t++) {
        for (var p = 2; p <= 14; p++) {
          if (p != t) yield* _choices(hand, [(t, 3), (p, 2)]);
        }
      }
    case TurnType.straight:
      // One suit is a bomb, not a straight.
      yield* runs(1, 1, 5).where((play) => play.type == TurnType.straight);
    case TurnType.pairStraight:
      yield* runs(2, 2, 2);
    case TurnType.bomb:
      final natural = hand - Hand([cardOf(CardFace.phoenix.index, 4)]);
      for (var v = 2; v <= 14; v++) {
        yield* _choices(natural, [(v, 4)]);
      }
      for (var color = 0; hand.hasFlush && color < 4; color++) {
        final suit = Hand(hand.where((card) => card.color.index == color));
        for (var n = 13; n >= 5; n--) {
          for (var low = 15 - n; low >= 2; low--) {
            yield* _choices(suit, [for (var v = low; v < low + n; v++) (v, 1)]);
          }
        }
      }
    case TurnType.none || TurnType.empty:
  }
}

/// The plays that take so many cards of each rank (1: the Mah Jong) in
/// [parts] from [hand], the Phoenix in the place of one or not.
Iterable<TichuTurn> _choices(Hand hand, List<(int, int)> parts) {
  var missing = 0;
  for (final (v, n) in parts) {
    final held = v == 1
        ? (hand.hasMahJong ? 1 : 0)
        : bitCount(hand.colorsOf(v));
    if (held < n) missing += v == 1 ? 2 : n - held;
  }
  return missing > (hand.hasPhoenix ? 1 : 0)
      ? const []
      : _fill(hand, parts, 0, Hand.empty, 0);
}

/// The [_choices] for the parts [from] on, on top of the cards [taken] with
/// the Phoenix as [phoenix] (0: not taken).
Iterable<TichuTurn> _fill(
  Hand hand,
  List<(int, int)> parts,
  int from,
  Hand taken,
  int phoenix,
) sync* {
  if (from == parts.length) {
    yield combinationOf(taken, phoenix)!;
    return;
  }
  final (v, n) = parts[from];
  final held = [
    for (final card in hand)
      if (card.face.index == v) card,
  ];
  for (var set = 0; set < 1 << held.length; set++) {
    final wild = bitCount(set) == n - 1;
    if (!wild && bitCount(set) != n) continue;
    if (wild && (phoenix != 0 || v == 1 || !hand.hasPhoenix)) continue;
    final cards = Hand([
      for (var i = 0; i < held.length; i++)
        if (set & 1 << i != 0) held[i],
      if (wild) cardOf(CardFace.phoenix.index, 4),
    ]);
    yield* _fill(hand, parts, from + 1, taken | cards, wild ? v : phoenix);
  }
}
