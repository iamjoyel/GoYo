import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

/// SessionGuard does nothing until the shell starts it, and its whole effect
/// hangs on four lines in main.dart that no behavioural test of the guard
/// would miss: started once, renewing at launch while signed in, letting go
/// of the shell's memory (and only that) when a session ends, and opening the
/// sign-in tab when the traveller asked for it. Each is pinned here.
void main() {
  String source() =>
      File('lib/main.dart').readAsStringSync().replaceAll('\r\n', '\n');

  /// From [marker] to the end of that method (its closing brace at
  /// class-member depth).
  String method(String marker) {
    final s = source();
    final start = s.indexOf(marker);
    expect(start, isNonNegative, reason: '$marker not found');
    return s.substring(start, s.indexOf('\n  }\n', start));
  }

  test('the shell starts the guard once, with what to do at the end', () {
    expect(method('void initState()'),
        contains('SessionGuard.instance.start(onSessionEnded: _releaseSession)'));
    expect('SessionGuard.instance.start('.allMatches(source()).length, 1);
  });

  test('a launch renews a signed-in session, and only a signed-in one', () {
    final check = method('Future<void> _checkAuth()');
    final signedIn = check.indexOf('if (_isAuthenticated) {');
    final renew = check.indexOf("renewIfDue(trigger: 'launch')");
    expect(renew, isNonNegative);
    expect(renew, greaterThan(signedIn));
  });

  test('a session that ends lets go of memory, never of the phone', () {
    final release = method('Future<void> _releaseSession(');
    for (final step in [
      'PushService.instance.signOut()',
      'ConnectService.instance.disconnect()',
      'ConnectCrypto.forgetCachedKeys()',
      'ApiCache.instance.clearMemory()',
    ]) {
      expect(release, contains(step));
    }
    expect(release, isNot(contains('prefs.clear()')),
        reason: "the soft sign-out keeps the phone's trips; a wipe is "
            'what reinstalling did');
    expect(release, isNot(contains('AuthSync.instance.bump()')),
        reason: 'the guard announces it once prefs name a guest');
  });

  test('"Sign in" from Home lands on the sign-in tab', () {
    expect(method('void _onAuthChanged()'), contains('takeSignInRequest()'));
  });
}
