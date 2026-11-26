import 'package:flutter/foundation.dart' show debugPrint, visibleForTesting;
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'account_identity.dart';
import 'session_guard.dart' show readSessionClaims;

/// The live session token, in the platform keystore and nowhere else.
///
/// It is a 30-day bearer credential -- the one every own-API request carries
/// -- and it used to sit in SharedPreferences (`session_token`), a plain
/// XML/plist file, while the passkey's copy of the very same token was already
/// kept in the keystore. Every reader and writer goes through here.
///
/// Reads are served from memory after the first: every request reads the
/// token, and the keystore is slow. Writes and clears change the memory copy
/// at once, before their keystore call, and keystore calls run one at a time
/// in call order.
///
/// A keystore that fails is never taken for a signed-out phone: a read that
/// throws raises [SessionTokenUnavailable] and the next read tries again.
class SessionTokenStore {
  SessionTokenStore._();
  static final SessionTokenStore instance = SessionTokenStore._();

  /// Where builds up to 1.0.2 kept the token in plaintext. Read once, by the
  /// migration in [_load]; removed by every write and clear.
  static const legacyKey = 'session_token';

  /// Not the passkey's key (`goyo_passkey_token`): the passkey is a separate
  /// copy with its own lifetime, kept across sign-out on purpose.
  static const _kToken = 'goyo_session_token';

  static const FlutterSecureStorage _secure = FlutterSecureStorage(
    aOptions: AndroidOptions(),
    iOptions: IOSOptions(
      // As for the passkey: bound to this device, never in an iCloud backup.
      // Readable after the first unlock, so a background launch can use it.
      accessibility: KeychainAccessibility.first_unlock_this_device,
    ),
  );

  String _cached = '';
  bool _loaded = false;
  Future<String>? _loading;
  int _generation = 0;

  /// The last keystore call queued; null when none has been since a reset.
  Future<void>? _tail;

  /// Runs keystore work one call at a time, in call order.
  Future<T> _serial<T>(Future<T> Function() op) {
    final prev = _tail;
    final next = prev == null ? Future.sync(op) : prev.then((_) => op());
    _tail = next.then((_) {}, onError: (Object _) {});
    return next;
  }

  /// The session token, '' when there is none.
  ///
  /// Throws [SessionTokenUnavailable] when the keystore could not be read and
  /// nothing else is known: that is no verdict on the session.
  Future<String> read() async {
    if (_loaded) return _cached;
    final generation = _generation;
    final loading = _loading ??= _serial(_load);
    final String value;
    try {
      value = await loading;
    } catch (e) {
      if (identical(_loading, loading)) _loading = null;
      // A sign-in or renewal stored a token meanwhile: that one is known.
      if (_loaded) return _cached;
      throw SessionTokenUnavailable(e);
    }
    if (!_loaded && generation == _generation) {
      _cached = value;
      _loaded = true;
    }
    return _loaded ? _cached : value;
  }

  /// Stores a new session (sign-in). True when the keystore holds it.
  ///
  /// When the keystore refuses, the session still works for this run, from
  /// memory, and nothing goes to plaintext. The previous token is deleted
  /// then: it may be another account's, and must not be what the next start
  /// reads.
  Future<bool> write(String token) {
    _set(token);
    return _serial(() async {
      final stored = await _store(token);
      if (!stored) {
        try {
          await _secure.delete(key: _kToken);
        } catch (e) {
          debugPrint('SessionTokenStore: delete failed ($e)');
        }
      }
      // After the new token is stored: a process killed in between still
      // finds a session.
      await (await SharedPreferences.getInstance()).remove(legacyKey);
      return stored;
    });
  }

  /// Replaces [expected] with [fresh] (renewal), only if [expected] is still
  /// the session: a sign-in that landed meanwhile has the token to keep.
  ///
  /// A failed keystore write keeps the old token stored; it is still valid,
  /// and deleting it would end the session at the next start.
  Future<bool> replace(String expected, String fresh) async {
    await read();
    if (_cached != expected) return false;
    _set(fresh);
    await _serial(() async {
      if (await _store(fresh)) {
        await (await SharedPreferences.getInstance()).remove(legacyKey);
      }
    });
    return true;
  }

