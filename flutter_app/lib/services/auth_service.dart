import 'dart:convert';
import 'package:flutter/foundation.dart' show visibleForTesting;
import 'package:google_sign_in/google_sign_in.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sign_in_with_apple/sign_in_with_apple.dart';
import 'secure_http.dart' as http;  // pinned client (SSL pinning + sanitizers)
import '../api_config.dart';
import 'account_identity.dart';
import 'auth_config.dart';
import 'json_body.dart';
import 'passkey_store.dart';
import 'session_token_store.dart';
import 'telemetry_service.dart';

/// Shown when sign-in fails for a reason the traveller cannot fix themselves.
const String _supportEmail = 'support@goyonders.com';

/// Result of a successful social sign-in, after the backend has verified the
/// provider token and issued a GoYo session.
class AuthResult {
  final String email;
  final String userName;
  final String displayName;
  final String sessionToken;
  final String? profileImageUrl;

  /// The account the server signed in (`users.id`), or null when it did not
  /// say or its two answers disagree ([AccountIdentity.resolve]).
  final int? accountId;

  AuthResult({
    required this.email,
    required this.userName,
    required this.displayName,
    required this.sessionToken,
    this.profileImageUrl,
    this.accountId,
  });

  factory AuthResult.fromResponse(Map<String, dynamic> body) {
    final user = (body['user'] as Map<String, dynamic>? ?? {});
    final userName = (user['user_name'] ?? '').toString();
    final first = (user['first_name'] ?? '').toString();
    final last = (user['last_name'] ?? '').toString();
    final display = [first, last].where((s) => s.isNotEmpty).join(' ');
    final token = (body['session_token'] ?? '').toString();
    return AuthResult(
      email: (user['email'] ?? '').toString(),
      userName: userName,
      displayName: display.isNotEmpty ? display : userName,
      sessionToken: token,
      profileImageUrl: (user['profile_image_url'] as String?),
      accountId: AccountIdentity.resolve(token, user['id']),
    );
  }
}

/// Handed back when the provider verified an email GoYo has never seen: there
/// is no account yet, so the app runs the sign-up flow and finishes with
/// [AuthService.completeSignup].
///
/// [ticket] is a short-lived server-signed token carrying the verified email —
/// the app never gets to name the address itself.
class SignupTicket {
  final String ticket;
  final String email;
  final String? suggestedFirstName;
  final String? suggestedLastName;

  SignupTicket({
    required this.ticket,
    required this.email,
    this.suggestedFirstName,
    this.suggestedLastName,
  });

  factory SignupTicket.fromResponse(Map<String, dynamic> body) => SignupTicket(
        ticket: (body['signup_ticket'] ?? '').toString(),
        email: (body['email'] ?? '').toString(),
        suggestedFirstName: body['suggested_first_name'] as String?,
        suggestedLastName: body['suggested_last_name'] as String?,
      );
}

/// What a social sign-in produced: either a ready session ([signedIn]) or a
/// sign-up that still has to be filled in ([signupRequired]). Exactly one of
/// the two fields is non-null.
class AuthOutcome {
  final AuthResult? signedIn;
  final SignupTicket? signupRequired;

  const AuthOutcome._({this.signedIn, this.signupRequired});

  factory AuthOutcome.fromResponse(Map<String, dynamic> body) {
    if ((body['status'] ?? '').toString() == 'signup_required') {
      final ticket = SignupTicket.fromResponse(body);
      if (ticket.ticket.isEmpty || ticket.email.isEmpty) {
        throw AuthException('Sign-up could not be started. Please try again.');
      }
      return AuthOutcome._(signupRequired: ticket);
    }
    final result = AuthResult.fromResponse(body);
    if (result.email.isEmpty) {
      throw AuthException('Sign-in succeeded but no account was returned.');
    }
    return AuthOutcome._(signedIn: result);
  }

  bool get needsSignup => signupRequired != null;
}

/// A user-facing sign-in failure with a message ready to show in a snackbar.
class AuthException implements Exception {
  final String message;

  /// True only for a genuine "the user changed their mind" cancellation, which
  /// is the one failure worth staying silent about.
  ///
  /// This is a flag rather than a check on [message] because it used to be the
  /// latter: the login screen compared the text against 'Sign-in cancelled',
  /// which meant any rewording silently re-enabled the bug it was guarding.
  final bool cancelled;

  AuthException(this.message, {this.cancelled = false});
  @override
  String toString() => message;
}

