import 'package:flutter_app/services/auth_service.dart';
import 'package:flutter_test/flutter_test.dart';

/// The bug these cover: Credential Manager reports server-side configuration
/// failures as `canceled`, and the login screen silenced every cancellation by
/// comparing the message text. A completely broken sign-in therefore showed the
/// user nothing — no error, no hint, just a button that did nothing.
void main() {
  group('AuthException', () {
    test('a plain failure is not a cancellation', () {
      final e = AuthException('Google sign-in failed. Please try again.');
      expect(e.cancelled, isFalse,
          reason: 'anything not explicitly a cancel must reach the user');
    });

    test('a cancellation is flagged structurally, not by its wording', () {
      final e = AuthException('Sign-in cancelled', cancelled: true);
      expect(e.cancelled, isTrue);
    });

    test('rewording a cancellation keeps it silent', () {
      // The old guard compared against the exact string 'Sign-in cancelled',
      // so any copy change silently re-enabled the bug. The flag survives
      // rewording; that is the whole point of it.
      final e = AuthException('You cancelled sign-in', cancelled: true);
      expect(e.cancelled, isTrue);
    });

    test('a failure whose text happens to mention cancelling still shows', () {
      // Inverse of the above: text that looks like a cancel but is a genuine
      // failure must not be swallowed.
      final e = AuthException('Google cancelled the request unexpectedly');
      expect(e.cancelled, isFalse);
    });

    test('the message is what toString reports', () {
      expect(AuthException('boom').toString(), 'boom');
    });
  });
}
