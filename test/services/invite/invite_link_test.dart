import 'package:flutter_test/flutter_test.dart';
import 'package:tichu/services/invite/invite_link.dart';

void main() {
  test('the invite link is the page with ?join= and no fragment', () {
    expect(
      inviteUrl(Uri.parse('https://example.org/tichu/#/'), '12345').toString(),
      'https://example.org/tichu/?join=12345',
    );
    expect(
      inviteUrl(
        Uri.parse('https://example.org/tichu/?lang=de&join=1'),
        '12345',
      ).toString(),
      'https://example.org/tichu/?lang=de&join=12345',
    );
  });

  test('reads the join code of an invite link', () {
    expect(
      joinCodeFromUrl(Uri.parse('https://example.org/?join=12345#/')),
      '12345',
    );
    expect(
      joinCodeFromUrl(Uri.parse('https://example.org/?join=%2012345')),
      '12345',
    );
    expect(joinCodeFromUrl(Uri.parse('https://example.org/')), isNull);
    expect(joinCodeFromUrl(Uri.parse('https://example.org/?join=')), isNull);
    expect(
      joinCodeFromUrl(Uri.parse('https://example.org/?join=%3Cscript%3E')),
      isNull,
    );
  });

  test('the invite message has the link where there is a page', () {
    expect(
      inviteMessage('12345', page: Uri.parse('https://example.org/tichu/')),
      contains('https://example.org/tichu/?join=12345'),
    );
    expect(inviteMessage('12345'), contains('12345'));
    expect(inviteMessage('12345'), isNot(contains('http')));
  });
}
