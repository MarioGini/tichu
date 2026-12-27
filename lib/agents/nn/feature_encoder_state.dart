part of 'feature_encoder.dart';

/// State-feature groups (hand, played, unseen, trick, seats, self, hand
/// structure, history, turn, claim, received, passed, partner signal); layout in
/// `rl/schema/feature_spec.json`.
extension _StateEncoding on FeatureEncoder {
  Float64List _encodeValueState(Float64List f) {
    _encodeHand(f);
    _encodeTrick(f);
    _encodeSeats(f);
    _encodeSelf(f);
    return f;
  }

  void _encodeHand(Float64List f) {
    for (var i = 0; i < _hand.length; i++) {
      final slot = cardSlot(_hand[i]);
      if (slot >= 0) f[handOffset + slot] = 1.0;
    }
  }

  /// All state features in [f] (zeros before).
  Float64List _encodeState(Float64List f) {
    // hand / played bitmaps.
    _encodeHand(f);
    for (var slot = 0; slot < CardKnowledge.slotCount; slot++) {
      if (_k.isSlotPlayed(slot)) f[playedOffset + slot] = 1.0;
    }

    // unseen per rank.
    final unseen = _k.unseenRankCounts;
    for (var i = 0; i < 13; i++) {
      f[unseenOffset + i] = unseen[2 + i] / 4.0;
    }
    f[unseenOffset + 13] = _k.unseenCount(CardFace.mahJong).toDouble();
    f[unseenOffset + 14] = _k.dogUnseen ? 1.0 : 0.0;
    f[unseenOffset + 15] = _k.phoenixUnseen ? 1.0 : 0.0;
    f[unseenOffset + 16] = _k.dragonUnseen ? 1.0 : 0.0;

    _encodeTrick(f);
    _encodeSeats(f);
    _encodeSelf(f);
    _handShape.writeTo(f, handStructureOffset);
    _encodeHistory(f);
    // Deciding while another player is to move (an interrupting bomb).
    // Bots never decide out of turn any more, so this stays 0; the input
    // is kept for the feature layout.
    if (snapshot.phase == GamePhase.play &&
        snapshot.currentPlayerId != playerId) {
      f[turnOffset] = 1.0;
    }
    if (_k.isTracking) {
      ClaimResult.writeScore(_handClaim, f, claimOffset);
    }
    _encodeReceived(f);
    _encodePassed(f);
    _encodePartnerSignal(f);
    return f;
  }

  /// The card I received in this round's schupf from the left opponent, the
  /// partner and the right opponent, one-hot over the 17 rank classes each
  /// (as in `unseen`). Only in the play phase: before the exchange is done
  /// the snapshot's selections are other players' pending choices.
  void _encodeReceived(Float64List f) {
    if (snapshot.phase != GamePhase.play) return;
    final selections = snapshot.schupfSelections;
    for (var rel = 1; rel <= 3; rel++) {
      final sender = _playerAtSeat((_mySeat + rel) % 4);
      if (sender == null) continue;
      final pass = selections[sender.id];
      if (pass == null) continue;
      // My left neighbour passes to me as its right, my right as its left.
      final card = switch (rel) {
        1 => pass.toRight,
        2 => pass.toPartner,
        _ => pass.toLeft,
      };
      final h = _histIndex(card);
      if (h >= 0) f[receivedOffset + (rel - 1) * 17 + h] = 1.0;
    }
  }

  /// The card I passed in this round's schupf to the left opponent, the
  /// partner and the right opponent, one-hot over the 17 rank classes, as
  /// long as that player still holds it (e.g. "my partner has the Dragon I
  /// passed": my Aces are safe from it). Only in the play phase.
  void _encodePassed(Float64List f) {
    if (snapshot.phase != GamePhase.play) return;
    final pass = snapshot.schupfSelections[playerId];
    if (pass == null) return;
    for (var rel = 1; rel <= 3; rel++) {
      final card = switch (rel) {
        1 => pass.toLeft,
        2 => pass.toPartner,
        _ => pass.toRight,
      };
      if (!_k.isUnseen(card)) continue;
      final h = _histIndex(card);
      if (h >= 0) f[passedOffset + (rel - 1) * 17 + h] = 1.0;
    }
  }

