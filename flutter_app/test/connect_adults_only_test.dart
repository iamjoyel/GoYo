import 'dart:io';

import 'package:flutter_app/connect_page.dart';
import 'package:flutter_test/flutter_test.dart';

/// GoYo accounts start at 13, and Connect stays 18+. The server refuses an
/// under-18 account's traveller card with 403 {"reason": "adults_only"}; the
/// page then says Connect is for adults instead of offering a card form the
/// server would refuse, or a "couldn't load" retry that could never succeed.
void main() {
  group('connectAdultsOnly', () {
    test("the server's adults-only refusal", () {
      expect(
          connectAdultsOnly(403,
              '{"detail": "Connect is for travellers 18 and over.", "reason": "adults_only"}'),
          isTrue);
    });

    test('nothing else counts as it', () {
      expect(connectAdultsOnly(403, '{"detail": "x", "reason": "restricted"}'),
          isFalse);
      expect(connectAdultsOnly(403, '{"detail": "Account is suspended"}'),
          isFalse);
      expect(connectAdultsOnly(403, 'not json'), isFalse);
      expect(connectAdultsOnly(403, '[]'), isFalse);
      expect(connectAdultsOnly(404, '{"reason": "adults_only"}'), isFalse);
      expect(connectAdultsOnly(500, '{"reason": "adults_only"}'), isFalse);
      expect(connectAdultsOnly(200, '{"reason": "adults_only"}'), isFalse);
    });
  });

  group('the page', () {
    final src = File('lib/connect_page.dart')
        .readAsStringSync()
        .replaceAll('\r\n', '\n');

    test('the fetch sets the adults-only state from that refusal', () {
      final fetch = src.substring(src.indexOf('Future<void> _fetchMyProfile()'));
      final body = fetch.substring(0, fetch.indexOf('\n  }\n'));
      expect(body, contains('connectAdultsOnly(res.statusCode, res.body)'));
      expect(body, contains('_adultsOnly = true'));
    });

    test('an adults-only account sees the notice, never the card form', () {
      final build = src.substring(src.indexOf('  Widget build(BuildContext context) {\n    if (_loading)'));
      final notice = build.indexOf('if (_adultsOnly) return _adultsOnlyNotice();');
      expect(notice, isNonNegative);
      expect(notice, lessThan(build.indexOf('_ProfileSetupForm(')));
      expect(notice, lessThan(build.indexOf("Couldn't load your traveller card")));
    });

    test('the notice says who Connect is for and leads somewhere', () {
      final notice = src.substring(src.indexOf('Widget _adultsOnlyNotice()'));
      expect(notice, contains("'Connect is for travellers 18 and over'"));
      expect(notice, contains('plan trips'));
      expect(notice, contains('widget.onOpenTrips'));
    });
  });
}
