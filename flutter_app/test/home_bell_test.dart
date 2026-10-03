import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_app/app_theme.dart';
import 'package:flutter_app/home_page.dart';
import 'package:flutter_app/services/api_cache.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:geolocator/geolocator.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';

/// Home's notification bell. It made two raw GETs one after the other, so a
/// failed notifications request skipped the app-update check, and kept
/// nothing, so a cold start offline showed an empty bell ("You're all caught
/// up!") over notifications the phone had already seen: a network failure
/// rendered as a fact. Viewing left the badge up until the next 30-second
/// poll, and pulling Home down inside the feed's 2-min TTL fetched nothing
/// and never touched the bell.
void main() {
  setUpAll(() => GoogleFonts.config.allowRuntimeFetching = false);

  group('source guards', () {
    String source() =>
        File('lib/home_page.dart').readAsStringSync().replaceAll('\r\n', '\n');

    /// From [marker] to the end of that method (its closing brace at
    /// class-member depth).
    String method(String s, String marker) {
      final start = s.indexOf(marker);
      expect(start, isNonNegative, reason: '$marker not found');
      return s.substring(start, s.indexOf('\n  }\n', start));
    }

    test('pulling Home down forces the feed and the bell', () {
      final s = source();
      final at = s.indexOf('RefreshIndicator(');
      expect(at, isNonNegative);
      final indicator = s.substring(
        at,
        s.indexOf('child: SingleChildScrollView', at),
      );
      expect(
        indicator,
        contains('fetchData(force: true)'),
        reason:
            'inside the 2-min TTL an unforced get answers from the '
            'cache, so the pull fetched nothing',
      );
      expect(
        indicator,
        contains('_fetchNotifications(force: true)'),
        reason: 'the pull never refreshed the bell',
      );
    });

    test('the 30-second poll stays unforced', () {
      final s = source();
      final at = s.indexOf('onTick: () {');
      expect(at, isNonNegative);
      final tick = s.substring(at, s.indexOf('\n      },', at));
      expect(tick, contains('fetchData();'));
      expect(tick, contains('_fetchNotifications();'));
      expect(
        tick,
        isNot(contains('force: true')),
        reason: 'a forced poll would skip the cache every 30 s',
      );
    });

    test('no raw GET of the bell\'s endpoints remains', () {
      final s = source();
      final raw = RegExp(
        r'http\.get\([^;]*(/api/connect/notifications|/api/app/app-updates)',
      );
      expect(
        raw.hasMatch(s),
        isFalse,
        reason: 'a raw GET keeps nothing to show offline',
      );
      expect(
        method(s, 'Future<void> _fetchNotifications('),
        contains('Future.wait('),
        reason:
            'one after the other, a failed notifications request '
            'skipped the app-update check',
      );
    });

    test('opening the sheet fetches fresh', () {
      expect(
        method(source(), 'Future<void> _showNotificationsSheet()'),
        contains('await _fetchNotifications(force: true)'),
      );
    });

    test('every change to the list drops the cached copy', () {
      final s = source();
      for (final m in [
        'Future<void> _markNotificationsViewed()',
        'Future<void> _dismissNotification(',
        'Future<void> _clearAllNotifications()',
      ]) {
        expect(
          method(s, m),
          contains("invalidate('notifs:')"),
          reason:
              '$m: the cached list would answer the next fetch with '
              'what the server has just changed',
        );
      }
    });

    test('no comment says viewing deletes', () {
      expect(
        source(),
        isNot(contains('deleted server-side')),
        reason:
            'the server marks them seen and keeps them an hour; '
            'pinned team notices stay until cleared',
      );
    });
  });

  group('the bell', () {
    const email = 'ada@example.com';
    final cache = ApiCache.instance;
    late List<Uri> requests;

    /// The feed, so Home paints its header (and the bell) rather than the
    /// skeleton or the error page. No photos: the test cannot load them.
    final lastFeed = jsonEncode({
      'highlights': <Object>[],
      'destinations': <Object>[],
      'config': {
        'categories': ['Waterfalls'],
      },
    });

    final oneUnseen = jsonEncode({
      'notifications': [
        {
          'id': 7,
          'type': 'admin',
          'payload': {'title': 'Ridge path closed', 'body': 'Until Friday.'},
          'created_at': '2026-10-01 09:00:00',
          'seen': false,
          'pinned': false,
        },
      ],
    });
    final oneUpdate = jsonEncode({
      'updates': [
        {'id': 'v41', 'title': 'GoYo got faster', 'body': 'Update today.'},
      ],
    });
    final noUpdates = jsonEncode({'updates': <Object>[]});

    String hoursOld(String body) =>
        '${DateTime.now().subtract(const Duration(hours: 3)).millisecondsSinceEpoch}'
        '|$body';

    void seed({String? notifs}) => SharedPreferences.setMockInitialValues({
      'user_email': email,
      'api_cache:home:$email': hoursOld(lastFeed),
      if (notifs != null) 'api_cache:notifs:$email': hoursOld(notifs),
    });

    bool isNotifs(Uri u) => u.path.startsWith('/api/connect/notifications/');
    bool isUpdates(Uri u) => u.path == '/api/app/app-updates';

    /// Answers each request with [answer] for its kind; null never answers.
    void serve({
      Future<http.Response> Function()? notifs,
      Future<http.Response> Function()? updates,
      Future<http.Response> Function()? home,
    }) {
      cache.fetcher = (uri, {headers}) {
        requests.add(uri);
        final answer = isNotifs(uri)
            ? notifs
            : isUpdates(uri)
            ? updates
            : uri.path == '/api/app/home'
            ? home
            : null;
        return answer?.call() ?? Completer<http.Response>().future;
      };
    }

    Future<http.Response> offline() async =>
        throw const SocketException('Failed host lookup');
    Future<http.Response> Function() ok(String body) =>
        () async => http.Response(body, 200);

    setUp(() {
      GeolocatorPlatform.instance = _FakeGeolocator(); // no fix
      requests = [];
      cache.resetForTest();
    });

    tearDown(() => cache.resetForTest());

    Future<void> settle(WidgetTester tester) async {
      for (var i = 0; i < 5; i++) {
        await tester.pump(const Duration(milliseconds: 50));
      }
    }

    Future<void> pumpHome(WidgetTester tester) async {
      tester.view.physicalSize = const Size(412, 1000);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(
        MaterialApp(
          theme: buildGoYoTheme(
            dark: false,
            systemBars: SystemUiOverlayStyle.dark,
          ),
          // Not active: the 30-second poll is ForegroundPoller's own business.
          home: const Scaffold(body: HomePage(active: false)),
        ),
      );
      await settle(tester);
    }

    // The count is in the bell's label: the badge alone is a red dot a
    // screen reader cannot see.
    // Getters: the finder checks semantics are on when it is built, which is
    // only inside a test.
    Finder oneNew() => find.bySemanticsLabel('Notifications, 1 new');
    Finder noneNew() => find.bySemanticsLabel('Notifications');

    testWidgets('offline, a cold start shows the last known list', (
      tester,
    ) async {
      seed(notifs: oneUnseen);
      serve(notifs: offline, updates: offline, home: offline);

      await pumpHome(tester);

      expect(
        requests.where(isNotifs),
        hasLength(1),
        reason: 'hours old, the list is still asked for',
      );
      expect(
        oneNew(),
        findsOneWidget,
        reason: 'a network failure is not an empty bell',
      );
      expect(tester.takeException(), isNull);
    });

    testWidgets('app updates do not wait for notifications', (tester) async {
      seed();
      serve(updates: ok(oneUpdate), home: ok(lastFeed)); // notifs hang

      await pumpHome(tester);

      expect(requests.where(isNotifs), hasLength(1));
      expect(
        requests.where(isUpdates),
        hasLength(1),
        reason:
            'one after the other, a slow notifications request held '
            'the app-update check behind it',
      );
      expect(oneNew(), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('failed notifications still show the app update', (
      tester,
    ) async {
      seed();
      serve(notifs: offline, updates: ok(oneUpdate), home: ok(lastFeed));

      await pumpHome(tester);

      expect(
        oneNew(),
        findsOneWidget,
        reason: 'a throw in the first request skipped the second',
      );
      expect(tester.takeException(), isNull);
    });

    testWidgets('a failed app-update check still shows notifications', (
      tester,
    ) async {
      seed();
      serve(notifs: ok(oneUnseen), updates: offline, home: ok(lastFeed));

      await pumpHome(tester);

      expect(oneNew(), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('closing the sheet clears the badge without another fetch', (
      tester,
    ) async {
      seed();
      serve(notifs: ok(oneUnseen), updates: ok(noUpdates), home: ok(lastFeed));

      await pumpHome(tester);
      expect(oneNew(), findsOneWidget);

      await tester.tap(find.byTooltip('Notifications, 1 new'));
      await settle(tester);
      expect(
        find.text('Ridge path closed'),
        findsOneWidget,
        reason: 'the sheet did not open',
      );
      expect(
        requests.where(isNotifs),
        hasLength(2),
        reason: 'opening the sheet fetches fresh',
      );

      // A tap on the scrim above the sheet closes it.
      await tester.tapAt(const Offset(200, 40));
      await settle(tester);
      expect(find.text('Ridge path closed'), findsNothing);

      expect(requests.where(isNotifs), hasLength(2));
      expect(
        oneNew(),
        findsNothing,
        reason: 'the badge stayed up until the next 30-second poll',
      );
      expect(noneNew(), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('pulling Home down refetches the feed and the bell', (
      tester,
    ) async {
      seed();
      serve(notifs: ok(oneUnseen), updates: ok(noUpdates), home: ok(lastFeed));

      await pumpHome(tester);
      final feeds = requests.where((u) => u.path == '/api/app/home').length;
      final bells = requests.where(isNotifs).length;
      expect(feeds, 1);

      await tester.fling(
        find.text('New places. New stories. Same you.'),
        const Offset(0, 300),
        1000,
      );
      await tester.pump();
      await tester.pump(const Duration(seconds: 1)); // the scroll settles
      await tester.pump(const Duration(seconds: 1)); // the indicator settles
      await settle(tester);

      expect(
        requests.where((u) => u.path == '/api/app/home').length,
        feeds + 1,
        reason: 'inside the 2-min TTL the feed answered from the cache',
      );
      expect(
        requests.where(isNotifs).length,
        bells + 1,
        reason: 'the pull never refreshed the bell',
      );
      expect(tester.takeException(), isNull);
    });
  });
}

/// Extends rather than implements the platform, which is what passes its
/// token check. Location services off: Home's quiet lookup gives up at once.
class _FakeGeolocator extends GeolocatorPlatform {
  @override
  Future<bool> isLocationServiceEnabled() async => false;
}