/// Handles the full social sign-in flow:
///  1. get a signed ID token from Google / Apple on the device,
///  2. POST it to the backend, which verifies it and either returns a session
///     token (returning traveller) or a sign-up ticket (first time here),
///  3. hand the outcome back to the UI.
///
/// The client never asserts identity itself — the server decides.
class AuthService {
  AuthService._();
  static final AuthService instance = AuthService._();

  bool _googleReady = false;

  Future<void> _ensureGoogleInitialized() async {
    if (_googleReady) return;
    await GoogleSignIn.instance.initialize(
      // null on Android — see AuthConfig.platformClientId.
      clientId: AuthConfig.platformClientId,
      serverClientId: AuthConfig.googleServerClientId,
    );
    _googleReady = true;
  }

  /// Interactive Google sign-in. Throws [AuthException] on any failure.
  /// Turn a [GoogleSignInException] into something the user and we can both
  /// act on.
  ///
  /// The subtlety that cost real debugging time: Credential Manager reports
  /// server-side configuration failures as `canceled`. An unregistered
  /// package/certificate pair (`UNREGISTERED_ON_API_CONSOLE`) arrives here
  /// looking exactly like a dismissed account chooser, so the old code — which
  /// silenced every cancellation — showed the user nothing at all while
  /// sign-in was completely broken.
  ///
  /// A real cancellation carries no description and no details; a failure
  /// dressed as one does. That is the distinction used below. Every failure is
  /// reported to diagnostics either way, so this class of breakage can never
  /// again be invisible from both sides at once.
  AuthException _googleFailure(GoogleSignInException e) {
    final detail = [
      if (e.description != null && e.description!.isNotEmpty) e.description,
      if (e.details != null) e.details.toString(),
    ].join(' ');

    TelemetryService.instance.recordSignInFailure(
      'google', e.code.name,
      detail: detail.isEmpty ? 'no detail' : detail,
    );

    if (e.code == GoogleSignInExceptionCode.canceled && detail.isEmpty) {
      return AuthException('Sign-in cancelled', cancelled: true);
    }

    switch (e.code) {
      case GoogleSignInExceptionCode.clientConfigurationError:
      case GoogleSignInExceptionCode.providerConfigurationError:
        return AuthException(
            "Google sign-in isn't set up correctly for this version of GoYo. "
            "We've been notified — please try Apple sign-in if you have it, or "
            'get in touch at $_supportEmail.');
      case GoogleSignInExceptionCode.canceled:
        // A "cancellation" that brought detail with it is a real failure.
        return AuthException(
            "Google couldn't complete sign-in for this build of GoYo. We've "
            'been notified — please try again, or contact $_supportEmail.');
      case GoogleSignInExceptionCode.interrupted:
        return AuthException('Sign-in was interrupted. Please try again.');
      case GoogleSignInExceptionCode.uiUnavailable:
        return AuthException(
            "Google sign-in couldn't open on this device. Check that Google "
            'Play services is up to date, then try again.');
      case GoogleSignInExceptionCode.userMismatch:
        return AuthException(
            'That was a different Google account. Please pick the one you '
            'signed up with.');
      case GoogleSignInExceptionCode.unknownError:
        return AuthException('Google sign-in failed. Please try again.');
    }
  }

  Future<AuthOutcome> signInWithGoogle() async {
    if (!AuthConfig.googleConfigured) {
      throw AuthException(
        "Google sign-in isn't configured yet. Add your OAuth client IDs in "
        "lib/services/auth_config.dart.",
      );
    }
    await _ensureGoogleInitialized();

    final signIn = GoogleSignIn.instance;
    if (!signIn.supportsAuthenticate()) {
      throw AuthException(
        "Google sign-in isn't supported on this platform. Try a mobile device.",
      );
    }

    final GoogleSignInAccount account;
    try {
      account = await signIn.authenticate(scopeHint: const ['email', 'profile']);
    } on GoogleSignInException catch (e) {
      throw _googleFailure(e);
    }

    final idToken = account.authentication.idToken;
    if (idToken == null || idToken.isEmpty) {
      throw AuthException(
        'Google did not return an ID token. Check the serverClientId (Web '
        'client ID) in auth_config.dart.',
      );
    }
    return _exchange('/api/auth/google', {'id_token': idToken});
  }

