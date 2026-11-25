import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_app/services/auth_service.dart';
import 'package:flutter_app/services/passkey_store.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Signing out used to happen only on the phone. The app forgot its session
/// token, but the server kept accepting it for the rest of its 30 days, so a
/// token lifted from a backup, a proxy log or a rooted handset went on working
/// after the traveller thought they had signed out. Sign-out now revokes the
/// session on the server as well.
///
/// The passkey makes that delicate, because it is not a second credential. It
/// is a keystore copy of the same token, so revoking the session also kills the
/// passkey unless the server issues a fresh token to put in its place. If that
/// fresh token is written back at the wrong moment, it can bring back a passkey
/// that a later sign-in deliberately cleared. These tests pin all of it: the
/// old token dies, the shortcut survives, a failure never touches the passkey,
/// and nothing is written after someone else has taken over the phone.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  final auth = AuthService.instance;
  const bearer = {'Authorization': 'Bearer tok-1'};

  /// Every request the app sent, in order.
  late List<http.Request> requests;

  /// How the fake server answers. Tests replace it; the recording wrapper in
  /// [setUp] captures the request first, whatever the answer turns out to be.
  late Future<http.Response> Function(http.Request) respond;

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    FlutterSecureStorage.setMockInitialValues({});
    requests = [];
    respond = (_) async => http.Response('{"status":"ok"}', 200);
    auth.client = MockClient((request) async {
      requests.add(request);
      return respond(request);
    });
    auth.logoutTimeout = AuthService.kLogoutTimeout;
  });

  Future<void> savePasskey() => PasskeyStore.instance.save(
    email: 'ada@example.com',
    name: 'Ada',
    token: 'tok-1',
  );

  group('revoking the session on sign-out', () {
    test('posts to /api/auth/logout with the captured header, not whatever '
        'prefs hold now', () async {
      // By the time the call goes out, prefs have been wiped and may already
      // hold somebody else's session. The header captured before the wipe is
      // the only one that names the session being signed out.
      SharedPreferences.setMockInitialValues({'session_token': 'later'});

      auth.revokeSession(bearer);
      await auth.pendingRevocation;

      expect(requests, hasLength(1));
      final request = requests.single;
      expect(request.method, 'POST');
      expect(request.url.path, '/api/auth/logout');
      expect(
        request.headers['Authorization'],
        'Bearer tok-1',
        reason:
            'revoking the token now in prefs would sign out whoever is '
            'there next and leave the old session alive',
      );
      expect(
        request.headers['Content-Type'],
        startsWith('application/json'),
        reason: 'the server reads the body as JSON',
      );
      expect(jsonDecode(request.body), {'reissue': false});
    });

    test('with a passkey to keep, it asks for a re-issue and stores the fresh '
        'token', () async {
      await savePasskey();
      respond = (_) async =>
          http.Response('{"status":"ok","token":"tok-2"}', 200);

      auth.revokeSession(bearer, keep: await PasskeyStore.instance.read());
      await auth.pendingRevocation;

      expect(requests, hasLength(1));
      expect(
        jsonDecode(requests.single.body),
        {'reissue': true},
        reason:
            'without a re-issue the passkey holds a revoked token and '
            'fails at the last step of the next sign-in',
      );
      final after = await PasskeyStore.instance.read();
      expect(after, isNotNull);
      expect(after!.token, 'tok-2');
      expect(after.email, 'ada@example.com');
      expect(after.name, 'Ada');
    });

    test(
      'a late re-issue does not bring back a passkey a sign-in cleared',
      () async {
        await savePasskey();
        respond = (_) async {
          // Another traveller signs in while the call is in flight, which
          // clears the passkey that belonged to the person signing out.
          await PasskeyStore.instance.clear();
          return http.Response('{"status":"ok","token":"tok-2"}', 200);
        };

        auth.revokeSession(bearer, keep: await PasskeyStore.instance.read());
        await auth.pendingRevocation;

        expect(
          await PasskeyStore.instance.read(),
          isNull,
          reason:
              'writing the fresh token back would hand the new person a '
              'one-tap way into the previous account',
        );
      },
    );

    test(
      'a late re-issue does not overwrite a different traveller\'s passkey',
      () async {
        await savePasskey();
        respond = (_) async {
          // The traveller who signs in during the round trip enrols their own
          // passkey.
          await PasskeyStore.instance.clear();
          await PasskeyStore.instance.save(
            email: 'bob@example.com',
            name: 'Bob',
            token: 'tok-bob',
          );
          return http.Response('{"status":"ok","token":"tok-2"}', 200);
        };

        auth.revokeSession(bearer, keep: await PasskeyStore.instance.read());
        await auth.pendingRevocation;

        final after = await PasskeyStore.instance.read();
        expect(after, isNotNull);
        expect(after!.email, 'bob@example.com');
        expect(
          after.token,
          'tok-bob',
          reason: 'Ada\'s fresh token must not replace Bob\'s passkey',
        );
      },
    );

    test(
      "nor one another account enrolled at the same address",
      () async {
        // An address can pass to another account (renamed or deleted
        // elsewhere): the passkey under it is then theirs, not the one kept.
        await savePasskey();
        respond = (_) async {
          await PasskeyStore.instance.clear();
          await PasskeyStore.instance.save(
            email: 'ada@example.com',
            name: 'New holder',
            token: 'tok-new-holder',
          );
          return http.Response('{"status":"ok","token":"tok-2"}', 200);
        };

        auth.revokeSession(bearer, keep: await PasskeyStore.instance.read());
        await auth.pendingRevocation;

        expect((await PasskeyStore.instance.read())!.token, 'tok-new-holder');
      },
    );

    test(
      'an unreachable server leaves the passkey alone and still settles',
      () async {
        await savePasskey();
        respond = (_) async => throw const SocketException('offline');

        auth.revokeSession(bearer, keep: await PasskeyStore.instance.read());
        await auth.pendingRevocation;

        expect(requests, hasLength(1));
        final after = await PasskeyStore.instance.read();
        expect(
          after,
          isNotNull,
          reason:
              'being offline at sign-out must not cost the traveller '
              'their passkey',
        );
        expect(after!.token, 'tok-1');
      },
    );

    test('a server error leaves the passkey alone and still settles', () async {
      await savePasskey();
      // Carries a token anyway, so only a status check keeps it out.
      respond = (_) async =>
          http.Response('{"detail":"boom","token":"tok-2"}', 500);

      auth.revokeSession(bearer, keep: await PasskeyStore.instance.read());
      await auth.pendingRevocation;

      expect(requests, hasLength(1));
      final after = await PasskeyStore.instance.read();
      expect(after, isNotNull);
      expect(after!.token, 'tok-1');
    });

    test('no header, no request', () async {
      // A guest, or a session that was already gone: nothing to revoke.
      auth.revokeSession({});
      await auth.pendingRevocation;

      expect(requests, isEmpty);
    });

    test('the request is bounded', () async {
      expect(AuthService.kLogoutTimeout, const Duration(seconds: 10));
      auth.logoutTimeout = const Duration(milliseconds: 50);
      addTearDown(() => auth.logoutTimeout = AuthService.kLogoutTimeout);
      await savePasskey();
      respond = (_) => Completer<http.Response>().future; // never answers

      auth.revokeSession(bearer, keep: await PasskeyStore.instance.read());
      // Throws TimeoutException if the revocation never settles, and then a
      // passkey sign-in, which waits on it, would hang forever.
      await auth.pendingRevocation.timeout(const Duration(seconds: 2));

      final after = await PasskeyStore.instance.read();
      expect(after, isNotNull);
      expect(after!.token, 'tok-1');
    });
  });

  group('wiring', () {
    /// [path] with CRLF normalised and whole-line comments dropped, so an
    /// explanatory comment that names a call cannot satisfy or trip a guard.
    String code(String path) => File(path)
        .readAsStringSync()
        .replaceAll('\r\n', '\n')
        .split('\n')
        .where((line) => !line.trimLeft().startsWith('//'))
        .join('\n');

    /// The text from [from] up to the first [to] after it.
    String slice(String source, String from, String to) {
      final start = source.indexOf(from);
      expect(start, isNonNegative, reason: '$from not found');
      final end = source.indexOf(to, start);
      expect(end, isNonNegative, reason: '$to not found after $from');
      return source.substring(start, end);
    }

    test('_logOut captures the header before the wipe and revokes after the '
        'passkey is back', () {
      final body = slice(
        code('lib/main.dart'),
        'Future<void> _logOut(',
        'AuthSync.instance.bump();',
      );

      final capture = body.indexOf('AuthService.authHeaders()');
      final wipe = body.indexOf('await prefs.clear()');
      expect(
        capture,
        isNonNegative,
        reason:
            '_logOut must capture the session header to revoke it; '
            'without it sign-out never reaches the server',
      );
      expect(wipe, isNonNegative, reason: 'prefs.clear() not found in _logOut');
      expect(
        capture,
        lessThan(wipe),
        reason:
            'read after prefs.clear() the header is empty, so no '
            'request is sent and the session outlives sign-out',
      );

      final restore = body.indexOf('PasskeyStore.instance.save(');
      final revoke = body.indexOf('revokeSession(');
      expect(
        revoke,
        isNonNegative,
        reason: '_logOut must revoke the session on the server',
      );
      expect(
        restore,
        isNonNegative,
        reason: 'PasskeyStore.instance.save( not found in _logOut',
      );
      expect(
        revoke,
        greaterThan(restore),
        reason:
            'revoking before the passkey is re-saved races it: the '
            're-issue either finds no passkey to update or is overwritten '
            'by the old, revoked token, and the next passkey sign-in fails',
      );
      expect(
        body.substring(restore, revoke),
        contains('}'),
        reason:
            'the revoke belongs after the passkey block, not inside it: '
            'nested there, anyone without a passkey is never signed out '
            'on the server',
      );
      expect(
        body.substring(revoke, body.indexOf(';', revoke)),
        contains('keep:'),
        reason:
            'without keep: the passkey\'s token is revoked with no '
            're-issue, and the next passkey sign-in fails as "expired"',
      );
    });

    test('Google/Apple sign-in lets a pending revocation land before it '
        'decides the passkey', () {
      final body = slice(
        code('lib/login_page.dart'),
        'Future<void> _completeOAuthSignIn(',
        'Future<void> _handleOutcome(',
      );
      final wait = body.indexOf('await AuthService.instance.pendingRevocation');
      final decide = body.indexOf('PasskeyStore.instance.clear()');
      expect(wait, isNonNegative,
          reason: 'a late re-issue could otherwise put back the previous '
              "account's passkey after this sign-in cleared it");
      expect(decide, isNonNegative,
          reason: 'PasskeyStore.instance.clear() not found in '
              '_completeOAuthSignIn');
      expect(wait, lessThan(decide));
    });

    test('passkey sign-in waits for a pending revocation', () {
      final body = slice(
        code('lib/login_page.dart'),
        'Future<void> _completePasskeySignIn(',
        'Widget build(BuildContext context)',
      );

      final wait = body.indexOf('await AuthService.instance.pendingRevocation');
      final read = body.indexOf('PasskeyStore.instance.read()');
      expect(
        wait,
        isNonNegative,
        reason:
            'a passkey tapped straight after sign-out would otherwise '
            'spend the token the server is about to revoke',
      );
      expect(
        read,
        isNonNegative,
        reason:
            'PasskeyStore.instance.read() not found in '
            '_completePasskeySignIn',
      );
      expect(
        wait,
        lessThan(read),
        reason:
            'reading the passkey before the revocation settles picks up '
            'the old token instead of the re-issued one, and the sign-in '
            'fails as "expired"',
      );
    });
  });
}
