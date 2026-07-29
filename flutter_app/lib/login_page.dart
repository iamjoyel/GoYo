import 'dart:convert';
import 'dart:math';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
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
import 'legal_pages.dart';

class LoginPage extends StatefulWidget {
  const LoginPage({super.key});

  @override
  State<LoginPage> createState() => _LoginPageState();
}

class _LoginPageState extends State<LoginPage> {
  bool _isLoading = false;

  // Passkey state (password-less biometric login for returning users)
  bool _hasPasskey = false;
  String _passkeyEmail = '';
  String _passkeyName = '';

  @override
  void initState() {
    super.initState();
    _checkDevicePasskey();
  }

  Future<void> _checkDevicePasskey() async {
    final prefs = await SharedPreferences.getInstance();
    final enabled = prefs.getBool('goyo_passkey_enabled') ?? false;
    final email = prefs.getString('goyo_passkey_email') ?? '';
    final name = prefs.getString('goyo_passkey_name') ?? '';

    if (enabled && email.isNotEmpty && mounted) {
      setState(() {
        _hasPasskey = true;
        _passkeyEmail = email;
        _passkeyName = name;
      });
    }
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

  /// Fetches the backend account for [email], creating it if it doesn't
  /// exist yet. Returns the display name to use for the session.
  Future<String> _ensureBackendUser(String email, String displayName) async {
    // Existing account?
    final res = await http
        .get(Uri.parse('${ApiConfig.baseUrl}/api/app/user/$email'));
    if (res.statusCode == 200) {
      final data = jsonDecode(res.body);
      final existing = (data['user_name'] ?? '').toString();
      return existing.isNotEmpty ? existing : displayName;
    }

    // First sign-in: create the account with a random password (never used —
    // this app only signs in via Google / Apple / phone).
    final rng = Random.secure();
    final password =
        List.generate(24, (_) => rng.nextInt(36).toRadixString(36)).join();
    // A referral code entered on the sign-in sheet rewards its owner once
    // the account is created.
    final prefs = await SharedPreferences.getInstance();
    final referralCode = prefs.getString('pending_referral_code');
    // Usernames are letters/numbers/_ only — coerce the display name (which
    // may contain spaces/punctuation) into that shape before registering.
    var userName = _toUsername(displayName, rng);
    for (var attempt = 0; attempt < 2; attempt++) {
      final reg = await http.post(
        Uri.parse('${ApiConfig.baseUrl}/api/auth/register'),
        headers: {'Content-Type': 'application/json'},
        body: jsonEncode({
          'user_name': userName,
          'email': email,
          'password': password,
          if (referralCode != null && referralCode.isNotEmpty)
            'referral_code': referralCode,
        }),
      );
      if (reg.statusCode == 200) {
        await prefs.remove('pending_referral_code');
        return userName;
      }
      final detail =
          (jsonDecode(reg.body)['detail'] ?? '').toString().toLowerCase();
      if (detail.contains('username')) {
        userName = '${_toUsername(displayName, rng)}${1000 + rng.nextInt(9000)}';
        continue;
      }
      if (detail.contains('email')) return userName; // raced: account exists
      throw Exception(detail.isEmpty ? 'Sign-in failed' : detail);
    }
    return userName;
  }

  /// Turns any display name into a valid username: letters/numbers/`_` only,
  /// 3–30 chars. Falls back to a random handle when nothing usable remains.
  String _toUsername(String displayName, Random rng) {
    var name = displayName.replaceAll(RegExp(r'[^A-Za-z0-9_]'), '_');
    name = name.replaceAll(RegExp(r'_+'), '_').replaceAll(RegExp(r'^_|_$'), '');
    if (name.length > 30) name = name.substring(0, 30);
    if (name.length < 3) name = 'traveler${1000 + rng.nextInt(9000)}';
    return name;
  }

  Future<void> _completeSignIn(String email, String displayName) async {
    setState(() => _isLoading = true);
    try {
      final userName = await _ensureBackendUser(email, displayName);
      final prefs = await SharedPreferences.getInstance();
      // Drop any leftovers from a previous account on this device.
      await prefs.remove('profile_image_url');
      await prefs.setString('user_email', email);
      await prefs.setString('user_name', userName);
      final firstName = displayName.split(' ').first;
      await prefs.setString(
          'first_name', firstName.isNotEmpty ? firstName : 'Traveler');
      // Move anything saved as a guest (spots, itinerary history) into
      // the account so nothing disappears after logging in.
      await GuestStore.migrateToAccount(email);
      SettingsService.instance.recordLoginEvent(); // device history
      _navigateToHome();
    } catch (e) {
      _showError('Could not sign you in. Is the GoYo server reachable?');
    } finally {
      if (mounted) setState(() => _isLoading = false);
    }
  }

  /// Stores the verified session from a Google / Apple sign-in and enters the
  /// app. The backend already created-or-loaded the account and issued the
  /// session token, so there's no REST account dance here.
  Future<void> _completeOAuthSignIn(AuthResult result) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.remove('profile_image_url');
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

  void _navigateToHome() {
    if (mounted) {
      Navigator.pushReplacement(
        context,
        MaterialPageRoute(builder: (context) => const MainScreen()),
      );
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
        subtitle: 'Confirm biometrics to log in as $_passkeyEmail',
        onSuccess: () => _completeSignIn(_passkeyEmail, _passkeyName),
      ),
    );
  }

