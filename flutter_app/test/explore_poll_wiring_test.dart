import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

/// Explore's 5-minute refresh only stops on other tabs because MainScreen
/// tells it so (QA A-09, the same defect as Home's). The poller's own tests
/// cover the poller; this covers the line that connects it and the timer it
/// replaced, neither of which any other test would miss.
void main() {
  String source(String path) =>
      File(path).readAsStringSync().replaceAll('\r\n', '\n');

  test('Explore is told when it is on screen', () {
    final s = source('lib/main.dart');
    final explore = s.indexOf('ExplorePage(');
    expect(explore, isNonNegative, reason: 'ExplorePage not built in main.dart');
    final args = s.substring(explore, s.indexOf('),', explore));

    expect(
      args,
      contains('active:'),
      reason: 'Without it ExplorePage.active defaults to true and Explore '
          'polls on every tab and behind every overlay again (QA A-09).',
    );
    // The tab index, and the two overlays that cover Explore.
    for (final flag in [
      '_selectedIndex == 1',
      '_showItinerary',
      '_showSavedSpots'
    ]) {
      expect(args, contains(flag), reason: flag);
    }
  });

  test('Explore does not arm a refresh timer of its own', () {
    final s = source('lib/explore_page.dart');

    expect(
      s.contains('ForegroundPoller'),
      isTrue,
      reason: 'the refresh has to go through the poller to stop off screen',
    );
    expect(
      s.contains('Timer.periodic'),
      isFalse,
      reason: 'a bare periodic timer runs until the OS freezes the process, '
          'whichever tab is in front (QA A-09).',
    );
  });
}
