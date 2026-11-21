import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_app/api_config.dart';
import 'package:flutter_app/services/auth_service.dart';
import 'package:flutter_app/services/connect_service.dart';
import 'package:flutter_app/services/passkey_store.dart';
import 'package:flutter_app/services/secure_http.dart' as sh;
import 'package:flutter_app/services/session_guard.dart';
import 'package:flutter_app/services/session_token_store.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Every reader of the session token -- each request's Authorization header,
/// the Connect socket's auth frame, the explicit headers some calls capture,
/// the session check -- now reads it from the keystore through
/// SessionTokenStore. These follow the token from where it is stored to where
/// it is spent, on the real keystore channel so the keystore can fail.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const channel = MethodChannel('plugins.it_nomads.com/flutter_secure_storage');
  const sessionKey = 'goyo_session_token';
  const passkeyKey = 'goyo_passkey_token';
  final keystore = <String, String>{};
  late bool failReads;

  String jwtFor(String sub, {DateTime? exp}) {
    String b64(Map<String, Object> m) =>
        base64Url.encode(utf8.encode(jsonEncode(m))).replaceAll('=', '');
    final e = (exp ?? DateTime.utc(2100)).millisecondsSinceEpoch ~/ 1000;
    return '${b64({'alg': 'HS256'})}.'
        '${b64({'sub': sub, 'tv': 0, 'exp': e})}.c2ln';
  }

  final ada = jwtFor('ada@example.com');
  final bob = jwtFor('bob@example.com');
  final api = ApiConfig.baseUrl;

  Future<SharedPreferences> prefs() => SharedPreferences.getInstance();

  http.Request ownApi() => http.Request('GET', Uri.parse('$api/api/app/home'));

  setUp(() {
    keystore.clear();
    failReads = false;
    SharedPreferences.setMockInitialValues({});
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (call) async {
      final k = (call.arguments as Map)['key'] as String?;
      switch (call.method) {
        case 'read':
          if (failReads) {
            throw PlatformException(
                code: 'Unexpected security result code',
                message: 'errSecInteractionNotAllowed');
          }
          return keystore[k];
        case 'write':
          keystore[k!] = (call.arguments as Map)['value'] as String;
          return null;
        case 'delete':
          keystore.remove(k);
          return null;
      }
      return null;
    });
  });

  tearDown(() => TestDefaultBinaryMessengerBinding
      .instance.defaultBinaryMessenger
      .setMockMethodCallHandler(channel, null));

  group('every request to our API', () {
    test('carries the keystore token', () async {
      keystore[sessionKey] = ada;
      SharedPreferences.setMockInitialValues({'user_email': 'ada@example.com'});
      final req = ownApi();

      expect(await sh.attachSession(req), ada);
      expect(req.headers['Authorization'], 'Bearer $ada');
    });

    test('after an upgrade, carries the token that was in prefs, now only in '
        'the keystore', () async {
      SharedPreferences.setMockInitialValues(
          {'user_email': 'ada@example.com', 'session_token': ada});
      final req = ownApi();

      await sh.attachSession(req);

      expect(req.headers['Authorization'], 'Bearer $ada');
      expect(keystore[sessionKey], ada);
      expect((await prefs()).getString('session_token'), isNull);
    });

    test('goes without one when the keystore cannot be read just now',
        () async {
      keystore[sessionKey] = ada;
      SharedPreferences.setMockInitialValues({'user_email': 'ada@example.com'});
      failReads = true;
      final req = ownApi();

      expect(await sh.attachSession(req), isNull);
      expect(req.headers.containsKey('Authorization'), isFalse);
      expect(keystore[sessionKey], ada, reason: 'nothing cleared over it');
    });

    test('keeps an explicit header, and names its token', () async {
      keystore[sessionKey] = ada;
      SharedPreferences.setMockInitialValues({'user_email': 'ada@example.com'});
      final req = ownApi()..headers['Authorization'] = 'Bearer explicit';

      expect(await sh.attachSession(req), 'explicit');
      expect(req.headers['Authorization'], 'Bearer explicit');
    });

    test('never another host', () async {
      keystore[sessionKey] = ada;
      SharedPreferences.setMockInitialValues({'user_email': 'ada@example.com'});
      final req = http.Request(
          'GET', Uri.parse('https://nominatim.openstreetmap.org/search?q=x'));

      expect(await sh.attachSession(req), isNull);
      expect(req.headers.containsKey('Authorization'), isFalse);
    });
  });

  group('AuthService.authHeaders', () {
    test('reads the keystore token', () async {
      keystore[sessionKey] = ada;
      SharedPreferences.setMockInitialValues({'user_email': 'ada@example.com'});
      expect(await AuthService.authHeaders(), {'Authorization': 'Bearer $ada'});
    });

    test('is empty, not a failure, when the keystore cannot be read',
        () async {
      keystore[sessionKey] = ada;
      SharedPreferences.setMockInitialValues({'user_email': 'ada@example.com'});
      failReads = true;
      expect(await AuthService.authHeaders(), isEmpty);
    });
  });

  group('the Connect socket', () {
    test('proves the session with the keystore token', () async {
      keystore[sessionKey] = ada;
      SharedPreferences.setMockInitialValues({'user_email': 'ada@example.com'});
      expect(jsonDecode(await ConnectService.authFrame()),
          {'type': 'auth', 'token': ada});
    });

    test('does not send an empty token when the keystore cannot be read',
        () async {
      keystore[sessionKey] = ada;
      SharedPreferences.setMockInitialValues({'user_email': 'ada@example.com'});
      failReads = true;
      await expectLater(
          ConnectService.authFrame(), throwsA(isA<SessionTokenUnavailable>()));
    });

    test('_open sends authFrame() and closes the socket when it throws', () {
      final s = File('lib/services/connect_service.dart')
          .readAsStringSync()
          .replaceAll('\r\n', '\n');
      final start = s.indexOf('Future<void> _open() async {');
      final body = s.substring(start, s.indexOf('\n  }\n', start));
      expect(body, contains('await authFrame()'));
      expect(body, contains('on SessionTokenUnavailable'));
      expect(body, contains('channel.sink.close()'));
      expect(body, isNot(contains("'session_token'")));
    });
  });

  group('the session check', () {
    final guard = SessionGuard.instance;
    late List<String> ended;
    late List<http.Request> sent;

    setUp(() {
      guard.resetForTest();
      ended = [];
      sent = [];
      guard.reportEnded = (reason, trigger, ageDays) => ended.add(reason);
      guard.reportRenewed = (_) {};
      guard.client = MockClient((req) async {
        sent.add(req);
        return http.Response('{"detail":"x"}', 401);
      });
    });

    tearDown(() => guard.resetForTest());

    test('a keystore that cannot be read ends nothing', () async {
      // A week old, so the renewal would otherwise go to the server.
      final old = jwtFor('ada@example.com',
          exp: DateTime.now().add(const Duration(days: 20)));
      keystore[sessionKey] = old;
      SharedPreferences.setMockInitialValues({'user_email': 'ada@example.com'});
      failReads = true;

      await guard.renewIfDue(trigger: 'launch');
      guard.reportUnauthorized(old);
      await guard.pending;

      expect(ended, isEmpty,
          reason: 'an unreadable keystore is no verdict on the session');
      expect(sent, isEmpty);
      expect((await prefs()).getString('user_email'), 'ada@example.com');
      expect(keystore[sessionKey], old);
    });
  });

  group('signing out with biometric sign-in on', () {
    /// main.dart `_logOut`, in its order (pinned by the source test below).
    Future<Map<String, String>> logOut() async {
      final passkey = await PasskeyStore.instance.read();
      final auth = await AuthService.authHeaders();
      await SessionTokenStore.instance.clear();
      await (await prefs()).clear();
      if (passkey != null) {
        await PasskeyStore.instance.save(
            email: passkey.email, name: passkey.name, token: passkey.token);
      }
      return auth;
    }

    test('clears the session token from both stores and keeps the passkey',
        () async {
      // Upgraded mid-way: the migration could not move the plaintext copy.
      keystore[passkeyKey] = ada;
      SharedPreferences.setMockInitialValues({
        'user_email': 'ada@example.com',
        'session_token': ada,
        'goyo_passkey_enabled': true,
        'goyo_passkey_email': 'ada@example.com',
        'goyo_passkey_name': 'Ada',
      });

      final auth = await logOut();

      expect(auth, {'Authorization': 'Bearer $ada'},
          reason: 'captured before the wipe, to revoke it on the server');
      expect(keystore.containsKey(sessionKey), isFalse);
      expect((await prefs()).getString('session_token'), isNull);
      expect(await SessionTokenStore.instance.read(), '');
      final passkey = await PasskeyStore.instance.read();
      expect(passkey?.token, ada, reason: 'biometric sign-in still works');

      // And the next request, as a guest, carries nothing.
      final req = ownApi();
      await sh.attachSession(req);
      expect(req.headers.containsKey('Authorization'), isFalse);
    });

    test('_logOut captures the header, then clears the token, then wipes '
        'prefs', () {
      final s = File('lib/main.dart').readAsStringSync().replaceAll('\r\n', '\n');
      final start = s.indexOf('Future<void> _logOut(');
      final body = s.substring(start, s.indexOf('\n  }\n', start));
      final capture = body.indexOf('AuthService.authHeaders()');
      final clear = body.indexOf('SessionTokenStore.instance.clear()');
      final wipe = body.indexOf('await prefs.clear()');
      expect(capture, isNonNegative);
      expect(clear, greaterThan(capture),
          reason: 'cleared first, the logout would go out with no token');
      expect(wipe, greaterThan(clear));
    });
  });

  group('switching accounts', () {
    test("Bob's requests never carry Ada's token", () async {
      keystore[sessionKey] = ada;
      SharedPreferences.setMockInitialValues({'user_email': 'ada@example.com'});
      expect(await SessionTokenStore.instance.read(), ada);

      // Ada signs out; Bob signs in (login_page._completeOAuthSignIn).
      await SessionTokenStore.instance.clear();
      await (await prefs()).clear();
      await (await prefs()).setString('user_email', 'bob@example.com');
      await SessionTokenStore.instance.write(bob);

      final req = ownApi();
      await sh.attachSession(req);
      expect(req.headers['Authorization'], 'Bearer $bob');
      expect(keystore[sessionKey], bob);
      expect(keystore.values, isNot(contains(ada)));
    });
  });
}
