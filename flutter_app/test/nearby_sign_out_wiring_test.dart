import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

/// Offline Connect lets go of an account only if every way out of one tells
/// it to: sign-out, a session the server ended, and account deletion. Each
/// call is one line nothing else would miss, so each is pinned here, and the
/// sign-out ones before the wipe, while the service can still stop cleanly.
void main() {
  String source(String path) =>
      File(path).readAsStringSync().replaceAll('\r\n', '\n');

  /// From [marker] to the end of that method (its closing brace at
  /// class-member depth).
  String method(String path, String marker, {String end = '\n  }\n'}) {
    final s = source(path);
    final start = s.indexOf(marker);
    expect(start, isNonNegative, reason: '$marker not found in $path');
    return s.substring(start, s.indexOf(end, start));
  }

  const signOut = 'MeshService.instance.signOut()';

  test('sign-out signs Offline Connect out before the wipe', () {
    final logOut = method('lib/main.dart', 'Future<void> _logOut(');
    expect(logOut, contains(signOut));
    expect(logOut.indexOf(signOut),
        lessThan(logOut.indexOf('await prefs.clear();')));
  });

  test('a session that ended signs Offline Connect out too', () {
    expect(method('lib/main.dart', 'Future<void> _releaseSession('),
        contains(signOut));
  });

  test('deleting the account takes its Offline Connect history', () {
    final s = method('lib/login_security_page.dart',
        'Future<void> _submitDeletionRequest(');
    final wipe = s.indexOf('await prefs.clear();');
    expect(wipe, isNonNegative);
    for (final step in [
      signOut,
      'OfflineStore.instance.deleteAccountHistory()',
    ]) {
      expect(s.indexOf(step), isNonNegative, reason: step);
      expect(s.indexOf(step), lessThan(wipe), reason: '$step before the wipe');
    }
  });

  test('the old shared history file is dropped at launch', () {
    expect(method('lib/main.dart', 'void main()', end: '\n}\n'),
        contains('OfflineStore.instance.dropLegacy()'));
  });
}
