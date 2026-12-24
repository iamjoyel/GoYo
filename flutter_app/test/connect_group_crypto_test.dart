import 'dart:async';
import 'dart:convert';

import 'package:flutter_app/groups/group_api.dart';
import 'package:flutter_app/services/connect_crypto.dart';
import 'package:flutter_app/services/secure_http.dart' as http;
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/testing.dart';

/// A group's words are only ever sealed. So where a one-to-one chat may answer
/// "no key", these throw, and nothing can take that for "send it as it is".
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const cacheKey = 'goyo_group_keys_ada@example.com';
  final locked = throwsA(isA<ConnectLockedException>());

  String keyFor(int seed) =>
      base64Encode(List<int>.generate(32, (i) => (i * 7 + seed) % 256));

  /// {version: key} as the server would answer now, for every group, or an
  /// error to throw. And which groups were asked about.
  late Object server;
  late List<String> asked;

  Future<void> signIn(String account, {bool gate = true}) async {
    await ConnectCrypto.bindAccount(account);
    await ConnectCrypto.setGateEnabled(gate);
    await ConnectCrypto.unlock();
  }

  setUp(() async {
    asked = [];
    server = {1: keyFor(1)};
    GroupApi.client = MockClient((request) async {
      asked.add(request.url.pathSegments[3]);
      final now = server;
      if (now is! Map<int, String>) throw now;
      return http.Response(
          json.encode({
            'version': now.keys.last,
            'keys': {for (final e in now.entries) '${e.key}': e.value},
          }),
          200);
    });
    FlutterSecureStorage.setMockInitialValues({});
    await ConnectCrypto.bindAccount(null);
    await signIn('ada@example.com');
  });

  test('words survive the round trip, and only sealed', () async {
    final sealed = await ConnectCrypto.encryptGroup('g-1', 'castle at 6 🏰');
    expect(sealed.keyVersion, 1);
    expect(utf8.decode(base64Decode(sealed.text), allowMalformed: true),
        isNot(contains('castle')));
    expect(await ConnectCrypto.decryptGroup('g-1', 1, sealed.text),
        'castle at 6 🏰');
    expect(asked, ['g-1'], reason: 'the key is asked for once');
  });

  test('what does not open is null, and is not asked about again', () async {
    final sealed = await ConnectCrypto.encryptGroup('g-1', 'hello');
    server = {1: keyFor(2)};
    expect(await ConnectCrypto.decryptGroup('g-2', 1, sealed.text), isNull);
    for (final blob in ['', 'AA==', 'not base64', '@@@@']) {
      expect(await ConnectCrypto.decryptGroup('g-1', 1, blob), isNull);
    }
    server = {3: keyFor(3)};
    asked.clear();
    for (var i = 0; i < 3; i++) {
      expect(await ConnectCrypto.decryptGroup('g-3', 2, sealed.text), isNull);
    }
    expect(asked, ['g-3']);
  });

  test('a message with a newer key fetches it, once for all of them', () async {
    await ConnectCrypto.encryptGroup('g-1', 'warm');
    server = {1: keyFor(1), 2: keyFor(9)};
    await ConnectCrypto.refreshGroupKey('g-1');
    final sealed = await ConnectCrypto.encryptGroup('g-1', 'after they left');
    expect(sealed.keyVersion, 2);
    // Another phone of theirs, which still knows the first one only.
    FlutterSecureStorage.setMockInitialValues({
      cacheKey: json.encode({
        'g-1': {'version': 1, 'keys': {'1': keyFor(1)}},
      }),
    });
    ConnectCrypto.lock();
    await ConnectCrypto.unlock();
    asked.clear();
    final read = await Future.wait([
      for (var i = 0; i < 5; i++)
        ConnectCrypto.decryptGroup('g-1', 2, sealed.text),
    ]);
    expect(read, List.filled(5, 'after they left'));
    expect(asked, ['g-1']);
  });

  test('words are sealed with the old key until somebody asks again', () async {
    await ConnectCrypto.encryptGroup('g-1', 'warm');
    server = {1: keyFor(1), 2: keyFor(9)};
    expect((await ConnectCrypto.encryptGroup('g-1', 'x')).keyVersion, 1);
    await ConnectCrypto.refreshGroupKey('g-1');
    expect((await ConnectCrypto.encryptGroup('g-1', 'x')).keyVersion, 2);
  });

  test('with no key there is nothing to send, and it says why', () async {
    server = http.ClientException('no signal');
    final offline = throwsA(isA<GroupFailure>()
        .having((f) => f.offline, 'offline', isTrue));
    await expectLater(ConnectCrypto.encryptGroup('g-1', 'hello'), offline);
    await expectLater(ConnectCrypto.decryptGroup('g-1', 1, 'AA=='), offline);
    // It was the signal and not the group: the next try is a real one.
    server = {1: keyFor(1)};
    expect((await ConnectCrypto.encryptGroup('g-1', 'hello')).keyVersion, 1);
    // A key that is none is not used either.
    server = {1: base64Encode([1, 2, 3])};
    await expectLater(ConnectCrypto.encryptGroup('g-2', 'hello'),
        throwsA(isA<GroupFailure>()));
  });

  test('locked, it neither reads, writes nor asks', () async {
    final sealed = await ConnectCrypto.encryptGroup('g-1', 'hello');
    ConnectCrypto.lock();
    asked.clear();
    await expectLater(ConnectCrypto.encryptGroup('g-1', 'hello'), locked);
    await expectLater(ConnectCrypto.decryptGroup('g-1', 1, sealed.text), locked);
    await expectLater(ConnectCrypto.refreshGroupKey('g-1'), locked);
    expect(asked, isEmpty);
  });

  test('after a lock the keystore has it, with no signal needed', () async {
    final sealed = await ConnectCrypto.encryptGroup('g-1', 'hello');
    await pumpEventQueue();
    ConnectCrypto.lock();
    await ConnectCrypto.unlock();
    server = http.ClientException('no signal');
    expect(await ConnectCrypto.decryptGroup('g-1', 1, sealed.text), 'hello');
  });

  test('a second group does not push the first out of the keystore', () async {
    await ConnectCrypto.encryptGroup('g-1', 'hello');
    await pumpEventQueue();
    ConnectCrypto.lock();
    await ConnectCrypto.unlock();
    await ConnectCrypto.encryptGroup('g-2', 'hello');
    await pumpEventQueue();
    final kept = json.decode((await ConnectCrypto.store.read(key: cacheKey))!);
    expect((kept as Map).keys, unorderedEquals(['g-1', 'g-2']));
  });

  test('a keystore holding nonsense is no reason to stop', () async {
    for (final odd in ['x', '[]', '{"g-1": 1}', '{"g-1": {"version": "1"}}',
      '{"g-1": {"version": 1, "keys": {"1": 2, "x": "y", "1.5": ""}}}']) {
      FlutterSecureStorage.setMockInitialValues({cacheKey: odd});
      ConnectCrypto.lock();
      await ConnectCrypto.unlock();
      expect((await ConnectCrypto.encryptGroup('g-1', 'hello')).keyVersion, 1,
          reason: odd);
    }
  });

  test('signing out deletes them all, also those not opened since a lock',
      () async {
    await ConnectCrypto.encryptGroup('g-1', 'hello');
    await pumpEventQueue();
    expect(await ConnectCrypto.store.read(key: cacheKey), isNotNull);
    ConnectCrypto.lock();
    await ConnectCrypto.forgetCachedKeys();
    expect(await ConnectCrypto.store.read(key: cacheKey), isNull);
  });

  test('the next account asks for its own', () async {
    final sealed = await ConnectCrypto.encryptGroup('g-1', 'hello');
    await pumpEventQueue();
    server = {1: keyFor(5)};
    asked.clear();
    await signIn('bob@example.com');
    expect(await ConnectCrypto.decryptGroup('g-1', 1, sealed.text), isNull);
    expect(asked, ['g-1']);
  });

  test('a key that arrives after a lock or a sign-out is not kept', () async {
    for (final leave in [
      () async => ConnectCrypto.lock(),
      ConnectCrypto.forgetCachedKeys,
      () => ConnectCrypto.bindAccount('bob@example.com'),
    ]) {
      await signIn('ada@example.com');
      final answer = Completer<http.Response>();
      GroupApi.client = MockClient((_) => answer.future);
      final waiting = ConnectCrypto.decryptGroup('g-9', 1, 'AA==');
      final refused = expectLater(waiting, locked);
      await pumpEventQueue();
      await leave();
      answer.complete(http.Response(
          json.encode({'version': 1, 'keys': {'1': keyFor(1)}}), 200));
      await refused;
      await pumpEventQueue();
      for (final account in ['ada', 'bob']) {
        expect(await ConnectCrypto.store
            .read(key: 'goyo_group_keys_$account@example.com'), isNull);
      }
    }
  });
}
