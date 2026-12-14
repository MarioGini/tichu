import 'package:tichu/agents/card_knowledge.dart';
import 'package:tichu/game/turn/tichu_data.dart';

/// The fewest plays that empty a hand, exactly (a search over its
/// combinations, memoized by rank counts): how close a hand is to going
/// out. The schupf of a hand that goes out first keeps the hand that needs
/// the fewest; the value rows read it as a feature.
abstract final class HandPlays {
  static final Map<int, (int, int)> _memo = {};

  /// [hand]'s fewest plays and the fewest singles among such plays, as
  /// [plays, singles]; the Dog and the Dragon are singles of their own.
  static List<int> of(Iterable<Card> hand) {
    final counts = List<int>.filled(15, 0);
    var phoenix = false;
    var extra = 0;
    for (final card in hand) {
      final slot = cardSlot(card);
      if (slot < 52) {
        counts[2 + slot % 13]++;
      } else if (slot == CardKnowledge.mahJongSlot) {
        counts[1]++;
      } else if (slot == CardKnowledge.phoenixSlot) {
        phoenix = true;
      } else {
        extra++; // Dog, Dragon
      }
    }
    final (plays, singles) = _fewest(counts, phoenix: phoenix);
    return [plays + extra, singles + extra];
  }

  /// Fewest plays that empty a hand, and the fewest singles among such
  /// decompositions: (plays, singles). Combos by rank counts ([counts] index
  /// = rank, 1 = Mah Jong, 2..14), the Phoenix as a wild card (a single, or
  /// one missing card of a pair, triple, full house, straight or pair run).
  /// Four of a kind (a bomb) is one play; suits are ignored (a straight flush
  /// is a straight). Dog and Dragon are singles of their own.
  static (int, int) _fewest(List<int> counts, {required bool phoenix}) {
    var key = phoenix ? 1 : 0;
    for (var r = 1; r <= 14; r++) {
      key = key * 5 + counts[r];
    }
    final hit = _memo[key];
    if (hit != null) return hit;
    var low = 1;
    while (low <= 14 && counts[low] == 0) {
      low++;
    }
    if (low > 14) return phoenix ? (1, 1) : (0, 0);
    var best = (99, 99);
    void consider((int, int) rest, int singles) {
      final c = (rest.$1 + 1, rest.$2 + singles);
      if (c.$1 < best.$1 || (c.$1 == best.$1 && c.$2 < best.$2)) best = c;
    }

    // Take [n] cards of rank [r] (Phoenix filling one when [wild]), recurse,
    // put them back.
    (int, int) sub(List<(int, int)> take, {required bool wild}) {
      for (final (r, n) in take) {
        counts[r] -= n;
      }
      final rest = _fewest(counts, phoenix: phoenix && !wild);
      for (final (r, n) in take) {
        counts[r] += n;
      }
      return rest;
    }

    final c = counts[low];
    consider(sub([(low, 1)], wild: false), 1);
    if (low >= 2) {
      // pair, triple, bomb, full house with the low rank as triple or pair
      for (final size in [2, 3]) {
        for (final wild in [false, true]) {
          final own = wild ? size - 1 : size;
          if (own < 1 || c < own || (wild && !phoenix)) continue;
          consider(sub([(low, own)], wild: wild), 0);
          for (var t = low + 1; t <= 14; t++) {
            final other = 5 - size; // the full house's other part
            for (final wild2 in [false, true]) {
              if (wild && wild2) continue;
              if (wild2 && !phoenix) continue;
              final need = wild2 ? other - 1 : other;
              if (need < 1 || counts[t] < need) continue;
              consider(sub([(low, own), (t, need)], wild: wild || wild2), 0);
            }
          }
        }
      }
      if (c == 4) consider(sub([(low, 4)], wild: false), 0);
      // pair runs from the low rank
      for (final wild in [false, true]) {
        if (wild && !phoenix) continue;
        final take = <(int, int)>[];
        var usedWild = false;
        for (var r = low; r <= 14; r++) {
          if (counts[r] >= 2) {
            take.add((r, 2));
          } else if (wild && !usedWild && counts[r] >= 1) {
            take.add((r, 1));
            usedWild = true;
          } else {
            break;
          }
          if (take.length >= 2 && (!wild || usedWild)) {
            consider(sub(List.of(take), wild: wild), 0);
          }
        }
      }
    }
    // straights from the low rank (the Phoenix may fill one missing rank)
    for (final wild in [false, true]) {
      if (wild && !phoenix) continue;
      final take = <(int, int)>[];
      var usedWild = false;
      var length = 0;
      for (var r = low; r <= 14; r++) {
        if (counts[r] >= 1) {
          take.add((r, 1));
        } else if (wild && !usedWild && r > low) {
          usedWild = true;
        } else {
          break;
        }
        length++;
        if (length >= 5 && (!wild || usedWild)) {
          consider(sub(List.of(take), wild: wild), 0);
        }
      }
      // the Phoenix extending a straight at its top
      if (wild && !usedWild && length >= 4 && low + length <= 14) {
        consider(sub(List.of(take), wild: true), 0);
      }
    }
    _memo[key] = best;
    return best;
  }
}
