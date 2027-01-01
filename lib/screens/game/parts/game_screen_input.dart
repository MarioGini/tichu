part of '../game_screen.dart';

/// Keyboard shortcuts.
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
    if (_schupf.isPicking) {
      return _handleSchupfKey(key, isRepeat: isRepeat);
    }
    if (_schupf.hasPendingReceipts) {
      if (isRepeat || !_isEnter(key)) return KeyEventResult.ignored;
      unawaited(_schupf.acknowledge());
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
    LogicalKeyboardKey key, {
    required bool isRepeat,
  }) {
    if (key == LogicalKeyboardKey.arrowLeft) {
      _schupf.moveCursor(-1);
    } else if (key == LogicalKeyboardKey.arrowRight) {
      _schupf.moveCursor(1);
    } else if (isRepeat) {
      return KeyEventResult.ignored;
    } else if (_isEnter(key)) {
      unawaited(_schupf.assignAtCursor(submitWhenFull: true));
    } else if (key == LogicalKeyboardKey.space ||
        key == LogicalKeyboardKey.arrowUp) {
      unawaited(_schupf.assignAtCursor(submitWhenFull: false));
    } else if (key == LogicalKeyboardKey.escape) {
      SchupfSlot.values.forEach(_schupf.clearSlot);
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

  @override
  bool get _hasKeyboard {
    final size = MediaQuery.maybeSizeOf(context);
    if (size != null && size.shortestSide < 600) return false;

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
