import 'dart:convert';
import 'package:flutter/foundation.dart'
    show defaultTargetPlatform, kIsWeb, TargetPlatform;
import 'package:flutter/material.dart';
import 'package:google_fonts/google_fonts.dart';
import 'services/secure_http.dart' as http;  // pinned client (SSL pinning + sanitizers)
import 'package:shared_preferences/shared_preferences.dart';
import 'main.dart';
import 'api_config.dart';
import 'app_theme.dart';
import 'widgets/biometric_auth_sheet.dart';
import 'services/auth_service.dart';
import 'services/guest_store.dart';
import 'services/settings_service.dart';
import 'services/passkey_store.dart';
import 'signup_flow_page.dart';
import 'widgets/google_mark.dart';
import 'legal_pages.dart';

/// Which social sign-in buttons this platform offers.
///
/// Android → Google. iOS → Google **and** Sign in with Apple (App Store review
/// guideline 4.8 requires Apple to be offered wherever another social login is,
/// and no less prominently — so it leads on Apple devices).
bool get _showAppleSignIn =>
    !kIsWeb &&
    (defaultTargetPlatform == TargetPlatform.iOS ||
        defaultTargetPlatform == TargetPlatform.macOS);

class LoginPage extends StatefulWidget {
  const LoginPage({super.key});

  @override
  State<LoginPage> createState() => _LoginPageState();
}

class _LoginPageState extends State<LoginPage> {
  bool _isLoading = false;

  // Passkey state (password-less biometric login for returning users on a
  // device where they already enabled it in Login & security).
  bool _hasPasskey = false;
  String _passkeyEmail = '';
  String _passkeyName = '';

  @override
  void initState() {
    super.initState();
    _checkDevicePasskey();
  }

  Future<void> _checkDevicePasskey() async {
    // Reads the token too, so a half-record (metadata with no keystore entry)
    // can't produce a shortcut that fails at the last step.
    final record = await PasskeyStore.instance.read();
    if (record == null) return;

    // The passkey is only as real as the device challenge behind it. If the
    // screen lock and every biometric have been removed since it was set up,
    // there is nothing left to verify — so hide the shortcut rather than offer
    // a button that can only fail. Google/Apple sign-in still works.
    if (!await BiometricAvailability.isAvailable()) return;

    if (!mounted) return;
    setState(() {
      _hasPasskey = true;
      _passkeyEmail = record.email;
      _passkeyName = record.name;
    });
  }

