import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:tichu/screens/game/widgets/grand_tichu_banner.dart';

Future<List<bool>> _pumpBanner(
  WidgetTester tester, {
  required bool selectNo,
}) async {
  final decisions = <bool>[];
  await tester.pumpWidget(
    MaterialApp(
      home: Scaffold(
        body: GrandTichuBanner(
          selectNo: selectNo,
          isPending: false,
          onDecision: decisions.add,
        ),
      ),
    ),
  );
  return decisions;
}

void main() {
  testWidgets('one tap on Yes calls Grand Tichu while No is highlighted', (
    tester,
  ) async {
    final decisions = await _pumpBanner(tester, selectNo: true);
    await tester.tap(find.text('Yes'));
    await tester.pump();
    expect(decisions, [true]);
  });

  testWidgets('one tap on No declines while Yes is highlighted', (
    tester,
  ) async {
    final decisions = await _pumpBanner(tester, selectNo: false);
    await tester.tap(find.text('No'));
    await tester.pump();
    expect(decisions, [false]);
  });
}
