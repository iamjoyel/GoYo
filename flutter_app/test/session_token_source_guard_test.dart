import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

/// The session token lived in SharedPreferences under `session_token`, read
/// and written from eight files. It now lives in the keystore behind
/// SessionTokenStore, and the prefs key survives only as the one-time
/// migration's source. A new `prefs.getString('session_token')` would quietly
/// bring the plaintext copy back, or read a key nothing writes any more, so
/// this reads the source.
void main() {
  final dartFiles = Directory('lib')
      .listSync(recursive: true)
      .whereType<File>()
      .where((f) => f.path.endsWith('.dart'))
      .toList();

  String rel(File f) => f.path.replaceAll('\\', '/');

  test('no file under lib/ reads or writes session_token in prefs, except the '
      'store', () {
    final offenders = <String>[];
    for (final f in dartFiles) {
      if (rel(f).endsWith('lib/services/session_token_store.dart')) continue;
      final lines = f.readAsLinesSync();
      for (var i = 0; i < lines.length; i++) {
        final line = lines[i];
        if (line.trimLeft().startsWith('//')) continue;
        if (!line.contains("'session_token'") &&
            !line.contains('"session_token"')) {
          continue;
        }
        // The sign-in response's JSON field is not the prefs key.
        if (line.contains("body['session_token']")) continue;
        offenders.add('${rel(f)}:${i + 1}: ${line.trim()}');
      }
    }
    expect(offenders, isEmpty,
        reason: 'go through SessionTokenStore instead');
  });

  test('the store touches the prefs key only to migrate it and remove it', () {
    final s = File('lib/services/session_token_store.dart').readAsStringSync();
    expect(s, isNot(contains('setString(')),
        reason: 'nothing writes the token to plaintext');
    expect(RegExp(r'getString\(legacyKey\)').allMatches(s), hasLength(1),
        reason: 'one read: the one-time migration');
  });

  test('account deletion wipes the phone even if its page was closed', () {
    // An `if (!mounted) return;` before the wipe left the deleted account
    // signed in, with its session token, when the page went away mid-request.
    final s = File('lib/login_security_page.dart')
        .readAsStringSync()
        .replaceAll('\r\n', '\n');
    final start = s.indexOf('if (response.statusCode == 200) {',
        s.indexOf('Future<void> _submitDeletionRequest('));
    final wipe = s.indexOf('await prefs.clear();', start);
    expect(start, isNonNegative);
    expect(wipe, greaterThan(start));
    expect(s.substring(start, wipe), isNot(contains('if (!mounted) return;')));
    expect(s.substring(start, wipe),
        contains('SessionTokenStore.instance.clear()'));
  });

  test('every wipe of prefs also clears the keystore token', () {
    // prefs.clear() used to take the token with it. It no longer reaches it.
    for (final path in ['lib/main.dart', 'lib/login_security_page.dart']) {
      final s = File(path).readAsStringSync();
      final wipes = 'await prefs.clear()'.allMatches(s).length;
      expect(wipes, greaterThan(0), reason: path);
      expect('SessionTokenStore.instance.clear()'.allMatches(s).length,
          greaterThanOrEqualTo(wipes),
          reason: '$path wipes prefs without clearing the session token');
    }
  });
}