  void _showError(String message) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(message),
        behavior: SnackBarBehavior.floating,
        backgroundColor: GoYo.navy,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
        margin: const EdgeInsets.fromLTRB(20, 0, 20, 20),
      ),
    );
  }

  /// Stores a verified session and enters the app. The backend has already
  /// authenticated the account and issued the session token — the client never
  /// creates accounts by itself.
  Future<void> _completeOAuthSignIn(AuthResult result) async {
    final prefs = await SharedPreferences.getInstance();
    // Drop any leftovers from a previous account on this device.
    await prefs.remove('profile_image_url');
    // Including a passkey belonging to someone else: it survives sign-out on
    // purpose, but once a different traveller signs in on this phone, offering
    // the previous account's shortcut would be both confusing and a way back
    // into an account this user has no claim to.
    if (!await PasskeyStore.instance.isEnabledFor(result.email)) {
      await PasskeyStore.instance.clear();
    }
    await prefs.setString('user_email', result.email);
    await prefs.setString('user_name', result.userName);
    await prefs.setString('session_token', result.sessionToken);
    final firstName = result.displayName.split(' ').first;
    await prefs.setString(
        'first_name', firstName.isNotEmpty ? firstName : 'Traveler');
    if (result.profileImageUrl != null &&
        result.profileImageUrl!.isNotEmpty) {
      await prefs.setString('profile_image_url', result.profileImageUrl!);
    }
    // Carry any guest data (saved spots, itinerary history) into the account.
    await GuestStore.migrateToAccount(result.email);
    SettingsService.instance.recordLoginEvent(); // device history
    _navigateToHome();
  }

  /// Google/Apple came back: either the traveller already has an account (sign
  /// them straight in) or this email is new, and the sign-up flow collects
  /// their details and confirms the address before anything is created.
  Future<void> _handleOutcome(AuthOutcome outcome) async {
    if (!outcome.needsSignup) {
      await _completeOAuthSignIn(outcome.signedIn!);
      return;
    }
    if (!mounted) return;
    setState(() => _isLoading = false);
    final result = await Navigator.push<AuthResult>(
      context,
      MaterialPageRoute(
        builder: (_) => SignupFlowPage(ticket: outcome.signupRequired!),
      ),
    );
    if (result != null) {
      setState(() => _isLoading = true);
      await _completeOAuthSignIn(result);
    }
  }

  void _navigateToHome() {
    if (mounted) {
      Navigator.pushReplacement(
        context,
        MaterialPageRoute(builder: (context) => const MainScreen()),
      );
    }
  }

  // ── Google ─────────────────────────────────────────────────────────────
  // Real OAuth: google_sign_in returns a signed ID token, the backend verifies
  // it against Google's public keys and issues a GoYo session.
  Future<void> _loginWithGoogle() async {
    setState(() => _isLoading = true);
    try {
      await _handleOutcome(await AuthService.instance.signInWithGoogle());
    } on AuthException catch (e) {
      // Silent only for a real cancellation. Matching on the message text used
      // to hide genuine configuration failures, which Credential Manager
      // reports as cancellations.
      if (!e.cancelled) _showError(e.message);
    } catch (_) {
      _showError('Google sign-in failed. Please try again.');
    } finally {
      if (mounted) setState(() => _isLoading = false);
    }
  }

  // ── Apple ──────────────────────────────────────────────────────────────
  Future<void> _loginWithApple() async {
    setState(() => _isLoading = true);
    try {
      await _handleOutcome(await AuthService.instance.signInWithApple());
    } on AuthException catch (e) {
      // Silent only for a real cancellation. Matching on the message text used
      // to hide genuine configuration failures, which Credential Manager
      // reports as cancellations.
      if (!e.cancelled) _showError(e.message);
    } catch (_) {
      _showError('Apple sign-in failed. Please try again.');
    } finally {
      if (mounted) setState(() => _isLoading = false);
    }
  }

  // ── Passkey (biometric) ────────────────────────────────────────────────
  void _loginWithPasskey() {
    if (!_hasPasskey) return;
    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (context) => BiometricAuthSheet(
        title: 'Sign in with Passkey',
        subtitle: "Confirm it's you to sign in as $_passkeyEmail",
        onSuccess: _completePasskeySignIn,
        // A failed or cancelled challenge must not sign anyone in.
        onFailure: _showError,
      ),
    );
  }

  /// Passkey sign-in only ever resumes an account that already exists — it
  /// never creates one. If the account is gone, the passkey is cleared and the
  /// traveller is sent back to Google / Apple.
  Future<void> _completePasskeySignIn() async {
    setState(() => _isLoading = true);
    try {
      // Restore the session token BEFORE the lookup: /api/app/user/{email} is
      // token-gated now, so an unauthenticated check would 401 and look like
      // a deleted account.
      final record = await PasskeyStore.instance.read();
      if (record == null) {
        await _forgetPasskey();
        _showError('Your passkey is no longer available. Please sign in again.');
        return;
      }
      final prefs0 = await SharedPreferences.getInstance();
      await prefs0.setString('session_token', record.token);

      final res = await http
          .get(Uri.parse('${ApiConfig.baseUrl}/api/app/user/$_passkeyEmail'))
          .timeout(const Duration(seconds: 20));
      if (res.statusCode != 200) {
        await _forgetPasskey();
        // A 401 here is almost always the 30-day session token expiring, not a
        // deleted account — saying "no longer available" sent people hunting
        // for a problem that didn't exist.
        _showError(res.statusCode == 401
            ? 'Your passkey has expired. Please sign in again.'
            : 'That account is no longer available. Please sign in again.');
        return;
      }
      final data = jsonDecode(res.body) as Map<String, dynamic>;
      final userName = (data['user_name'] ?? '').toString();
      final first = (data['first_name'] ?? '').toString();

      final prefs = await SharedPreferences.getInstance();
      await prefs.remove('profile_image_url');
      await prefs.setString('user_email', _passkeyEmail);
      await prefs.setString(
          'user_name', userName.isNotEmpty ? userName : _passkeyName);
      await prefs.setString(
          'first_name',
          first.isNotEmpty
              ? first
              : (_passkeyName.split(' ').first.isNotEmpty
                  ? _passkeyName.split(' ').first
                  : 'Traveler'));
      await GuestStore.migrateToAccount(_passkeyEmail);
      SettingsService.instance.recordLoginEvent();
      _navigateToHome();
    } catch (_) {
      _showError('Could not reach the GoYo server. Check your connection.');
    } finally {
      if (mounted) setState(() => _isLoading = false);
    }
  }

  Future<void> _forgetPasskey() async {
    await PasskeyStore.instance.clear();
    if (mounted) setState(() => _hasPasskey = false);
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: GoYo.navy,
      body: Stack(
        children: [
          // Decorative backdrop
          Positioned(
            top: -90,
            right: -70,
            child: Container(
              width: 260,
              height: 260,
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                color: GoYo.teal.withValues(alpha: 0.10),
              ),
            ),
          ),
          Positioned(
            top: 120,
            left: -100,
            child: Container(
              width: 220,
              height: 220,
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                color: Colors.white.withValues(alpha: 0.04),
              ),
            ),
          ),
          // Light/dark switch — available before signing in.
          Positioned(
            top: 0,
            right: 16,
            child: SafeArea(
              child: Semantics(
                label: 'Toggle dark theme',
                button: true,
                child: GestureDetector(
                  onTap: () => ThemeController.instance.toggle(),
                  child: Container(
                    margin: const EdgeInsets.only(top: 10),
                    width: 44,
                    height: 44,
                    decoration: BoxDecoration(
                      color: Colors.white.withValues(alpha: 0.08),
                      shape: BoxShape.circle,
                      border: Border.all(
                        color: Colors.white.withValues(alpha: 0.15),
                      ),
                    ),
                    child: Icon(
                      GoYo.dark
                          ? Icons.light_mode_rounded
                          : Icons.dark_mode_rounded,
                      color: GoYo.teal,
                      size: 21,
                    ),
                  ),
                ),
              ),
            ),
          ),
          SafeArea(
            child: Column(
              children: [
                // ── Brand hero ──
                Expanded(
                  child: Center(
                    child: SingleChildScrollView(
                      padding: const EdgeInsets.symmetric(horizontal: 32),
                      child: Column(
                        children: [
                          Container(
                            width: 76,
                            height: 76,
                            decoration: BoxDecoration(
                              gradient: const LinearGradient(
                                begin: Alignment.topLeft,
                                end: Alignment.bottomRight,
                                colors: [GoYo.teal, Color(0xFF17BBAE)],
                              ),
                              borderRadius: BorderRadius.circular(22),
                              boxShadow: [
                                BoxShadow(
                                  color: GoYo.teal.withValues(alpha: 0.35),
                                  blurRadius: 30,
                                  offset: const Offset(0, 10),
                                ),
                              ],
                            ),
                            child: Icon(Icons.travel_explore_rounded,
                                color: GoYo.ink, size: 38),
                          ),
                          const SizedBox(height: 22),
                          Text(
                            'GoYo',
                            style: GoogleFonts.inter(
                              fontSize: 38,
                              fontWeight: FontWeight.w800,
                              color: Colors.white,
                              letterSpacing: -1,
                            ),
                          ),
                          const SizedBox(height: 10),
                          Text(
                            'Your next adventure\nstarts here',
                            textAlign: TextAlign.center,
                            style: GoogleFonts.inter(
                              fontSize: 21,
                              fontWeight: FontWeight.w700,
                              color: Colors.white.withValues(alpha: 0.92),
                              height: 1.25,
                              letterSpacing: -0.4,
                            ),
                          ),
                          const SizedBox(height: 8),
                          Text(
                            'Discover places, save your favourites and\nplan day-by-day trips in seconds.',
                            textAlign: TextAlign.center,
                            style: TextStyle(
                              fontSize: 13.5,
                              color: Colors.white.withValues(alpha: 0.55),
                              height: 1.45,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),

                // ── Sign-in panel ──
                Container(
                  padding: const EdgeInsets.fromLTRB(24, 26, 24, 28),
                  decoration: BoxDecoration(
                    color: GoYo.card,
                    borderRadius: BorderRadius.vertical(top: Radius.circular(30)),
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      if (_isLoading)
                        const Padding(
                          padding: EdgeInsets.symmetric(vertical: 40),
                          child: Center(
                            child: CircularProgressIndicator(
                                color: GoYo.tealDark),
                          ),
                        )
                      else ...[
                        Text(
                          'Sign in or create an account',
                          textAlign: TextAlign.center,
                          style: GoogleFonts.inter(
                            fontSize: 15,
                            fontWeight: FontWeight.w800,
                            color: GoYo.ink,
                            letterSpacing: -0.2,
                          ),
                        ),
                        const SizedBox(height: 4),
                        Text(
                          "New here? We'll walk you through it.",
                          textAlign: TextAlign.center,
                          style: TextStyle(
                              fontSize: 12.5, color: GoYo.textMuted),
                        ),
                        const SizedBox(height: 20),
                        // Apple leads on iOS/macOS; Android sees Google only.
                        if (_showAppleSignIn) ...[
                          _authButton(
                            onTap: _loginWithApple,
                            background: GoYo.dark ? Colors.white : Colors.black,
                            leading: Icon(Icons.apple,
                                color: GoYo.dark ? Colors.black : Colors.white,
                                size: 23),
                            label: 'Continue with Apple',
                            labelColor:
                                GoYo.dark ? Colors.black : Colors.white,
                          ),
                          const SizedBox(height: 12),
                        ],
                        _authButton(
                          onTap: _loginWithGoogle,
                          background: Colors.white,
                          border: GoYo.line,
                          leading: _buildGoogleIcon(size: 20),
                          label: 'Continue with Google',
                          labelColor: GoYo.navy,
                        ),
                        if (_hasPasskey) ...[
                          const SizedBox(height: 18),
                          GestureDetector(
                            onTap: _loginWithPasskey,
                            child: Row(
                              mainAxisAlignment: MainAxisAlignment.center,
                              children: [
                                const Icon(Icons.fingerprint_rounded,
                                    size: 19, color: GoYo.tealDark),
                                const SizedBox(width: 6),
                                Text(
                                  'Sign in with passkey',
                                  style: GoogleFonts.inter(
                                    fontSize: 13.5,
                                    fontWeight: FontWeight.w700,
                                    color: GoYo.tealDark,
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ],
                        const SizedBox(height: 18),
                        Text.rich(
                          TextSpan(
                            text: 'By continuing you agree to our ',
                            children: [
                              WidgetSpan(
                                alignment: PlaceholderAlignment.middle,
                                child: _legalLink('Terms of Service',
                                    () => _openLegal(LegalDoc.terms)),
                              ),
                              const TextSpan(text: ' and '),
                              WidgetSpan(
                                alignment: PlaceholderAlignment.middle,
                                child: _legalLink('Privacy Policy',
                                    () => _openLegal(LegalDoc.privacy)),
                              ),
                              const TextSpan(text: '.'),
                            ],
                          ),
                          textAlign: TextAlign.center,
                          style: TextStyle(
                            fontSize: 11.5,
                            color: GoYo.textMuted,
                            height: 1.4,
                          ),
                        ),
                      ],
                    ],
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  /// Tappable underlined link used inside the "By continuing…" caption.
  Widget _legalLink(String label, VoidCallback onTap) {
    return GestureDetector(
      onTap: onTap,
      child: Text(
        label,
        style: TextStyle(
          fontSize: 11.5,
          height: 1.4,
          color: GoYo.tealDark,
          fontWeight: FontWeight.w700,
          decoration: TextDecoration.underline,
          decorationColor: GoYo.tealDark,
        ),
      ),
    );
  }

  void _openLegal(LegalDoc doc) {
    Navigator.push(
      context,
      MaterialPageRoute(builder: (_) => LegalDocumentPage(doc: doc)),
    );
  }

  Widget _authButton({
    required VoidCallback onTap,
    required Color background,
    Color? border,
    required Widget leading,
    required String label,
    required Color labelColor,
  }) {
    return Semantics(
      button: true,
      label: label,
      child: GestureDetector(
        onTap: onTap,
        child: Container(
          padding: const EdgeInsets.symmetric(vertical: 14),
          decoration: BoxDecoration(
            color: background,
            borderRadius: BorderRadius.circular(16),
            border:
                border != null ? Border.all(color: border, width: 1.5) : null,
            boxShadow: border == null ? null : GoYo.softShadow,
          ),
          child: Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              leading,
              const SizedBox(width: 10),
              Text(
                label,
                style: GoogleFonts.inter(
                  fontSize: 15,
                  fontWeight: FontWeight.w700,
                  color: labelColor,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildGoogleIcon({double size = 20}) => GoogleMark(size: size);
}