  // ── Google ─────────────────────────────────────────────────────────────
  // Real OAuth: google_sign_in returns a signed ID token, the backend verifies
  // it against Google's public keys and issues a GoYo session.
  Future<void> _loginWithGoogle() async {
    setState(() => _isLoading = true);
    try {
      final result = await AuthService.instance.signInWithGoogle();
      await _completeOAuthSignIn(result);
    } on AuthException catch (e) {
      if (e.message != 'Sign-in cancelled') _showError(e.message);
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
      final result = await AuthService.instance.signInWithApple();
      await _completeOAuthSignIn(result);
    } on AuthException catch (e) {
      if (e.message != 'Sign-in cancelled') _showError(e.message);
    } catch (_) {
      _showError('Apple sign-in failed. Please try again.');
    } finally {
      if (mounted) setState(() => _isLoading = false);
    }
  }

  // ── Phone ──────────────────────────────────────────────────────────────
  void _loginWithPhone() {
    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (context) => PhoneSignInSheet(
        onVerified: (phone) {
          final digits = phone.replaceAll(RegExp(r'\D'), '');
          _completeSignIn('ph$digits@goyo.app', 'Traveler $digits');
        },
      ),
    );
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
                        // Google
                        _authButton(
                          onTap: _loginWithGoogle,
                          background: Colors.white,
                          border: GoYo.line,
                          leading: _buildGoogleIcon(size: 20),
                          label: 'Continue with Google',
                          labelColor: GoYo.navy,
                        ),
                        const SizedBox(height: 12),
                        // Apple
                        _authButton(
                          onTap: _loginWithApple,
                          background: Colors.black,
                          leading: const Icon(Icons.apple,
                              color: Colors.white, size: 22),
                          label: 'Continue with Apple',
                          labelColor: Colors.white,
                        ),
                        const SizedBox(height: 12),
                        // Phone
                        _authButton(
                          onTap: _loginWithPhone,
                          background: GoYo.teal,
                          leading: Icon(Icons.phone_iphone_rounded,
                              color: GoYo.ink, size: 20),
                          label: 'Continue with phone number',
                          labelColor: GoYo.navy,
                        ),
                        if (_hasPasskey) ...[
                          const SizedBox(height: 16),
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
                        const SizedBox(height: 14),
                        // ── TEMPORARY: dev test login ──────────────────────
                        // Signs in as a seeded demo account so the app can be
                        // exercised without configured OAuth. Remove before
                        // release.
                        GestureDetector(
                          onTap: () => _completeSignIn(
                              'bob@example.com', 'Bob Johnson'),
                          child: Container(
                            padding: const EdgeInsets.symmetric(vertical: 13),
                            decoration: BoxDecoration(
                              color: GoYo.bg,
                              borderRadius: BorderRadius.circular(16),
                              border: Border.all(
                                color: GoYo.tealDark.withValues(alpha: 0.5),
                                width: 1.5,
                                style: BorderStyle.solid,
                              ),
                            ),
                            child: Row(
                              mainAxisAlignment: MainAxisAlignment.center,
                              children: [
                                Icon(Icons.bug_report_rounded,
                                    color: GoYo.tealDark, size: 19),
                                const SizedBox(width: 8),
                                Text(
                                  'Test login (dev only)',
                                  style: GoogleFonts.inter(
                                    fontSize: 14.5,
                                    fontWeight: FontWeight.w700,
                                    color: GoYo.tealDark,
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ),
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
    return GestureDetector(
      onTap: onTap,
      child: Container(
        padding: const EdgeInsets.symmetric(vertical: 14),
        decoration: BoxDecoration(
          color: background,
          borderRadius: BorderRadius.circular(16),
          border: border != null ? Border.all(color: border, width: 1.5) : null,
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
    );
  }

  Widget _buildGoogleIcon({double size = 20}) {
    return CustomPaint(
      size: Size(size, size),
      painter: _GoogleIconPainter(),
    );
  }
}

/// Phone number sign-in: number entry → 6-digit code verification.
/// This demo build uses the fixed code 123456 (no SMS gateway configured).
class PhoneSignInSheet extends StatefulWidget {
  final void Function(String phone) onVerified;

  const PhoneSignInSheet({super.key, required this.onVerified});

  @override
  State<PhoneSignInSheet> createState() => _PhoneSignInSheetState();
}

class _PhoneSignInSheetState extends State<PhoneSignInSheet> {
  final _phoneController = TextEditingController();
  final _codeController = TextEditingController();
  final _referralController = TextEditingController();
  String _countryCode = '+44';
  int _step = 1;
  String _error = '';
  bool _isSending = false;

  static const _codes = ['+44', '+1', '+91', '+61', '+33', '+49', '+81'];

  @override
  void dispose() {
    _phoneController.dispose();
    _codeController.dispose();
    _referralController.dispose();
    super.dispose();
  }

  String get _fullPhone => '$_countryCode${_phoneController.text.trim()}';

  Future<void> _sendCode() async {
    final digits = _phoneController.text.replaceAll(RegExp(r'\D'), '');
    if (digits.length < 7) {
      setState(() => _error = 'Enter a valid phone number');
      return;
    }
    setState(() {
      _isSending = true;
      _error = '';
    });
    // Simulated SMS delay — no gateway in this build.
    await Future.delayed(const Duration(milliseconds: 900));
    if (!mounted) return;
    setState(() {
      _isSending = false;
      _step = 2;
    });
  }

  Future<void> _verify() async {
    if (_codeController.text.trim() != '123456') {
      setState(() => _error = 'Incorrect code. Use 123456 in this demo build.');
      return;
    }
    // Stash the (optional) referral code so account creation — phone or
    // OAuth — can credit the referrer server-side.
    final prefs = await SharedPreferences.getInstance();
    final referral = _referralController.text.trim().toUpperCase();
    if (referral.isNotEmpty) {
      await prefs.setString('pending_referral_code', referral);
    } else {
      await prefs.remove('pending_referral_code');
    }
    if (!mounted) return;
    Navigator.pop(context);
    widget.onVerified(_fullPhone);
  }

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding:
          EdgeInsets.only(bottom: MediaQuery.of(context).viewInsets.bottom),
      child: Container(
        padding: const EdgeInsets.fromLTRB(24, 14, 24, 30),
        decoration: BoxDecoration(
          color: GoYo.card,
          borderRadius: BorderRadius.vertical(top: Radius.circular(26)),
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Center(
              child: Container(
                width: 42,
                height: 4,
                decoration: BoxDecoration(
                  color: GoYo.line,
                  borderRadius: BorderRadius.circular(2),
                ),
              ),
            ),
            const SizedBox(height: 20),
            Row(
              children: [
                Container(
                  width: 44,
                  height: 44,
                  decoration: BoxDecoration(
                    color: GoYo.teal.withValues(alpha: 0.15),
                    borderRadius: BorderRadius.circular(13),
                  ),
                  child: Icon(
                    _step == 1
                        ? Icons.phone_iphone_rounded
                        : Icons.sms_rounded,
                    color: GoYo.tealDark,
                    size: 22,
                  ),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        _step == 1 ? 'Your phone number' : 'Enter the code',
                        style: GoogleFonts.inter(
                          fontSize: 17,
                          fontWeight: FontWeight.w800,
                          color: GoYo.ink,
                        ),
                      ),
                      Text(
                        _step == 1
                            ? "We'll text you a 6-digit code to sign in."
                            : 'Sent to $_fullPhone · demo code is 123456',
                        style: TextStyle(
                            fontSize: 12, color: GoYo.textMuted),
                      ),
                    ],
                  ),
                ),
              ],
            ),
            const SizedBox(height: 18),
            if (_error.isNotEmpty) ...[
              Container(
                padding:
                    const EdgeInsets.symmetric(horizontal: 12, vertical: 9),
                decoration: BoxDecoration(
                  color: GoYo.dangerTint,
                  borderRadius: BorderRadius.circular(12),
                ),
                child: Text(
                  _error,
                  style: TextStyle(
                    color: GoYo.danger,
                    fontSize: 12.5,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
              const SizedBox(height: 12),
            ],
            if (_step == 1) ...[
              Row(
                children: [
                  Container(
                    padding: const EdgeInsets.symmetric(horizontal: 10),
                    decoration: BoxDecoration(
                      color: GoYo.bg,
                      borderRadius: BorderRadius.circular(14),
                    ),
                    child: DropdownButtonHideUnderline(
                      child: DropdownButton<String>(
                        value: _countryCode,
                        items: _codes
                            .map((c) => DropdownMenuItem(
                                  value: c,
                                  child: Text(
                                    c,
                                    style: TextStyle(
                                      fontWeight: FontWeight.w700,
                                      fontSize: 14,
                                      color: GoYo.ink,
                                    ),
                                  ),
                                ))
                            .toList(),
                        onChanged: (v) =>
                            setState(() => _countryCode = v ?? '+44'),
                      ),
                    ),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Container(
                      padding: const EdgeInsets.symmetric(horizontal: 14),
                      decoration: BoxDecoration(
                        color: GoYo.bg,
                        borderRadius: BorderRadius.circular(14),
                      ),
                      child: TextField(
                        controller: _phoneController,
                        keyboardType: TextInputType.phone,
                        inputFormatters: [
                          FilteringTextInputFormatter.allow(
                              RegExp(r'[\d\s]')),
                        ],
                        style: TextStyle(
                          fontSize: 15,
                          fontWeight: FontWeight.w700,
                          color: GoYo.ink,
                          letterSpacing: 0.5,
                        ),
                        decoration: InputDecoration(
                          hintText: '7911 123456',
                          hintStyle: TextStyle(
                              color: GoYo.textMuted,
                              fontWeight: FontWeight.w400),
                          border: InputBorder.none,
                          isCollapsed: true,
                          contentPadding: EdgeInsets.symmetric(vertical: 15),
                        ),
                      ),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 12),
              // Optional referral code — new accounts created with a
              // friend's code reward that friend (handled server-side).
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 14),
                decoration: BoxDecoration(
                  color: GoYo.bg,
                  borderRadius: BorderRadius.circular(14),
                ),
                child: TextField(
                  controller: _referralController,
                  textCapitalization: TextCapitalization.characters,
                  inputFormatters: [
                    FilteringTextInputFormatter.allow(
                        RegExp(r'[A-Za-z0-9\-]')),
                    LengthLimitingTextInputFormatter(12),
                  ],
                  style: TextStyle(
                    fontSize: 14,
                    fontWeight: FontWeight.w700,
                    color: GoYo.ink,
                    letterSpacing: 1,
                  ),
                  decoration: InputDecoration(
                    hintText: 'Referral code (optional) — e.g. GOYO-ABC123',
                    hintStyle: TextStyle(
                        color: GoYo.textMuted,
                        fontWeight: FontWeight.w400,
                        letterSpacing: 0),
                    icon: Icon(Icons.card_giftcard_rounded,
                        size: 18, color: GoYo.tealDark),
                    border: InputBorder.none,
                    isCollapsed: true,
                    contentPadding:
                        const EdgeInsets.symmetric(vertical: 15),
                  ),
                ),
              ),
              const SizedBox(height: 16),
              FilledButton(
                onPressed: _isSending ? null : _sendCode,
                style: FilledButton.styleFrom(
                  backgroundColor: GoYo.navy,
                  padding: const EdgeInsets.symmetric(vertical: 15),
                  shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(14)),
                ),
                child: _isSending
                    ? const SizedBox(
                        width: 18,
                        height: 18,
                        child: CircularProgressIndicator(
                            strokeWidth: 2, color: Colors.white),
                      )
                    : const Text('Send code',
                        style: TextStyle(
                            fontWeight: FontWeight.w700, fontSize: 15)),
              ),
            ] else ...[
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 14),
                decoration: BoxDecoration(
                  color: GoYo.bg,
                  borderRadius: BorderRadius.circular(14),
                ),
                child: TextField(
                  controller: _codeController,
                  keyboardType: TextInputType.number,
                  maxLength: 6,
                  textAlign: TextAlign.center,
                  inputFormatters: [FilteringTextInputFormatter.digitsOnly],
                  style: GoogleFonts.inter(
                    fontSize: 24,
                    fontWeight: FontWeight.w800,
                    color: GoYo.ink,
                    letterSpacing: 12,
                  ),
                  decoration: const InputDecoration(
                    hintText: '······',
                    counterText: '',
                    border: InputBorder.none,
                    contentPadding: EdgeInsets.symmetric(vertical: 14),
                  ),
                  onSubmitted: (_) => _verify(),
                ),
              ),
              const SizedBox(height: 16),
              FilledButton(
                onPressed: _verify,
                style: FilledButton.styleFrom(
                  backgroundColor: GoYo.teal,
                  foregroundColor: GoYo.navy,
                  padding: const EdgeInsets.symmetric(vertical: 15),
                  shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(14)),
                ),
                child: const Text('Verify & sign in',
                    style:
                        TextStyle(fontWeight: FontWeight.w800, fontSize: 15)),
              ),
              const SizedBox(height: 10),
              Center(
                child: GestureDetector(
                  onTap: () => setState(() {
                    _step = 1;
                    _error = '';
                    _codeController.clear();
                  }),
                  child: const Text(
                    'Use a different number',
                    style: TextStyle(
                      fontSize: 12.5,
                      fontWeight: FontWeight.w600,
                      color: GoYo.tealDark,
                    ),
                  ),
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }
}

// Google G logo painter — high-fidelity, no image assets needed.
class _GoogleIconPainter extends CustomPainter {
  @override
  void paint(Canvas canvas, Size size) {
    final double w = size.width;
    final double r = w / 2;

    final Paint pRed = Paint()
      ..color = const Color(0xFFEA4335)
      ..style = PaintingStyle.fill;
    final Paint pYellow = Paint()
      ..color = const Color(0xFFFBBC05)
      ..style = PaintingStyle.fill;
    final Paint pGreen = Paint()
      ..color = const Color(0xFF34A853)
      ..style = PaintingStyle.fill;
    final Paint pBlue = Paint()
      ..color = const Color(0xFF4285F4)
      ..style = PaintingStyle.fill;

    final Path pathRed = Path()
      ..moveTo(r, r)
      ..relativeLineTo(0, -r)
      ..arcToPoint(Offset(r + r * 0.766, r - r * 0.643),
          radius: Radius.circular(r), clockwise: true)
      ..lineTo(r, r)
      ..arcToPoint(Offset(r - r * 0.766, r - r * 0.643),
          radius: Radius.circular(r), clockwise: false)
      ..close();
    canvas.drawPath(pathRed, pRed);

    final Path pathYellow = Path()
      ..moveTo(r, r)
      ..lineTo(r - r * 0.766, r - r * 0.643)
      ..arcToPoint(Offset(r - r * 0.766, r + r * 0.643),
          radius: Radius.circular(r), clockwise: false)
      ..close();
    canvas.drawPath(pathYellow, pYellow);

    final Path pathGreen = Path()
      ..moveTo(r, r)
      ..lineTo(r - r * 0.766, r + r * 0.643)
      ..arcToPoint(Offset(r + r * 0.35, r + r * 0.93),
          radius: Radius.circular(r), clockwise: false)
      ..lineTo(r, r)
      ..close();
    canvas.drawPath(pathGreen, pGreen);

    final Path pathBlue = Path()
      ..moveTo(r, r)
      ..lineTo(r + r * 0.35, r + r * 0.93)
      ..arcToPoint(Offset(r + r * 0.96, r - r * 0.26),
          radius: Radius.circular(r), clockwise: false)
      ..lineTo(r + r * 0.96, r - r * 0.26)
      ..lineTo(r + r * 0.1, r - r * 0.26)
      ..lineTo(r + r * 0.1, r)
      ..close();
    canvas.drawPath(pathBlue, pBlue);
  }

  @override
  bool shouldRepaint(covariant CustomPainter oldDelegate) => false;
}