  /// Interactive Apple sign-in. Throws [AuthException] on any failure.
  Future<AuthOutcome> signInWithApple() async {
    if (!await SignInWithApple.isAvailable()) {
      throw AuthException(
        'Sign in with Apple is only available on Apple devices.',
      );
    }
    final AuthorizationCredentialAppleID credential;
    try {
      credential = await SignInWithApple.getAppleIDCredential(
        scopes: const [
          AppleIDAuthorizationScopes.email,
          AppleIDAuthorizationScopes.fullName,
        ],
      );
    } on SignInWithAppleAuthorizationException catch (e) {
      if (e.code == AuthorizationErrorCode.canceled) {
        throw AuthException('Sign-in cancelled', cancelled: true);
      }
      TelemetryService.instance
          .recordSignInFailure('apple', e.code.name, detail: e.message);
      throw AuthException('Apple sign-in failed: ${e.message}');
    }

    final identityToken = credential.identityToken;
    if (identityToken == null || identityToken.isEmpty) {
      throw AuthException('Apple did not return an identity token.');
    }
    return _exchange('/api/auth/apple', {
      'identity_token': identityToken,
      // Apple only sends the name on the very first sign-in; forward it so the
      // backend can save it before Apple stops returning it.
      'given_name': credential.givenName,
      'family_name': credential.familyName,
    });
  }

  /// POSTs the provider token to the backend and parses the response into
  /// either a session or a sign-up ticket.
  Future<AuthOutcome> _exchange(String path, Map<String, dynamic> body) async {
    final json = await _post(path, body, 'Sign-in failed');
    return AuthOutcome.fromResponse(json);
  }

  // ── Sign-up (new travellers) ────────────────────────────────────────────
  // The email is already provider-verified, but GoYo also confirms it with a
  // 6-digit code mailed by the GoYo team before any account is created.

  /// Asks the backend to email the confirmation code for [ticket]. Returns
  /// false when the address turns out to already have an account.
  Future<bool> sendSignupCode(SignupTicket ticket) async {
    final json = await _post('/api/auth/signup/send-code',
        {'signup_ticket': ticket.ticket}, 'Could not send the code');
    return (json['status'] ?? '').toString() != 'already_registered';
  }

  /// Final step: the code plus the details collected during onboarding. On
  /// success the account exists and a session token comes back.
  Future<AuthResult> completeSignup({
    required SignupTicket ticket,
    required String code,
    required String firstName,
    required String lastName,
    required String dob,
    required String gender,
    String? referralCode,
  }) async {
    final json = await _post(
      '/api/auth/signup/complete',
      {
        'signup_ticket': ticket.ticket,
        'code': code,
        'first_name': firstName,
        'last_name': lastName,
        'dob': dob,
        'gender': gender,
        if (referralCode != null && referralCode.isNotEmpty)
          'referral_code': referralCode,
      },
      'Could not create your account',
    );
    final result = AuthResult.fromResponse(json);
    if (result.email.isEmpty) {
      throw AuthException('Sign-up succeeded but no account was returned.');
    }
    final prefs = await SharedPreferences.getInstance();
    await prefs.remove('pending_referral_code');
    return result;
  }

  /// One JSON POST to the auth API, with the shared error handling every step
  /// of the flow needs.
  Future<Map<String, dynamic>> _post(
      String path, Map<String, dynamic> body, String fallbackError) async {
    // A referral code entered before signing in rewards its owner if this
    // flow ends up creating a brand-new account.
    final prefs = await SharedPreferences.getInstance();
    final referralCode = prefs.getString('pending_referral_code');
    if (referralCode != null &&
        referralCode.isNotEmpty &&
        !body.containsKey('referral_code')) {
      body = {...body, 'referral_code': referralCode};
    }

    final http.Response res;
    try {
      res = await http
          .post(
            Uri.parse('${ApiConfig.baseUrl}$path'),
            headers: {'Content-Type': 'application/json'},
            body: jsonEncode(body),
          )
          .timeout(const Duration(seconds: 20));
    } catch (_) {
      throw AuthException('Could not reach the GoYo server. Check your '
          'connection and try again.');
    }

    if (res.statusCode == 200) {
      final decoded = jsonDecode(res.body);
      if (decoded is! Map<String, dynamic>) {
        throw AuthException(fallbackError);
      }
      return decoded;
    }

    String detail = fallbackError;
    try {
      final parsed = jsonDecode(res.body);
      if (parsed is Map && parsed['detail'] != null) {
        detail = parsed['detail'].toString();
      }
    } catch (_) {}
    throw AuthException(detail);
  }