  /// What the card from my partner promises about their high cards under the
  /// 2+HC Odd rule, and how many promised ones they must still hold. Only in
  /// the play phase, and not for a person, who does not follow the rule.
  void _encodePartnerSignal(Float64List f) {
    if (snapshot.phase != GamePhase.play) return;
    final partner = _playerAtSeat((_mySeat + 2) % 4);
    if (partner == null || partner.type != PlayerType.automated) return;
    final received = snapshot.schupfSelections[partner.id]?.toPartner;
    if (received == null) return;
    const convention = PartnerConvention.twoHighCardsOdd;
    final calls = snapshot.scoreState.tichuCalls;
    if (!convention.appliesTo(
      calls[partner.id] ?? TichuCall.none,
      calls[playerId] ?? TichuCall.none,
    )) {
      return;
    }
    if (convention.promise(received) == HighCardPromise.zero) {
      f[partnerSignalOffset] = 1.0;
      return;
    }
    f[partnerSignalOffset + 1] = 1.0;
    // The partner is the second of the other seats.
    var played = _highCards[1];
    final gift = snapshot.schupfSelections[playerId]?.toPartner;
    if (gift != null &&
        PartnerConvention.isHighCard(gift) &&
        !_k.isUnseen(gift)) {
      played--;
    }
    f[partnerSignalOffset + 2] = (2 - played).clamp(0, 2) / 2.0;
  }

  /// Per other player (left, partner, right; 22 features each), from the
  /// public round log: the cards they played this round (rank histogram as
  /// in `unseen`), the lowest single and the lowest pair they passed on
  /// while one of their opponents was winning the trick (flag + value), and
  /// how often they passed on an opponent's trick.
  void _encodeHistory(Float64List f) {
    final log = snapshot.roundLog;
    final minSingle = _minSingle;
    final minPair = _minPair;
    final passes = _passes;
    final highCards = _highCards;
    final start = _starts[_mySeat];
    var from = start.length;
    if (start.begins(log) && log.length - from <= _HistoryStart.far) {
      start.read(f);
    } else {
      from = 0;
      minSingle.fillRange(0, 3, double.infinity);
      minPair.fillRange(0, 3, double.infinity);
      passes.fillRange(0, 3, 0);
      highCards.fillRange(0, 3, 0);
    }
    if (log.isEmpty) return;
    final keepAt = from == 0 ? log.length - _HistoryStart.near : -1;
    for (var n = from; n < log.length; n++) {
      if (n == keepAt && n > 0) start.keep(log, n, f);
      final e = log[n];
      // The other three seats, 0..2; each seat's sums run in log order.
      final i = _relativeSeat(e.playerId) - 1;
      if (i < 0) continue;
      final cards = e.cards;
      if (cards.isNotEmpty) {
        final o = historyOffset + i * 22;
        for (var c = 0; c < cards.length; c++) {
          final h = _histIndex(cards[c]);
          if (h >= 0) f[o + h] += h < 13 ? 0.25 : 1.0;
          if (PartnerConvention.isHighCard(cards[c])) highCards[i]++;
        }
        continue;
      }
      if (e.trickWinner.isEmpty) continue;
      final winner = _relativeSeat(e.trickWinner);
      if (winner < 0 || winner.isEven == (i + 1).isEven) continue;
      passes[i]++;
      if (e.trickType == TurnType.single && e.trickValue < minSingle[i]) {
        minSingle[i] = e.trickValue;
      } else if (e.trickType == TurnType.pair && e.trickValue < minPair[i]) {
        minPair[i] = e.trickValue;
      }
    }
    for (var i = 0; i < 3; i++) {
      final o = historyOffset + i * 22;
      if (minSingle[i].isFinite) {
        f[o + 17] = 1.0;
        f[o + 18] = _unit(minSingle[i] / 15.0);
      }
      if (minPair[i].isFinite) {
        f[o + 19] = 1.0;
        f[o + 20] = _unit(minPair[i] / 15.0);
      }
      f[o + 21] = _unit(passes[i] / 5.0);
    }
  }

