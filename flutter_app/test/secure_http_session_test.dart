import 'dart:io';

import 'package:flutter_app/api_config.dart';
import 'package:flutter_app/services/secure_http.dart' as http;
import 'package:flutter_test/flutter_test.dart';

/// The app counts itself signed in while it holds an email and never looked
/// at its token, so a token the server had stopped accepting left every
/// account screen failing for good -- Home said "We couldn't reach GoYo" over
/// a working connection, and only a reinstall got three testers back in
/// (October 2026). Every request goes through secure_http, so that is where a
/// refused token is noticed; what to do about it is SessionGuard's call.
void main() {
  final api = ApiConfig.baseUrl;
  late List<String> reported;

  setUp(() {
    reported = [];
    http.onSessionRejected = reported.add;
  });

  tearDown(() => http.onSessionRejected = null);

  test('our API refusing a token it was sent is reported, with that token', () {
    http.reportRejectedSession(Uri.parse('$api/api/app/home?x=1'), 401, 'tok');
    http.reportRejectedSession(
        Uri.parse('$api/api/app/users/a%40b.c/progress'), 401, 'tok2');
    expect(reported, ['tok', 'tok2']);
  });

  test('nothing is reported without a token to blame', () {
    http.reportRejectedSession(Uri.parse('$api/api/app/home'), 401, null);
    http.reportRejectedSession(Uri.parse('$api/api/app/home'), 401, '');
    expect(reported, isEmpty);
  });

  test("the auth routes' own answers are not reports", () {
    // A refresh's 401 is how SessionGuard learns its answer, and logging out
    // a dead token is already the end; reporting either would loop.
    http.reportRejectedSession(Uri.parse('$api/api/auth/refresh'), 401, 'tok');
    http.reportRejectedSession(Uri.parse('$api/api/auth/logout'), 401, 'tok');
    expect(reported, isEmpty);
  });

  test('only a 401 says the session was refused', () {
    for (final status in [200, 304, 403, 404, 429, 500, 502, 503, 504]) {
      http.reportRejectedSession(Uri.parse('$api/api/app/home'), status, 'tok');
    }
    expect(reported, isEmpty);
  });

  test('another host refusing something is none of our business', () {
    http.reportRejectedSession(
        Uri.parse('https://nominatim.openstreetmap.org/search?q=x'), 401, 'tok');
    expect(reported, isEmpty);
  });

  group('source guards', () {
    String send() {
      final s = File('lib/services/secure_http.dart')
          .readAsStringSync()
          .replaceAll('\r\n', '\n');
      final start = s.indexOf('Future<http.StreamedResponse> send(');
      expect(start, isNonNegative);
      return s.substring(start, s.indexOf('\n  }\n', start));
    }

    test('every answer is shown to the session check', () {
      expect(send(), contains('reportRejectedSession('),
          reason: 'a refused token would go unnoticed, as it did for weeks');
    });

    test('a failed request is recorded by cause, not by obfuscated type', () {
      final s = send();
      expect(s, contains('transportFailureName(e)'));
      expect(s, isNot(contains('runtimeType')),
          reason: 'release builds turn the type into `_dIa`');
    });
  });
}
