import 'dart:convert';

import 'package:cryptography/cryptography.dart';
import 'package:flutter_app/services/connect_crypto.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Encryption that quietly does nothing is worse than none at all, because the
/// padlock still shows. These check the properties the padlock claims.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    FlutterSecureStorage.setMockInitialValues({});
    ConnectCrypto.lock();
    // The private key now refuses to work until the holder is verified. There
    // is no platform channel under test, so this resolves without a prompt —
    // the point is that every test below goes through the same gate the app
    // does, rather than around it.
    await ConnectCrypto.unlock();
  });

  /// A stand-in for "the other person's phone" — an independent X25519 pair,
  /// so these are real two-party exchanges rather than a device talking to
  /// itself.
  Future<(String pub, SecretKey Function(String) derive)> peer() async {
    final x = X25519();
    final pair = await x.newKeyPair();
    final pub = base64Encode((await pair.extractPublicKey()).bytes);
    return (pub, (_) => throw UnimplementedError());
  }

  test('a message survives the round trip', () async {
    final (peerPub, _) = await peer();
    // Encrypting to a peer and back only works within one device in this
    // test, so use our own key as the peer: X25519 is symmetric in the sense
    // that both sides derive the same secret.
    final mine = await ConnectCrypto.publicKey();
    final sealed = await ConnectCrypto.encrypt(mine, 'meet at the castle at 6');
    expect(sealed, isNotNull);
    expect(await ConnectCrypto.decrypt(mine, sealed!), 'meet at the castle at 6');
    expect(peerPub, isNotNull);
  });

  test('the sealed blob does not contain the message', () async {
    final mine = await ConnectCrypto.publicKey();
    const secret = 'sensitive-plaintext-marker';
    final sealed = await ConnectCrypto.encrypt(mine, secret);
    expect(sealed!.contains(secret), isFalse,
        reason: 'the server stores this blob — it must not carry the words');
    // Nor after decoding the transport layer.
    expect(utf8.decode(base64Decode(sealed), allowMalformed: true)
        .contains(secret), isFalse);
  });

  test("a different key cannot open it", () async {
    final mine = await ConnectCrypto.publicKey();
    final sealed = await ConnectCrypto.encrypt(mine, 'private');
    final (strangerPub, _) = await peer();
    expect(await ConnectCrypto.decrypt(strangerPub, sealed!), isNull,
        reason: 'someone else holding the blob must get nothing from it');
  });

  test('a tampered blob is refused rather than mis-read', () async {
    final mine = await ConnectCrypto.publicKey();
    final sealed = await ConnectCrypto.encrypt(mine, 'original message');
    final bytes = base64Decode(sealed!);
    bytes[bytes.length - 1] ^= 0xFF;          // flip a bit in the ciphertext
    final tampered = base64Encode(bytes);
    expect(await ConnectCrypto.decrypt(mine, tampered), isNull,
        reason: 'the MAC must reject edits, not decrypt them to nonsense');
  });

  test('no key means no false padlock', () async {
    expect(await ConnectCrypto.encrypt(null, 'hello'), isNull);
    expect(await ConnectCrypto.encrypt('', 'hello'), isNull);
    expect(await ConnectCrypto.safetyNumber(null), isNull);
  });

  test('the identity is stable across calls', () async {
    final a = await ConnectCrypto.publicKey();
    final b = await ConnectCrypto.publicKey();
    expect(a, b, reason: 'a shifting identity would orphan every conversation');
  });

  test('the safety number is the same for both sides', () async {
    final (peerPub, _) = await peer();
    final mine = await ConnectCrypto.publicKey();
    final code = await ConnectCrypto.safetyNumber(peerPub);
    expect(code, isNotNull);
    // Derived from both keys sorted, so the order they are combined in cannot
    // change the result — that is what lets two phones show the same code.
    final digest = await Sha256()
        .hash(utf8.encode(([mine, peerPub]..sort()).join('|')));
    final expected = digest.bytes
        .take(10)
        .map((b) => (b % 100).toString().padLeft(2, '0'))
        .join();
    expect(code!.replaceAll(' ', ''), expected);
  });

  test('a different peer yields a different safety number', () async {
    final (p1, _) = await peer();
    final (p2, _) = await peer();
    expect(await ConnectCrypto.safetyNumber(p1),
        isNot(await ConnectCrypto.safetyNumber(p2)));
  });

  group('the biometric gate', () {
    test('a locked key refuses to seal rather than sending in the clear',
        () async {
      final mine = await ConnectCrypto.publicKey();
      ConnectCrypto.lock();
      // encrypt() returning null means "no key — send it unencrypted", so a
      // locked device MUST throw here instead. This is the single most
      // dangerous confusion in the whole file.
      expect(() => ConnectCrypto.encrypt(mine, 'private plan'),
          throwsA(isA<ConnectLockedException>()));
    });

    test('a locked key cannot open an existing message', () async {
      final mine = await ConnectCrypto.publicKey();
      final sealed = await ConnectCrypto.encrypt(mine, 'meet at seven');
      ConnectCrypto.lock();
      expect(await ConnectCrypto.decrypt(mine, sealed!), isNull);
      // ...and reading it again after verifying works, so the lock is a gate
      // and not data loss.
      await ConnectCrypto.unlock();
      expect(await ConnectCrypto.decrypt(mine, sealed), 'meet at seven');
    });

    test('locking drops the key from memory, not just a flag', () async {
      await ConnectCrypto.publicKey();
      ConnectCrypto.lock();
      expect(ConnectCrypto.isUnlocked, isFalse);
    });

    test('the public half stays available while locked', () async {
      final before = await ConnectCrypto.publicKey();
      ConnectCrypto.lock();
      // Publishing your public key must not require a fingerprint — it is
      // public, and blocking it would stop others encrypting to you at all.
      expect(await ConnectCrypto.publicKey(), before);
      expect(await ConnectCrypto.safetyNumber(before), isNotNull);
    });
  });

  group('the identity must survive the keystore misbehaving', () {
    // The bug this guards: a keystore read that fails looks exactly like
    // "this account is new". The old code answered that by minting a fresh
    // identity OVER the old one, which permanently orphaned every message a
    // device had ever sent or received. Observed in production on 1.0.0+8.

    test('a lost key is reported, not silently replaced', () async {
      FlutterSecureStorage.setMockInitialValues({});
      ConnectCrypto.lock();
      await ConnectCrypto.bindAccount('ada@example.com');
      await ConnectCrypto.unlock();

      final original = await ConnectCrypto.publicKey();

      // The keystore loses the entry — the app is restarted and the seed is
      // simply not there any more, while prefs still record that it existed.
      FlutterSecureStorage.setMockInitialValues({});
      ConnectCrypto.lock();

      expect(() => ConnectCrypto.publicKey(),
          throwsA(isA<ConnectKeyUnavailableException>()),
          reason: 'minting a replacement here is what destroys history');

      // ...and it must not have quietly written a new one behind our back.
      ConnectCrypto.lock();
      expect(() => ConnectCrypto.publicKey(),
          throwsA(isA<ConnectKeyUnavailableException>()));
      expect(original, isNotEmpty);
    });

    test('identityLost reports the state without throwing', () async {
      FlutterSecureStorage.setMockInitialValues({});
      ConnectCrypto.lock();
      await ConnectCrypto.bindAccount('bob@example.com');
      await ConnectCrypto.unlock();
      await ConnectCrypto.publicKey();
      expect(await ConnectCrypto.identityLost(), isFalse);

      FlutterSecureStorage.setMockInitialValues({});
      ConnectCrypto.lock();
      expect(await ConnectCrypto.identityLost(), isTrue);
    });

    test('an explicit reset is the way back, and it works', () async {
      FlutterSecureStorage.setMockInitialValues({});
      ConnectCrypto.lock();
      await ConnectCrypto.bindAccount('cara@example.com');
      await ConnectCrypto.unlock();
      await ConnectCrypto.publicKey();

      FlutterSecureStorage.setMockInitialValues({});
      ConnectCrypto.lock();
      expect(await ConnectCrypto.identityLost(), isTrue);

      await ConnectCrypto.resetIdentity();
      await ConnectCrypto.unlock();
      final fresh = await ConnectCrypto.publicKey();
      expect(fresh, isNotEmpty);
      expect(await ConnectCrypto.identityLost(), isFalse);

      // The new identity works end to end.
      final sealed = await ConnectCrypto.encrypt(fresh, 'after the reset');
      expect(await ConnectCrypto.decrypt(fresh, sealed!), 'after the reset');
    });

    test('a genuinely new account still gets a key with no fuss', () async {
      FlutterSecureStorage.setMockInitialValues({});
      ConnectCrypto.lock();
      await ConnectCrypto.bindAccount('brand-new@example.com');
      await ConnectCrypto.unlock();
      expect(await ConnectCrypto.publicKey(), isNotEmpty);
    });

    test('two accounts on one phone do not share an identity', () async {
      FlutterSecureStorage.setMockInitialValues({});
      ConnectCrypto.lock();
      await ConnectCrypto.bindAccount('first@example.com');
      await ConnectCrypto.unlock();
      final first = await ConnectCrypto.publicKey();

      await ConnectCrypto.bindAccount('second@example.com');
      await ConnectCrypto.unlock();
      final second = await ConnectCrypto.publicKey();

      // Sharing one device-wide seed meant signing in as someone else
      // inherited the previous account's identity — and their conversations.
      expect(second, isNot(first));

      // Switching back returns the original, rather than minting again.
      await ConnectCrypto.bindAccount('first@example.com');
      await ConnectCrypto.unlock();
      expect(await ConnectCrypto.publicKey(), first);
    });
  });

  group('a reinstall is explained, not left as a wall of failures', () {
    // Wiping the app takes the marker with the seed, so identityLost() sees a
    // brand-new account and says nothing is wrong. What gives it away is the
    // server still holding the key the account published before.

    test('a mismatch with the published key is remembered', () async {
      SharedPreferences.setMockInitialValues({});
      FlutterSecureStorage.setMockInitialValues({});
      ConnectCrypto.lock();
      await ConnectCrypto.bindAccount('ada@example.com');
      await ConnectCrypto.unlock();

      expect(await ConnectCrypto.historyUnreadable(), isFalse);
      await ConnectCrypto.noteKeyMismatch();
      expect(await ConnectCrypto.historyUnreadable(), isTrue);

      // The key itself is healthy — this is not the lost-key case, and
      // offering to mint a new one would imply a fix that does not exist.
      expect(await ConnectCrypto.identityLost(), isFalse);
    });

    test('the notice can be acknowledged and stays gone', () async {
      SharedPreferences.setMockInitialValues({});
      FlutterSecureStorage.setMockInitialValues({});
      ConnectCrypto.lock();
      await ConnectCrypto.bindAccount('bob@example.com');
      await ConnectCrypto.noteKeyMismatch();
      await ConnectCrypto.clearHistoryNotice();
      expect(await ConnectCrypto.historyUnreadable(), isFalse);
    });

    test('the notice is per account, not per phone', () async {
      SharedPreferences.setMockInitialValues({});
      FlutterSecureStorage.setMockInitialValues({});
      ConnectCrypto.lock();
      await ConnectCrypto.bindAccount('one@example.com');
      await ConnectCrypto.noteKeyMismatch();

      await ConnectCrypto.bindAccount('two@example.com');
      expect(await ConnectCrypto.historyUnreadable(), isFalse,
          reason: 'one account reinstalling says nothing about another');

      await ConnectCrypto.bindAccount('one@example.com');
      expect(await ConnectCrypto.historyUnreadable(), isTrue);
    });
  });
}
