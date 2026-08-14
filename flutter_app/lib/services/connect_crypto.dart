import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';

import 'package:cryptography/cryptography.dart';
import 'package:flutter/services.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:local_auth/local_auth.dart';

import '../widgets/biometric_auth_sheet.dart';

/// Thrown when the private key is asked to do work before the person holding
/// the phone has been verified.
///
/// This is deliberately not folded into the "returns null" path that means
/// *no key available*: that path falls back to sending in the clear, and a
/// locked device silently downgrading to plaintext would be the worst possible
/// outcome. Callers must handle this one separately.
class ConnectLockedException implements Exception {
  const ConnectLockedException();
  @override
  String toString() => 'Connect key is locked';
}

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

  /// How long one biometric check is good for.
  ///
  /// Challenging on every message would make people turn the feature off; not
  /// challenging again at all would mean a phone handed to someone for two
  /// minutes stays readable for the rest of the day.
  static const _unlockWindow = Duration(minutes: 5);
  static DateTime? _unlockedAt;

  static bool get isUnlocked {
    final at = _unlockedAt;
    if (at == null) return false;
    if (DateTime.now().difference(at) > _unlockWindow) {
      lock();
      return false;
    }
    return true;
  }

  /// Verify the device holder before the private key will decrypt anything.
  ///
  /// Returns true when the session is (or becomes) unlocked. On a device with
  /// no screen lock at all there is nothing to challenge with, so this allows
  /// the work rather than making Connect unusable — the key is still confined
  /// to the keystore; it just is not additionally gated.
  static Future<bool> unlock({String reason = 'Unlock your messages'}) async {
    if (isUnlocked) {
      _unlockedAt = DateTime.now(); // sliding window while in use
      return true;
    }
    if (!await BiometricAvailability.isAvailable()) {
      _unlockedAt = DateTime.now();
      return true;
    }
    bool ok;
    try {
      ok = await LocalAuthentication().authenticate(
        localizedReason: reason,
        options: const AuthenticationOptions(
          stickyAuth: true,
          // PIN/pattern must be allowed: locking someone out of their own
          // conversations because a fingerprint sensor is wet helps nobody.
          biometricOnly: false,
        ),
      );
    } on PlatformException {
      ok = false;
    } on MissingPluginException {
      // No platform channel (tests, desktop) — do not hard-fail the feature.
      ok = true;
    }
    if (ok) _unlockedAt = DateTime.now();
    return ok;
  }

  /// Forget the verification and drop the key from memory.
  ///
  /// Clearing [_pair] matters: leaving the derived key sitting in RAM while
  /// flipping a boolean would be a lock in name only.
  static void lock() {
    _unlockedAt = null;
    _pair = null;
  }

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
    // The public half is handed out freely; this is where the private half
    // does work, so this is where being the phone's owner is checked.
    if (!isUnlocked) throw const ConnectLockedException();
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
    final sealed = await encryptBytes(peerPublicKeyB64, utf8.encode(text));
    return sealed == null ? null : base64Encode(sealed);
  }

  /// Seal arbitrary bytes — a voice recording, in practice.
  ///
  /// Same key, same framing as [encrypt]; the difference is that the result
  /// stays binary instead of being base64'd. Audio is large enough that the
  /// 33% base64 tax would be paid in bucket storage and in the recipient's
  /// mobile data, twice, for nothing.
  static Future<Uint8List?> encryptBytes(
      String? peerPublicKeyB64, List<int> data) async {
    if (peerPublicKeyB64 == null || peerPublicKeyB64.isEmpty) return null;
    try {
      final key = await _sharedKey(peerPublicKeyB64);
      final box = await _cipher.encrypt(data, secretKey: key);
      // [nonceLen][nonce][macLen][mac][cipher]
      final out = BytesBuilder()
        ..addByte(box.nonce.length)
        ..add(box.nonce)
        ..addByte(box.mac.bytes.length)
        ..add(box.mac.bytes)
        ..add(box.cipherText);
      return out.toBytes();
    } on ConnectLockedException {
      rethrow;   // null here would mean "send it in the clear instead"
    } catch (_) {
      return null;
    }
  }

  /// Open a sealed blob. Returns null if it cannot be read on this device —
  /// a different device wrote it, or the key has since been replaced.
  static Future<String?> decrypt(String? peerPublicKeyB64, String blob) async {
    try {
      final clear = await decryptBytes(peerPublicKeyB64, base64Decode(blob));
      return clear == null ? null : utf8.decode(clear);
    } catch (_) {
      return null;   // not valid base64, or not valid UTF-8 underneath
    }
  }

  /// Open a sealed byte blob. Null when this device cannot read it.
  static Future<Uint8List?> decryptBytes(
      String? peerPublicKeyB64, List<int> blob) async {
    if (peerPublicKeyB64 == null || peerPublicKeyB64.isEmpty) return null;
    try {
      final key = await _sharedKey(peerPublicKeyB64);
      final bytes = blob;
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
      return Uint8List.fromList(clear);
    } on ConnectLockedException {
      return null;   // shown as locked, not as a failed message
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
