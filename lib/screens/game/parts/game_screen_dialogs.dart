part of '../game_screen.dart';

mixin _GameScreenDialogs on _GameScreenStateBase {
  @override
  Future<void> _showOptionsDialog() async {
    if (!mounted) return;
    await showDialog<void>(
      context: context,
      builder: (context) => OptionsDialog(
        aiSuggestionEnabled: _options.aiSuggestionEnabled,
        opponentDelay: _options.opponentDelaySeconds,
        autoPassMode: _options.autoPassMode,
        soundEnabled: _options.soundEnabled,
        botSchupf: _options.botSchupf,
        gameId: _gameId,
        showKeyboardShortcuts: _hasKeyboard,
        onAiSuggestionChanged: (value) {
          _updateOptions(_options.copyWith(aiSuggestionEnabled: value));
          if (!value) {
            _clearAiSuggestionSelection();
            return;
          }
          final snapshot = _snapshot;
          if (snapshot == null) return;
          unawaited(_maybeApplyAiSuggestion(snapshot));
        },
        onOpponentDelayChanged: (value) {
          _updateOptions(_options.copyWith(opponentDelaySeconds: value));
          unawaited(_applyOpponentDelay());
        },
        onAutoPassChanged: (value) {
          _updateOptions(_options.copyWith(autoPassMode: value));
          final snapshot = _snapshot;
          if (snapshot != null) _maybeAutoPass(snapshot);
        },
        onSoundChanged: (value) {
          _updateOptions(_options.copyWith(soundEnabled: value));
        },
        onBotSchupfChanged: (value) {
          _updateOptions(_options.copyWith(botSchupf: value));
        },
      ),
    );
  }

  @override
  void _maybeShowDragonGiveDialog(PlayerSnapshot snapshot) {
    if (_dragonGiveDialogOpen) return;
    if (snapshot.pendingDragonGiveBy != _humanId) return;
    if (snapshot.pendingDragonGiveTargets.isEmpty) return;
    if (_gameId == null) return;

    _dragonGiveDialogOpen = true;
    WidgetsBinding.instance.addPostFrameCallback((_) async {
      if (!mounted) return;
      final selectedTarget =
          _finishedDragonGiveTarget(snapshot) ??
          await _askDragonGiveTarget(snapshot);

      _dragonGiveDialogOpen = false;
      if (!mounted) return;
      if (selectedTarget == null) return;
      try {
        await _submitGameAction(
          GiveDragonAction(playerId: _humanId, targetPlayerId: selectedTarget),
        );
      } on Exception catch (error) {
        _showSnack(error.toString());
      }
    });
  }

  /// The opponent who is already out, when only one of them is: the dragon
  /// trick goes to them without asking. They can no longer finish last, so
  /// the points stay theirs, while the other opponent's tricks come to us
  /// if they finish last.
  String? _finishedDragonGiveTarget(PlayerSnapshot snapshot) {
    final finishOrder = snapshot.scoreState.finishOrder;
    final finished = snapshot.pendingDragonGiveTargets
        .where(finishOrder.contains)
        .toList();
    return finished.length == 1 ? finished.single : null;
  }

  Future<String?> _askDragonGiveTarget(PlayerSnapshot snapshot) {
    final targetIds = _orderDragonGiveTargetsForDisplay(snapshot);
    return showDialog<String>(
      context: context,
      barrierDismissible: false,
      builder: (context) => AlertDialog(
        title: const Text('Who receives the dragon?'),
        content: const Text('The trick goes to an opponent.'),
        actionsAlignment: MainAxisAlignment.center,
        actions: targetIds.map((targetId) {
          final name = snapshot.players
              .firstWhere((player) => player.id == targetId)
              .name;
          return TextButton(
            onPressed: () => Navigator.of(context).pop(targetId),
            style: TextButton.styleFrom(
              minimumSize: const Size(110, 44),
              shape: const StadiumBorder(),
              backgroundColor: Colors.white.withValues(alpha: 0.08),
            ),
            child: Text(name),
          );
        }).toList(),
      ),
    );
  }

  List<String> _orderDragonGiveTargetsForDisplay(PlayerSnapshot snapshot) {
    final targetIds = List<String>.from(snapshot.pendingDragonGiveTargets);
    final seatById = {
      for (final player in snapshot.players) player.id: player.seat,
    };
    final humanSeat = seatById[_humanId];
    final playerCount = snapshot.players.length;
    if (humanSeat == null || playerCount <= 0) {
      return targetIds;
    }

    int displayPriority(String playerId) {
      final seat = seatById[playerId];
      if (seat == null) return 3;
      final relativeSeat = (seat - humanSeat + playerCount) % playerCount;
      if (relativeSeat == playerCount - 1) return 0;
      if (relativeSeat == 1) return 1;
      return 2;
    }

    targetIds.sort((a, b) {
      final priorityComparison = displayPriority(a)
          .compareTo(displayPriority(b));
      if (priorityComparison != 0) {
        return priorityComparison;
      }
      final seatA = seatById[a] ?? playerCount;
      final seatB = seatById[b] ?? playerCount;
      return seatA.compareTo(seatB);
    });

    return targetIds;
  }

  @override
  bool _shouldShowGrandTichuDecision(PlayerSnapshot snapshot) {
    if (snapshot.phase != GamePhase.grandTichu) return false;
    if (snapshot.currentPlayerId != _humanId) return false;
    if (snapshot.grandTichuDecisions.containsKey(_humanId)) return false;
    final humanCall = snapshot.scoreState.tichuCalls[_humanId];
    if (humanCall != null && humanCall != TichuCall.none) return false;
    return true;
  }

  @override
  Future<CardFace?> _promptWish({CardFace? defaultWish}) async {
    if (_wishDialogOpen) return null;
    if (!mounted) return null;

    _wishDialogOpen = true;
    final selection = await showDialog<CardFace>(
      context: context,
      barrierDismissible: false,
      builder: (context) => WishDialog(defaultWish: defaultWish),
    );
    _wishDialogOpen = false;
    return selection;
  }

  @override
  Future<TichuTurn?> _promptPhoenixFullHouse(List<TichuTurn> readings) {
    if (!mounted) return Future.value();
    return showDialog<TichuTurn>(
      context: context,
      builder: (context) => PhoenixFullHouseDialog(readings: readings),
    );
  }

  @override
  Future<void> _submitGrandTichuDecision(bool call) async {
    final snapshot = _snapshot;
    if (snapshot == null) return;
    if (_grandTichuDialogOpen) return;
    _grandTichuDialogOpen = true;
    try {
      await _submitGameAction(
        GrandTichuDecisionAction(playerId: _humanId, call: call),
      );
    } on Exception catch (error) {
      _showSnack(error.toString());
    } finally {
      _grandTichuDialogOpen = false;
    }
  }

  @override
  Future<void> _submitSchupf() async {
    final snapshot = _snapshot;
    if (snapshot == null) return;
    if (snapshot.phase != GamePhase.schupf) return;
    if (snapshot.schupfCompletedPlayers.contains(_humanId)) return;
    if (_schupfToLeft == null ||
        _schupfToPartner == null ||
        _schupfToRight == null) {
      _showSnack('Pick one card for each player before sending.');
      return;
    }

    final toLeft = _schupfToLeft!;
    final toPartner = _schupfToPartner!;
    final toRight = _schupfToRight!;

    final wishDefault = defaultWishFaceFromSchupf(
      toLeft: toLeft,
      toPartner: toPartner,
      toRight: toRight,
    );

    try {
      await _submitGameAction(
        SchupfAction(
          playerId: _humanId,
          toLeft: toLeft,
          toPartner: toPartner,
          toRight: toRight,
        ),
      );
      if (!mounted) return;
      setState(() {
        _schupfSentCards = <Card>[toLeft, toPartner, toRight];
        _defaultWishFaceFromSchupf = wishDefault;
        _defaultWishRoundNumber = snapshot.scoreState.roundNumber;
        _selectedIndexes.clear();
        _schupfToLeft = null;
        _schupfToPartner = null;
        _schupfToRight = null;
      });
    } on Exception catch (error) {
      _showSnack(error.toString());
    }
  }
}
