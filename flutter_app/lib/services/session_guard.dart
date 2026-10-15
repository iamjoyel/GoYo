import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart' show debugPrint, visibleForTesting;
import 'package:shared_preferences/shared_preferences.dart';

import '../api_config.dart';
import 'passkey_store.dart';
import 'secure_http.dart' as http;
import 'telemetry_service.dart';

/// Keeps a live session alive, and notices a dead one.
///
/// A session token dies 30 days after it was minted. Nothing used to renew
/// one, and the app counted itself signed in while it held an email -- it
/// never looked at the token. So from 7 to 9 October 2026 the three testers
/// who joined on 7 September found every account screen refusing them: Home
/// said "We couldn't reach GoYo" over a working connection, "Try again" sent
/// the same dead token, and only a reinstall got them back in.
///
/// Two jobs. [renewIfDue] (launch and resume) trades a token a week old for a
/// fresh one at POST /api/auth/refresh, so a session ends after 30 days
/// unused rather than 30 days after sign-in. And when the server does refuse
/// a session, the app lets it go -- softly: what the phone holds stays.
///
/// Only the server ends a session. A 429, a 5xx, a timeout or no connection
/// is no verdict, and a session is never ended over one.
class SessionGuard {
  SessionGuard._();
  static final SessionGuard instance = SessionGuard._();

  /// When the last renewal was tried, epoch ms (see [renewAttemptEvery]).
  static const _attemptKey = 'session_renew_attempt_at';

  /// A token is renewed once fewer than this many days are left on it: once
  /// it is a week old.
  static const renewWhenLeft = Duration(days: 23);

  /// At most one renewal attempt per this long, whatever came of it, or
  /// every resume of a phone that cannot reach the server would ask again.
  static const renewAttemptEvery = Duration(hours: 12);

  /// The client every refresh goes through: in production the one pinned
  /// client, so TLS validation applies. `late` so a test swaps it first.
  @visibleForTesting
  late http.Client client = http.pinnedClient;

  /// The clock token expiry is read against. A seam for tests.
  @visibleForTesting
  DateTime Function() now = DateTime.now;

  /// Telemetry for a session that ended, and for a renewal. Seams, so tests
  /// can count them without the telemetry queue.
  @visibleForTesting
  void Function(String reason, String trigger, int? ageDays) reportEnded =
      TelemetryService.instance.recordSessionEnded;
  @visibleForTesting
  void Function(int ms) reportRenewed =
      (ms) => TelemetryService.instance.recordMetric('session_renewed', ms);

  /// What the shell does when a session ends; set by [start].
  Future<void> Function(String email)? _onSessionEnded;

