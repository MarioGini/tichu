import 'package:flutter_test/flutter_test.dart';
import 'package:tichu/app_version.dart';

void main() {
  test('a build names its pull request and short commit', () {
    expect(
      buildLabel(
        commit: 'f224cd7d0a7a6a1b2c3d4e5f60718293a4b5c6d7',
        pullRequest: '100',
      ),
      'PR #100 · f224cd7',
    );
  });

  test('a build without a pull request shows its commit', () {
    expect(buildLabel(commit: 'f224cd7d0a7a', pullRequest: ''), 'f224cd7');
    expect(buildLabel(commit: 'dev', pullRequest: ''), 'dev');
  });
}
