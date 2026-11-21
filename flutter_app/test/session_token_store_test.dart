import 'dart:convert';

import 'package:flutter/services.dart';
import 'package:flutter_app/services/session_token_store.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// The session token is a 30-day bearer credential. It used to sit in
/// SharedPreferences -- a plain XML/plist file -- beside the passkey's copy of
/// the same token, which already lived in the keystore. SessionTokenStore keeps
/// it in the keystore only, moves an older build's plaintext copy across once
/// the keystore has proved it holds it, and never takes a keystore failure for
/// a signed-out phone.
///
/// On the real method channel rather than
/// `FlutterSecureStorage.setMockInitialValues`, so reads and writes can be made
/// to fail and counted.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const channel = MethodChannel('plugins.it_nomads.com/flutter_secure_storage');
  const key = 'goyo_session_token';
  final store = SessionTokenStore.instance;

  final keystore = <String, String>{};
  late bool failReads;
  late bool failWrites;
  late bool failDeletes;

  /// A write that "succeeds" without storing anything: what a read-back is for.
  late bool dropWrites;
  late List<String> calls;

  String jwtFor(String sub) {
    String b64(Map<String, Object> m) =>
        base64Url.encode(utf8.encode(jsonEncode(m))).replaceAll('=', '');
    return '${b64({'alg': 'HS256'})}.'
        '${b64({'sub': sub, 'tv': 0, 'exp': 4102444800})}.c2ln';
  }

  final ada = jwtFor('ada@example.com');
  final bob = jwtFor('bob@example.com');

  Future<SharedPreferences> prefs() => SharedPreferences.getInstance();

  /// A new process: what the next app start sees.
  void restart() => store.resetForTest();

  setUp(() {
    restart();
    keystore.clear();
    failReads = false;
    failWrites = false;
    failDeletes = false;
    dropWrites = false;
    calls = [];
    SharedPreferences.setMockInitialValues({});
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (call) async {
      final k = (call.arguments as Map)['key'] as String?;
      calls.add(call.method);
      switch (call.method) {
        case 'read':
          if (failReads) {
            throw PlatformException(
                code: 'Unexpected security result code',
                message: 'errSecInteractionNotAllowed');
          }
          return keystore[k];
        case 'write':
          if (failWrites) {
            throw PlatformException(code: 'write', message: 'keystore busy');
          }
          if (!dropWrites) {
            keystore[k!] = (call.arguments as Map)['value'] as String;
          }
          return null;
        case 'delete':
          if (failDeletes) {
            throw PlatformException(code: 'delete', message: 'keystore busy');
          }
          keystore.remove(k);
          return null;
      }
      return null;
    });
  });

  tearDown(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, null);
    restart();
  });

  group('upgrading from a build that kept the token in prefs', () {
    test('moves it to the keystore, then removes the plaintext copy',
        () async {
      SharedPreferences.setMockInitialValues(
          {'user_email': 'ada@example.com', 'session_token': ada});

      expect(await store.read(), ada, reason: 'still signed in');
      expect(keystore[key], ada);
      expect((await prefs()).getString('session_token'), isNull,
          reason: 'the plaintext copy is the exposure this closes');
      expect((await prefs()).getString('user_email'), 'ada@example.com');
    });

    test('a failed keystore write keeps the plaintext copy and the session, '
        'and the next start tries again', () async {
      SharedPreferences.setMockInitialValues(
          {'user_email': 'ada@example.com', 'session_token': ada});
      failWrites = true;

      expect(await store.read(), ada,
          reason: 'a keystore that refuses must never sign anyone out');
      expect((await prefs()).getString('session_token'), ada,
          reason: 'nothing proved the keystore holds it');
      expect(keystore, isEmpty);

      failWrites = false;
      restart();
      expect(await store.read(), ada);
      expect(keystore[key], ada);
      expect((await prefs()).getString('session_token'), isNull);
    });

    test('a write that read back wrong keeps the plaintext copy', () async {
      SharedPreferences.setMockInitialValues(
          {'user_email': 'ada@example.com', 'session_token': ada});
      dropWrites = true;

      expect(await store.read(), ada);
      expect((await prefs()).getString('session_token'), ada,
          reason: 'the plaintext goes only once the keystore is proved to '
              'hold the same token');
    });
  });

  group('signing in', () {
    test('writes only to the keystore', () async {
      SharedPreferences.setMockInitialValues({'user_email': 'ada@example.com'});

      expect(await store.write(ada), isTrue);

      expect(keystore[key], ada);
      expect((await prefs()).getString('session_token'), isNull);
      expect(await store.read(), ada);
      restart();
      expect(await store.read(), ada, reason: 'it outlives the process');
    });

    test('a keystore that refuses keeps the session for this run, in memory '
        'only, and never falls back to plaintext', () async {
      SharedPreferences.setMockInitialValues({'user_email': 'ada@example.com'});
      failWrites = true;

      expect(await store.write(ada), isFalse);

      expect(await store.read(), ada);
      expect((await prefs()).getString('session_token'), isNull);
    });

    test('a different account replaces the previous one', () async {
      SharedPreferences.setMockInitialValues(
          {'user_email': 'ada@example.com', 'session_token': ada});
      expect(await store.read(), ada);

      await (await prefs()).setString('user_email', 'bob@example.com');
      await store.write(bob);

      expect(await store.read(), bob);
      expect(keystore[key], bob);
      expect((await prefs()).getString('session_token'), isNull);
    });

    test("a failed write for another account leaves no trace of the previous "
        "account's token", () async {
      keystore[key] = ada;
      SharedPreferences.setMockInitialValues({'user_email': 'ada@example.com'});
      expect(await store.read(), ada);

      failWrites = true;
      await (await prefs()).setString('user_email', 'bob@example.com');
      await store.write(bob);

      expect(await store.read(), bob);
      expect(keystore.containsKey(key), isFalse,
          reason: "Ada's token must not be what Bob's next start reads");
    });

    test("a plaintext token naming another account is not migrated",
        () async {
      SharedPreferences.setMockInitialValues(
          {'user_email': 'bob@example.com', 'session_token': ada});

      expect(await store.read(), '');
      expect(keystore.containsKey(key), isFalse);
      expect((await prefs()).getString('session_token'), isNull);
    });

    test("a stored token naming another account is never handed out",
        () async {
      // Bob signed in, the keystore write and the delete both failed, and
      // the app restarted: Ada's token is still in the keystore.
      keystore[key] = ada;
      SharedPreferences.setMockInitialValues({'user_email': 'bob@example.com'});

      expect(await store.read(), '');
      expect(keystore.containsKey(key), isFalse);
    });
  });

  group('reading', () {
    test('a keystore read that fails is no proof of a signed-out phone',
        () async {
      keystore[key] = ada;
      SharedPreferences.setMockInitialValues({'user_email': 'ada@example.com'});
      failReads = true;

      await expectLater(
          store.read(), throwsA(isA<SessionTokenUnavailable>()));
      expect(keystore[key], ada, reason: 'nothing is cleared over it');

      failReads = false;
      expect(await store.read(), ada, reason: 'the next read tries again');
    });

    test('a load that fails after a sign-in stored a token returns that '
        'token', () async {
      SharedPreferences.setMockInitialValues({'user_email': 'bob@example.com'});
      failReads = true;

      final loading = store.read();
      await store.write(bob);

      expect(await loading, bob,
          reason: 'the token is known; the failed load says nothing of it');
    });

    test('the keystore is read once per process', () async {
      keystore[key] = ada;
      SharedPreferences.setMockInitialValues({'user_email': 'ada@example.com'});

      final reads = await Future.wait(List.generate(12, (_) => store.read()));
      expect(reads, everyElement(ada));
      await store.read();
      expect(calls.where((c) => c == 'read'), hasLength(1),
          reason: 'every request reads the token; the keystore is slow');
    });

    test('a sign-in during the first load wins over what the load found',
        () async {
      keystore[key] = ada;
      SharedPreferences.setMockInitialValues({'user_email': 'ada@example.com'});

      final loading = store.read();
      final writing = store.write(bob);
      await loading;
      await writing;

      expect(await store.read(), bob);
      expect(keystore[key], bob);
    });
  });

  group('a reinstall', () {
    test('finds no account in prefs, so a token the iOS keychain kept is '
        'deleted, not used', () async {
      // The Keychain survives an uninstall; NSUserDefaults does not.
      keystore[key] = ada;
      SharedPreferences.setMockInitialValues({});

      expect(await store.read(), '');
      expect(keystore.containsKey(key), isFalse);
    });

    test('a delete that fails still hands nothing out', () async {
      keystore[key] = ada;
      SharedPreferences.setMockInitialValues({});
      failDeletes = true;

      expect(await store.read(), '');
    });
  });

  group('signing out', () {
    test('clears both stores', () async {
      keystore[key] = ada;
      SharedPreferences.setMockInitialValues(
          {'user_email': 'ada@example.com', 'session_token': ada});
      failWrites = true; // the migration keeps the plaintext copy
      expect(await store.read(), ada);
      failWrites = false;

      await store.clear();

      expect(await store.read(), '');
      expect(keystore.containsKey(key), isFalse);
      expect((await prefs()).getString('session_token'), isNull);
    });

    test("leaves the passkey's own keystore entry alone", () async {
      keystore['goyo_passkey_token'] = ada;
      keystore[key] = ada;
      SharedPreferences.setMockInitialValues({'user_email': 'ada@example.com'});

      await store.clear();

      expect(keystore['goyo_passkey_token'], ada);
    });
  });

  group('refreshing', () {
    test('replaces the token it renewed', () async {
      keystore[key] = ada;
      SharedPreferences.setMockInitialValues({'user_email': 'ada@example.com'});
      final fresh = '$ada.fresh';

      expect(await store.replace(ada, fresh), isTrue);

      expect(await store.read(), fresh);
      expect(keystore[key], fresh);
    });

    test('leaves a token a sign-in stored meanwhile', () async {
      keystore[key] = ada;
      SharedPreferences.setMockInitialValues({'user_email': 'ada@example.com'});
      await store.write(bob);

      expect(await store.replace(ada, '$ada.fresh'), isFalse);
      expect(await store.read(), bob);
    });

    test('a failed keystore write keeps the old token stored', () async {
      keystore[key] = ada;
      SharedPreferences.setMockInitialValues({'user_email': 'ada@example.com'});
      expect(await store.read(), ada);
      failWrites = true;

      expect(await store.replace(ada, '$ada.fresh'), isTrue);

      expect(await store.read(), '$ada.fresh', reason: 'used for this run');
      expect(keystore[key], ada,
          reason: 'the old token is still valid; deleting it would sign the '
              'next start out');
    });
  });
}
