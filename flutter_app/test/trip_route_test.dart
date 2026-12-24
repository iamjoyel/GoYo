import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

/// The shell's half of links to trips: main.dart read as text, for the reasons
/// support_route_test.dart gives. What a link shows is in
/// trip_link_page_test.dart, and how it waits in share_links_test.dart.
void main() {
  final source =
      File('lib/main.dart').readAsStringSync().replaceAll('\r\n', '\n');

  String method(String marker) {
    final start = source.indexOf(marker);
    expect(start, isNonNegative, reason: '$marker not found');
    return source.substring(start, source.indexOf('\n  }\n', start));
  }

  void inOrder(String body, List<String> parts) {
    var at = -1;
    for (final part in parts) {
      final next = body.indexOf(part, at + 1);
      expect(next, greaterThan(at), reason: '"$part" is missing or too early');
      at = next;
    }
  }

  test('a link is looked at before the question who is signed in', () {
    // A guest has to be sent to sign in, and not to lose it.
    inOrder(method('void _onOpenTab()'), [
      'AppRouting.consumeTab();',
      'if (target == NotificationTarget.tripLink) {',
      'unawaited(_openTripLink());',
      'return;',
      'if (!_isAuthenticated) {',
      'AppRouting.takeTrip();',
      'return;',
      'switch (target) {',
    ]);
  });

  test('signed out it goes on waiting, and leads to the sign-in', () {
    inOrder(method('Future<void> _openTripLink('), [
      'WaitingTripLink.take(forCard: forCard)',
      'if (token == null) return;',
      'if (email.isEmpty) await WaitingTripLink.hold(token);',
      'popUntil((route) => route.isFirst)',
      'if (email.isEmpty) {',
      '_selectedIndex = 3;',
      'return;',
      'ConnectService.instance.connect(email);',
      'TripLinkPage(token: token, email: email)',
    ]);
  });

  test('after a sign-in it opens, unless it waits for a card', () {
    inOrder(method('Future<void> _checkAuth()'), [
      '_isLoadingAuth = false;',
      '_onOpenTab();',
      'if (_isAuthenticated) unawaited(_openTripLink(forCard: false));',
    ]);
  });

  test('a trip from a notice opens on top, by its link', () {
    final open = method('Future<void> _openTrip()');
    inOrder(open, [
      'AppRouting.takeTrip()',
      'if (ref == null || !mounted) return;',
      'Navigator.of(context, rootNavigator: true)',
      'byLink: true',
    ]);
    expect(open, isNot(contains('_selectedIndex')));
  });

  test('Android hands the app both kinds of link', () {
    final manifest = File('android/app/src/main/AndroidManifest.xml')
        .readAsStringSync();
    final start = manifest.indexOf('<intent-filter android:autoVerify="true">');
    final filter =
        manifest.substring(start, manifest.indexOf('</intent-filter>', start));
    for (final path in ['"/p/"', '"/t/"']) {
      expect(filter, contains('android:pathPrefix=$path'));
    }
  });
}
