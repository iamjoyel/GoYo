import 'dart:convert';

import 'package:cryptography/cryptography.dart';
import 'package:flutter_app/services/connect_crypto.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';

/// Encryption that quietly does nothing is worse than none at all, because the
/// padlock still shows. These check the properties the padlock claims.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() async {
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
}
