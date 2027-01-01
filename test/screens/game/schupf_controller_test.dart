import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:tichu/game/game_actions.dart';
import 'package:tichu/game/game_types.dart';
import 'package:tichu/game/scoring/score_state.dart';
import 'package:tichu/game/turn/tichu_data.dart';
import 'package:tichu/screens/game/schupf_controller.dart';
import 'package:tichu/screens/game/schupf_selection.dart';

import '../../utils/cards.dart';
import '../../utils/test_game_fixtures.dart';

final List<Card> _hand = cards('5r 4r 3r 2r');

/// A [SchupfController] at a host whose answers the test decides.
class _Table {
  _Table({bool hasKeyboard = true}) {
    controller = SchupfController(
      playerId: testHumanId,
      submitAction: (action) {
        actions.add(action);
        return answer();
      },
      showMessage: messages.add,
      hasKeyboard: () => hasKeyboard,
    )..addListener(() => changes++);
  }

  late final SchupfController controller;
  final List<GameAction> actions = [];
  final List<String> messages = [];
  Future<void> Function() answer = () async {};
  int changes = 0;

  void show({
    GamePhase phase = GamePhase.schupf,
    bool passed = false,
    bool received = false,
    int round = 1,
  }) => controller.showSnapshot(
    buildPlayerSnapshot(
      hand: _hand,
      phase: phase,
      scoreState: ScoreState(roundNumber: round),
      schupfCompletedPlayers: [if (passed) testHumanId],
      schupfReceipts: [
        if (received)
          SchupfReceipt(
            fromPlayerId: testOpponentLeftId,
            direction: SchupfDirection.left,
            card: card('Ab'),
          ),
      ],
    ),
    _hand,
  );

  void pickThree() {
    for (final (index, slot) in SchupfSlot.values.indexed) {
      controller.setSlot(slot, _hand[index]);
    }
  }
}

void main() {
  group('view', _followsTheHost);
  group('cursor', _cursor);
  group('submit', _submit);
  group('acknowledge', _acknowledge);
}

void _followsTheHost() {
  test('nothing to pass before the first view', () async {
    final table = _Table();
    addTearDown(table.controller.dispose);
    expect(table.controller.isPicking, isFalse);
    expect(table.controller.showReceipts, isFalse);
    await table.controller.acknowledge();
    expect(table.actions, isEmpty);
  });

  test('picking, waiting, received, playing', () {
    final table = _Table();
    addTearDown(table.controller.dispose);
    (bool, bool, bool) state() => (
      table.controller.isPicking,
      table.controller.showReceipts,
      table.controller.hasPendingReceipts,
    );
    table.show(phase: GamePhase.grandTichu);
    expect(state(), (false, false, false));
    table.show();
    expect(state(), (true, false, false));
    table.show(passed: true);
    expect(state(), (false, true, false));
    table.show(phase: GamePhase.play, received: true);
    expect(state(), (false, true, true));
    table.show(phase: GamePhase.play);
    expect(state(), (false, false, false));
  });

  test('the picked cards are kept until the next round', () {
    final table = _Table();
    addTearDown(table.controller.dispose);
    table
      ..show()
      ..pickThree()
      ..show(passed: true)
      ..show(phase: GamePhase.play);
    expect(table.controller.selection[SchupfSlot.left], _hand[2]);
    table.show(round: 2);
    expect(table.controller.selection.available(_hand), _hand);
  });
}

