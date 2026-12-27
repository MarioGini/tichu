import 'package:flutter_test/flutter_test.dart';
import 'package:tichu/game/record/game_record_store.dart';
import 'package:tichu/game/record/round_log.dart';
import 'package:tichu/screens/observe/observe_controller.dart';

void main() {
  test('steps a four-bot round move by move and records it', () async {
    final store = InMemoryGameRecordStore();
    final controller = ObserveController(
      store: store,
      phaseDelay: Duration.zero,
    );
    addTearDown(controller.dispose);

    await controller.start();
    expect(controller.gameId, matches(RegExp(r'^[0-9a-f-]{36}$')));
    expect(controller.step, ObserveStep.move);

    var steps = 0;
    while (controller.step == ObserveStep.move && steps < 1000) {
      final before = controller.record!.actionCount;
      await controller.continueGame();
      steps++;
      // Each Continue applies exactly the one pending move.
      expect(controller.record!.actionCount, greaterThan(before));
    }
    expect(controller.step, ObserveStep.roundOver);

    final record = controller.record!;
    final moves = replayRoundLog(record.roundLogs.single.encode(), [
      for (final player in record.players) player.name,
    ]);
    expect(moves, hasLength(record.actionCount));
    final firstPlay = moves.firstWhere((m) => m.kind == RoundLogKind.play);
    expect(moves.indexOf(firstPlay), greaterThanOrEqualTo(4));
    expect(moves.last.hands.where((hand) => hand.isEmpty), isNotEmpty);

    await pumpEventQueue();
    final stored = await store.load(record.id);
    expect(stored, isNotNull);
    expect(stored!['format'], 3);
    expect((stored['log']! as List).length, 1);
    expect(stored['mode'], 'observe');

    // The next round starts on Continue.
    await controller.continueGame();
    expect(controller.snapshot!.scoreState.roundNumber, 2);
    expect(controller.step, ObserveStep.move);
  });
}
