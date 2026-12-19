import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:tichu/widgets/action_bar.dart';

void main() {
  testWidgets('Bomb and Tichu sit in the corners above Pass and Play', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(412, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Align(
            alignment: Alignment.bottomCenter,
            child: ActionBar(
              showTurnActions: true,
              showBomb: true,
              isPlayEnabled: true,
              isBombEnabled: true,
              isPassEnabled: true,
              isPassPreferred: false,
              showDeclareTichu: true,
              onPlay: () {},
              onBomb: () {},
              onPass: () {},
              onDeclareTichu: () {},
            ),
          ),
        ),
      ),
    );

    final bomb = tester.getRect(find.text('Bomb'));
    final tichu = tester.getRect(find.text('Tichu'));
    final pass = tester.getRect(find.text('Pass'));
    final play = tester.getRect(find.text('PLAY'));

    expect(bomb.bottom, lessThan(pass.top));
    expect(tichu.bottom, lessThan(play.top));
    expect(bomb.left, lessThan(pass.left));
    expect(tichu.right, greaterThan(play.right));
    expect(bomb.center.dx, lessThan(412 / 4));
    expect(tichu.center.dx, greaterThan(412 * 3 / 4));
  });
}
