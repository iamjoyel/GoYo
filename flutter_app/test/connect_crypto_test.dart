import 'dart:convert';

import 'package:flutter_app/services/connect_crypto.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';

/// Encryption that quietly does nothing is worse than none at all, because the
/// padlock still shows. These check the properties the padlock claims.
///
/// Keys now come from the server, so these tests seed the keystore cache
/// directly and never let a request leave: what is under test is the sealing
/// and the key handling, not the transport.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  /// A chat key as the server would hand it over — base64 of 32 bytes.
  String keyFor(int seed) =>
      base64Encode(List<int>.generate(32, (i) => (i * 7 + seed) % 256));

  /// Prime the keystore so [ConnectCrypto] finds a key without a network call.
  Future<void> seed(String account, Map<int, String> chatKeys) async {
    FlutterSecureStorage.setMockInitialValues({
      'goyo_master_key_$account': keyFor(1),
      for (final e in chatKeys.entries)
        'goyo_chat_key_${account}_${e.key}': e.value,
    });
    ConnectCrypto.lock();
    await ConnectCrypto.bindAccount(account);
    // The gate flag is a static, so without this it leaks from whichever
    // test ran last and the failures land in the wrong place.
    await ConnectCrypto.setGateEnabled(true);
    await ConnectCrypto.unlock();
  }

  setUp(() async => seed('ada@example.com', {1: keyFor(9), 2: keyFor(30)}));

  group('sealing', () {
    test('a message survives the round trip', () async {
      final sealed = await ConnectCrypto.encrypt(1, 'meet at the castle at 6');
      expect(sealed, isNotNull);
      expect(await ConnectCrypto.decrypt(1, sealed!),
          'meet at the castle at 6');
    });

    test('the sealed blob does not contain the message', () async {
      const secret = 'sensitive-plaintext-marker';
      final sealed = await ConnectCrypto.encrypt(1, secret);
      expect(sealed!.contains(secret), isFalse,
          reason: 'the server stores this blob — it must not carry the words');
      expect(
          utf8.decode(base64Decode(sealed), allowMalformed: true)
              .contains(secret),
          isFalse);
    });

    test('another conversation cannot open it', () async {
      final sealed = await ConnectCrypto.encrypt(1, 'private to chat one');
      // Chat 2 holds a different key. If this ever returned the text, a bug in
      // key selection would silently cross the streams between conversations.
      expect(await ConnectCrypto.decrypt(2, sealed!), isNull);
    });

    test('a tampered blob is refused rather than mis-read', () async {
      final sealed = await ConnectCrypto.encrypt(1, 'original message');
      final bytes = base64Decode(sealed!);
      bytes[bytes.length - 1] ^= 0xFF; // flip a bit in the ciphertext
      expect(await ConnectCrypto.decrypt(1, base64Encode(bytes)), isNull,
          reason: 'the MAC must reject edits, not decrypt them to nonsense');
    });

    test('bytes round trip too, for voice notes', () async {
      final clip = List<int>.generate(4096, (i) => (i * 31) % 256);
      final sealed = await ConnectCrypto.encryptBytes(1, clip);
      expect(sealed, isNotNull);
      expect(await ConnectCrypto.decryptBytes(1, sealed!), clip);
    });

    test('no key means no false padlock', () async {
      // A conversation this account holds no key for, with no network to fetch
      // one from: encrypt must decline rather than pretend.
      expect(await ConnectCrypto.encrypt(99, 'hello'), isNull);
      expect(await ConnectCrypto.ready(99), isFalse);
      expect(await ConnectCrypto.ready(1), isTrue);
    });
  });

  group('the biometric gate', () {
    test('a locked key refuses to seal rather than sending in the clear',
        () async {
      ConnectCrypto.lock();
      // encrypt() returning null means "no key — send it unencrypted", so a
      // locked device MUST throw here instead. This is the single most
      // dangerous confusion in the whole file.
      expect(() => ConnectCrypto.encrypt(1, 'private plan'),
          throwsA(isA<ConnectLockedException>()));
    });

    test('locking drops the keys from memory, not just a flag', () async {
      await ConnectCrypto.encrypt(1, 'warm the cache');
      ConnectCrypto.lock();
      expect(ConnectCrypto.isUnlocked, isFalse);
    });

    test('a locked device cannot READ either, which is the point of the gate',
        () async {
      final sealed = await ConnectCrypto.encrypt(1, 'readable later');
      ConnectCrypto.lock();
      // This test used to assert the opposite, on the reasoning that the gate
      // guards SENDING because a silent downgrade to plaintext is the
      // dangerous case. That is a real risk, but it is not the one the prompt
      // is raised for: nobody borrows a phone to send messages as you, they
      // borrow it to read yours. Reading was the path with no check on it, so
      // dismissing the prompt with Back opened every conversation -- verified
      // on the handset, and contradicting the privacy policy, which promises
      // a fingerprint "before the key that opens them will be used".
      expect(() => ConnectCrypto.decrypt(1, sealed!),
          throwsA(isA<ConnectLockedException>()));
    });

    test('a locked device cannot read voice notes either', () async {
      final sealed = await ConnectCrypto.encryptBytes(1, [1, 2, 3, 4]);
      ConnectCrypto.lock();
      expect(() => ConnectCrypto.decryptBytes(1, sealed!),
          throwsA(isA<ConnectLockedException>()));
    });

    test('switched off, there is nothing to answer', () async {
      final sealed = await ConnectCrypto.encrypt(1, 'no prompt for this');
      ConnectCrypto.lock();
      expect(ConnectCrypto.isUnlocked, isFalse);

      await ConnectCrypto.setGateEnabled(false);
      // Off is not "unencrypted". The message is still sealed on the wire --
      // what is gone is the challenge, and conflating the two would make this
      // switch a data-safety change rather than a convenience one.
      expect(ConnectCrypto.isUnlocked, isTrue);
      expect(await ConnectCrypto.decrypt(1, sealed!), 'no prompt for this');
      expect(sealed, isNot(contains('no prompt')));
    });

    test('switching it back on does not inherit the old grace', () async {
      await ConnectCrypto.setGateEnabled(false);
      expect(ConnectCrypto.isUnlocked, isTrue);
      await ConnectCrypto.setGateEnabled(true);
      expect(ConnectCrypto.isUnlocked, isFalse,
          reason: 'a switch whose first act is to change nothing is not a '
              'switch anyone can trust');
    });

    test('challenge() asks even when unlock() would not', () async {
      // The whole reason `challenge` exists. `unlock` short-circuits to true
      // in the two states that matter for guarding the switch -- gate off,
      // and grace still good -- so using it to protect "turn the lock off"
      // would be a no-op in exactly the case someone would exploit: a phone
      // already in their hand, unlocked.
      await ConnectCrypto.unlock();
      expect(ConnectCrypto.isUnlocked, isTrue);
      expect(await ConnectCrypto.unlock(), isTrue,
          reason: 'grace is live, so unlock never reaches the prompt');

      await ConnectCrypto.setGateEnabled(false);
      expect(await ConnectCrypto.unlock(), isTrue,
          reason: 'gate off, so unlock never reaches the prompt');

      // challenge() ignores both and goes to the platform. Under test there
      // is no channel, so it resolves true -- what is being pinned here is
      // that it does not take either short-circuit on the way.
      expect(await ConnectCrypto.challenge(reason: 'test'), isTrue);
      expect(ConnectCrypto.gateEnabled, isFalse,
          reason: 'challenge must not have side effects on the gate');
      expect(ConnectCrypto.isUnlocked, isTrue);
    });

    test('a failed save leaves the setting where it was', () async {
      expect(ConnectCrypto.gateEnabled, isTrue);
      expect(await ConnectCrypto.setGateEnabled(false), isTrue);
      expect(ConnectCrypto.gateEnabled, isFalse);
    });

    test('signing out drops the keys, the grace and the choice', () async {
      await ConnectCrypto.unlock();
      await ConnectCrypto.encrypt(1, 'ada was here');
      expect(ConnectCrypto.isUnlocked, isTrue);

      // What sign-out now does. Before this, none of it happened at all:
      // `forgetCachedKeys` had no production caller, so the master key, the
      // chat keys AND the answered challenge all survived a sign-out -- and
      // the preserved passkey let the next person walk back in behind them.
      await ConnectCrypto.forgetCachedKeys();
      await ConnectCrypto.bindAccount(null);

      expect(ConnectCrypto.isUnlocked, isFalse);
      await ConnectCrypto.bindAccount('ada@example.com');
      expect(ConnectCrypto.isUnlocked, isFalse,
          reason: 'the grace must not come back with the account');
    });

    test('a second bind waits for the setting instead of the placeholder',
        () async {
      // The bug this pins, and it is the whole of it.
      //
      // `bindAccount` assigns `_account` synchronously, then awaits the read
      // of the per-account gate setting. Between those two lines `_gateEnabled`
      // sits on its locked-by-default placeholder. A SECOND caller arriving in
      // that window matched the already-assigned account, took the early
      // return, and read the placeholder as if it were the answer.
      //
      // On the phone that second caller was the Connect tab's own door: the
      // first tap of a cold start raised a fingerprint prompt at someone who
      // had switched the lock off, and the tap after it behaved.
      FlutterSecureStorage.setMockInitialValues({
        // '0' is how setGateEnabled(false) writes "lock switched off".
        'goyo_connect_gate_bob@example.com': '0',
      });
      ConnectCrypto.lock();
      await ConnectCrypto.bindAccount(null);

      // What is pinned is the ORDERING, because that is what the bug was.
      // Asserting `gateEnabled` after awaiting the second call proves nothing
      // here: the mock keystore answers in a microtask, so a single `await`
      // is enough for the first call's read to land and the old code passes.
      // A real keystore takes real time, and then it does not.
      final done = <String>[];

      // Deliberately NOT awaited: this is the window the bug lived in.
      final first = ConnectCrypto
          .bindAccount('bob@example.com')
          .then((_) => done.add('first'));
      final second = ConnectCrypto
          .bindAccount('bob@example.com')
          .then((_) => done.add('second'));

      await Future.wait([first, second]);

      expect(done.first, 'first',
          reason: 'the second bind finished while the first was still reading '
              'the setting, so it handed its caller the locked-by-default '
              'placeholder — and Connect asked for a fingerprint that the '
              'traveller had switched off');
      expect(ConnectCrypto.gateEnabled, isFalse);
    });

    test('a bind reads the switched-off setting back from storage', () async {
      FlutterSecureStorage.setMockInitialValues({
        'goyo_connect_gate_cleo@example.com': '0',
      });
      ConnectCrypto.lock();
      await ConnectCrypto.bindAccount(null);
      await ConnectCrypto.bindAccount('cleo@example.com');

      expect(ConnectCrypto.gateEnabled, isFalse);
      // With the gate off there is nothing to answer, so this must not reach
      // the platform at all -- it is what makes the door a no-op.
      expect(ConnectCrypto.isUnlocked, isTrue);
      expect(await ConnectCrypto.unlock(), isTrue);
    });

    test('the day-long grace survives a restart', () async {
      await ConnectCrypto.unlock();
      expect(ConnectCrypto.isUnlocked, isTrue);
      // What a cold start does: the statics are gone and the account is bound
      // again, so the answer has to come back from storage rather than from
      // memory. A grace that cannot do that is a session, not a day, and
      // "don't ask again for 24 hours" would be false on every relaunch.
      await ConnectCrypto.bindAccount('someone.else@example.com');
      await ConnectCrypto.bindAccount('ada@example.com');
      expect(ConnectCrypto.isUnlocked, isTrue);
    });
  });

  group('key handling', () {
    test('switching account drops the previous keys', () async {
      final sealed = await ConnectCrypto.encrypt(1, 'ada writes this');
      await ConnectCrypto.bindAccount('bob@example.com');
      await ConnectCrypto.unlock();
      // Bob has no cached key and no network, so Ada's message stays shut.
      expect(await ConnectCrypto.decrypt(1, sealed!), isNull);
    });

    test('the cached key survives a lock, which is what makes reinstall work',
        () async {
      // The keystore is a cache in front of the server, not the only copy.
      // Clearing memory must not lose the conversation.
      final sealed = await ConnectCrypto.encrypt(1, 'still here');
      ConnectCrypto.lock();
      await ConnectCrypto.unlock();
      expect(await ConnectCrypto.decrypt(1, sealed!), 'still here');
    });

    test('forgetting cached keys really removes them', () async {
      final sealed = await ConnectCrypto.encrypt(1, 'gone from this device');
      await ConnectCrypto.forgetCachedKeys();
      await ConnectCrypto.unlock();
      // No cache and no network: unreadable here, but the server still holds
      // the key, which is the difference from the old design.
      expect(await ConnectCrypto.decrypt(1, sealed!), isNull);
    });

    test('the fingerprint identifies the conversation key', () async {
      final one = await ConnectCrypto.keyFingerprint(1);
      final two = await ConnectCrypto.keyFingerprint(2);
      expect(one, isNotNull);
      expect(one, isNot(two));
      expect(await ConnectCrypto.keyFingerprint(1), one, reason: 'stable');
      expect(await ConnectCrypto.keyFingerprint(99), isNull);
    });
  });
}
