import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:local_auth/local_auth.dart';
import 'package:local_auth/error_codes.dart' as auth_error;

import '../app_theme.dart';

/// Whether this device can actually verify who is holding it.
///
/// Callers check this BEFORE offering the passkey shortcut, so the app never
/// advertises a lock it cannot enforce.
class BiometricAvailability {
  static final LocalAuthentication _auth = LocalAuthentication();

  /// Test seam: widget tests have no platform channel, so the real check
  /// throws and every caller would silently behave as "unsupported". Setting
  /// this lets a test drive both branches deliberately.
  @visibleForTesting
  static bool? debugOverrideAvailable;

  /// True when the OS can challenge the user — an enrolled fingerprint/face,
  /// or failing that the device screen lock (PIN/pattern/password).
  ///
  /// `isDeviceSupported()` covers the screen-lock case; `canCheckBiometrics`
  /// alone is false on a phone with a PIN but no enrolled fingerprint, which
  /// is still a perfectly good challenge.
  static Future<bool> isAvailable() async {
    final override = debugOverrideAvailable;
    if (override != null) return override;
    try {
      return await _auth.isDeviceSupported();
    } on PlatformException {
      return false;
    } on MissingPluginException {
      return false;
    }
  }

  /// True when a biometric specifically (not just a PIN) is enrolled — used
  /// only to word the UI accurately.
  static Future<bool> hasEnrolledBiometrics() async {
    try {
      if (!await _auth.canCheckBiometrics) return false;
      return (await _auth.getAvailableBiometrics()).isNotEmpty;
    } on PlatformException {
      return false;
    }
  }
}

/// Branded wrapper around a REAL OS biometric challenge.
///
/// This sheet used to be a placeholder: it animated for 1.8 seconds and then
/// declared success, so anyone holding an unlocked phone could tap through it.
/// It now drives `local_auth`, which raises the platform's own BiometricPrompt
/// / Face ID dialog. [onSuccess] fires only when the OS says the challenge
/// passed; a cancel, a failure or an unsupported device all leave the caller's
/// state untouched.
class BiometricAuthSheet extends StatefulWidget {
  final String title;
  final String subtitle;
  final bool isRegistering;
  final VoidCallback onSuccess;

  /// Optional: told why the challenge did not pass, so the caller can surface
  /// it (e.g. revert a toggle the user had just flipped on).
  final void Function(String message)? onFailure;

  const BiometricAuthSheet({
    super.key,
    required this.title,
    required this.subtitle,
    this.isRegistering = false,
    required this.onSuccess,
    this.onFailure,
  });

  @override
  State<BiometricAuthSheet> createState() => _BiometricAuthSheetState();
}

enum _Phase { prompting, success, failed }

