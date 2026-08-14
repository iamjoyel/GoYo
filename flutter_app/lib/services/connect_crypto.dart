import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';

import 'package:cryptography/cryptography.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';

/// End-to-end encryption for Connect chats.
///
/// The device holds an X25519 identity whose private half never leaves it.
/// Both sides derive the same key from their own private key and the other's
/// public one (X25519 → HKDF-SHA256), and messages are sealed with
/// ChaCha20-Poly1305. The server stores and forwards the sealed blob; it has
/// nothing that could open it.
///
/// Three things this deliberately does NOT claim:
///
///  * **It is not proof against a hostile server.** Public keys are handed out
///    by GoYo, so a server that wanted to read a conversation could serve its
///    own key instead of your correspondent's. [safetyNumber] exists so two
///    people can check they hold each other's real keys; until they compare
///    it, this protects against a stolen database and a curious operator, not
///    against a determined one.
///  * **Losing the device loses the history.** There is no key escrow, which
///    is the point — but it means a reinstall cannot read old messages.
///  * **The identity is separate from the offline-mesh identity on purpose.**
///    Reusing that key would tie a Connect account to a person's presence on
///    the nearby radio, which is meant to be pseudonymous.
class ConnectCrypto {
  ConnectCrypto._();

  static final _x = X25519();
  static final _cipher = Chacha20.poly1305Aead();

  /// Keystore-backed (Android EncryptedSharedPreferences / iOS Keychain) — a
  /// private key in plain preferences would undo the whole exercise.
  static const _store = FlutterSecureStorage(
    aOptions: AndroidOptions(),
    iOptions: IOSOptions(
      accessibility: KeychainAccessibility.first_unlock_this_device,
    ),
  );
  static const _seedKey = 'connect_identity_seed';

  static SimpleKeyPair? _pair;

  static Future<SimpleKeyPair> _keyPair() async {
    if (_pair != null) return _pair!;
    String? saved;
    try {
      saved = await _store.read(key: _seedKey);
    } catch (_) {
      saved = null;
    }
    final List<int> seed;
    if (saved != null && saved.isNotEmpty) {
      seed = base64Decode(saved);
    } else {
      final r = Random.secure();
      seed = List<int>.generate(32, (_) => r.nextInt(256));
      try {
        await _store.write(key: _seedKey, value: base64Encode(seed));
      } catch (_) {
        // A keystore that will not persist means this identity lasts only for
        // the session. Messages still encrypt; they just will not be readable
        // after a restart, which is preferable to falling back to plaintext.
      }
    }
    return _pair = await _x.newKeyPairFromSeed(seed);
  }

  /// This device's public key, base64 — published so others can encrypt to it.
  static Future<String> publicKey() async {
    final pk = await (await _keyPair()).extractPublicKey();
    return base64Encode(pk.bytes);
  }

  static Future<SecretKey> _sharedKey(String peerPublicKeyB64) async {
    final shared = await _x.sharedSecretKey(
      keyPair: await _keyPair(),
      remotePublicKey: SimplePublicKey(base64Decode(peerPublicKeyB64),
          type: KeyPairType.x25519),
    );
    return Hkdf(hmac: Hmac.sha256(), outputLength: 32).deriveKey(
      secretKey: shared,
      nonce: const [],
      info: utf8.encode('goyo-connect-chat'),
    );
  }

  /// Seal [text] for the holder of [peerPublicKeyB64].
  ///
  /// Returns null when there is no usable key for them — the caller then sends
  /// in the clear rather than dropping the message, because a chat that
  /// silently fails is worse than one a matched pair can still hold.
  static Future<String?> encrypt(String? peerPublicKeyB64, String text) async {
    if (peerPublicKeyB64 == null || peerPublicKeyB64.isEmpty) return null;
    try {
      final key = await _sharedKey(peerPublicKeyB64);
      final box = await _cipher.encrypt(utf8.encode(text), secretKey: key);
      // [nonceLen][nonce][macLen][mac][cipher], base64 for transport.
      final out = BytesBuilder()
        ..addByte(box.nonce.length)
        ..add(box.nonce)
        ..addByte(box.mac.bytes.length)
        ..add(box.mac.bytes)
        ..add(box.cipherText);
      return base64Encode(out.toBytes());
    } catch (_) {
      return null;
    }
  }

  /// Open a sealed blob. Returns null if it cannot be read on this device —
  /// a different device wrote it, or the key has since been replaced.
  static Future<String?> decrypt(String? peerPublicKeyB64, String blob) async {
    if (peerPublicKeyB64 == null || peerPublicKeyB64.isEmpty) return null;
    try {
      final key = await _sharedKey(peerPublicKeyB64);
      final bytes = base64Decode(blob);
      var i = 0;
      final nLen = bytes[i++];
      final nonce = bytes.sublist(i, i + nLen);
      i += nLen;
      final mLen = bytes[i++];
      final mac = bytes.sublist(i, i + mLen);
      i += mLen;
      final clear = await _cipher.decrypt(
        SecretBox(bytes.sublist(i), nonce: nonce, mac: Mac(mac)),
        secretKey: key,
      );
      return utf8.decode(clear);
    } catch (_) {
      return null;
    }
  }

  /// A short code both people can read aloud to confirm they hold each
  /// other's real keys.
  ///
  /// Derived from both public keys sorted, so both devices compute the same
  /// value. If the two phones show different codes, something is sitting in
  /// the middle — this is the only check that turns "the server probably is
  /// not reading this" into "the server cannot be".
  static Future<String?> safetyNumber(String? peerPublicKeyB64) async {
    if (peerPublicKeyB64 == null || peerPublicKeyB64.isEmpty) return null;
    try {
      final mine = await publicKey();
      final pair = [mine, peerPublicKeyB64]..sort();
      final digest = await Sha256().hash(utf8.encode(pair.join('|')));
      final digits = digest.bytes
          .take(10)
          .map((b) => (b % 100).toString().padLeft(2, '0'))
          .join();
      // Grouped in fives so it can be compared without losing your place.
      final groups = <String>[];
      for (var i = 0; i < digits.length; i += 5) {
        groups.add(digits.substring(i, min(i + 5, digits.length)));
      }
      return groups.join(' ');
    } catch (_) {
      return null;
    }
  }
}
