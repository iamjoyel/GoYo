import 'dart:convert';
import 'dart:math';

import 'package:crypto/crypto.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// On-device store for the GoYo-coins "vault".
///
/// The app never learns the coin balance: the server only sends an opaque,
/// one-way digest ("vault"). This class hashes that digest again with a
/// per-device random salt (SHA-256) before persisting it, so what's written
/// to disk is a hash of an already-opaque token — there is nothing here a
/// user could read or edit to discover or change their coins. It exists only
/// so a future integrity check can confirm the device is holding the value
/// the server issued.
///
/// There is deliberately no getter that returns coins — the point/coin
/// system is not accessible through the frontend at all.
class CoinVault {
  CoinVault._();

  static const _vaultKey = 'goyo_coin_vault_hash';
  static const _saltKey = 'goyo_coin_vault_salt';

  static Future<String> _deviceSalt(SharedPreferences prefs) async {
    var salt = prefs.getString(_saltKey);
    if (salt == null || salt.isEmpty) {
      // Random per-device salt so the stored hash differs on every device
      // even for identical vault tokens.
      final rng = Random.secure();
      salt = base64Url.encode(List<int>.generate(24, (_) => rng.nextInt(256)));
      await prefs.setString(_saltKey, salt);
    }
    return salt;
  }

  /// Persist the server's opaque vault digest, hashed with the device salt.
  static Future<void> store(String? vault) async {
    if (vault == null || vault.isEmpty) return;
    final prefs = await SharedPreferences.getInstance();
    final salt = await _deviceSalt(prefs);
    final digest = sha256.convert(utf8.encode('$salt::$vault')).toString();
    await prefs.setString(_vaultKey, digest);
  }

  /// Wipe on logout so the next account on this device starts clean.
  static Future<void> clear() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.remove(_vaultKey);
    await prefs.remove(_saltKey);
  }
}