void _cursor() {
  test('starts at the rightmost card and stays in the hand', () {
    final table = _Table()..show();
    final controller = table.controller;
    addTearDown(controller.dispose);
    expect(controller.cursorIndex, 3);
    controller.moveCursor(1);
    expect(controller.cursorIndex, 3);
    controller.moveCursor(-1);
    expect(controller.cursorIndex, 2);
    for (var i = 0; i < 5; i++) {
      controller.moveCursor(-1);
    }
    expect(controller.cursorIndex, 0);
  });

  test('fills the slots in order, then sends only when asked to', () async {
    final table = _Table()..show();
    final controller = table.controller;
    addTearDown(controller.dispose);
    for (var i = 0; i < 3; i++) {
      await controller.assignAtCursor(submitWhenFull: true);
    }
    expect([
      for (final slot in SchupfSlot.values) controller.selection[slot],
    ], cards('2r 3r 4r'));
    expect(controller.cursorIndex, isNull);
    expect(table.actions, isEmpty);

    await controller.assignAtCursor(submitWhenFull: false);
    expect(table.actions, isEmpty);
    await controller.assignAtCursor(submitWhenFull: true);
    expect(table.actions, [isA<SchupfAction>()]);
  });

  test('is back once a slot is emptied, gone once the cards are sent', () {
    final table = _Table()
      ..show()
      ..pickThree();
    final controller = table.controller;
    addTearDown(controller.dispose);
    expect(controller.cursorIndex, isNull);
    controller.clearSlot(SchupfSlot.partner);
    expect(controller.cursorIndex, 1);
    table.show(passed: true);
    expect(controller.cursorIndex, isNull);
  });

  test('there is none without a keyboard', () async {
    final table = _Table(hasKeyboard: false)..show();
    final controller = table.controller;
    addTearDown(controller.dispose);
    controller.moveCursor(-1);
    await controller.assignAtCursor(submitWhenFull: true);
    expect(controller.cursorIndex, isNull);
    expect(controller.selection.available(_hand), _hand);
  });
}

void _submit() {
  test('sends each card to its player', () async {
    final table = _Table()
      ..show()
      ..pickThree();
    addTearDown(table.controller.dispose);
    await table.controller.submit();
    final action = table.actions.single as SchupfAction;
    expect(action.playerId, testHumanId);
    expect(action.toRight, _hand[0]);
    expect(action.toPartner, _hand[1]);
    expect(action.toLeft, _hand[2]);
    expect(table.messages, isEmpty);
  });

  test('asks for the missing cards', () async {
    final table = _Table()..show();
    addTearDown(table.controller.dispose);
    await table.controller.submit();
    expect(table.actions, isEmpty);
    expect(table.messages, ['Pick one card for each player before sending.']);
  });

  test('sends nothing once the host has the cards', () async {
    final table = _Table()
      ..show()
      ..pickThree()
      ..show(passed: true);
    addTearDown(table.controller.dispose);
    await table.controller.submit();
    expect(table.actions, isEmpty);
  });

  test('a failure is told and keeps the cards', () async {
    final table = _Table()
      ..show()
      ..pickThree()
      ..answer = () async => throw const FormatException('offline');
    addTearDown(table.controller.dispose);
    await table.controller.submit();
    expect(table.messages, [contains('offline')]);
    expect(table.controller.selection.isComplete, isTrue);
  });
}

void _acknowledge() {
  test('hides the cards at once and is sent only once', () async {
    final table = _Table()..show(phase: GamePhase.play, received: true);
    final controller = table.controller;
    addTearDown(controller.dispose);
    final answer = Completer<void>();
    table.answer = () => answer.future;

    final sent = controller.acknowledge();
    await controller.acknowledge();
    expect(table.actions, [isA<AcknowledgeSchupfAction>()]);
    expect(controller.ackPending, isTrue);
    expect(controller.showReceipts, isFalse);
    expect(controller.hasPendingReceipts, isTrue);

    table.show(phase: GamePhase.play);
    expect(controller.hasPendingReceipts, isFalse);
    answer.complete();
    await sent;
    expect(controller.hasPendingReceipts, isFalse);
  });

  test('a failure shows the cards again', () async {
    final table = _Table()
      ..show(phase: GamePhase.play, received: true)
      ..answer = () async => throw const FormatException('offline');
    addTearDown(table.controller.dispose);
    await table.controller.acknowledge();
    expect(table.messages, [contains('offline')]);
    expect(table.controller.ackPending, isFalse);
    expect(table.controller.showReceipts, isTrue);
  });

  test('an answer after the player left changes nothing', () async {
    final table = _Table()..show(phase: GamePhase.play, received: true);
    final answer = Completer<void>();
    table.answer = () => answer.future;
    final sent = table.controller.acknowledge();
    final changes = table.changes;
    table.controller.dispose();
    answer.completeError(const FormatException('offline'));
    await sent;
    expect(table.changes, changes);
  });
}
