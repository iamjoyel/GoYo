import 'dart:io';

import 'package:flutter_app/services/push_registration_memo.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Every launch while signed in used to POST `/api/app/push/register`, for a
/// server row that is only pruned 60 days after it was last seen. Decided: a
/// phone re-registers at most once a day, unless the token, the session or
/// the account changed. These tests pin the memo that decides it, and the
/// two lines of PushService that consult and write it.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const token = 'fcm-token-abc:APA91b-123';
  const auth = 'Bearer session-tok-1';
  const email = 'ada@example.com';
  final now = DateTime(2026, 10, 1, 12);

  setUp(() => SharedPreferences.setMockInitialValues({}));

  Future<void> record({
    String token = token,
    String auth = auth,
    String email = email,
    DateTime? at,
  }) =>
      PushRegistrationMemo.record(
        token: token,
        auth: auth,
        email: email,
        now: at ?? now,
      );

  Future<bool> isFresh({
    String token = token,
    String auth = auth,
    String email = email,
    DateTime? at,
  }) =>
      PushRegistrationMemo.isFresh(
        token: token,
        auth: auth,
        email: email,
        now: at ?? now,
      );

  group('freshness', () {
    test('nothing recorded yet: not fresh', () async {
      expect(await isFresh(), isFalse);
    });

    test('right after a registration: fresh', () async {
      await record();
      expect(await isFresh(), isTrue);
    });

    test('23 h 59 m later: still fresh', () async {
      await record();
      expect(
        await isFresh(at: now.add(const Duration(hours: 23, minutes: 59))),
        isTrue,
      );
    });

    test('24 h later: not fresh', () async {
      await record();
      expect(await isFresh(at: now.add(const Duration(hours: 24))), isFalse);
    });

    test('a stamp 2 h in the future (the clock went back): not fresh',
        () async {
      await record(at: now.add(const Duration(hours: 2)));
      expect(await isFresh(), isFalse);
    });

    test('a stamp 1 h in the future (ordinary drift): still fresh', () async {
      await record(at: now.add(const Duration(hours: 1)));
      expect(await isFresh(), isTrue);
    });

    test('an unreadable stored value: not fresh', () async {
      SharedPreferences.setMockInitialValues(
          {'push_registration_memo': 'garbage'});
      expect(await isFresh(), isFalse);
    });
  });

  group('what changed', () {
    test('a new token (Google rotated it): not fresh', () async {
      await record();
      expect(await isFresh(token: 'fcm-token-rotated'), isFalse);
    });

    test('a new session (signed in again): not fresh', () async {
      await record();
      expect(await isFresh(auth: 'Bearer session-tok-2'), isFalse);
    });

    test('another account: not fresh', () async {
      await record();
      expect(await isFresh(email: 'grace@example.com'), isFalse);
    });

    test("sign-out's prefs.clear() forgets it", () async {
      await record();
      await (await SharedPreferences.getInstance()).clear();
      expect(await isFresh(), isFalse);
    });
  });

  test('stores a stamp and a hash, never the token or the session', () async {
    await record();
    final stored =
        (await SharedPreferences.getInstance()).getString('push_registration_memo');
    expect(stored, isNotNull);
    expect(stored, matches(RegExp(r'^\d+\|[0-9a-f]{64}$')));
    expect(stored, isNot(contains(token)));
    expect(stored, isNot(contains(auth)));
    expect(stored, isNot(contains('session-tok-1')));
  });

  group('wiring', () {
    /// push_service.dart with CRLF normalised and whole-line comments
    /// dropped, so a comment that names a call cannot satisfy a guard.
    String code() => File('lib/services/push_service.dart')
        .readAsStringSync()
        .replaceAll('\r\n', '\n')
        .split('\n')
        .where((line) => !line.trimLeft().startsWith('//'))
        .join('\n');

    /// The text from [from] up to the first [to] after it.
    String slice(String from, String to) {
      final source = code();
      final start = source.indexOf(from);
      expect(start, isNonNegative, reason: '$from not found');
      final end = source.indexOf(to, start);
      expect(end, isNonNegative, reason: '$to not found after $from');
      return source.substring(start, end);
    }

    test('_signIn consults the memo after wiring the refresh listener and '
        'before registering', () {
      final s = slice('Future<void> _signIn() async {',
          'Future<void> requestPermissionOnce()');
      final listener = s.indexOf('onTokenRefresh');
      final fresh = s.indexOf('PushRegistrationMemo.isFresh(');
      final register = s.indexOf('_register(token)');
      expect(listener, isNonNegative, reason: 'onTokenRefresh not wired');
      expect(fresh, isNonNegative,
          reason: 'Without it every launch POSTs /push/register again.');
      expect(register, isNonNegative, reason: '_register(token) not called');
      expect(listener < fresh, isTrue,
          reason: 'Skipping before the listener is wired would let a token '
              'rotation go unregistered.');
      expect(fresh < register, isTrue);
    });

    test('_register records the memo', () {
      final s = slice('Future<void> _register(String? token) async {',
          '? _registered;');
      final ok = s.indexOf('res.statusCode == 200');
      final recorded = s.indexOf('PushRegistrationMemo.record(');
      expect(recorded, isNonNegative,
          reason: 'Unrecorded, the memo is never fresh and nothing is saved.');
      expect(ok, isNonNegative);
      expect(ok < recorded, isTrue,
          reason: 'Only a 200 may be remembered, or a failed attempt would '
              'not be retried for a day.');
    });

    // A source guard rather than a behavioural test: _register is private,
    // posts through secure_http's top-level http.post (no client seam), and
    // is reached only through Firebase (_signIn after init(), or the
    // onTokenRefresh listener).
    test('_register keeps nothing from a 200 that lands after a sign-out',
        () {
      final s = slice('Future<void> _register(String? token) async {',
          '? _registered;');
      final captured = s.indexOf('final epoch = _epoch;');
      final firstAwait = s.indexOf('await ');
      final post = s.indexOf('http.post(');
      expect(captured, isNonNegative,
          reason: 'Without it a 200 arriving after signOut() sets '
              '_registered and writes the memo into the wiped prefs.');
      expect(firstAwait, isNonNegative);
      expect(captured < firstAwait, isTrue,
          reason: 'Captured after an await, a sign-out during it goes '
              'unseen.');
      expect(post, isNonNegative);
      final check = s.indexOf('if (epoch != _epoch) return;', post);
      final kept = s.indexOf('_registered = (');
      final recorded = s.indexOf('PushRegistrationMemo.record(');
      expect(check, isNonNegative,
          reason: 'The epoch must be compared once the post comes back.');
      expect(check < kept, isTrue);
      expect(check < recorded, isTrue);
    });
  });
}