  /// Renew the stored token if it is a week old. Never throws.
  ///
  /// A token the phone reads as expired still goes to the server rather than
  /// ending the session here: a phone whose clock runs ahead would otherwise
  /// sign out a session the server still accepts. Only the server's 401 ends
  /// it.
  Future<void> renewIfDue({required String trigger}) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final email = prefs.getString('user_email') ?? '';
      if (email.isEmpty) return;
      final token = prefs.getString('session_token') ?? '';
      // Signed in with no token, or with another account's: every request
      // naming this account is refused, so there is no session to keep.
      if (token.isEmpty) return _end(email, 'missing', trigger, null);
      final claims = readSessionClaims(token);
      if (claims != null) {
        if (!_sameAccount(claims.sub, email)) {
          return _end(email, 'mismatch', trigger, claims);
        }
        if (claims.expires.difference(now()) > renewWhenLeft) return;
      }
      final last = prefs.getInt(_attemptKey);
      if (last != null) {
        final since =
            now().difference(DateTime.fromMillisecondsSinceEpoch(last));
        if (!since.isNegative && since < renewAttemptEvery) return;
      }
      await prefs.setInt(_attemptKey, now().millisecondsSinceEpoch);
      if (await _refresh(token, email) == 401) {
        await _end(email, 'server', trigger, claims);
      }
    } catch (e) {
      debugPrint('SessionGuard: renewal skipped: $e');
    }
  }

  /// How often a refused token may be checked with the server. A cold start
  /// sends a dozen account requests at once, and with a dead token every one
  /// of them is a 401.
  static const serverCheckEvery = Duration(minutes: 1);

  Future<void>? _verifying;
  DateTime? _lastServerCheck;

  /// The check [reportUnauthorized] started, if one is running. For tests.
  @visibleForTesting
  Future<void>? get pending => _verifying;

  /// Our API answered 401 to a request carrying [token] (secure_http's
  /// onSessionRejected). One 401 is not proof the session is over, so it is
  /// confirmed first; one check at a time.
  void reportUnauthorized(String token) {
    if (_verifying != null) return;
    _verifying = _verify(token).whenComplete(() => _verifying = null);
  }

  Future<void> _verify(String token) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final email = prefs.getString('user_email') ?? '';
      if (email.isEmpty) return;
      // Not the token held now: a sign-in replaced it while that request was
      // out, and its 401 says nothing about the new one.
      if (prefs.getString('session_token') != token) return;
      final claims = readSessionClaims(token);
      if (claims != null) {
        if (!_sameAccount(claims.sub, email)) {
          return _end(email, 'mismatch', '401', claims);
        }
        // The server refused it AND it is past its own expiry: settled,
        // without asking again.
        if (claims.expires.isBefore(now())) {
          return _end(email, 'expired_local', '401', claims);
        }
      }
      final last = _lastServerCheck;
      if (last != null && now().difference(last) < serverCheckEvery) return;
      _lastServerCheck = now();
      // Renewing is the check: 200 means live (and fresher now), 401 means
      // over, anything else means nobody knows yet.
      if (await _refresh(token, email) == 401) {
        await _end(email, 'server', '401', claims);
      }
    } catch (e) {
      debugPrint('SessionGuard: check skipped: $e');
    }
  }

  /// Asks the server to renew [token]; the status it answered, or null for
  /// no answer. A fresh token is stored only over [token] itself: a sign-in
  /// that landed while this was out has the token to keep.
  Future<int?> _refresh(String token, String email) async {
    final watch = Stopwatch()..start();
    try {
      final res = await client
          .post(Uri.parse('${ApiConfig.baseUrl}/api/auth/refresh'),
              headers: {'Authorization': 'Bearer $token'})
          .timeout(http.kRequestTimeout);
      if (res.statusCode == 200) {
        final fresh = jsonDecode(res.body)['token'];
        final prefs = await SharedPreferences.getInstance();
        if (fresh is String &&
            fresh.isNotEmpty &&
            prefs.getString('session_token') == token &&
            prefs.getString('user_email') == email) {
          await prefs.setString('session_token', fresh);
          // The passkey is a copy of the session token. Left behind, it
          // would die on the old token's day 30.
          final passkey = await PasskeyStore.instance.read();
          if (passkey != null && _sameAccount(passkey.email, email)) {
            await PasskeyStore.instance.save(
                email: passkey.email, name: passkey.name, token: fresh);
          }
          reportRenewed(watch.elapsedMilliseconds);
        }
      }
      return res.statusCode;
    } catch (_) {
      return null; // offline, timed out, or an unreadable answer
    }
  }

  /// The session for [email] is over.
  Future<void> _end(String email, String reason, String trigger,
      SessionClaims? claims) async {
    final minted = claims?.expires.subtract(const Duration(days: 30));
    reportEnded(reason, trigger,
        minted == null ? null : now().difference(minted).inDays);
    try {
      await _onSessionEnded?.call(email);
    } catch (e) {
      debugPrint('SessionGuard: release failed: $e');
    }
  }

  static bool _sameAccount(String a, String b) =>
      a.trim().toLowerCase() == b.trim().toLowerCase();

  /// Back to launch state, with the real network and clock. A process-wide
  /// singleton, so one test's state would otherwise reach the next.
  @visibleForTesting
  void resetForTest() {
    client = http.pinnedClient;
    now = DateTime.now;
    reportEnded = TelemetryService.instance.recordSessionEnded;
    reportRenewed =
        (ms) => TelemetryService.instance.recordMetric('session_renewed', ms);
    _onSessionEnded = null;
    _verifying = null;
    _lastServerCheck = null;
  }
}

/// What a session token says about itself: whose it is, at which version,
/// and when it ends.
///
/// Read from the token's own payload -- a JWT's middle part is plain base64
/// JSON -- so the phone can tell when its session runs out without asking.
/// The signature is NOT checked: that is the server's job, and nothing here
/// grants anything. It only decides when to ask the server.
class SessionClaims {
  const SessionClaims(this.sub, this.tv, this.expires);

  final String sub;
  final int tv;

  /// UTC.
  final DateTime expires;
}

/// [token]'s claims, or null for anything that is not a readable token.
SessionClaims? readSessionClaims(String token) {
  try {
    final parts = token.split('.');
    if (parts.length != 3) return null;
    final payload = jsonDecode(
        utf8.decode(base64Url.decode(base64Url.normalize(parts[1]))));
    if (payload is! Map) return null;
    final exp = payload['exp'];
    if (exp is! num) return null;
    final tv = payload['tv'];
    return SessionClaims(
      (payload['sub'] ?? '').toString(),
      tv is num ? tv.toInt() : 0,
      DateTime.fromMillisecondsSinceEpoch((exp * 1000).round(), isUtc: true),
    );
  } catch (_) {
    return null;
  }
}
