import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

/// The signed-in avatar is stored in prefs, and the shell (for the locked nav
/// bar) and Explore (for the map puck) each read it back. Both used to prefix
/// `ApiConfig.baseUrl` onto a relative value. The nav bar then asked
/// `ApiConfig.mediaUrl` for the thumb, which returns any absolute URL
/// untouched; Explore handed it straight to Image.network, which the API
/// 302'd. Either way the ≤1600 px original downloaded for a 30–40 px circle
/// on every cold start.
///
/// AvatarCache and mediaPath have their own tests; this covers the two reads
/// that connect them, which a refactor could put back to the old prefixing
/// without any behavioural test going red — the picture still shows, it is
/// just the wrong size and never from disk.
void main() {
  String source(String path) =>
      File(path).readAsStringSync().replaceAll('\r\n', '\n');

  /// From [start] to the closing brace of that member, which sits at the
  /// two-space class indent on a line of its own.
  String method(String s, String start, String file) {
    final open = s.indexOf(start);
    expect(open, isNonNegative, reason: '$start not found in $file');
    final close = s.indexOf('\n  }\n', open);
    expect(close, isNonNegative, reason: '$start is never closed in $file');
    return s.substring(open, close + '\n  }\n'.length);
  }

  /// `${ApiConfig.baseUrl}` glued straight onto a variable: the prefixing that
  /// turned a stored path into an absolute URL mediaUrl could not size. An
  /// API route (`${ApiConfig.baseUrl}/api/...`) does not match.
  final prefixesAVariable = RegExp(r'\$\{ApiConfig\.baseUrl\}\$\{?\w');

  test('the shell stores and reads the canonical path, warmed first', () {
    final body = method(source('lib/main.dart'),
        'Future<void> _refreshProfilePhoto(', 'lib/main.dart');

    expect(
      body,
      contains('ApiConfig.mediaPath('),
      reason: 'an absolute stored value makes the nav bar\'s thumb the full '
          'original; mediaPath turns it back into a path mediaUrl can size',
    );
    expect(
      body,
      isNot(contains('ApiConfig.baseUrl')),
      reason: 'prefixing baseUrl is what defeated the thumb in the first place',
    );
    expect(
      body,
      contains('AvatarCache.instance.warm('),
      reason: 'the nav bar is hash-locked; seeding the shared ImageCache key is '
          'the only way it paints from disk',
    );
    final warm = body.indexOf('AvatarCache.instance.warm(');
    final setState = body.indexOf('setState(');
    expect(setState, isNonNegative, reason: 'the nav bar is never told');
    expect(
      warm,
      lessThan(setState),
      reason: 'warm must seed the key before the setState that rebuilds the '
          'nav bar, or its first Image.network starts a download of its own',
    );
  });

  test('the Explore puck reads the canonical thumb', () {
    final body = method(source('lib/explore_page.dart'),
        'Future<void> _loadUserData(', 'lib/explore_page.dart');

    expect(body, contains('ApiConfig.mediaPath('));
    expect(
      body,
      contains('ImageVariant.thumb'),
      reason: 'the puck is 40 px; the thumb is also the very key AvatarCache '
          'warmed, so it paints from disk',
    );
    expect(body, isNot(contains(r'ApiConfig.baseUrl}$avatar')));
    expect(
      prefixesAVariable.hasMatch(body),
      isFalse,
      reason: 'image URLs go through ApiConfig.mediaUrl, never a baseUrl '
          'prefix: it leaves the result absolute, so no variant is asked for',
    );
  });
}
