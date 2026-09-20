import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

/// Home's 30-second refresh only stops on other tabs because MainScreen tells
/// it so (QA A-09). The poller's own tests cover the poller; this covers the
/// one line that connects it, which a refactor of MainScreen could drop
/// without a single test going red.
void main() {
  String source() =>
      File('lib/main.dart').readAsStringSync().replaceAll('\r\n', '\n');

  test('Home is told when it is on screen', () {
    final s = source();
    final home = s.indexOf('HomePage(');
    expect(home, isNonNegative, reason: 'HomePage not built in main.dart');
    final args = s.substring(home, s.indexOf('),', home));

    expect(
      args,
      contains('active:'),
      reason: 'Without it HomePage.active defaults to true and Home polls on '
          'every tab and behind every overlay again (QA A-09).',
    );
    // The two overlays that cover Home inside its own tab.
    for (final flag in ['_selectedIndex == 0', '_showItinerary', '_showSavedSpots']) {
      expect(args, contains(flag), reason: flag);
    }
  });
}
