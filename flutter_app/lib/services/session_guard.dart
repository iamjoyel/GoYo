import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart' show debugPrint, visibleForTesting;
import 'package:flutter/widgets.dart' show AppLifecycleListener;
import 'package:shared_preferences/shared_preferences.dart';

import '../api_config.dart';
import 'account_caches.dart';
import 'account_identity.dart';
import 'app_sync.dart';
import 'passkey_store.dart';
import 'saved_spots_store.dart';
import 'secure_http.dart' as http;
import 'session_token_store.dart';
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

  /// The account whose session ended on its own, until someone signs in:
  /// Home and the sign-in page say so, and [settleEndedSession] reads it.
  static const endedEmailKey = 'session_ended_email';

  /// Whose session it was, by the server's account id: what
  /// [settleEndedSession] compares. The address in [endedEmailKey] is not
  /// enough, since an address can pass to another account.
  static const endedAccountKey = 'session_ended_account';

  /// What letting go of a session removes: the session and the account's
  /// name and face, so the shell is a guest's. Nothing else -- not the trips
  /// saved on this phone, guest saves, the visit queue, caches, settings or
  /// the passkey. Reinstalling was the only way back in, and it took all of
  /// those with it. The token itself is in the keystore
  /// ([SessionTokenStore]), cleared beside these.
  static const _sessionKeys = [
    'user_email',
    AccountIdentity.prefsKey,
    'user_name',
    'first_name',
    'profile_image_url',
    _attemptKey,
  ];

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

  AppLifecycleListener? _lifecycle;
  bool _signInRequested = false;

  /// Called once by the shell. [onSessionEnded] lets go of what the shell
  /// holds in memory for the account (MainScreen._releaseSession); it runs
  /// while prefs still name the account, and the account-changed signal
  /// follows once they no longer do.
  void start({required Future<void> Function(String email) onSessionEnded}) {
    _onSessionEnded = onSessionEnded;
    http.onSessionRejected = reportUnauthorized;
    _lifecycle ??= AppLifecycleListener(
        onResume: () => unawaited(renewIfDue(trigger: 'resume')));
  }

  /// The traveller asked to sign in again (Home's "Please sign in again"):
  /// let the session go the same soft way, and ask the shell for the
  /// sign-in tab ([takeSignInRequest]).
  Future<void> endNow({required String trigger}) async {
    final prefs = await SharedPreferences.getInstance();
    final email = prefs.getString('user_email') ?? '';
    if (email.isEmpty) return;
    String? token;
    try {
      token = await SessionTokenStore.instance.read();
    } on SessionTokenUnavailable {
      // Only the telemetry's token age is lost; the traveller asked, so
      // the session ends whatever its token is.
    }
    await _end(email, 'user', trigger, readSessionClaims(token ?? ''),
        token: token, openSignIn: true);
  }

  /// Whether the shell should open the sign-in tab, once.
  bool takeSignInRequest() {
    final asked = _signInRequested;
    _signInRequested = false;
    return asked;
  }

  /// At sign-in, before the new session is stored, with the account the
  /// server signed in ([AccountIdentity.resolve]). The same account coming
  /// back finds everything where it was, whatever its address is now. Anyone
  /// else gets the wipe a sign-out would have done (main.dart `_logOut`), so
  /// one traveller's trips and queue are never handed to another; the passkey
  /// is kept, as sign-out keeps it, and the sign-in decides its fate.
  ///
  /// By account id, never the address: an address can pass from one account
  /// to another, and the same address signing in used to inherit everything
  /// its previous holder left here. An account nobody can name -- a session
  /// that ended before ids were recorded, or a sign-in whose id is unknown --
  /// counts as someone else.
  static Future<void> settleEndedSession(int? accountId) async {
    final prefs = await SharedPreferences.getInstance();
    if (!prefs.containsKey(endedEmailKey) &&
        !prefs.containsKey(endedAccountKey)) {
      return;
    }
    final ended = prefs.get(endedAccountKey);
    if (accountId != null && ended is int && ended == accountId) {
      await prefs.remove(endedEmailKey);
      await prefs.remove(endedAccountKey);
      return;
    }
    AccountCaches.clearBeforeWipe();
    await PasskeyStore.instance.keepAcross(() async {
      await prefs.clear();
    });
    AccountCaches.clearAfterWipe();
  }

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
      // A keystore that cannot be read just now throws, and the renewal is
      // skipped below: no verdict, so the session is not ended over it.
      final token = await SessionTokenStore.instance.read();
      // Signed in with no token, or with another account's: every request
      // naming this account is refused, so there is no session to keep.
      if (token.isEmpty) {
        return _end(email, 'missing', trigger, null, token: token);
      }
      final claims = readSessionClaims(token);
      if (claims != null) {
        if (!_sameAccount(claims.sub, email) ||
            _otherAccount(AccountIdentity.stored(prefs), claims.uid)) {
          return _end(email, 'mismatch', trigger, claims, token: token);
        }
        final uid = claims.uid;
        // Signed in before account ids were recorded. Still this session:
        // the keystore read above gave a sign-in time to replace it.
        if (uid != null &&
            AccountIdentity.needsAdopting(prefs) &&
            prefs.getString('user_email') == email) {
          await AccountIdentity.record(prefs, uid);
        }
        // A token that does not name its account is renewed now, not in a
        // week: the renewal names it, and until then nothing on the phone
        // can be opened for the account.
        if (uid != null && claims.expires.difference(now()) > renewWhenLeft) {
          return;
        }
      }
      final last = prefs.getInt(_attemptKey);
      if (last != null) {
        final since =
            now().difference(DateTime.fromMillisecondsSinceEpoch(last));
        if (!since.isNegative && since < renewAttemptEvery) return;
      }
      await prefs.setInt(_attemptKey, now().millisecondsSinceEpoch);
      // This is the server check a 401 at the same cold start would make;
      // counted, so it does not make a second one (the limiter allows 15 a
      // minute per IP, and a carrier NAT shares one IP).
      _lastServerCheck = now();
      if (await _refresh(token, email) == 401) {
        await _end(email, 'server', trigger, claims, token: token);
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
      if (await SessionTokenStore.instance.read() != token) return;
      final claims = readSessionClaims(token);
      if (claims != null) {
        if (!_sameAccount(claims.sub, email) ||
            _otherAccount(AccountIdentity.stored(prefs), claims.uid)) {
          return _end(email, 'mismatch', '401', claims, token: token);
        }
        // The server refused it AND it is past its own expiry: settled,
        // without asking again.
        if (claims.expires.isBefore(now())) {
          return _end(email, 'expired_local', '401', claims,
              token: token);
        }
      }
      final last = _lastServerCheck;
      if (last != null && now().difference(last) < serverCheckEvery) return;
      _lastServerCheck = now();
      // Renewing is the check: 200 means live (and fresher now), 401 means
      // over, anything else means nobody knows yet.
      if (await _refresh(token, email) == 401) {
        await _end(email, 'server', '401', claims, token: token);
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
        final freshId = fresh is String ? AccountIdentity.ofToken(fresh) : null;
        if (fresh is String &&
            fresh.isNotEmpty &&
            prefs.getString('user_email') == email &&
            !_otherAccount(AccountIdentity.stored(prefs), freshId) &&
            await SessionTokenStore.instance.replace(token, fresh)) {
          // A token from before tokens named their account comes back
          // naming it: from now on the phone knows whose its data is.
          if (freshId != null &&
              AccountIdentity.needsAdopting(prefs) &&
              prefs.getString('user_email') == email) {
            await AccountIdentity.record(prefs, freshId);
          }
          // The passkey is a copy of the session token. Left behind, it
          // would die on the old token's day 30. Only this account's: a
          // passkey another account left at the same address keeps its own.
          final passkey = await PasskeyStore.instance.read();
          if (passkey != null &&
              _sameAccount(passkey.email, email) &&
              !_otherAccount(
                  AccountIdentity.ofToken(passkey.token), freshId)) {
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

  /// The session for [email] is over: let it go without a wipe.
  ///
  /// Not `prefs.clear()`, which is what sign-out does and what a reinstall
  /// did: the account's trips saved on this phone, guest saves, the visit
  /// queue and settings stay for the traveller to come back to. Only
  /// [_sessionKeys] go, so the app is a guest's again and its sign-in page is
  /// one tap away.
  ///
  /// [token] is the session the verdict is about: the token that was
  /// refused, or found missing or mismatched. The end goes ahead only while
  /// the phone still holds that very token. A verdict takes a round trip,
  /// and the account can change meanwhile: signed out, and another account
  /// signed in -- at the same address, once an address has passed from one
  /// account to another. That account has a token of its own, and a late
  /// verdict on the old one must not sign it out or take its session. Null
  /// only for the traveller's own "Sign in" when the keystore cannot be
  /// read: the session on screen ends, whatever its token.
  Future<void> _end(String email, String reason, String trigger,
      SessionClaims? claims,
      {required String? token, bool openSignIn = false}) async {
    // Letting go causes 401s of its own -- push unregisters with the dead
    // token -- and one of those landing mid-way must not end it twice; nor
    // two ends started in one turn (Home's "Sign in" and a 401). Taken
    // before the first await, or both get past it.
    if (_ending) return;
    _ending = true;
    try {
      final prefs = await SharedPreferences.getInstance();
      // Someone signed in while this was being decided: theirs is not over.
      if (prefs.getString('user_email') != email) return;
      if (token != null && !await _stillHeld(token)) return;
      // Whose it was, read before the session keys go. The token's own
      // claim only for a session from before ids were recorded, and only
      // when the token is this address's: a mismatched one names another
      // account.
      final account = !AccountIdentity.needsAdopting(prefs)
          ? AccountIdentity.stored(prefs)
          : claims != null && _sameAccount(claims.sub, email)
              ? claims.uid
              : null;
      final minted = claims?.expires.subtract(const Duration(days: 30));
      reportEnded(reason, trigger,
          minted == null ? null : now().difference(minted).inDays);
      try {
        await _onSessionEnded?.call(email);
      } catch (e) {
        debugPrint('SessionGuard: release failed: $e');
      }
      // Asked again after letting go, which awaits: a sign-in may have
      // landed during it. From the check to the session keys going there is
      // no await (prefs update their copy at once and write behind), so no
      // sign-in can store a session of its own between the two.
      final tokenGone = token == null
          ? SessionTokenStore.instance.clear()
          : SessionTokenStore.instance.clearIfHeld(token);
      if (tokenGone == null) return;
      final keysGone = Future.wait([
        for (final key in _sessionKeys) prefs.remove(key),
        prefs.setString(endedEmailKey, email),
        if (account != null)
          prefs.setInt(endedAccountKey, account)
        else
          prefs.remove(endedAccountKey),
      ]);
      await tokenGone;
      await keysGone;
      // After the removals, as sign-out does (AccountCaches.clearAfterWipe):
      // its clear notifies, and a page reloading on that must find a guest.
      SavedSpotsStore.instance.clear();
      // Only for the end that actually happened: a "Sign in" that lost the
      // race to an automatic end would otherwise leave this set, and some
      // later sign-in would land on the sign-in tab.
      if (openSignIn) _signInRequested = true;
      AuthSync.instance.bump();
    } finally {
      _ending = false;
    }
  }

  bool _ending = false;

  /// Whether the phone still holds [token]. A keystore that cannot be read
  /// just now is no verdict: nothing is ended over it.
  static Future<bool> _stillHeld(String token) async {
    try {
      return await SessionTokenStore.instance.read() == token;
    } on SessionTokenUnavailable {
      return false;
    }
  }

  static bool _sameAccount(String a, String b) =>
      a.trim().toLowerCase() == b.trim().toLowerCase();

  /// Two account ids that are both known and differ. An unknown one (a token
  /// from before tokens named their account) is the server's to judge.
  static bool _otherAccount(int? a, int? b) => a != null && b != null && a != b;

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
    _signInRequested = false;
    _ending = false;
    _lifecycle?.dispose();
    _lifecycle = null;
    if (http.onSessionRejected == reportUnauthorized) {
      http.onSessionRejected = null;
    }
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
  const SessionClaims(this.sub, this.tv, this.expires, {this.uid});

  final String sub;
  final int tv;

  /// The account (`users.id`) the server minted the token for; null for a
  /// token from before tokens named their account.
  final int? uid;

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
    final uid = payload['uid'];
    return SessionClaims(
      (payload['sub'] ?? '').toString(),
      tv is num ? tv.toInt() : 0,
      DateTime.fromMillisecondsSinceEpoch((exp * 1000).round(), isUtc: true),
      uid: uid is int && uid > 0 ? uid : null,
    );
  } catch (_) {
    return null;
  }
}
