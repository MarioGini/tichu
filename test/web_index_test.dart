import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

/// web/index.html names files of the build: a renamed one would silently
/// be downloaded late (or preloaded in vain).
void main() {
  final page = File('web/index.html').readAsStringSync();
  final preloaded = [
    for (final match in RegExp(
      'rel="preload" href="assets/(assets/[^"]+)"',
    ).allMatches(page))
      match[1]!,
  ];

  test('the page preloads exactly the bundled fonts', () {
    final fonts = [
      for (final match in RegExp(
        r'- asset: (\S+)',
      ).allMatches(File('pubspec.yaml').readAsStringSync()))
        match[1]!,
    ];
    expect(fonts, isNotEmpty);
    expect(preloaded, unorderedEquals(fonts));
  });

  test('the page has the placeholders the build fills with the loader', () {
    expect(page, contains('{{flutter_js}}'));
    expect(page, contains('{{flutter_build_config}}'));
  });
}
