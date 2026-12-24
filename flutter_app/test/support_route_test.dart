import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

/// The shell's half of "support has replied": where that tap lands.
///
/// This reads main.dart as text rather than pumping it, and the reason is not
/// convenience. MainScreen is MaterialApp.home and nothing else may construct
/// it (test/route_rebuild_test.dart pins that), so mounting it means mounting
/// the Home tab, SessionGuard, ShareLinkRouter, ConnectivityStatus and the
/// HTTP stack behind them, and then driving a SharedPreferences answer to
/// decide auth -- a rig whose failures would say nothing about the four lines
/// this task added. test/session_wiring_test.dart already pins the shell's
/// other wiring this way for the same reason. What a behavioural test would
/// add, AppRouting's own behaviour, is covered in test/app_routing_test.dart;
/// what is left here is genuinely structural: which branch does what, and in
/// what order.
///
/// Each expectation below is anchored on the exact line it is about, so
/// breaking that line fails this suite -- which is the whole point, because
/// the bug being guarded against is silent. A support ref left behind on a
/// signed-out tap opens the PREVIOUS account's case thread for whoever signs
/// in next, and nothing on screen says so.
void main() {
  String source() =>
      // Normalised, so a CRLF checkout on Windows reads the same as LF.
      File('lib/main.dart').readAsStringSync().replaceAll('\r\n', '\n');

  /// From [marker] to the end of that method (its closing brace at
  /// class-member depth).
  String method(String marker) {
    final s = source();
    final start = s.indexOf(marker);
    expect(start, isNonNegative, reason: '$marker not found');
    return s.substring(start, s.indexOf('\n  }\n', start));
  }

  /// The body of the `support` case, up to the case that follows it.
  String supportCase() {
    final open = method('void _onOpenTab()');
    final start = open.indexOf('case NotificationTarget.support:');
    expect(start, isNonNegative, reason: 'the support case is not handled');
    final next = open.indexOf('      case ', start + 1);
    return open.substring(start, next == -1 ? open.length : next);
  }

  group('a support intent while signed in', () {
    test('opens the chat with the ref that was published', () {
      final open = method('void _openSupportChat');
      expect(open, contains('AppRouting.openSupportRef.value'),
          reason: 'the chat must open on the ref the notification carried, '
              'not on a hardcoded thread');
      expect(open, contains('SupportChatPage(ref: ref)'));
      // One construction site, so the ref cannot be read and then dropped in
      // favour of a default further down.
      expect('SupportChatPage('.allMatches(source()).length, 1);
    });

    test('leaves the tab alone', () {
      // The design: support never goes through a tab, so it never meets
      // Connect's profile gate or its lock. Someone who tapped "support has
      // replied" must not be stopped by either on the way to asking for help.
      for (final tabChange in ['_selectedIndex', 'setState', '_builtTabs']) {
        expect(supportCase(), isNot(contains(tabChange)),
            reason: 'the support case must not touch the tab stack');
        expect(method('void _openSupportChat'), isNot(contains(tabChange)),
            reason: 'nor may the method it calls');
      }
      expect(supportCase(), isNot(contains('_challengeForConnect')),
          reason: 'and it must not raise Connect\'s challenge either');
    });

    test('pushes on the root navigator, not the nearest one', () {
      // The nearest Navigator inside the shell is a tab's own; a chat pushed
      // there would sit under the nav bar and disappear on a tab switch.
      expect(method('void _openSupportChat'),
          contains('Navigator.of(context, rootNavigator: true).push('));
    });

    test('lands directly on the shell, not on top of what was open', () {
      // The pop above the switch runs for every non-stay target, support
      // included. That is deliberate: backing out of the chat should return
      // to the shell, not to a settings page nobody asked to come back to --
      // and it is also where the bell's push lands, since the bell only
      // exists on Home with nothing over it.
      final open = method('void _onOpenTab()');
      final pop = open.indexOf('popUntil((route) => route.isFirst)');
      final switchAt = open.indexOf('switch (target) {');
      expect(pop, isNonNegative);
      expect(switchAt, greaterThan(pop),
          reason: 'the pop must still precede the switch');
      expect(open.substring(pop, switchAt),
          isNot(contains('NotificationTarget.support')),
          reason: 'support must not be excluded from the pop');
    });

    test('a support target with no ref opens nothing', () {
      // openFromNotification publishes nothing unless the ref is a non-empty
      // string, but the notifier is public and the guard costs a line. It
      // must not fall back to the shared 'general' thread: a reply about
      // somebody's own case would be written where nobody is looking.
      final open = method('void _openSupportChat');
      expect(open, contains("if (ref == null || ref.isEmpty) return;"));
      expect(open, isNot(contains("'general'")));
    });
  });

  group('a support intent while signed out', () {
    test('is dropped, and consumed with the chat intents', () {
      // The sharp one. Left behind, this ref sends the NEXT account into the
      // previous account's conversation with us.
      final open = method('void _onOpenTab()');
      final guard = open.indexOf('if (!_isAuthenticated) {');
      expect(guard, isNonNegative);
      final block = open.substring(guard, open.indexOf('\n    }\n', guard));
      for (final consume in [
        'AppRouting.consumeChat();',
        'AppRouting.consumeChatsList();',
        'AppRouting.consumeSupport();',
        'AppRouting.consumeGroup();',
      ]) {
        expect(block, contains(consume),
            reason: 'a signed-out tap must clear every intent it drops');
      }
      expect(block, contains('return;'),
          reason: 'and then go no further: there is nothing of theirs to open');
      // Nothing is pushed on the way out.
      expect(block, isNot(contains('SupportChatPage')));
    });
  });

  group('a support intent while auth is loading', () {
    test('survives, because the shell returns before consuming anything', () {
      final open = method('void _onOpenTab()');
      final early = open.indexOf('if (!mounted || _isLoadingAuth) return;');
      expect(early, isNonNegative,
          reason: 'a cold-start tap arrives before _checkAuth answers; acting '
              'then throws a real tap away as if nobody were signed in');
      // Anything consumed before that return is lost for good, so the return
      // has to come first.
      for (final consume in [
        'AppRouting.consumeTab();',
        'AppRouting.consumeSupport();',
      ]) {
        final at = open.indexOf(consume);
        if (at == -1) continue;
        expect(at, greaterThan(early));
      }
    });

    test('is replayed once auth lands', () {
      final check = method('Future<void> _checkAuth()');
      final settled = check.indexOf('_isLoadingAuth = false;');
      final replay = check.indexOf('_onOpenTab();');
      expect(settled, isNonNegative);
      expect(replay, greaterThan(settled),
          reason: 'the parked tap is collected after auth is known');
    });
  });

  test('the intent is consumed before the push, so a rebuild cannot repeat it',
      () {
    // A rotation or a theme change rebuilds the shell and fires the listener
    // again; an unconsumed ref would stack a second copy of the chat.
    final open = method('void _openSupportChat');
    final read = open.indexOf('AppRouting.openSupportRef.value');
    final consume = open.indexOf('AppRouting.consumeSupport();');
    final push = open.indexOf('Navigator.of(context, rootNavigator: true)');
    expect(consume, greaterThan(read));
    expect(push, greaterThan(consume));
  });
}