  void _encodeTrick(Float64List f) {
    final deck = snapshot.deck;
    final turn = deck.turn;
    const o = trickOffset;
    if (_isLead(deck)) {
      f[o + 0] = 1.0;
    } else {
      switch (turn.type) {
        case TurnType.single:
          f[o + 1] = 1.0;
        case TurnType.pair:
          f[o + 2] = 1.0;
        case TurnType.triplet:
          f[o + 3] = 1.0;
        case TurnType.fullHouse:
          f[o + 4] = 1.0;
        case TurnType.straight:
          f[o + 5] = 1.0;
        case TurnType.pairStraight:
          f[o + 6] = 1.0;
        case TurnType.bomb:
          f[o + 7] = 1.0;
        case TurnType.none || TurnType.empty || TurnType.dog:
          break;
      }
      f[o + 8] = _signedUnit(turn.value / 25.0);
      f[o + 9] = turn.cards.length / 14.0;
      f[o + 19] =
          turn.type == TurnType.single && holdsFace(turn.cards, CardFace.dragon)
          ? 1.0
          : 0.0;
    }
    f[o + 10] = _signedUnit(snapshot.trickPoints / 50.0);

    final winner = deck.currentWinner;
    if (winner.isNotEmpty) {
      final rel = _relativeSeat(winner);
      if (rel >= 0) f[o + 11 + rel] = 1.0;
    }
    f[o + 15] = _unit(snapshot.consecutivePasses / 3.0);

    final wish = snapshot.activeWish;
    if (wish != CardFace.none) {
      f[o + 16] = 1.0;
      f[o + 17] = faceRank(wish) / 14.0;
      f[o + 18] = holdsFace(_hand, wish) ? 1.0 : 0.0;
    }
  }

  void _encodeSeats(Float64List f) {
    final score = snapshot.scoreState;
    final finishOrder = score.finishOrder;
    for (var rel = 1; rel <= 3; rel++) {
      final o = seatsOffset + (rel - 1) * 9;
      final player = _playerAtSeat((_mySeat + rel) % 4);
      if (player == null) continue;
      final id = player.id;
      final count = snapshot.hands[id]?.length ?? 0;
      f[o + 0] = count / 14.0;
      f[o + 1] = count == 1 ? 1.0 : 0.0;
      f[o + 2] = count > 0 && count <= 3 ? 1.0 : 0.0;
      f[o + 3] = finishOrder.contains(id) ? 1.0 : 0.0;
      f[o + 4] = finishOrder.isNotEmpty && finishOrder.first == id ? 1.0 : 0.0;
      final call = score.tichuCalls[id] ?? TichuCall.none;
      f[o + 5] = call == TichuCall.tichu ? 1.0 : 0.0;
      f[o + 6] = call == TichuCall.grandTichu ? 1.0 : 0.0;
      f[o + 7] = _signedUnit((score.playerRoundPoints[id] ?? 0) / 100.0);
      f[o + 8] = _knownPassedHeld(id) / 3.0;
    }
  }

  /// Cards I schupfed to [otherId] that have not been played yet — these are
  /// known to still be in that player's hand.
  int _knownPassedHeld(String otherId) {
    final receipts =
        snapshot.schupfReceipts[otherId] ?? const <SchupfReceipt>[];
    var held = 0;
    for (final r in receipts) {
      if (r.fromPlayerId != playerId) continue;
      if (_k.isUnseen(r.card)) held++;
    }
    return held;
  }

