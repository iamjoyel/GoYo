import 'package:flutter/foundation.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'session_guard.dart' show readSessionClaims;

/// The device passkey, split by sensitivity.
///
/// A passkey is two things: a bit of metadata the sign-in screen needs in order
/// to draw the shortcut ("signed in as ada@example.com"), and the session token
/// that shortcut actually spends. Those deserve different homes:
///
///  * metadata → SharedPreferences. Not secret, and readable synchronously
///    enough to render the login screen without a flash of the wrong state.
///  * token → the platform keystore (Android EncryptedSharedPreferences over
///    AES-GCM with RSA-OAEP key wrapping; iOS Keychain). It is a 30-day
///    credential — the same one `Authorization: Bearer` carries — so it must
///    not sit in a world-readable plist on a rooted or jailbroken device.
///
/// Everything that touches the passkey goes through here, because the pieces
/// must move together: a token with no metadata is unusable, and metadata with
/// no token produces a shortcut that fails at the last step.
class PasskeyStore {
  PasskeyStore._();
  static final PasskeyStore instance = PasskeyStore._();

  static const _kEnabled = 'goyo_passkey_enabled';
  static const _kEmail = 'goyo_passkey_email';
  static const _kName = 'goyo_passkey_name';

  /// Key for the token — same name in both stores, which is what makes the
  /// one-time migration below unambiguous.
  static const _kToken = 'goyo_passkey_token';

  static const FlutterSecureStorage _secure = FlutterSecureStorage(
    // resetOnError defaults to true: if an Android backup restores the
    // encrypted blob to a device whose keystore key did not come with it, the
    // plugin clears the entry instead of throwing forever. A lost passkey just
    // means signing in with Google again.
    aOptions: AndroidOptions(),
    iOptions: IOSOptions(
      // Never migrate to a new device and never leave the keychain in an
      // iCloud backup: the passkey is bound to THIS device by definition.
      accessibility: KeychainAccessibility.first_unlock_this_device,
    ),
  );

  /// The passkey on this device, or null if there isn't a usable one.
  ///
  /// Returns null when the token is missing even though the metadata says
  /// enabled — a half-record can only produce a shortcut that fails, so it is
  /// cleaned up here rather than surfaced. A keystore read that fails is not
  /// that: it also returns null, but clears nothing, so the next read can
  /// still find the passkey.
  Future<PasskeyRecord?> read() async {
    final prefs = await SharedPreferences.getInstance();
    if (prefs.getBool(_kEnabled) != true) return null;
    final email = prefs.getString(_kEmail) ?? '';
    if (email.isEmpty) return null;

    final String? token;
    try {
      token = await _readToken(prefs);
    } catch (e) {
      // An iOS keychain read before the first unlock throws, as can a
      // transient Android keystore error. Treated as a missing token, it
      // used to delete the passkey for good.
      debugPrint('PasskeyStore: secure read failed ($e)');
      return null;
    }
    if (token == null || token.isEmpty) {
      await clear();
      return null;
    }
    return PasskeyRecord(
      email: email,
      name: prefs.getString(_kName) ?? '',
      token: token,
    );
  }

  /// Enrol (or re-enrol) this device.
  Future<void> save({
    required String email,
    required String name,
    required String token,
  }) async {
    final prefs = await SharedPreferences.getInstance();
    await _write(_kToken, token);
    await prefs.setBool(_kEnabled, true);
    await prefs.setString(_kEmail, email);
    await prefs.setString(_kName, name);
  }

  /// Forget the passkey completely, in BOTH stores.
  ///
  /// This must be called explicitly wherever the app used to rely on
  /// `SharedPreferences.clear()` to wipe everything: `clear()` does not reach
  /// the keystore, so without this the token would outlive the account.
  Future<void> clear() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.remove(_kEnabled);
    await prefs.remove(_kEmail);
    await prefs.remove(_kName);
    await prefs.remove(_kToken); // legacy plaintext copy, if still present
    try {
      await _secure.delete(key: _kToken);
    } catch (_) {/* nothing stored, or keystore unavailable */}
  }

  /// Runs [wipe], a `SharedPreferences.clear()`, without taking the passkey
  /// with it: its metadata is put back exactly as it was, and the token is in
  /// the keystore, which a prefs wipe never reaches.
  ///
  /// Not read() then save(): a keystore read that fails just then returns
  /// null, and the wipe would take a passkey nothing ever judged.
  Future<void> keepAcross(Future<void> Function() wipe) async {
    final prefs = await SharedPreferences.getInstance();
    final enabled = prefs.getBool(_kEnabled);
    final email = prefs.getString(_kEmail);
    final name = prefs.getString(_kName);
    final legacy = prefs.getString(_kToken);
    await wipe();
    if (enabled != null) await prefs.setBool(_kEnabled, enabled);
    if (email != null) await prefs.setString(_kEmail, email);
    if (name != null) await prefs.setString(_kName, name);
    if (legacy != null) await prefs.setString(_kToken, legacy);
  }

  /// True when a passkey is enrolled for [email] specifically — the settings
  /// toggle should not read as "on" for a different account's passkey.
  Future<bool> isEnabledFor(String email) async {
    final prefs = await SharedPreferences.getInstance();
    return prefs.getBool(_kEnabled) == true &&
        prefs.getString(_kEmail) == email &&
        email.isNotEmpty;
  }

  /// True when the passkey is [email]'s and not another account's: its token
  /// names account [accountId], or names no account (minted before tokens
  /// did, so the server judges it). An address can pass to another account,
  /// and the passkey it left must not be offered as the new one's. A keystore
  /// read that fails leaves the address to decide, as [isEnabledFor] does.
  Future<bool> belongsTo(String email, int? accountId) async {
    if (!await isEnabledFor(email)) return false;
    final record = await read();
    if (record == null) return true;
    final uid = readSessionClaims(record.token)?.uid;
    return uid == null || uid == accountId;
  }

  /// Reads the token, migrating a pre-keystore install on the way.
  ///
  /// Older builds wrote the token straight into SharedPreferences. Anyone
  /// upgrading still has it there, so move it into the keystore once and
  /// delete the plaintext copy — otherwise the very credential this change
  /// exists to protect would sit in the clear indefinitely.
  ///
  /// Throws when the keystore read fails; null means it found nothing.
  Future<String?> _readToken(SharedPreferences prefs) async {
    final legacy = prefs.getString(_kToken);
    if (legacy != null && legacy.isNotEmpty) {
      await _write(_kToken, legacy);
      await prefs.remove(_kToken);
      return legacy;
    }
    return _secure.read(key: _kToken);
  }

  Future<void> _write(String key, String value) async {
    try {
      await _secure.write(key: key, value: value);
    } catch (e) {
      // Writing failed (no keystore, locked device). Do NOT fall back to
      // plaintext — a passkey that cannot be stored securely simply doesn't
      // get stored, and the user signs in with Google instead.
      debugPrint('PasskeyStore: secure write failed ($e)');
    }
  }
}

class PasskeyRecord {
  final String email;
  final String name;
  final String token;
  const PasskeyRecord({
    required this.email,
    required this.name,
    required this.token,
  });
}
