import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';

import 'package:cryptography/cryptography.dart';
import 'package:flutter/services.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:local_auth/local_auth.dart';
import 'package:shared_preferences/shared_preferences.dart';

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

/// Thrown when this account had an encryption identity and the keystore can no
/// longer produce it.
///
/// Distinct from [ConnectLockedException], which means "prove who you are".
/// This one means the key is GONE: existing messages cannot be opened by
/// anybody, ever. It exists so that case can be reported instead of papered
/// over — the previous code answered it by minting a replacement key, which
/// silently orphaned every message a device had ever sent or received.
class ConnectKeyUnavailableException implements Exception {
  const ConnectKeyUnavailableException();
  @override
  String toString() => 'Connect identity is missing';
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

  /// Which account's identity is in use. Set by [bindAccount].
  static String? _account;

  /// A per-account key name, so two people signing in on one phone do not
  /// share an encryption identity.
  ///
  /// The old build used a single device-wide seed, which meant signing out and
  /// signing in as someone else inherited the previous account's identity —
  /// and with it the ability to open their conversations.
  static String get _seedKeyName {
    final acct = _account;
    if (acct == null || acct.isEmpty) return _seedKey;
    final tag = base64Url
        .encode(utf8.encode(acct.trim().toLowerCase()))
        .replaceAll('=', '');
    return '${_seedKey}_$tag';
  }

  /// Plain-preferences marker recording that this account HAS an identity.
  ///
  /// This is the guard against the failure that lost a device's whole history:
  /// when the keystore cannot produce the seed, the read looks exactly like
  /// "this account is new" — and the old code responded by minting a fresh
  /// identity over the top, orphaning every message ever sent. The marker
  /// lives outside the keystore precisely so it survives the keystore going
  /// wrong, and it holds no secret: it is a boolean.
  static String get _markerName => 'has_identity_$_seedKeyName';

  /// Point the crypto at an account. Call on sign-in and whenever the signed-in
  /// address becomes known; a different account drops the cached key.
  static Future<void> bindAccount(String? email) async {
    final next = (email ?? '').trim().toLowerCase();
    if (next == (_account ?? '')) return;
    _account = next.isEmpty ? null : next;
    _pair = null;          // never carry one account's key into another
    _unlockedAt = null;
  }

  static Future<SimpleKeyPair> _keyPair() async {
    if (_pair != null) return _pair!;

    String? saved;
    var readThrew = false;
    try {
      saved = await _store.read(key: _seedKeyName);
    } catch (_) {
      readThrew = true;
    }

    // One-time adoption of the old device-wide seed, so upgrading does not
    // orphan conversations that are currently readable.
    if (!readThrew && (saved == null || saved.isEmpty) && _account != null) {
      try {
        final legacy = await _store.read(key: _seedKey);
        if (legacy != null && legacy.isNotEmpty) {
          await _store.write(key: _seedKeyName, value: legacy);
          saved = legacy;
        }
      } catch (_) {
        readThrew = true;
      }
    }

    final prefs = await SharedPreferences.getInstance();
    final hadIdentity = prefs.getBool(_markerName) ?? false;

    if (saved != null && saved.isNotEmpty) {
      if (!hadIdentity) await prefs.setBool(_markerName, true);
      return _pair = await _x.newKeyPairFromSeed(base64Decode(saved));
    }

    // Nothing came back. Whether the store threw or quietly returned nothing,
    // if we know an identity existed then it has been LOST, not never created
    // — and minting a replacement here is what silently destroys history.
    // Refuse, and make the caller surface it; ConnectCrypto.resetIdentity is
    // the deliberate, informed way out.
    if (readThrew || hadIdentity) {
      throw const ConnectKeyUnavailableException();
    }

    // Genuinely new: no seed, and no record of ever having had one.
    final r = Random.secure();
    final seed = List<int>.generate(32, (_) => r.nextInt(256));
    try {
      await _store.write(key: _seedKeyName, value: base64Encode(seed));
      await prefs.setBool(_markerName, true);
    } catch (_) {
      // A keystore that will not persist means this identity lasts only for
      // the session. Messages still encrypt; they just will not be readable
      // after a restart, which is preferable to falling back to plaintext.
    }
    return _pair = await _x.newKeyPairFromSeed(seed);
  }

  /// True when this account had an identity that the keystore can no longer
  /// produce — the state where old messages are unreadable and only an
  /// explicit reset will get the chat working again.
  static Future<bool> identityLost() async {
    try {
      await _keyPair();
      return false;
    } on ConnectKeyUnavailableException {
      return true;
    } catch (_) {
      return false;
    }
  }

  /// Record that this device's key differs from the one the account last
  /// published — so the older messages cannot be opened here.
  ///
  /// This is the reinstall case, and [identityLost] cannot see it: wiping the
  /// app takes the marker with the seed, so a fresh install looks exactly like
  /// a brand-new account. What gives it away is the server, which still holds
  /// the public key this account was using before. A mismatch there means
  /// history exists that this phone has no way to read, and saying so is the
  /// difference between an explanation and a column of "can't be read".
  static Future<void> noteKeyMismatch() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool('history_unreadable_$_seedKeyName', true);
  }

  /// True when older messages were sealed with a key this device does not have.
  static Future<bool> historyUnreadable() async {
    final prefs = await SharedPreferences.getInstance();
    return prefs.getBool('history_unreadable_$_seedKeyName') ?? false;
  }

  /// Acknowledge the above — the explanation has been read, stop showing it.
  static Future<void> clearHistoryNotice() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.remove('history_unreadable_$_seedKeyName');
  }

  /// Throw the old identity away and start again. Destroys the ability to read
  /// existing messages, which is why nothing calls this automatically.
  static Future<void> resetIdentity() async {
    _pair = null;
    _unlockedAt = null;
    final prefs = await SharedPreferences.getInstance();
    await prefs.remove(_markerName);
    try {
      await _store.delete(key: _seedKeyName);
    } catch (_) {}
    await _keyPair();      // mints a fresh one, marker included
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
