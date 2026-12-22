part of '../game_screen.dart';

/// Keyboard shortcuts and schupf slot / cursor handling.
mixin _GameScreenInput on _GameScreenStateBase {
  @override
  void _requestKeyboardFocus() {
    if (!mounted) return;
    _keyboardFocusNode.requestFocus();
  }

  /// Keyboard play (` shows these keys over the table):
  ///
  /// * ←/→ (Home/End) move the cursor over the hand, Space toggles the card
  ///   under it, ↑ selects and ↓ deselects it.
  /// * A rank key (2–9, 0 for the ten, J, Q, K, A, 1 for the Mah Jong)
  ///   selects the next card of that rank; once all of them are selected it
  ///   deselects them again.
  /// * Enter plays the selection, P passes, B bombs, Esc clears the
  ///   selection.
  /// * Grand Tichu: ←/→ and Enter, or Y / N. Schupf: ←/→ pick a card,
  ///   Space or Enter put it into the next free slot, Enter schupfs once all
  ///   three are filled, Esc empties the slots.
  @override
  KeyEventResult _handleKeyEvent(KeyEvent event) {
    if (event is! KeyDownEvent && event is! KeyRepeatEvent) {
      return KeyEventResult.ignored;
    }
    // Leave browser and system shortcuts (Ctrl+R, Cmd+W, ...) alone.
    final keyboard = HardwareKeyboard.instance;
    if (keyboard.isControlPressed ||
        keyboard.isMetaPressed ||
        keyboard.isAltPressed) {
      return KeyEventResult.ignored;
    }
    // No one plays while a celebration runs.
    if (_celebrating) return KeyEventResult.handled;
    final key = event.logicalKey;
    // Holding a key down repeats only the cursor movement.
    final isRepeat = event is KeyRepeatEvent;

    // The key left of 1 (` on English layouts; matched by position too, so
    // other layouts work) shows the shortcuts; Esc also closes them.
    if (key == LogicalKeyboardKey.backquote ||
        event.physicalKey == PhysicalKeyboardKey.backquote) {
      if (!isRepeat) setState(() => _showKeyboardHelp = !_showKeyboardHelp);
      return KeyEventResult.handled;
    }
    if (_showKeyboardHelp && key == LogicalKeyboardKey.escape) {
      setState(() => _showKeyboardHelp = false);
      return KeyEventResult.handled;
    }

    final snapshot = _snapshot;
    if (snapshot == null) return KeyEventResult.ignored;

    if (_shouldShowGrandTichuDecision(snapshot)) {
      if (isRepeat) return KeyEventResult.ignored;
      return _handleGrandTichuKey(key);
    }
    if (snapshot.phase == GamePhase.schupf) {
      return _handleSchupfKey(snapshot, key, isRepeat: isRepeat);
    }
    if (snapshot.schupfReceipts.isNotEmpty || _schupfAckPending) {
      if (isRepeat || !_isEnter(key)) return KeyEventResult.ignored;
      if (!_schupfAckPending) unawaited(_acknowledgeSchupfReceipts());
      return KeyEventResult.handled;
    }
    if (snapshot.phase != GamePhase.play) return KeyEventResult.ignored;
    return _handlePlayKey(snapshot, key, isRepeat: isRepeat);
  }

  bool _isEnter(LogicalKeyboardKey key) =>
      key == LogicalKeyboardKey.enter || key == LogicalKeyboardKey.numpadEnter;

  KeyEventResult _handleGrandTichuKey(LogicalKeyboardKey key) {
    if (_isEnter(key)) {
      unawaited(_submitGrandTichuDecision(!_grandTichuSelectNo));
    } else if (key == LogicalKeyboardKey.keyY) {
      unawaited(_submitGrandTichuDecision(true));
    } else if (key == LogicalKeyboardKey.keyN) {
      unawaited(_submitGrandTichuDecision(false));
    } else if (key == LogicalKeyboardKey.arrowLeft) {
      setState(() => _grandTichuSelectNo = true);
    } else if (key == LogicalKeyboardKey.arrowRight) {
      setState(() => _grandTichuSelectNo = false);
    } else {
      return KeyEventResult.ignored;
    }
    return KeyEventResult.handled;
  }

  KeyEventResult _handleSchupfKey(
    PlayerSnapshot snapshot,
    LogicalKeyboardKey key, {
    required bool isRepeat,
  }) {
    if (key == LogicalKeyboardKey.arrowLeft) {
      _moveSchupfCursor(snapshot, -1);
    } else if (key == LogicalKeyboardKey.arrowRight) {
      _moveSchupfCursor(snapshot, 1);
    } else if (isRepeat) {
      return KeyEventResult.ignored;
    } else if (_isEnter(key)) {
      _assignSchupfCard(snapshot, submitWhenFull: true);
    } else if (key == LogicalKeyboardKey.space ||
        key == LogicalKeyboardKey.arrowUp) {
      _assignSchupfCard(snapshot, submitWhenFull: false);
    } else if (key == LogicalKeyboardKey.escape) {
      SchupfSlot.values.forEach(_clearSchupfSlot);
    } else {
      return KeyEventResult.ignored;
    }
    return KeyEventResult.handled;
  }

  KeyEventResult _handlePlayKey(
    PlayerSnapshot snapshot,
    LogicalKeyboardKey key, {
    required bool isRepeat,
  }) {
    if (_hand.isNotEmpty) {
      final cursor = _handCursorIndex;
      final last = _hand.length - 1;
      int? moveTo;
      if (key == LogicalKeyboardKey.arrowLeft) {
        moveTo = cursor == null ? last : math.max(0, cursor - 1);
      } else if (key == LogicalKeyboardKey.arrowRight) {
        moveTo = cursor == null ? 0 : math.min(last, cursor + 1);
      } else if (key == LogicalKeyboardKey.home) {
        moveTo = 0;
      } else if (key == LogicalKeyboardKey.end) {
        moveTo = last;
      }
      if (moveTo != null) {
        setState(() => _handCursorIndex = moveTo);
        return KeyEventResult.handled;
      }
    }
    if (isRepeat) return KeyEventResult.ignored;

    final face = _faceForKey(key);
    if (face != null) {
      _selectNextOfFace(face);
      return KeyEventResult.handled;
    }

    final cursor = _handCursorIndex;
    if (key == LogicalKeyboardKey.space) {
      if (cursor != null) _toggleSelect(cursor);
    } else if (key == LogicalKeyboardKey.arrowUp) {
      if (cursor != null && !_selectedIndexes.contains(cursor)) {
        _toggleSelect(cursor);
      }
    } else if (key == LogicalKeyboardKey.arrowDown) {
      if (cursor != null && _selectedIndexes.contains(cursor)) {
        _toggleSelect(cursor);
      }
    } else if (key == LogicalKeyboardKey.escape) {
      _clearSelection();
    } else if (_isEnter(key)) {
      _playSelectedFromKeyboard(snapshot);
    } else if (key == LogicalKeyboardKey.keyP) {
      unawaited(_pass());
    } else if (key == LogicalKeyboardKey.keyB) {
      if (snapshot.canBomb) unawaited(_playBomb());
    } else {
      return KeyEventResult.ignored;
    }
    return KeyEventResult.handled;
  }

  void _playSelectedFromKeyboard(PlayerSnapshot snapshot) {
    if (_canPlaySelected(snapshot)) {
      unawaited(_playSelected());
      return;
    }
    // Say why nothing happens instead of ignoring the key.
    if (_selectedIndexes.isEmpty) {
      if (snapshot.currentPlayerId == _humanId) {
        _showSnack('Select cards first: arrow keys and Space, or a rank key.');
      }
    } else if (_resolveSelectedTurn(snapshot) == null) {
      _showSnack('Selected cards do not form a valid play.');
    } else {
      _showSnack('The selected cards cannot be played now.');
    }
  }

  /// The card face a rank key stands for.
  CardFace? _faceForKey(LogicalKeyboardKey key) => switch (key) {
    LogicalKeyboardKey.digit1 || LogicalKeyboardKey.numpad1 => CardFace.mahJong,
    LogicalKeyboardKey.digit2 || LogicalKeyboardKey.numpad2 => CardFace.two,
    LogicalKeyboardKey.digit3 || LogicalKeyboardKey.numpad3 => CardFace.three,
    LogicalKeyboardKey.digit4 || LogicalKeyboardKey.numpad4 => CardFace.four,
    LogicalKeyboardKey.digit5 || LogicalKeyboardKey.numpad5 => CardFace.five,
    LogicalKeyboardKey.digit6 || LogicalKeyboardKey.numpad6 => CardFace.six,
    LogicalKeyboardKey.digit7 || LogicalKeyboardKey.numpad7 => CardFace.seven,
    LogicalKeyboardKey.digit8 || LogicalKeyboardKey.numpad8 => CardFace.eight,
    LogicalKeyboardKey.digit9 || LogicalKeyboardKey.numpad9 => CardFace.nine,
    LogicalKeyboardKey.digit0 || LogicalKeyboardKey.numpad0 => CardFace.ten,
    LogicalKeyboardKey.keyJ => CardFace.jack,
    LogicalKeyboardKey.keyQ => CardFace.queen,
    LogicalKeyboardKey.keyK => CardFace.king,
    LogicalKeyboardKey.keyA => CardFace.ace,
    _ => null,
  };

  /// Selects the next unselected card of [face] and puts the cursor on it;
  /// once every card of [face] is selected, deselects them all. A suggested
  /// play the player has not touched is dropped first.
  void _selectNextOfFace(CardFace face) {
    final matches = [
      for (var i = 0; i < _hand.length; i++)
        if (_hand[i].face == face) i,
    ];
    if (matches.isEmpty) return;
    // Picking by rank starts a selection of the player's own instead of
    // adding to the suggested play.
    if (_aiSuggestionSelectionOwned) _selectedIndexes.clear();
    final next = matches
        .where((i) => !_selectedIndexes.contains(i))
        .firstOrNull;
    setState(() {
      _aiSuggestionSelectionOwned = false;
      if (next == null) {
        _selectedIndexes.removeAll(matches);
        _handCursorIndex = matches.first;
      } else {
        _selectedIndexes.add(next);
        _handCursorIndex = next;
      }
    });
  }

  /// Puts the card under the schupf cursor into the next free slot. With
  /// [submitWhenFull], schupfs once all three slots are filled.
  void _assignSchupfCard(
    PlayerSnapshot snapshot, {
    required bool submitWhenFull,
  }) {
    if (!_isSchupfing(snapshot) || !_hasKeyboard) return;
    final slot = _schupf.nextFreeSlot;
    if (slot == null) {
      if (submitWhenFull) unawaited(_submitSchupf());
      return;
    }
    final available = _schupf.available(_hand);
    if (available.isEmpty) return;
    final last = available.length - 1;
    _setSchupfSlot(slot, available[math.min(_schupfCursorIndex ?? last, last)]);
  }

  /// Moves the schupf cursor by [delta] (-1 = left, +1 = right).
  void _moveSchupfCursor(PlayerSnapshot snapshot, int delta) {
    if (!_isSchupfing(snapshot) || !_hasKeyboard || _schupf.isComplete) return;
    final last = _schupf.available(_hand).length - 1;
    if (last < 0) return;
    setState(() {
      _schupfCursorIndex = ((_schupfCursorIndex ?? last) + delta).clamp(
        0,
        last,
      );
    });
  }

  @override
  void _setSchupfSlot(SchupfSlot slot, Card card) {
    setState(() {
      _schupf = _schupf.withCard(slot, card);
      _syncSchupfCursor();
    });
  }

  @override
  void _clearSchupfSlot(SchupfSlot slot) {
    setState(() {
      _schupf = _schupf.without(slot);
      _syncSchupfCursor();
    });
  }

  /// Keeps the cursor on a card that is still in the hand, starting at the
  /// rightmost; none without a keyboard or once the slots are full.
  @override
  void _syncSchupfCursor() {
    final last = !_hasKeyboard || _schupf.isComplete
        ? -1
        : _schupf.available(_hand).length - 1;
    _schupfCursorIndex = last < 0
        ? null
        : math.min(_schupfCursorIndex ?? last, last);
  }

  @override
  bool get _hasKeyboard {
    final mediaQuery = MediaQuery.maybeOf(context);
    if (mediaQuery != null) {
      final shortestSide = math.min(
        mediaQuery.size.width,
        mediaQuery.size.height,
      );
      if (shortestSide < 600) {
        return false;
      }
    }

    switch (defaultTargetPlatform) {
      case TargetPlatform.macOS:
      case TargetPlatform.windows:
      case TargetPlatform.linux:
        return true;
      case TargetPlatform.android:
      case TargetPlatform.iOS:
      case TargetPlatform.fuchsia:
        return false;
    }
  }
}
