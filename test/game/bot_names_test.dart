import 'package:flutter_test/flutter_test.dart';
import 'package:tichu/game/bot_names.dart';

void main() {
  test('bots are named Alice, Bob, Carol in turn', () {
    final taken = <String?>['Mario'];
    for (final expected in ['Alice', 'Bob', 'Carol']) {
      final name = nextBotName(taken);
      expect(name, expected);
      taken.add(name);
    }
  });

  test('a new bot fills the name a removed bot left free', () {
    expect(nextBotName(['Mario', 'Bob', null, null]), 'Alice');
    expect(nextBotName(['Mario', 'Alice', 'Bob']), 'Carol');
  });

  test('a person called Alice is not given a bot twin', () {
    expect(nextBotName(['Alice', null]), 'Bob');
  });
}
