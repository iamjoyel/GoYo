import 'dart:convert';
import 'package:google_sign_in/google_sign_in.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sign_in_with_apple/sign_in_with_apple.dart';
import 'secure_http.dart' as http;  // pinned client (SSL pinning + sanitizers)
import '../api_config.dart';
import 'auth_config.dart';

/// Result of a successful social sign-in, after the backend has verified the
/// provider token and issued a GoYo session.
class AuthResult {
  final String email;
  final String userName;
  final String displayName;
  final String sessionToken;
  final String? profileImageUrl;

  AuthResult({
    required this.email,
    required this.userName,
    required this.displayName,
    required this.sessionToken,
    this.profileImageUrl,
  });

  factory AuthResult.fromResponse(Map<String, dynamic> body) {
    final user = (body['user'] as Map<String, dynamic>? ?? {});
    final userName = (user['user_name'] ?? '').toString();
    final first = (user['first_name'] ?? '').toString();
    final last = (user['last_name'] ?? '').toString();
    final display = [first, last].where((s) => s.isNotEmpty).join(' ');
    return AuthResult(
      email: (user['email'] ?? '').toString(),
      userName: userName,
      displayName: display.isNotEmpty ? display : userName,
      sessionToken: (body['session_token'] ?? '').toString(),
      profileImageUrl: (user['profile_image_url'] as String?),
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
  AuthException(this.message);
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
      if (e.code == GoogleSignInExceptionCode.canceled) {
        throw AuthException('Sign-in cancelled');
      }
      throw AuthException('Google sign-in failed: ${e.description ?? e.code.name}');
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
        throw AuthException('Sign-in cancelled');
      }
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
  /// then gets whatever the server serves anonymously).
  static Future<Map<String, String>> authHeaders() async {
    final prefs = await SharedPreferences.getInstance();
    final token = prefs.getString('session_token') ?? '';
    return token.isEmpty ? {} : {'Authorization': 'Bearer $token'};
  }

  /// Clears the Google session so the account picker shows next time.
  Future<void> signOut() async {
    try {
      if (_googleReady) await GoogleSignIn.instance.signOut();
    } catch (_) {}
  }
}
