import 'dart:convert';
import 'package:flutter/foundation.dart'
    show defaultTargetPlatform, kIsWeb, TargetPlatform;
import 'package:flutter/material.dart';
import 'services/secure_http.dart' as http;  // pinned client (SSL pinning + sanitizers)
import 'package:shared_preferences/shared_preferences.dart';
import 'api_config.dart';
import 'app_theme.dart';
import 'widgets/biometric_auth_sheet.dart';
import 'widgets/feedback_popover.dart';
import 'services/app_sync.dart';
import 'services/auth_service.dart';
import 'services/guest_store.dart';
import 'services/settings_service.dart';
import 'services/passkey_store.dart';
import 'services/session_guard.dart';
import 'signup_flow_page.dart';
import 'widgets/google_mark.dart';
import 'widgets/soft.dart';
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

  /// A session SessionGuard let go, nobody signed in since: the panel says
  /// so, since the traveller never signed out and may wonder why they are
  /// here.
  bool _sessionEnded = false;

  @override
  void initState() {
    super.initState();
    _checkDevicePasskey();
    _checkSessionEnded();
  }

  Future<void> _checkSessionEnded() async {
    final prefs = await SharedPreferences.getInstance();
    final ended = prefs.getString(SessionGuard.endedEmailKey) != null;
    if (ended && mounted) setState(() => _sessionEnded = true);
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
        backgroundColor: GoYo.inverseSurface,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(GoYoRadius.chip)),
        margin: const EdgeInsets.fromLTRB(20, 0, 20, 20),
      ),
    );
  }

  /// Stores a verified session and enters the app. The backend has already
  /// authenticated the account and issued the session token — the client never
  /// creates accounts by itself.
  Future<void> _completeOAuthSignIn(AuthResult result) async {
    // A sign-out moments ago may still be re-issuing the previous account's
    // passkey token (AuthService.revokeSession). Let it land first, or its
    // read-then-save could put back a passkey this sign-in clears below.
    await AuthService.instance.pendingRevocation;
    // A session that ended on its own left the phone as it was. The same
    // account picks up where it left off; anyone else gets sign-out's wipe
    // first. Before anything below is stored, or the wipe would take it.
    await SessionGuard.settleEndedSession(result.email);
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
    _announceSignedIn();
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
      if (!mounted) return;
      setState(() => _isLoading = true);
      await _completeOAuthSignIn(result);
    }
  }

  /// Signed in. LoginPage is already a TAB of the shell (slot 3 when signed
  /// out), so there is nothing to navigate to — pushing a second MainScreen
  /// here stacked a whole extra shell on top of the first, and left the
  /// visible one outside the theme listener in main.dart. Announcing it
  /// instead lets the shell swap this tab for the profile and start over.
  void _announceSignedIn() {
    AuthSync.instance.bump();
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
      // A sign-out moments ago may still be swapping this passkey's token for
      // a fresh one (AuthService.revokeSession); the old one is dead on the
      // server, or about to be, so reading the passkey now would spend it.
      await AuthService.instance.pendingRevocation;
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
      // As for Google and Apple, settle a session that ended on its own --
      // but only now the passkey has worked: settled first, a refused passkey
      // cleared the note and a different account signing in next skipped the
      // wipe. A wipe (someone else's account) keeps the passkey and takes the
      // session token, so the token goes back after it.
      await SessionGuard.settleEndedSession(_passkeyEmail);
      await prefs0.setString('session_token', record.token);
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
      _announceSignedIn();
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
    // Wider than the sign-in panel, it floats as a card: capped, its square
    // bottom edge would stop short above the narrower nav bar like a slab
    // cut off. Measured inside the side insets, where the panel is laid out.
    final panelFloats = MediaQuery.sizeOf(context).width -
            MediaQuery.paddingOf(context).horizontal >
        GoYoLayout.formMaxWidth;
    return Scaffold(
      backgroundColor: GoYo.abyss,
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
                color: GoYo.verdigris.withValues(alpha: 0.10),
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
              // Built on the brand ground rather than as a SoftIconButton: the
              // soft surfaces are made of the page, and this page is abyss.
              // It still presses like every other control.
              child: SoftPressable(
                semanticLabel: 'Toggle dark theme',
                onTap: () => ThemeController.instance.toggle(),
                builder: (context, s) => AnimatedContainer(
                    duration: GoYoMotion.press,
                    margin: const EdgeInsets.only(top: 10),
                    width: 44,
                    height: 44,
                    decoration: BoxDecoration(
                      color: Colors.white
                          .withValues(alpha: s.pressed ? 0.16 : 0.08),
                      shape: BoxShape.circle,
                      border: Border.all(
                        color: s.focused
                            ? GoYo.verdigris
                            : Colors.white.withValues(alpha: 0.15),
                        width: s.focused ? 2 : 1,
                      ),
                    ),
                    child: Icon(
                      GoYo.dark
                          ? Icons.light_mode_rounded
                          : Icons.dark_mode_rounded,
                      color: GoYo.verdigris,
                      size: GoYoIconSize.regular,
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
                              gradient: LinearGradient(
                                begin: Alignment.topLeft,
                                end: Alignment.bottomRight,
                                // A brand mark, so it is the same object in
                                // both themes. It used to end on GoYo.accent,
                                // which collapses the gradient to one flat
                                // teal in dark mode -- and the glyph on it
                                // took GoYo.ink, which flips to near-white
                                // there and washed out at 2.5:1.
                                colors: [
                                  GoYo.verdigris,
                                  GoYo.verdigrisDeep, // ignore: accent-fill
                                ],
                              ),
                              borderRadius: BorderRadius.circular(GoYoRadius.card),
                              boxShadow: [
                                BoxShadow( // ignore: soft-depth -- brand mark glow
                                  color: GoYo.verdigris.withValues(alpha: 0.35),
                                  blurRadius: 30,
                                  offset: const Offset(0, 10),
                                ),
                              ],
                            ),
                            child: const Icon( // ignore: soft-depth -- brand mark glyph, sized to the 76px mark
                                Icons.travel_explore_rounded,
                                color: GoYo.abyss, size: 38),
                          ),
                          const SizedBox(height: 22),
                          Text(
                            'GoYo',
                            style: GoYoType.wordmark,
                          ),
                          const SizedBox(height: 10),
                          Text(
                            'Your next adventure\nstarts here',
                            textAlign: TextAlign.center,
                            style: GoYoType.title.copyWith(color: Colors.white.withValues(alpha: 0.92)),
                          ),
                          const SizedBox(height: 8),
                          Text(
                            'Discover places, save your favourites and\nplan day-by-day trips in seconds.',
                            textAlign: TextAlign.center,
                            style: GoYoType.subtle.copyWith(
                              color: Colors.white.withValues(alpha: 0.6),
                              height: 1.45,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),

                // ── Sign-in panel ──
                // A floating sheet over the brand ground. Its top radius was
                // GoYoRadius.pill, which rounded the whole top edge into an arc.
                // On a tablet it is a centred card as wide as the app's
                // sheets, not a 1019 dp button; a phone is narrower than the
                // cap and keeps its sheet.
                Container(
                  constraints:
                      const BoxConstraints(maxWidth: GoYoLayout.formMaxWidth),
                  margin: panelFloats
                      ? const EdgeInsets.only(bottom: GoYoSpace.lg)
                      : null,
                  padding: const EdgeInsets.fromLTRB(24, 26, 24, 28),
                  decoration: BoxDecoration(
                    color: GoYo.floatSurface,
                    borderRadius: panelFloats
                        ? BorderRadius.circular(GoYoRadius.sheet)
                        : const BorderRadius.vertical(
                            top: Radius.circular(GoYoRadius.sheet)),
                  ),
                  child: SoftGround(
                  floating: true,
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      if (_isLoading)
                        Padding(
                          padding: const EdgeInsets.symmetric(vertical: 40),
                          child: Center(
                            child: CircularProgressIndicator(
                                color: GoYo.accent),
                          ),
                        )
                      else ...[
                        if (_sessionEnded) ...[
                          const SoftNotice.info(
                            icon: Icons.lock_outline_rounded,
                            message: 'Your session ended. Sign in again to '
                                'pick up where you left off.',
                          ),
                          const SizedBox(height: GoYoSpace.lg),
                        ],
                        Text(
                          'Sign in or create an account',
                          textAlign: TextAlign.center,
                          style: GoYoType.strong,
                        ),
                        const SizedBox(height: 4),
                        Text(
                          "New here? We'll walk you through it.",
                          textAlign: TextAlign.center,
                          style: GoYoType.caption,
                        ),
                        const SizedBox(height: 20),
                        // Apple leads on iOS/macOS; Android sees Google only.
                        if (_showAppleSignIn) ...[
                          _authButton(
                            onTap: _loginWithApple,
                            background: GoYo.dark ? Colors.white : Colors.black,
                            leading: Icon(Icons.apple,
                                color: GoYo.dark ? Colors.black : Colors.white,
                                size: GoYoIconSize.large),
                            label: 'Continue with Apple',
                            labelColor:
                                GoYo.dark ? Colors.black : Colors.white,
                          ),
                          const SizedBox(height: 12),
                        ],
                        _authButton(
                          onTap: _loginWithGoogle,
                          // Google's own button is a white face with an edge,
                          // in both themes.
                          background: Colors.white,
                          border: GoYo.lineStrong,
                          leading: _buildGoogleIcon(size: 20),
                          label: 'Continue with Google',
                          labelColor: GoYo.abyss,
                        ),
                        if (_hasPasskey) ...[
                          const SizedBox(height: GoYoSpace.md),
                          Center(
                            child: SoftButton.tertiary(
                              label: 'Sign in with passkey',
                              icon: Icons.fingerprint_rounded,
                              compact: true,
                              onPressed: _loginWithPasskey,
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
                        // The only door a signed-out tester has: the Profile
                        // tab is this page for them, and Help sits behind it.
                        const SizedBox(height: GoYoSpace.md),
                        Center(
                          child: SoftButton.tertiary(
                            label: 'Send feedback',
                            icon: Icons.rate_review_rounded,
                            compact: true,
                            onPressed: () => FeedbackPopover.show(
                                context: context, screen: 'login'),
                          ),
                        ),
                      ],
                    ],
                  ),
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
          color: GoYo.accent,
          fontWeight: FontWeight.w700,
          decoration: TextDecoration.underline,
          decorationColor: GoYo.accent,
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
    // Raised faces made of the panel, pressing like every other soft control.
    // The faces keep their provider colours: those are the providers' marks.
    return SoftPressable(
      onTap: onTap,
      semanticLabel: label,
      builder: (context, s) => SoftSurface(
        color: background,
        radius: GoYoRadius.control,
        pressed: s.pressed,
        ring: s.focused ? GoYo.accent : border,
        ringWidth: s.focused ? 2 : 1.5,
        padding: const EdgeInsets.symmetric(vertical: 14),
        child: Row(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            leading,
            const SizedBox(width: 10),
            Text(
              label,
              style: GoYoType.strong.copyWith(color: labelColor),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildGoogleIcon({double size = 20}) => GoogleMark(size: size);
}
