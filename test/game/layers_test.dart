import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

void main() {
  test('the rules know nothing of the bots and the screens', () {
    final above = RegExp(
      'package:tichu/(agents|headless|profile|screens|services)/',
    );
    final files = Directory('lib/game')
        .listSync(recursive: true)
        .whereType<File>()
        .where((file) => file.path.endsWith('.dart'));
    expect(files, isNotEmpty);
    expect([
      for (final file in files)
        if (above.hasMatch(file.readAsStringSync())) file.path,
    ], isEmpty);
  });
}
