import 'package:flutter/foundation.dart'
    show defaultTargetPlatform, kIsWeb, TargetPlatform;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sign_in_with_apple/sign_in_with_apple.dart'
    show AppleLogoPainter;
import 'app_theme.dart';
import 'widgets/biometric_auth_sheet.dart';
import 'widgets/feedback_popover.dart';
import 'services/account_identity.dart';
import 'services/app_sync.dart';
import 'services/auth_service.dart';
import 'services/guest_store.dart';
import 'services/settings_service.dart';
import 'services/passkey_sign_in.dart';
import 'services/passkey_store.dart';
import 'services/session_guard.dart';
import 'services/session_token_store.dart';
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
  /// [signInWithApple] is the Apple round trip; tests pass a fake.
  const LoginPage({super.key, this.signInWithApple});

  final Future<AuthOutcome> Function()? signInWithApple;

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

  /// The traveller left sign-up to share their real email instead of Apple's
  /// relay address. Apple only asks once per app, so the panel says where on
  /// the iPhone to make it ask again.
  bool _showAppleReset = false;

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

  void _showError(String message, {SnackBarAction? action}) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(message),
        action: action,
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
    await SessionGuard.settleEndedSession(result.accountId);
    final prefs = await SharedPreferences.getInstance();
    // Drop any leftovers from a previous account on this device.
    await prefs.remove('profile_image_url');
    // Including a passkey belonging to someone else: it survives sign-out on
    // purpose, but once a different traveller signs in on this phone, offering
    // the previous account's shortcut would be both confusing and a way back
    // into an account this user has no claim to. Someone else by account,
    // not only by address: an address can pass to another account.
    if (!await PasskeyStore.instance
        .belongsTo(result.email, result.accountId)) {
      await PasskeyStore.instance.clear();
    }
    // The account before the address: a store that sees the address finds
    // whose it is.
    await AccountIdentity.record(prefs, result.accountId);
    await prefs.setString('user_email', result.email);
    await prefs.setString('user_name', result.userName);
    // The keystore only. If it refuses, the session still works for this
    // run, and nothing goes to plaintext (SessionTokenStore.write).
    await SessionTokenStore.instance.write(result.sessionToken);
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
        builder: (_) => SignupFlowPage(
          ticket: outcome.signupRequired!,
          onUseRealEmail: () {
            if (mounted) setState(() => _showAppleReset = true);
          },
        ),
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
      final signIn =
          widget.signInWithApple ?? AuthService.instance.signInWithApple;
      await _handleOutcome(await signIn());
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

  /// Said when the lookup got no verdict; the passkey is still there.
  void _showUnreachable() => _showError(
        "Couldn't reach GoYo. Please try again.",
        // Through the biometric challenge again, never straight to the lookup.
        // The snackbar can outlive this page (a sign-in another way).
        action: SnackBarAction(
            label: 'Try again',
            onPressed: () {
              if (mounted) _loginWithPasskey();
            }),
      );

  /// Passkey sign-in only ever resumes an account that already exists — it
  /// never creates one. Only an answer proving the passkey dead clears it
  /// (PasskeySignIn): a 429, a 5xx, a timeout or no connection keeps it.
  Future<void> _completePasskeySignIn() async {
    setState(() => _isLoading = true);
    try {
      // A sign-out moments ago may still be swapping this passkey's token for
      // a fresh one (AuthService.revokeSession); the old one is dead on the
      // server, or about to be, so reading the passkey now would spend it.
      await AuthService.instance.pendingRevocation;
      final record = await PasskeyStore.instance.read();
      if (record == null) {
        // Not cleared here: read() already swept a half-record, and a
        // keystore read that failed keeps the passkey for the next try.
        if (mounted) setState(() => _hasPasskey = false);
        _showError('Your passkey is no longer available. Please sign in again.');
        return;
      }
      if (record.email != _passkeyEmail) {
        // Enrolled again for another account since the shortcut was drawn:
        // the lookup and the sign-in must name the same one.
        await _checkDevicePasskey();
        _showError('Your passkey was updated. Please try again.');
        return;
      }
      // /api/app/user/{email} is token-gated, so the lookup carries the
      // passkey's token itself.
      final lookup = await PasskeySignIn.instance.check(record);
      switch (lookup.verdict) {
        case PasskeyVerdict.live:
          break;
        case PasskeyVerdict.refused:
          // Cleared by check(). Almost always the 30-day token expiring, not
          // a deleted account -- saying "no longer available" sent people
          // hunting for a problem that didn't exist.
          if (mounted) setState(() => _hasPasskey = false);
          _showError('Your passkey has expired. Please sign in again.');
          return;
        case PasskeyVerdict.accountGone:
          if (mounted) setState(() => _hasPasskey = false);
          _showError(
              'That account is no longer available. Please sign in again.');
          return;
        case PasskeyVerdict.unreachable:
          _showUnreachable();
          return;
      }
      // As for Google and Apple, settle a session that ended on its own --
      // but only now the passkey has worked: settled first, a refused passkey
      // cleared the note and a different account signing in next skipped the
      // wipe. A wipe (someone else's account) keeps the passkey and takes the
      // session token, so the token goes back after it. By the account the
      // server answered for, never the address.
      final data = lookup.profile!;
      final account = AccountIdentity.resolve(record.token, data['id']);
      await SessionGuard.settleEndedSession(account);
      await SessionTokenStore.instance.write(record.token);
      final userName = (data['user_name'] ?? '').toString();
      final first = (data['first_name'] ?? '').toString();

      final prefs = await SharedPreferences.getInstance();
      await prefs.remove('profile_image_url');
      await AccountIdentity.record(prefs, account);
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
      _showUnreachable();
    } finally {
      if (mounted) setState(() => _isLoading = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    // Light status-bar icons in BOTH themes. The app-wide style follows the
    // theme, which is right everywhere else and wrong here: this page is the
    // brand dark in both, so in light mode the clock and battery were dark
    // icons on navy. The navigation-bar icons stay the theme's, because the
    // panel under them does follow the theme; its colour is the panel's, so
    // a phone that still paints that bar shows no strip below the sheet.
    final systemBars = (Theme.of(context).appBarTheme.systemOverlayStyle ??
            const SystemUiOverlayStyle())
        .copyWith(
      statusBarColor: Colors.transparent,
      statusBarIconBrightness: Brightness.light,
      statusBarBrightness: Brightness.dark,
      systemNavigationBarColor: GoYo.floatSurface,
    );
    return AnnotatedRegion<SystemUiOverlayStyle>(
      value: systemBars,
      child: Scaffold(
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
                // What it will do, as on the Profile page.
                semanticLabel: GoYo.dark
                    ? 'Switch to light mode'
                    : 'Switch to dark mode',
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
          // Open at the bottom: the panel runs to the screen's edge and pads
          // itself clear of the nav bar instead.
          SafeArea(
            bottom: false,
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
                // A sheet over the brand ground. Its top radius was
                // GoYoRadius.pill, which rounded the whole top edge into an arc.
                // On a tablet it is as wide as the app's sheets, not a
                // 1019 dp button.
                //
                // It runs to the bottom edge, under the nav bar, and pads
                // itself clear of it: the shell extends its body under the
                // bar, so the bottom padding already includes the bar. Ending
                // above the bar left it floating on a strip of the brand dark,
                // where its ink measured 1.1:1 in light mode. It also retires
                // the tablet's floating card, which existed only because the
                // panel stopped short of the bar.
                //
                // Never taller than most of the screen, scrolling inside
                // itself past that: the Hide My Email steps on a small phone
                // with larger text overran the screen by hundreds of pixels.
                Container(
                  key: const Key('login_panel'),
                  constraints: BoxConstraints(
                      maxWidth: GoYoLayout.formMaxWidth,
                      maxHeight: MediaQuery.sizeOf(context).height * 0.8),
                  padding: EdgeInsets.fromLTRB(
                      24, 26, 24, 28 + MediaQuery.paddingOf(context).bottom),
                  decoration: BoxDecoration(
                    color: GoYo.floatSurface,
                    borderRadius: const BorderRadius.vertical(
                        top: Radius.circular(GoYoRadius.sheet)),
                    // The dark panel meets abyss at 1.06:1, so it had no top
                    // edge at all. A lit hairline, the way the nav bar's glass
                    // has a rim.
                    border: GoYo.dark
                        ? Border(
                            top: BorderSide(
                                color: Colors.white.withValues(alpha: 0.12)))
                        : null,
                  ),
                  child: SoftGround(
                  floating: true,
                  child: SingleChildScrollView(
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
                        // In place of the session note rather than beside it:
                        // both at once would crowd the hero off a small phone,
                        // and anyone reading this one has just been through
                        // Apple's sign-in.
                        if (_showAppleReset) ...[
                          const SoftNotice.info(
                            icon: Icons.settings_rounded,
                            title: 'To share your real email',
                            message: 'On your iPhone, open Settings → your '
                                'name → Sign in with Apple → GoYo → Delete.\n'
                                'On older iOS: Settings → your name → '
                                'Sign-In & Security → Sign in with Apple → '
                                'GoYo → Stop Using Apple ID.\n'
                                'Then tap Continue with Apple and choose '
                                'Share My Email.',
                          ),
                          const SizedBox(height: GoYoSpace.lg),
                        ] else if (_sessionEnded) ...[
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
                          // Apple's own logo and the system font, as its button
                          // guidelines ask; a Material glyph standing in for
                          // the mark is an App Review finding. The painter is
                          // the one the plugin's own button draws, in the
                          // proportions it draws it.
                          _authButton(
                            onTap: _loginWithApple,
                            background: GoYo.dark ? Colors.white : Colors.black,
                            // Lifted 2 px, as the plugin lifts it, so the
                            // mark sits on the text rather than below it.
                            leading: Padding(
                              padding: const EdgeInsets.only(bottom: 4),
                              child: SizedBox(
                                width: GoYoIconSize.regular * 25 / 31,
                                height: GoYoIconSize.regular,
                                child: CustomPaint(
                                  painter: AppleLogoPainter(
                                      color: GoYo.dark
                                          ? Colors.black
                                          : Colors.white),
                                ),
                              ),
                            ),
                            label: 'Continue with Apple',
                            labelColor:
                                GoYo.dark ? Colors.black : Colors.white,
                            labelFamily: 'CupertinoSystemText',
                          ),
                          const SizedBox(height: 12),
                        ],
                        _authButton(
                          onTap: _loginWithGoogle,
                          // Google's own button, in the variant for the
                          // theme: a white face with an edge in light, and in
                          // dark its dark face (#131314, a 1 px #8E918F edge,
                          // #E3E3E3 text). The white one was the brightest
                          // thing on a dark screen.
                          background: GoYo.dark
                              ? const Color(0xFF131314)
                              : Colors.white,
                          border: GoYo.dark
                              ? const Color(0xFF8E918F)
                              : GoYo.lineStrong,
                          borderWidth: GoYo.dark ? 1 : 1.5,
                          leading: _buildGoogleIcon(size: 20),
                          label: 'Continue with Google',
                          labelColor: GoYo.dark
                              ? const Color(0xFFE3E3E3)
                              : GoYo.abyss,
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
                ),
              ],
            ),
          ),
        ],
      ),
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
    double borderWidth = 1.5,
    required Widget leading,
    required String label,
    required Color labelColor,
    String? labelFamily,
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
        ringWidth: s.focused ? 2 : borderWidth,
        padding: const EdgeInsets.symmetric(vertical: 14),
        child: Row(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            leading,
            const SizedBox(width: 10),
            // Wraps rather than overflowing at the largest text sizes.
            Flexible(
              child: Text(
                label,
                textAlign: TextAlign.center,
                style: GoYoType.strong
                    .copyWith(color: labelColor, fontFamily: labelFamily),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildGoogleIcon({double size = 20}) => GoogleMark(size: size);
}