  /// [clear], but only while the token held is still [expected]: what ends a
  /// session the server refused. A sign-in since then has a token of its
  /// own -- even one at the same address, for another account -- and its
  /// session is not over. Synchronous, so the comparison and the clearing
  /// are one step; null, with nothing cleared, when another token has taken
  /// its place, or when no token has been read yet (call after [read]).
  Future<void>? clearIfHeld(String expected) {
    if (!_loaded || _cached != expected) return null;
    return clear();
  }

  /// Forgets the session in both stores (sign-out, deletion, ended session).
  Future<void> clear() {
    _set('');
    return _serial(() async {
      await (await SharedPreferences.getInstance()).remove(legacyKey);
      try {
        await _secure.delete(key: _kToken);
      } catch (e) {
        debugPrint('SessionTokenStore: delete failed ($e)');
      }
    });
  }

  void _set(String token) {
    _generation++;
    _cached = token;
    _loaded = true;
    _loading = null;
  }

  /// Writes [token] and reads it back. False on any failure.
  Future<bool> _store(String token) async {
    try {
      await _secure.write(key: _kToken, value: token);
      return await _secure.read(key: _kToken) == token;
    } catch (e) {
      debugPrint('SessionTokenStore: secure write failed ($e)');
      return false;
    }
  }

  /// The first read of a process.
  ///
  /// No account in prefs means no session, whatever the keystore holds: the
  /// iOS Keychain survives an uninstall and NSUserDefaults does not, so a
  /// reinstall finds the last install's token there. It is deleted, never
  /// attached to a guest's requests.
  Future<String> _load() async {
    final prefs = await SharedPreferences.getInstance();
    final email = (prefs.getString('user_email') ?? '').trim().toLowerCase();
    final legacy = prefs.getString(legacyKey) ?? '';
    if (email.isEmpty) {
      await prefs.remove(legacyKey);
      try {
        await _secure.delete(key: _kToken);
      } catch (e) {
        debugPrint('SessionTokenStore: delete failed ($e)');
      }
      return '';
    }
    if (legacy.isNotEmpty) {
      if (_belongsTo(legacy, email, AccountIdentity.stored(prefs))) {
        // Upgrade: moved only once the keystore is proved to hold it. Any
        // failure keeps the plaintext copy, and the next start tries again.
        if (await _store(legacy)) await prefs.remove(legacyKey);
        return legacy;
      }
      // Another account's, left by an interrupted switch: never handed out.
      await prefs.remove(legacyKey);
    }
    final stored = await _secure.read(key: _kToken) ?? '';
    if (stored.isNotEmpty &&
        !_belongsTo(stored, email, AccountIdentity.stored(prefs))) {
      // Another account's token, left by a sign-in whose write and delete
      // both failed. Never handed out for this account.
      try {
        await _secure.delete(key: _kToken);
      } catch (_) {}
      return '';
    }
    return stored;
  }

  /// Whether [token] is [email]'s (lower-cased) and, where both are known,
  /// account [accountId]'s: an address can pass to another account, so the
  /// address alone does not say. A token whose claims cannot be read is the
  /// server's to judge, so it counts as theirs, as does one minted before
  /// tokens named their account.
  static bool _belongsTo(String token, String email, int? accountId) {
    final claims = readSessionClaims(token);
    if (claims == null) return true;
    final uid = claims.uid;
    return claims.sub.trim().toLowerCase() == email &&
        (accountId == null || uid == null || uid == accountId);
  }

  /// Back to a fresh process. A singleton, so one test would reach the next.
  ///
  /// Trap: the keystore queue then starts from the first call made after
  /// this. Make that call inside the test body, not in `setUp`: a future
  /// created outside a `testWidgets` fake-async zone never lets work chained
  /// onto it run inside one.
  @visibleForTesting
  void resetForTest() {
    _generation++;
    _cached = '';
    _loaded = false;
    _loading = null;
    // Not a fresh Future.value(): one made here belongs to the caller's zone
    // (a test's setUp), and work chained onto it never runs inside a
    // testWidgets fake-async zone.
    _tail = null;
  }
}

/// The keystore could not be read just now. Not "signed out".
class SessionTokenUnavailable implements Exception {
  SessionTokenUnavailable(this.cause);
  final Object cause;
  @override
  String toString() => 'SessionTokenUnavailable: $cause';
}
