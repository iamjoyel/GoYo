import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_app/services/passkey_sign_in.dart';
import 'package:flutter_app/services/passkey_store.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// A passkey sign-in looks the account up before it lets anyone in. Any
/// answer but 200 used to delete the passkey and say the account was gone, so
/// a 502 during a deploy, a 429 from the limiter or a database blip destroyed
/// a working credential. Only an answer that proves the passkey dead may
/// delete it: a 401 (expired, revoked by a sign-out elsewhere or a
/// suspension) or the route's own 404 "User not found" (account purged).
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const email = 'ada@example.com';
  const token = 'passkey-token';
  const record = PasskeyRecord(email: email, name: 'Ada', token: token);
  final signIn = PasskeySignIn.instance;

  late List<http.Request> sent;

  void answer(FutureOr<http.Response> Function(http.Request) server) {
    signIn.client = MockClient((req) async {
      sent.add(req);
      return server(req);
    });
  }

  Future<PasskeyRecord?> stored() => PasskeyStore.instance.read();

  setUp(() async {
    sent = [];
    signIn.resetForTest();
    SharedPreferences.setMockInitialValues({});
    FlutterSecureStorage.setMockInitialValues({});
    await PasskeyStore.instance.save(email: email, name: 'Ada', token: token);
  });

  tearDown(signIn.resetForTest);

  String detail(String text) => jsonEncode({'detail': text});

  group('a retryable failure keeps the passkey', () {
    for (final status in [500, 502, 503, 504, 429]) {
      test('$status', () async {
        answer((_) => http.Response(detail('Internal Server Error'), status));
        final result = await signIn.check(record);
        expect(result.verdict, PasskeyVerdict.unreachable);
        expect((await stored())?.token, token,
            reason: 'a server that could not answer has not judged it');
      });
    }

    test('a timeout', () async {
      signIn.timeout = const Duration(milliseconds: 20);
      answer((_) => Completer<http.Response>().future); // never answers
      final result = await signIn.check(record);
      expect(result.verdict, PasskeyVerdict.unreachable);
      expect((await stored())?.token, token);
    });

    test('a network error', () async {
      answer((_) => throw const SocketException('Failed host lookup'));
      final result = await signIn.check(record);
      expect(result.verdict, PasskeyVerdict.unreachable);
      expect((await stored())?.token, token);
    });

    test('a 404 that is not the route saying the account is gone', () async {
      // A proxy or a mid-deploy route table answers 404 too, with a page.
      answer((_) => http.Response('<html>Not Found</html>', 404));
      final result = await signIn.check(record);
      expect(result.verdict, PasskeyVerdict.unreachable);
      expect((await stored())?.token, token);
    });

    test('a 200 whose body is not the account', () async {
      answer((_) => http.Response('<html>maintenance</html>', 200));
      final result = await signIn.check(record);
      expect(result.verdict, PasskeyVerdict.unreachable);
      expect((await stored())?.token, token);
    });
  });

  group('an answer that proves the passkey dead clears it', () {
    test('401 for a revoked or expired token', () async {
      answer((_) =>
          http.Response(detail('Please sign in again to continue'), 401));
      final result = await signIn.check(record);
      expect(result.verdict, PasskeyVerdict.refused);
      expect(await stored(), isNull);
    });

    test('404 "User not found" for a deleted account', () async {
      answer((_) => http.Response(detail('User not found'), 404));
      final result = await signIn.check(record);
      expect(result.verdict, PasskeyVerdict.accountGone);
      expect(await stored(), isNull);
    });

    test('but not a passkey enrolled again while it was out', () async {
      answer((_) async {
        await PasskeyStore.instance
            .save(email: email, name: 'Ada', token: 'newer-token');
        return http.Response(detail('Please sign in again to continue'), 401);
      });
      final result = await signIn.check(record);
      expect(result.verdict, PasskeyVerdict.refused);
      expect((await stored())?.token, 'newer-token',
          reason: 'the verdict was about the old token, not this one');
    });
  });

  test('a live account signs in and keeps its passkey', () async {
    answer((_) => http.Response(
        jsonEncode({'email': email, 'user_name': 'Ada L', 'first_name': 'Ada'}),
        200));
    final result = await signIn.check(record);
    expect(result.verdict, PasskeyVerdict.live);
    expect(result.profile?['user_name'], 'Ada L');
    expect((await stored())?.token, token);
  });

  test('the sign-in page leaves the verdict to PasskeySignIn', () {
    final s =
        File('lib/login_page.dart').readAsStringSync().replaceAll('\r\n', '\n');
    final start = s.indexOf('Future<void> _completePasskeySignIn(');
    expect(start, isNonNegative);
    final body = s.substring(start, s.indexOf('\n  }\n', start));
    final check = body.indexOf('PasskeySignIn.instance.check(record)');
    expect(check, isNonNegative);
    expect(body, isNot(contains('PasskeyStore.instance.clear(')),
        reason: 'only check() may clear a passkey, on a proven-dead verdict; '
            'a failed keystore read is no verdict either');
    expect(body.substring(check), isNot(contains('statusCode')),
        reason: 'no second reading of the status beside the named verdicts');
    expect(body, contains('_showUnreachable()'));
  });

  test('the lookup carries the passkey token, for that account', () async {
    answer((_) => http.Response(jsonEncode({'email': email}), 200));
    await signIn.check(record);
    expect(sent, hasLength(1));
    expect(sent.single.url.path, '/api/app/user/$email');
    expect(sent.single.headers['Authorization'], 'Bearer $token');
  });
}