  void _encodeSelf(Float64List f) {
    const o = selfOffset;
    final score = snapshot.scoreState;
    final myCall = score.tichuCalls[playerId] ?? TichuCall.none;
    f[o + 0] = _hand.length / 14.0;
    f[o + 1] = myCall == TichuCall.tichu ? 1.0 : 0.0;
    f[o + 2] = myCall == TichuCall.grandTichu ? 1.0 : 0.0;
    f[o + 3] = (snapshot.canCallTichuByPlayer[playerId] ?? false) ? 1.0 : 0.0;
    f[o + 4] = _signedUnit((score.playerRoundPoints[playerId] ?? 0) / 100.0);
    f[o + 5] = score.finishOrder.length / 4.0;
    if (score.finishOrder.isNotEmpty) {
      final first = _relativeSeat(score.finishOrder.first);
      if (first == 0 || first == 2) {
        f[o + 6] = 1.0;
      } else if (first == 1 || first == 3) {
        f[o + 7] = 1.0;
      }
    }
    f[o + 8] = _handShape.bombs > 0 ? 1.0 : 0.0;

    final myTeam = _mySeat.isEven ? 0 : 1;
    final ownRound = myTeam == 0 ? score.teamOneRound : score.teamTwoRound;
    final oppRound = myTeam == 0 ? score.teamTwoRound : score.teamOneRound;
    final ownTotal = myTeam == 0 ? score.teamOneTotal : score.teamTwoTotal;
    final oppTotal = myTeam == 0 ? score.teamTwoTotal : score.teamOneTotal;
    f[o + 9] = _signedUnit(ownRound / 100.0);
    f[o + 10] = _signedUnit(oppRound / 100.0);
    f[o + 11] = _signedUnit(
      (ownTotal + ownRound - oppTotal - oppRound) / 500.0,
    );
    final target = score.targetScore > 0 ? score.targetScore : 1000;
    f[o + 12] = _unit((target - ownTotal) / target);
    f[o + 13] = _unit((target - oppTotal) / target);
    f[o + 14] = _k.unseenBombPossible ? 1.0 : 0.0;
  }
}

/// Scratch of `_encodeHistory`, by relative seat.
final Float64List _minSingle = Float64List(3);
final Float64List _minPair = Float64List(3);
final Int32List _passes = Int32List(3);
final Int32List _highCards = Int32List(3);

/// `_encodeHistory` after the first entries of a round's log, by my seat.
/// The playouts of a search share the log up to its position, so each reads
/// the start of it here and adds only the actions since. The sums are of
/// quarters: exact, whatever they start from.
final List<_HistoryStart> _starts = [
  for (var seat = 0; seat < 4; seat++) _HistoryStart(),
];

class _HistoryStart {
  /// How many entries before the end of a log a start is kept: more than a
  /// search's playouts have added when they first ask.
  static const int near = 8;

  /// With more entries than this since, a new start is worth keeping.
  static const int far = 24;

  int length = 0;
  RoundLogEntry? _last;
  final Float64List _features = Float64List(3 * 22);
  final Float64List _singles = Float64List(3);
  final Float64List _pairs = Float64List(3);
  final Int32List _passCounts = Int32List(3);
  final Int32List _highCounts = Int32List(3);

  /// Whether [log] begins with the entries of this start. An entry is made
  /// for one place of one log and only copies of that log share it, so the
  /// last one stands for all before it.
  bool begins(List<RoundLogEntry> log) =>
      length > 0 && length <= log.length && identical(log[length - 1], _last);

  void keep(List<RoundLogEntry> log, int n, Float64List f) {
    length = n;
    _last = log[n - 1];
    _features.setRange(0, 3 * 22, f, historyOffset);
    _singles.setRange(0, 3, _minSingle);
    _pairs.setRange(0, 3, _minPair);
    _passCounts.setRange(0, 3, _passes);
    _highCounts.setRange(0, 3, _highCards);
  }

  void read(Float64List f) {
    f.setRange(historyOffset, historyOffset + 3 * 22, _features);
    _minSingle.setRange(0, 3, _singles);
    _minPair.setRange(0, 3, _pairs);
    _passes.setRange(0, 3, _passCounts);
    _highCards.setRange(0, 3, _highCounts);
  }
}
