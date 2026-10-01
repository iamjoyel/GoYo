import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Remembers when this phone last registered for pushes, and for whom, so a
/// launch can skip a registration that would change nothing.
///
/// Every launch while signed in used to POST `/api/app/push/register`. The
/// server only needs that to keep the row alive: it prunes a row 60 days
/// after `last_seen_at`, and only a registration refreshes it. Decided: at
/// most once every 24 hours, unless the token, the session or the account
/// changed -- any of those registers at once. A day rather than weeks bounds
/// what a row the server lost anyway (trimmed past an account's ten phones,
/// say) costs: a day of missed pushes, not a month.
///
/// Kept in prefs under `push_registration_memo` as
/// `"<epoch ms>|<sha256 of token|auth|email>"`. The hash is only ever
/// compared, so neither the FCM token nor the bearer token is written to disk
/// a second time. Sign-out's `prefs.clear()` takes it with it, so the next
/// sign-in always registers.
class PushRegistrationMemo {
  PushRegistrationMemo._();

  static const _key = 'push_registration_memo';

  static const Duration _every = Duration(hours: 24);

  /// How far ahead of now a stamp may be and still count. Ordinary clock
  /// drift stays fresh; further ahead means the clock went back, and a stamp
  /// from the "future" would otherwise hold off registering for that long.
  static const Duration _drift = Duration(hours: 1);

  static String _digest(String token, String auth, String email) =>
      sha256.convert(utf8.encode('$token|$auth|$email')).toString();

  /// Whether [token] was registered under the session [auth] (the
  /// Authorization header, '' without one) for [email] less than a day ago.
  ///
  /// Never throws: an unreadable memo is not fresh, and the cost of that is
  /// one registration.
  static Future<bool> isFresh({
    required String token,
    required String auth,
    required String email,
    DateTime? now,
  }) async {
    try {
      final stored =
          (await SharedPreferences.getInstance()).getString(_key);
      if (stored == null) return false;
      final bar = stored.indexOf('|');
      if (bar < 0) return false;
      final at = int.tryParse(stored.substring(0, bar));
      if (at == null) return false;
      if (stored.substring(bar + 1) != _digest(token, auth, email)) {
        return false;
      }
      final age = (now ?? DateTime.now()).millisecondsSinceEpoch - at;
      return age < _every.inMilliseconds && age >= -_drift.inMilliseconds;
    } catch (_) {
      return false;
    }
  }

  /// Notes a registration the server accepted. Call it only on a 200: a
  /// failure records nothing, so the next launch tries again.
  static Future<void> record({
    required String token,
    required String auth,
    required String email,
    DateTime? now,
  }) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(
      _key,
      '${(now ?? DateTime.now()).millisecondsSinceEpoch}|'
      '${_digest(token, auth, email)}',
    );
  }
}
