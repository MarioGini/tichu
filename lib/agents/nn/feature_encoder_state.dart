part of 'feature_encoder.dart';

/// State-feature groups (hand, played, unseen, trick, seats, self, hand
/// structure, history, turn, claim, received, passed, partner signal); layout in
/// `rl/schema/feature_spec.json`.
extension _StateEncoding on FeatureEncoder {
  Float64List _encodeState() {
    final f = Float64List(stateFeatureCount);

    // hand / played bitmaps.
    for (final slot in _handSlots) {
      f[handOffset + slot] = 1.0;
    }
    for (var slot = 0; slot < CardKnowledge.slotCount; slot++) {
      if (_k.isSlotPlayed(slot)) f[playedOffset + slot] = 1.0;
    }

    // unseen per rank.
    for (var i = 0; i < CardFace.ranks.length; i++) {
      f[unseenOffset + i] = _k.unseenCount(CardFace.ranks[i]) / 4.0;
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
    var played = PartnerConvention.highCards([
      for (final e in snapshot.roundLog)
        if (e.playerId == partner.id) ...e.cards,
    ]);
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
    if (log.isEmpty) return;
    final teamOf = <String, int>{
      for (final p in snapshot.players) p.id: p.seat % 2,
    };
    // The other three seats (index rel - 1), read in one pass over the log;
    // each seat's sums still accumulate in log order.
    final ids = List<String?>.filled(3, null);
    final teams = List<int>.filled(3, 0);
    for (var rel = 1; rel <= 3; rel++) {
      final player = _playerAtSeat((_mySeat + rel) % 4);
      if (player == null) continue;
      ids[rel - 1] = player.id;
      teams[rel - 1] = player.seat % 2;
    }
    final minSingle = List<double>.filled(3, double.infinity);
    final minPair = List<double>.filled(3, double.infinity);
    final passes = List<int>.filled(3, 0);
    for (final e in log) {
      final id = e.playerId;
      final i = id == ids[0]
          ? 0
          : id == ids[1]
          ? 1
          : id == ids[2]
          ? 2
          : -1;
      if (i < 0) continue;
      if (!e.isPass) {
        final o = historyOffset + i * 22;
        for (final card in e.cards) {
          final h = _histIndex(card);
          if (h >= 0) f[o + h] += h < 13 ? 0.25 : 1.0;
        }
        continue;
      }
      final winnerTeam = teamOf[e.trickWinner];
      if (winnerTeam == null || winnerTeam == teams[i]) continue;
      passes[i]++;
      if (e.trickType == TurnType.single && e.trickValue < minSingle[i]) {
        minSingle[i] = e.trickValue;
      } else if (e.trickType == TurnType.pair && e.trickValue < minPair[i]) {
        minPair[i] = e.trickValue;
      }
    }
    for (var i = 0; i < 3; i++) {
      if (ids[i] == null) continue;
      final o = historyOffset + i * 22;
      if (minSingle[i].isFinite) {
        f[o + 17] = 1.0;
        f[o + 18] = (minSingle[i] / 15.0).clamp(0.0, 1.0);
      }
      if (minPair[i].isFinite) {
        f[o + 19] = 1.0;
        f[o + 20] = (minPair[i] / 15.0).clamp(0.0, 1.0);
      }
      f[o + 21] = (passes[i] / 5.0).clamp(0.0, 1.0);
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
      f[o + 8] = (turn.value / 25.0).clamp(-1.0, 1.0);
      f[o + 9] = turn.cards.length / 14.0;
      f[o + 19] =
          turn.type == TurnType.single &&
              turn.cards.any((c) => c.face == CardFace.dragon)
          ? 1.0
          : 0.0;
    }
    f[o + 10] = (snapshot.trickPoints / 50.0).clamp(-1.0, 1.0);

    final winner = deck.currentWinner;
    if (winner.isNotEmpty) {
      final rel = _relativeSeat(winner);
      if (rel >= 0) f[o + 11 + rel] = 1.0;
    }
    f[o + 15] = (snapshot.consecutivePasses / 3.0).clamp(0.0, 1.0);

    final wish = snapshot.activeWish;
    if (wish != CardFace.none) {
      f[o + 16] = 1.0;
      f[o + 17] = faceRank(wish) / 14.0;
      f[o + 18] = _hand.any((c) => c.face == wish) ? 1.0 : 0.0;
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
      f[o + 7] = ((score.playerRoundPoints[id] ?? 0) / 100.0).clamp(-1.0, 1.0);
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
    f[o + 4] = ((score.playerRoundPoints[playerId] ?? 0) / 100.0).clamp(
      -1.0,
      1.0,
    );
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
    f[o + 9] = (ownRound / 100.0).clamp(-1.0, 1.0);
    f[o + 10] = (oppRound / 100.0).clamp(-1.0, 1.0);
    f[o + 11] = ((ownTotal + ownRound - oppTotal - oppRound) / 500.0).clamp(
      -1.0,
      1.0,
    );
    final target = score.targetScore > 0 ? score.targetScore : 1000;
    f[o + 12] = ((target - ownTotal) / target).clamp(0.0, 1.0);
    f[o + 13] = ((target - oppTotal) / target).clamp(0.0, 1.0);
    f[o + 14] = _k.unseenBombPossible ? 1.0 : 0.0;
  }
}
