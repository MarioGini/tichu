import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:tichu/game/game_actions.dart';
import 'package:tichu/game/game_snapshot.dart';
import 'package:tichu/game/game_types.dart';
import 'package:tichu/game/turn/tichu_data.dart';
import 'package:tichu/screens/game/schupf_selection.dart';

/// The player's schupf: the cards they pick, the keyboard cursor over the
/// hand, sending the cards and accepting the received ones. Whether they
/// are picking or done follows the host's latest view ([showSnapshot]).
class SchupfController extends ChangeNotifier {
  SchupfController({
    required this.playerId,
    required this._submitAction,
    required this._showMessage,
    required this._hasKeyboard,
  });

  final String playerId;

  /// Sends an action to the host; throws an [Exception] when that fails.
  final Future<void> Function(GameAction action) _submitAction;
  final void Function(String message) _showMessage;

  /// Whether the device has a keyboard; there is no cursor without one.
  final bool Function() _hasKeyboard;

  PlayerSnapshot? _snapshot;
  List<Card> _hand = const [];
  SchupfSelection _selection = const SchupfSelection();
  int? _cursorIndex;
  bool _ackPending = false;
  bool _disposed = false;

  /// The cards picked for this round's schupf, kept once they are sent.
  SchupfSelection get selection => _selection;

  /// The card under the keyboard cursor, as an index into the cards of the
  /// hand that are in no slot.
  int? get cursorIndex => _cursorIndex;

  /// The received cards were accepted, which no view shows yet.
  bool get ackPending => _ackPending;

  /// The cards received and not yet accepted.
  List<SchupfReceipt> get receipts => _snapshot?.schupfReceipts ?? const [];

  /// Whether the player still has to pass their cards.
  bool get isPicking =>
      _snapshot?.phase == GamePhase.schupf && !_hasPassedCards;

  /// The own schupf is done: waiting for the others' or to accept theirs.
  bool get showReceipts =>
      !_ackPending && (receipts.isNotEmpty || _hasPassedCards);

  /// The received cards still hold up the play.
  bool get hasPendingReceipts => _ackPending || receipts.isNotEmpty;

  bool get _hasPassedCards =>
      _snapshot?.schupfCompletedPlayers.contains(playerId) ?? false;

  /// Follows the host's latest view; [hand] is its hand in display order.
  void showSnapshot(PlayerSnapshot snapshot, List<Card> hand) {
    final previousRound = _snapshot?.scoreState.roundNumber;
    _snapshot = snapshot;
    _hand = hand;
    if (snapshot.schupfReceipts.isEmpty) _ackPending = false;
    if (snapshot.scoreState.roundNumber != previousRound) {
      _selection = const SchupfSelection();
    }
    if (!isPicking) {
      _cursorIndex = null;
    } else if (_cursorIndex == null) {
      _syncCursor();
    }
    _notify();
  }

  void setSlot(SchupfSlot slot, Card card) {
    _selection = _selection.withCard(slot, card);
    _syncCursor();
    _notify();
  }

  void clearSlot(SchupfSlot slot) {
    _selection = _selection.without(slot);
    _syncCursor();
    _notify();
  }

  /// Moves the cursor by [delta] (-1 = left, +1 = right).
  void moveCursor(int delta) {
    if (!_hasKeyboard() || _selection.isComplete) return;
    final last = _selection.available(_hand).length - 1;
    if (last < 0) return;
    _cursorIndex = ((_cursorIndex ?? last) + delta).clamp(0, last);
    _notify();
  }

  /// Puts the card under the cursor into the next free slot. With
  /// [submitWhenFull], schupfs once all three slots are filled.
  Future<void> assignAtCursor({required bool submitWhenFull}) async {
    if (!_hasKeyboard()) return;
    final slot = _selection.nextFreeSlot;
    if (slot == null) {
      if (submitWhenFull) await submit();
      return;
    }
    final available = _selection.available(_hand);
    if (available.isEmpty) return;
    final last = available.length - 1;
    setSlot(slot, available[math.min(_cursorIndex ?? last, last)]);
  }

  /// Sends the picked cards.
  Future<void> submit() async {
    if (!isPicking) return;
    final toLeft = _selection[SchupfSlot.left];
    final toPartner = _selection[SchupfSlot.partner];
    final toRight = _selection[SchupfSlot.right];
    if (toLeft == null || toPartner == null || toRight == null) {
      _showMessage('Pick one card for each player before sending.');
      return;
    }
    try {
      await _submitAction(
        SchupfAction(
          playerId: playerId,
          toLeft: toLeft,
          toPartner: toPartner,
          toRight: toRight,
        ),
      );
    } on Exception catch (error) {
      _showMessage(error.toString());
    }
  }

  /// Accepts the received cards.
  Future<void> acknowledge() async {
    if (_snapshot == null || _ackPending) return;
    _ackPending = true;
    _notify();
    try {
      await _submitAction(AcknowledgeSchupfAction(playerId: playerId));
    } on Exception catch (error) {
      _ackPending = false;
      _notify();
      _showMessage(error.toString());
    }
  }

  /// Keeps the cursor on a card that is still in the hand, starting at the
  /// rightmost; none without a keyboard or once the slots are full.
  void _syncCursor() {
    final last = !_hasKeyboard() || _selection.isComplete
        ? -1
        : _selection.available(_hand).length - 1;
    _cursorIndex = last < 0 ? null : math.min(_cursorIndex ?? last, last);
  }

  /// An answer may come after the player has left the table.
  void _notify() {
    if (!_disposed) notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    super.dispose();
  }
}
