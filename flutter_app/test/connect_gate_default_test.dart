import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_app/services/connect_crypto.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';

/// "Lock my messages" used to start ON for everyone: a missing key in the
/// keystore read as on, and opening the Connect tab asked for a fingerprint
/// every time -- including from someone who had not made a traveller card
/// yet and had nothing to protect (owner report, 2026-10-21).
///
/// The gate is now three-state. A missing key, or a read that failed, is
/// UNDECIDED: still locked in memory, because that is the safe answer for a
/// lock, but nobody is prompted. The first profile lookup decides it once:
/// an account that already has a profile keeps the lock it always had, and
/// one that has none starts with it off. A choice already stored is never
/// overwritten, and a keystore that cannot be read is never written over.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const ada = 'ada@example.com';
  const gateKey = 'goyo_connect_gate_ada@example.com';
  final realStore = ConnectCrypto.store;

  /// What the keystore holds for Ada's gate right now.
  Future<String?> stored() => const FlutterSecureStorage().read(key: gateKey);

  /// Ada, bound fresh against a keystore holding [values].
  Future<void> bindWith(Map<String, String> values) async {
    FlutterSecureStorage.setMockInitialValues(values);
    // Unbind first: binding the account already bound is a no-op by design.
    await ConnectCrypto.bindAccount(null);
    await ConnectCrypto.bindAccount('ada@example.com');
  }

  tearDown(() async {
    ConnectCrypto.store = realStore;
    await ConnectCrypto.bindAccount(null);
  });

  group('undecided', () {
    test('a missing key stays locked, and is not a decision', () async {
      await bindWith({});
      expect(ConnectCrypto.gateDecided, isFalse);
      expect(
        ConnectCrypto.gateEnabled,
        isTrue,
        reason: 'undecided is locked in memory, the safe answer',
      );
      expect(ConnectCrypto.isUnlocked, isFalse);
      expect(await stored(), isNull, reason: 'binding writes nothing');
    });

    test('a stored choice is a decision, either way', () async {
      await bindWith({gateKey: '0'});
      expect(ConnectCrypto.gateDecided, isTrue);
      expect(ConnectCrypto.gateEnabled, isFalse);

      await bindWith({gateKey: '1'});
      expect(ConnectCrypto.gateDecided, isTrue);
      expect(ConnectCrypto.gateEnabled, isTrue);
    });

    test('switching accounts forgets the last one\'s decision', () async {
      await bindWith({gateKey: '0'});
      expect(ConnectCrypto.gateDecided, isTrue);
      await ConnectCrypto.bindAccount('grace@example.com');
      expect(ConnectCrypto.gateDecided, isFalse);
      expect(ConnectCrypto.gateEnabled, isTrue);
    });

    test('switching the lock by hand is a decision', () async {
      await bindWith({});
      expect(await ConnectCrypto.setGateEnabled(false), isTrue);
      expect(ConnectCrypto.gateDecided, isTrue);
      expect(await stored(), '0');
    });
  });

  group('settleGateDefault', () {
    test('no profile: the lock starts off, and nobody is asked', () async {
      await bindWith({});
      final prompt = await ConnectCrypto.settleGateDefault(
        email: ada,
        hasProfile: false,
      );
      expect(prompt, isFalse);
      expect(await stored(), '0');
      expect(ConnectCrypto.gateDecided, isTrue);
      expect(ConnectCrypto.gateEnabled, isFalse);
      expect(ConnectCrypto.isUnlocked, isTrue);
    });

    test('a profile: the lock it always had stays on, asked once', () async {
      await bindWith({});
      final prompt = await ConnectCrypto.settleGateDefault(
        email: ada,
        hasProfile: true,
      );
      expect(prompt, isTrue, reason: 'the caller asks, once');
      expect(await stored(), '1');
      expect(ConnectCrypto.gateDecided, isTrue);
      expect(ConnectCrypto.gateEnabled, isTrue);
      expect(
        await ConnectCrypto.settleGateDefault(email: ada, hasProfile: true),
        isFalse,
        reason: 'decided now, so a second lookup asks nobody',
      );
    });

    test('a stored "off" is never overwritten', () async {
      await bindWith({gateKey: '0'});
      expect(
        await ConnectCrypto.settleGateDefault(email: ada, hasProfile: true),
        isFalse,
      );
      expect(await stored(), '0');
      expect(ConnectCrypto.gateEnabled, isFalse);
    });

    test('a stored "on" is never overwritten', () async {
      await bindWith({gateKey: '1'});
      expect(
        await ConnectCrypto.settleGateDefault(email: ada, hasProfile: false),
        isFalse,
      );
      expect(await stored(), '1');
      expect(ConnectCrypto.gateEnabled, isTrue);
    });

    test('a keystore that will not read is never written over', () async {
      final store = _ThrowingReads();
      ConnectCrypto.store = store;
      await ConnectCrypto.bindAccount(null);
      await ConnectCrypto.bindAccount('ada@example.com');
      expect(ConnectCrypto.gateDecided, isFalse);
      expect(ConnectCrypto.gateEnabled, isTrue);

      await ConnectCrypto.settleGateDefault(email: ada, hasProfile: true);
      expect(
        ConnectCrypto.gateEnabled,
        isTrue,
        reason: 'what is stored may be either answer: stay locked',
      );
      expect(ConnectCrypto.isUnlocked, isFalse);
      expect(
        store.writes,
        isEmpty,
        reason: 'a real stored choice may sit behind the failed read',
      );
    });

    test('nor is it written over for an account with no profile', () async {
      final store = _ThrowingReads();
      ConnectCrypto.store = store;
      await ConnectCrypto.bindAccount(null);
      await ConnectCrypto.bindAccount('ada@example.com');

      expect(
        await ConnectCrypto.settleGateDefault(email: ada, hasProfile: false),
        isFalse,
      );
      expect(
        ConnectCrypto.gateEnabled,
        isFalse,
        reason: 'memory only: no profile means nothing to lock',
      );
      expect(store.writes, isEmpty);
    });
    test("a lookup about another account decides nothing", () async {
      // Ada's lookup, still in flight across a sign-out and Grace's sign-in.
      await bindWith({});
      await ConnectCrypto.bindAccount('grace@example.com');
      expect(
        await ConnectCrypto.settleGateDefault(email: ada, hasProfile: false),
        isFalse,
      );
      expect(ConnectCrypto.gateDecided, isFalse);
      expect(
        await const FlutterSecureStorage().read(
          key: 'goyo_connect_gate_grace@example.com',
        ),
        isNull,
      );
    });
  });

  group('wiring', () {
    String source(String path) =>
        File(path).readAsStringSync().replaceAll('\r\n', '\n');

    String slice(String src, String from, String to) {
      final start = src.indexOf(from);
      expect(start, isNonNegative, reason: '$from not found');
      final end = src.indexOf(to, start + from.length);
      expect(end, isNonNegative, reason: '$to not found after $from');
      return src.substring(start, end);
    }

    test('the Connect door asks nobody while the gate is undecided', () {
      final body = slice(
        source('lib/main.dart'),
        'void _challengeForConnect() {',
        '\n  }\n',
      );
      final bind = body.indexOf('ConnectCrypto.bindAccount(');
      final decided = body.indexOf('ConnectCrypto.gateDecided');
      final unlock = body.indexOf('ConnectCrypto.unlock(');
      expect(bind, isNonNegative);
      expect(
        decided,
        greaterThan(bind),
        reason: 'only the bind can tell whether it is decided',
      );
      expect(
        unlock,
        greaterThan(decided),
        reason: 'checked before anything prompts',
      );
    });

    test('the profile lookup settles the gate on a real answer only', () {
      final body = slice(
        source('lib/connect_page.dart'),
        'Future<void> _fetchMyProfile() async {',
        '\n  }\n',
      );
      final ok = body.indexOf('res.statusCode == 200');
      final missing = body.indexOf('res.statusCode == 404');
      final yes = body.indexOf('hasProfile: true)');
      final no = body.indexOf('hasProfile: false)');
      expect(yes, greaterThan(ok));
      expect(yes, lessThan(missing), reason: 'in the 200 branch');
      expect(no, greaterThan(missing), reason: 'in the 404 branch');
      expect(
        'settleGateDefault'.allMatches(body).length,
        2,
        reason: 'a failed lookup decides nothing',
      );
    });

    test('the create form has no lock switch', () {
      final src = source('lib/connect_page.dart');
      final row = src.indexOf("Text('Lock my messages'");
      expect(row, isNonNegative);
      final before = src.substring(row - 900, row);
      expect(
        before,
        contains('if (widget.existing != null)'),
        reason: 'nothing to lock until the card exists',
      );
    });
  });
}

/// A keystore whose reads fail, recording what is written to it.
///
/// The mock storage cannot throw, and a failed read is exactly the case where
/// a write would destroy a real choice the read could not see.
class _ThrowingReads implements FlutterSecureStorage {
  final List<String> writes = [];

  @override
  dynamic noSuchMethod(Invocation invocation) {
    final key = invocation.namedArguments[#key];
    switch (invocation.memberName) {
      case #read:
        return Future<String?>.error(
          PlatformException(code: 'keystore', message: 'unreadable'),
        );
      case #write:
        writes.add('$key=${invocation.namedArguments[#value]}');
        return Future<void>.value();
      case #delete:
        return Future<void>.value();
    }
    return super.noSuchMethod(invocation);
  }
}