class _BiometricAuthSheetState extends State<BiometricAuthSheet>
    with SingleTickerProviderStateMixin {
  final LocalAuthentication _auth = LocalAuthentication();

  late AnimationController _pulseController;
  late Animation<double> _pulseAnimation;

  _Phase _phase = _Phase.prompting;
  String _statusText = 'Waiting for you to confirm…';
  /// Set when the device can never satisfy the challenge (no screen lock at
  /// all, or biometrics permanently locked out) — retrying is pointless.
  bool _retryable = true;

  @override
  void initState() {
    super.initState();
    _pulseController = AnimationController(
      vsync: this,
      duration: const Duration(seconds: 1),
    )..repeat(reverse: true);

    _pulseAnimation = Tween<double>(begin: 1.0, end: 1.25).animate(
      CurvedAnimation(parent: _pulseController, curve: Curves.easeInOut),
    );

    _authenticate();
  }

  Future<void> _authenticate() async {
    setState(() {
      _phase = _Phase.prompting;
      _statusText = 'Waiting for you to confirm…';
    });
    if (!_pulseController.isAnimating) _pulseController.repeat(reverse: true);

    bool ok = false;
    String failure = 'Not verified';
    bool retryable = true;

    try {
      ok = await _auth.authenticate(
        localizedReason: widget.isRegistering
            ? 'Confirm it\'s you to save this device as a passkey'
            : 'Confirm it\'s you to sign in to GoYo',
        options: const AuthenticationOptions(
          // Keep the prompt alive if the app is backgrounded mid-challenge.
          stickyAuth: true,
          // Allow the device PIN/pattern/password as well as a fingerprint or
          // face: it is still a real challenge, and it stops someone being
          // locked out of their own account by a failing sensor.
          biometricOnly: false,
          useErrorDialogs: true,
        ),
      );
      if (!ok) failure = 'Cancelled — you were not verified';
    } on PlatformException catch (e) {
      ok = false;
      switch (e.code) {
        case auth_error.notAvailable:
          failure = 'This device can\'t verify your identity';
          retryable = false;
          break;
        case auth_error.notEnrolled:
          failure = 'Set up a fingerprint, face unlock or screen lock first';
          retryable = false;
          break;
        case auth_error.passcodeNotSet:
          failure = 'Set a screen lock on this device first';
          retryable = false;
          break;
        case auth_error.lockedOut:
          failure = 'Too many attempts — try again in a moment';
          break;
        case auth_error.permanentlyLockedOut:
          failure = 'Locked out. Unlock your device with your PIN, then retry';
          retryable = false;
          break;
        default:
          failure = 'Could not verify you. Please try again';
      }
    }

    if (!mounted) return;
    _pulseController.stop();

    if (ok) {
      setState(() {
        _phase = _Phase.success;
        _statusText = widget.isRegistering
            ? 'Passkey registered'
            : 'Verified';
      });
      // Let the tick land before handing back.
      await Future.delayed(const Duration(milliseconds: 650));
      if (!mounted) return;
      Navigator.pop(context);
      widget.onSuccess();
      return;
    }

    if (!mounted) return;
    setState(() {
      _phase = _Phase.failed;
      _statusText = failure;
      _retryable = retryable;
    });
  }

  void _cancel() {
    Navigator.pop(context);
    // Only report a real failure, not a plain dismissal before any verdict.
    if (_phase == _Phase.failed) widget.onFailure?.call(_statusText);
  }

  @override
  void dispose() {
    _pulseController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final success = _phase == _Phase.success;
    final failed = _phase == _Phase.failed;
    final accent = success
        ? Colors.green
        : failed
            ? GoYo.danger
            : GoYo.verdigris;

    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 24.0, vertical: 32.0),
      decoration: BoxDecoration(
        color: GoYo.card,
        borderRadius: const BorderRadius.vertical(top: Radius.circular(GoYoRadius.sheet)),
        boxShadow: const [
          BoxShadow(color: Colors.black12, blurRadius: 20.0, spreadRadius: 5.0),
        ],
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Align(
            alignment: Alignment.center,
            child: Container(
              width: 40,
              height: 4,
              decoration: BoxDecoration(
                color: GoYo.line,
                borderRadius: BorderRadius.circular(GoYoRadius.chip),
              ),
            ),
          ),
          const SizedBox(height: 24),
          Text(
            widget.title,
            textAlign: TextAlign.center,
            style: TextStyle(
              fontSize: 20,
              fontWeight: FontWeight.bold,
              color: GoYo.ink,
            ),
          ),
          const SizedBox(height: 8),
          Text(
            widget.subtitle,
            textAlign: TextAlign.center,
            style: TextStyle(fontSize: 14, color: GoYo.textMuted),
          ),
          const SizedBox(height: 40),
          Center(
            child: Stack(
              alignment: Alignment.center,
              children: [
                if (_phase == _Phase.prompting)
                  AnimatedBuilder(
                    animation: _pulseAnimation,
                    builder: (context, child) {
                      return Container(
                        width: 100 * _pulseAnimation.value,
                        height: 100 * _pulseAnimation.value,
                        decoration: BoxDecoration(
                          shape: BoxShape.circle,
                          color: accent.withValues(alpha: 0.15),
                        ),
                      );
                    },
                  ),
                Container(
                  width: 90,
                  height: 90,
                  decoration: BoxDecoration(
                    shape: BoxShape.circle,
                    color: accent.withValues(alpha: 0.1),
                    border: Border.all(color: accent, width: 2),
                  ),
                  child: Center(
                    child: Icon(
                      success
                          ? Icons.check_rounded
                          : failed
                              ? Icons.priority_high_rounded
                              : Icons.fingerprint_rounded,
                      size: 48,
                      color: accent,
                    ),
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(height: 32),
          Text(
            _statusText,
            textAlign: TextAlign.center,
            style: TextStyle(
              fontSize: 16,
              fontWeight: FontWeight.w600,
              color: success
                  ? Colors.green.shade700
                  : failed
                      ? GoYo.danger
                      : GoYo.ink,
            ),
          ),
          const SizedBox(height: 16),
          if (failed && _retryable)
            TextButton(
              onPressed: _authenticate,
              child: Text(
                'Try again',
                style: TextStyle(
                    color: GoYo.accent,
                    fontSize: 16,
                    fontWeight: FontWeight.bold),
              ),
            ),
          if (!success)
            TextButton(
              onPressed: _cancel,
              child: Text(
                failed ? 'Close' : 'Cancel',
                style: TextStyle(
                    color: GoYo.textMuted,
                    fontSize: 16,
                    fontWeight: FontWeight.w600),
              ),
            ),
          const SizedBox(height: 12),
        ],
      ),
    );
  }
}