  /// `Authorization: Bearer <session token>` for endpoints that verify the
  /// session server-side, or an empty map when there is no token (the request
  /// then gets whatever the server serves anonymously). A keystore that
  /// cannot be read just now counts as no token.
  static Future<Map<String, String>> authHeaders() async {
    final String token;
    try {
      token = await SessionTokenStore.instance.read();
    } on SessionTokenUnavailable {
      return {};
    }
    return token.isEmpty ? {} : {'Authorization': 'Bearer $token'};
  }

  /// The client [revokeSession] posts through, swappable for tests as
  /// `TileCache.client` is. In production it is the one pinned client every
  /// other call already goes through.
  ///
  /// `late` so that client is built on first use rather than with [instance]:
  /// a test binding refuses to create an HttpClient outside a test, and tests
  /// swap this before it is ever read.
  @visibleForTesting
  late http.Client client = http.pinnedClient;

  /// How long a sign-out waits for the server. Nothing on screen waits on it;
  /// only a passkey tap made in the same breath does, through
  /// [pendingRevocation], so it must end. It bounds the wait, not the request:
  /// package:http cannot abort one, so a logout given up on may still land.
  static const Duration kLogoutTimeout = Duration(seconds: 10);
  @visibleForTesting
  Duration logoutTimeout = kLogoutTimeout;

  Future<void> _revoking = Future.value();

  /// The sign-out still talking to the server, or a completed future.
  ///
  /// A passkey sign-in waits on this: the logout is re-issuing the very token
  /// that sign-in is about to spend, and the old one is dead once the server
  /// bumps. Never completes with an error.
  Future<void> get pendingRevocation => _revoking;

  /// Ends the session on the server, not just on the phone.
  ///
  /// Sign-out used to only forget the token locally, so a token lifted from a
  /// backup, a proxy log or a rooted handset kept working for the rest of its
  /// 30 days after the traveller thought they had signed out.
  ///
  /// [auth] must be captured with [authHeaders] BEFORE SharedPreferences is
  /// cleared. secure_http's automatic header is no substitute: it reads prefs
  /// inside `send()`, which races the wipe and can go out with no token at
  /// all, and the server treats a tokenless logout as a no-op. An empty
  /// [auth] (a guest, or a session already gone) sends nothing.
  ///
  /// [keep] is this device's passkey for the account signing out. The passkey
  /// is a keystore copy of the very token being revoked, so the server is
  /// asked to re-issue it at the new version and the fresh token goes back
  /// into the passkey; without that, the next passkey sign-in fails as
  /// "expired".
  ///
  /// Fire-and-forget: an offline sign-out still completes at once, and the
  /// token then lives out its expiry. Retrying later was rejected — it would
  /// mean keeping the old token on disk after sign-out, which is the exposure
  /// this closes. It signs the account out everywhere, passkeys enrolled on
  /// other phones included. Back-to-back sign-outs are chained, so an older
  /// re-issue can never land after a newer one.
  void revokeSession(Map<String, String> auth, {PasskeyRecord? keep}) {
    if (auth.isEmpty) return;
    _revoking = _revoking.then((_) => _revoke(auth, keep));
  }

  Future<void> _revoke(Map<String, String> auth, PasskeyRecord? keep) async {
    try {
      final res = await client
          .post(
            Uri.parse('${ApiConfig.baseUrl}/api/auth/logout'),
            headers: {...auth, 'Content-Type': 'application/json'},
            body: jsonEncode({'reissue': keep != null}),
          )
          .timeout(logoutTimeout);
      if (keep == null || res.statusCode != 200) return;
      final fresh = decodeJsonMap(res.body)?['token'];
      if (fresh is! String || fresh.isEmpty) return;
      // Re-read rather than trust [keep]: someone else may have signed in
      // during the round trip and cleared or replaced the passkey. A late
      // write must not bring it back, or overwrite theirs -- even at the
      // same address, which can belong to another account by now: only the
      // passkey that was kept, by its token, gets the fresh one.
      final current = await PasskeyStore.instance.read();
      if (current != null &&
          current.email == keep.email &&
          current.token == keep.token) {
        await PasskeyStore.instance.save(
          email: current.email,
          name: current.name,
          token: fresh,
        );
      }
    } catch (_) {
      // Offline, timed out, or an unreadable answer. A sign-out always
      // completes on the device, and the passkey keeps the token it had.
    }
  }

  /// Clears the Google session so the account picker shows next time.
  Future<void> signOut() async {
    try {
      if (_googleReady) await GoogleSignIn.instance.signOut();
    } catch (_) {}
  }
}
