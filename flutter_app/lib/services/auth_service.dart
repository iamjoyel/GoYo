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

/// A user-facing sign-in failure with a message ready to show in a snackbar.
class AuthException implements Exception {
  final String message;
  AuthException(this.message);
  @override
  String toString() => message;
}

/// Handles the full social sign-in flow:
///  1. get a signed ID token from Google / Apple on the device,
///  2. POST it to the backend, which verifies it and returns a session token,
///  3. hand the verified account back to the UI.
///
/// The client never asserts identity itself — the server decides.
class AuthService {
  AuthService._();
  static final AuthService instance = AuthService._();

  bool _googleReady = false;

  Future<void> _ensureGoogleInitialized() async {
    if (_googleReady) return;
    await GoogleSignIn.instance.initialize(
      clientId: AuthConfig.googleIosClientId,
      serverClientId: AuthConfig.googleServerClientId,
    );
    _googleReady = true;
  }

  /// Interactive Google sign-in. Throws [AuthException] on any failure.
  Future<AuthResult> signInWithGoogle() async {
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
  Future<AuthResult> signInWithApple() async {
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

  /// POSTs the provider token to the backend and parses the session response.
  Future<AuthResult> _exchange(String path, Map<String, dynamic> body) async {
    // A referral code entered before signing in rewards its owner if this
    // OAuth sign-in ends up creating a brand-new account.
    final prefs = await SharedPreferences.getInstance();
    final referralCode = prefs.getString('pending_referral_code');
    if (referralCode != null && referralCode.isNotEmpty) {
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
      throw AuthException('Could not reach the GoYo server. Is it running?');
    }

    if (res.statusCode == 200) {
      await prefs.remove('pending_referral_code');
      final result = AuthResult.fromResponse(jsonDecode(res.body));
      if (result.email.isEmpty) {
        throw AuthException('Sign-in succeeded but no account was returned.');
      }
      return result;
    }

    String detail = 'Sign-in failed';
    try {
      final parsed = jsonDecode(res.body);
      if (parsed is Map && parsed['detail'] != null) {
        detail = parsed['detail'].toString();
      }
    } catch (_) {}
    throw AuthException(detail);
  }

  /// Clears the Google session so the account picker shows next time.
  Future<void> signOut() async {
    try {
      if (_googleReady) await GoogleSignIn.instance.signOut();
    } catch (_) {}
  }
}
