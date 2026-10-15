import 'dart:convert';

import 'package:flutter_app/services/session_guard.dart';
import 'package:flutter_test/flutter_test.dart';

/// Every session token used to die 30 days after sign-in with nothing to renew
/// it, and the app never looked at its own: it counted itself signed in while
/// it held an email. From 7 to 9 October 2026 the three testers who joined on
/// 7 September found every account screen refusing them -- Home said "We
/// couldn't reach GoYo" over a working connection -- and only a reinstall got
/// them back in. SessionGuard renews a live session, confirms a refused one,
/// and lets a dead one go without taking what the phone holds.

/// A token shaped like the server's (HS256 JWT); the signature is never
/// checked on the phone, so any will do.
String jwtFor({String sub = 'ada@example.com', int tv = 0,
    required DateTime exp}) {
  String b64(Map<String, Object> m) =>
      base64Url.encode(utf8.encode(jsonEncode(m))).replaceAll('=', '');
  return '${b64({'alg': 'HS256', 'typ': 'JWT'})}.'
      '${b64({'sub': sub, 'tv': tv, 'exp': exp.millisecondsSinceEpoch ~/ 1000})}'
      '.c2ln';
}

void main() {
  group('readSessionClaims', () {
    test('reads who the token is for and when it ends', () {
      final exp = DateTime.utc(2026, 11, 14, 9, 30);
      final c = readSessionClaims(
          jwtFor(sub: 'Ada@Example.com', tv: 2, exp: exp));
      expect(c, isNotNull);
      expect(c!.sub, 'Ada@Example.com');
      expect(c.tv, 2);
      expect(c.expires, exp);
      expect(c.expires.isUtc, isTrue);
    });

    test('anything that is not a token reads as unknown, never a crash', () {
      final noExp = '${base64Url.encode(utf8.encode('{}'))}.'
          '${base64Url.encode(utf8.encode('{"sub":"a@b.c"}'))}.x';
      final notJson = 'a.${base64Url.encode(utf8.encode('not json'))}.c';
      for (final t in ['', 'a.b', 'a.!!!.c', notJson, noExp, 'a.b.c.d']) {
        expect(readSessionClaims(t), isNull, reason: '"$t"');
      }
    });
  });
}
