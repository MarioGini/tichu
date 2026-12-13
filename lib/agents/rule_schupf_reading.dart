import 'package:tichu/agents/endgame_search.dart';
import 'package:tichu/agents/partner_convention.dart';
import 'package:tichu/agents/rule_schupf_strategy.dart';
import 'package:tichu/game/engine.dart';
import 'package:tichu/game/game_types.dart';
import 'package:tichu/game/scoring/score_tracker.dart';
import 'package:tichu/game/turn/tichu_data.dart';
import 'package:tichu/game/turn/utils/bomb_utils.dart';

/// Whose passes a searcher reads as [RuleSchupfStrategy]'s, beyond the
/// partner's 2+HC Odd count (`conventionAccept`).
enum RuleSchupfReading {
  /// None.
  none,

  /// The partner's (a bot of the same team).
  partner,

  /// The partner's and the opponents' (every bot at the table passes by
  /// the rule, as in the app).
  table,
}

/// The deals in which the bots' passes to [actorId] are the ones
/// [RuleSchupfStrategy] makes from their hands (null when [reading] reads
/// none). The rule picks one card in each case, so the card shows which
/// cards the passer does not keep:
///
/// - the partner's even card (no high card) was their highest even card:
///   no even card above it;
/// - the partner's odd normal card (two or more high cards) was their
///   highest odd card, or their lowest for a hand that goes out first: no
///   odd card on one side of it;
/// - the partner's Mah Jong: no odd normal card;
/// - an opponent's card was one of their two lowest normal cards: no
///   normal card below it (with [RuleSchupfReading.table]).
///
/// Cards of a bomb do not count (the rule keeps them). Two cards each
/// passer received are unknown to [actorId] and may break the pattern:
/// up to [slack] such cards per passer are tolerated. Human passers, and a
/// partner whose team called Grand Tichu, follow no rule: not read.
bool Function(Deal deal)? ruleSchupfAccept(
  GameEngineState state,
  String actorId,
  RuleSchupfReading reading, {
  int slack = defaultRuleSlack,
  int opponentSlack = defaultOpponentRuleSlack,
}) {
  if (reading == RuleSchupfReading.none) return null;
  final actor = state.players.firstWhere((p) => p.id == actorId);
  GamePlayer at(int offset) =>
      state.players.firstWhere((p) => p.seat == (actor.seat + offset) % 4);
  final mine = state.completedSchupfSelections[actorId];
  final calls = state.scoreTracker.state.tichuCalls;
  final checks = <bool Function(Deal deal)>[];

  /// What [player] kept from their 14 cards in [deal] (bar the unknown
  /// cards they received): in hand or played, minus [gift] from the actor.
  List<Card> kept(Deal deal, String player, Card? gift) {
    final cards = [
      ...deal[player] ?? const <Card>[],
      for (final e in state.roundLog)
        if (e.playerId == player) ...e.cards,
    ];
    if (gift != null) cards.remove(gift);
    return cards;
  }

  /// [kept]'s normal cards outside a bomb.
  List<Card> free(List<Card> kept) {
    final bombs = <Card>{for (final bomb in getBombs(kept)) ...bomb.cards};
    return [
      for (final c in kept)
        if (_isNormal(c) && !bombs.contains(c)) c,
    ];
  }

  final partner = at(2);
  final fromPartner = state.completedSchupfSelections[partner.id]?.toPartner;
  if (fromPartner != null &&
      partner.type == PlayerType.automated &&
      RuleSchupfStrategy.convention.appliesTo(
        calls[partner.id] ?? TichuCall.none,
        calls[actorId] ?? TichuCall.none,
      )) {
    final gift = mine?.toPartner;
    final value = fromPartner.value;
    bool isOdd(Card c) => PartnerConvention.isOdd(c);

    /// The partner's kept normal [free] cards the rule would have passed
    /// instead of [fromPartner].
    int violations(List<Card> free) {
      if (fromPartner.face == CardFace.mahJong) return free.where(isOdd).length;
      if (!isOdd(fromPartner)) {
        return free.where((c) => !isOdd(c) && c.value > value).length;
      }
      // The highest odd card, or the lowest for a hand that goes out
      // first: no odd card on one of its sides.
      final odd = free.where(isOdd);
      final above = odd.where((c) => c.value > value).length;
      final below = odd.where((c) => c.value < value).length;
      return above < below ? above : below;
    }

    // A high card or the Dog shows nothing more.
    if (!PartnerConvention.isHighCard(fromPartner) &&
        fromPartner.face != CardFace.dog) {
      checks.add(
        (deal) => violations(free(kept(deal, partner.id, gift))) <= slack,
      );
    }
  }

  if (reading == RuleSchupfReading.table) {
    for (final (opponent, toMe, gift) in [
      (at(1), state.completedSchupfSelections[at(1).id]?.toRight, mine?.toLeft),
      (at(3), state.completedSchupfSelections[at(3).id]?.toLeft, mine?.toRight),
    ]) {
      if (toMe == null ||
          !_isNormal(toMe) ||
          opponent.type != PlayerType.automated) {
        continue;
      }
      checks.add(
        (deal) =>
            free(kept(deal, opponent.id, gift))
                .where((c) => c.value < toMe.value)
                .length <=
            opponentSlack,
      );
    }
  }
  if (checks.isEmpty) return null;
  return (deal) => checks.every((check) => check(deal));
}

/// Unknown received cards tolerated for the partner and for each opponent
/// (see [ruleSchupfAccept]): with these the true deal keeps the pattern in
/// all but a few in a thousand decisions of rule bots (the calibration in
/// `test/agents/rule_schupf_reading_test.dart`).
const defaultRuleSlack = 1;
const defaultOpponentRuleSlack = 2;

/// [first] and [second] together (null when both are).
bool Function(Deal deal)? bothAccept(
  bool Function(Deal deal)? first,
  bool Function(Deal deal)? second,
) {
  if (first == null) return second;
  if (second == null) return first;
  return (deal) => first(deal) && second(deal);
}

bool _isNormal(Card c) =>
    c.face != CardFace.dog &&
    c.face != CardFace.mahJong &&
    !PartnerConvention.isHighCard(c);
