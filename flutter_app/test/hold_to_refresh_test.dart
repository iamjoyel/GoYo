import 'dart:convert';
import 'dart:io';

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_app/app_theme.dart';
import 'package:flutter_app/explore_page.dart';
import 'package:flutter_app/home_page.dart';
import 'package:flutter_app/services/api_cache.dart';
import 'package:flutter_app/services/saved_spots_store.dart';
import 'package:flutter_app/services/session_guard.dart';
import 'package:flutter_app/services/tab_refresh.dart';
import 'package:flutter_app/widgets/hold_to_refresh.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:geolocator/geolocator.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Hold a nav-bar tab still and let go: that tab's page reloads, as pulling
/// it down does (asked for by the owner on 2026-12-05).
///
/// The bar itself is frozen (nav_bar_lock_test), so the hold is watched from
/// around it. These tests hold the watcher to never getting in the bar's way:
/// a tap still only switches, a press-and-slide still drags the droplet.
void main() {
  setUpAll(() => GoogleFonts.config.allowRuntimeFetching = false);

  group('HoldToRefresh', () {
    late List<String> haptics;

    setUp(() {
      haptics = [];
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(SystemChannels.platform, (call) async {
        if (call.method == 'HapticFeedback.vibrate') {
          haptics.add(call.arguments as String);
        }
        return null;
      });
    });

    tearDown(() => TestDefaultBinaryMessengerBinding
        .instance.defaultBinaryMessenger
        .setMockMethodCallHandler(SystemChannels.platform, null));

    Future<void> pump(WidgetTester tester, VoidCallback onHold,
        {Widget? child}) {
      return tester.pumpWidget(Directionality(
        textDirection: TextDirection.ltr,
        child: Center(
          child: HoldToRefresh(
            onHold: onHold,
            child: child ??
                const SizedBox(
                  width: 300,
                  height: 66,
                  child: ColoredBox(color: Color(0xFF000000)),
                ),
          ),
        ),
      ));
    }

    const firm = 'HapticFeedbackType.mediumImpact';

    testWidgets('a still hold fires once, on release, after a firm tick',
        (tester) async {
      var holds = 0;
      await pump(tester, () => holds++);

      final g = await tester.startGesture(tester.getCenter(find.byType(SizedBox)));
      await tester.pump(kLongPressTimeout - const Duration(milliseconds: 1));
      expect(haptics, isEmpty, reason: 'not armed before the timeout');

      await tester.pump(const Duration(milliseconds: 2));
      expect(haptics, [firm]);
      expect(holds, 0, reason: 'armed, but the finger is still down');

      await g.up();
      await tester.pump();
      expect(holds, 1);
    });

    testWidgets('a tap never fires', (tester) async {
      var holds = 0;
      await pump(tester, () => holds++);

      await tester.tap(find.byType(SizedBox));
      await tester.pump(const Duration(seconds: 1));

      expect(holds, 0);
      expect(haptics, isEmpty);
    });

    testWidgets('a small wobble still counts as holding still',
        (tester) async {
      var holds = 0;
      await pump(tester, () => holds++);

      final at = tester.getCenter(find.byType(SizedBox));
      final g = await tester.startGesture(at);
      await g.moveBy(const Offset(6, -4));
      await tester.pump(kLongPressTimeout + const Duration(milliseconds: 50));
      await g.moveBy(const Offset(-3, 5));
      await g.up();
      await tester.pump();

      expect(holds, 1);
    });

    testWidgets('moving off after the tick disarms it', (tester) async {
      var holds = 0;
      await pump(tester, () => holds++);

      final g = await tester.startGesture(tester.getCenter(find.byType(SizedBox)));
      await tester.pump(kLongPressTimeout + const Duration(milliseconds: 50));
      await g.moveBy(Offset(kTouchSlop + 2, 0));
      await g.up();
      await tester.pump();

      expect(holds, 0);
    });

    testWidgets('moving off before the tick never arms it', (tester) async {
      var holds = 0;
      await pump(tester, () => holds++);

      final at = tester.getCenter(find.byType(SizedBox));
      final g = await tester.startGesture(at);
      await g.moveBy(Offset(kTouchSlop + 2, 0));
      // Back where it began and held: still the same press, already a drag.
      await g.moveBy(Offset(-(kTouchSlop + 2), 0));
      await tester.pump(kLongPressTimeout * 2);
      await g.up();
      await tester.pump();

      expect(holds, 0);
      expect(haptics, isEmpty);
    });

    testWidgets('a cancelled press never fires', (tester) async {
      var holds = 0;
      await pump(tester, () => holds++);

      final g = await tester.startGesture(tester.getCenter(find.byType(SizedBox)));
      await tester.pump(kLongPressTimeout + const Duration(milliseconds: 50));
      await g.cancel();
      await tester.pump();

      expect(holds, 0);
    });

    testWidgets('a second finger cannot start a hold of its own',
        (tester) async {
      var holds = 0;
      await pump(tester, () => holds++);

      final at = tester.getCenter(find.byType(SizedBox));
      final first = await tester.startGesture(at, pointer: 1);
      await first.moveBy(Offset(kTouchSlop + 10, 0));
      final second =
          await tester.startGesture(at + const Offset(-60, 0), pointer: 2);
      await tester.pump(kLongPressTimeout * 2);
      await second.up();
      await first.up();
      await tester.pump();

      expect(holds, 0);
    });

    /// What the nav bar does with a pointer, minus the glass.
    Widget bar({
      required void Function(TapUpDetails) onTapUp,
      required VoidCallback onPanEnd,
    }) =>
        GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTapUp: onTapUp,
          onPanDown: (_) {},
          onPanUpdate: (_) {},
          onPanEnd: (_) => onPanEnd(),
          child: const SizedBox(width: 300, height: 66),
        );

    testWidgets('it runs after the bar has handled the same release',
        (tester) async {
      var openTab = 0;
      int? refreshed;
      await pump(
        tester,
        () => refreshed = openTab,
        child: bar(
          // The bar's tap opens the tab the finger lifted on.
          onTapUp: (d) => openTab = d.localPosition.dx < 150 ? 0 : 1,
          onPanEnd: () {},
        ),
      );

      final right = tester.getCenter(find.byType(SizedBox)) + const Offset(75, 0);
      final g = await tester.startGesture(right);
      await tester.pump(kLongPressTimeout + const Duration(milliseconds: 50));
      await g.up();
      await tester.pump();

      expect(openTab, 1, reason: "the bar's own tap still landed");
      expect(refreshed, 1, reason: 'the tab the finger lifted on, now open');
    });

    testWidgets('a hold that becomes a slide is still the droplet drag',
        (tester) async {
      var holds = 0;
      var taps = 0;
      var dragged = false;
      await pump(
        tester,
        () => holds++,
        child: bar(onTapUp: (_) => taps++, onPanEnd: () => dragged = true),
      );

      final g = await tester.startGesture(tester.getCenter(find.byType(SizedBox)));
      await tester.pump(kLongPressTimeout + const Duration(milliseconds: 50));
      for (var i = 0; i < 8; i++) {
        await g.moveBy(const Offset(12, 0));
        await tester.pump(const Duration(milliseconds: 16));
      }
      await g.up();
      await tester.pump();

      expect(dragged, isTrue, reason: 'the listener took nothing from the bar');
      expect(taps, 0);
      expect(holds, 0);
    });

    testWidgets('a quick tap reaches the bar and nothing else',
        (tester) async {
      var holds = 0;
      var taps = 0;
      await pump(
        tester,
        () => holds++,
        child: bar(onTapUp: (_) => taps++, onPanEnd: () {}),
      );

      await tester.tap(find.byType(SizedBox));
      await tester.pump();

      expect(taps, 1);
      expect(holds, 0);
    });
  });

  group('TabRefresh', () {
    test('holding the same tab twice asks twice', () {
      var asks = 0;
      void count() => asks++;
      TabRefresh.request.addListener(count);
      addTearDown(() => TabRefresh.request.removeListener(count));

      TabRefresh.ask(TabRefresh.explore);
      TabRefresh.ask(TabRefresh.explore);

      expect(asks, 2);
      expect(TabRefresh.isFor(TabRefresh.explore), isTrue);
      expect(TabRefresh.isFor(TabRefresh.home), isFalse);
    });
  });

  group('wiring', () {
    String read(String path) =>
        File(path).readAsStringSync().replaceAll('\r\n', '\n');

    test('the bar is wrapped at its call site and asks for the open tab', () {
      final s = read('lib/main.dart');
      final bar = s.indexOf('bottomNavigationBar:');
      expect(bar, isNonNegative);
      final site = s.substring(bar, s.indexOf('_LiquidGlassNavBar(', bar));
      expect(site, contains('child: HoldToRefresh('));
      expect(site, contains('onHold: () => TabRefresh.ask(_selectedIndex)'));
    });

    test("TabRefresh's indexes are the bar's tab order", () {
      final s = read('lib/main.dart');
      final items = s.substring(s.indexOf('static const _navItems = ['));
      final order = ['Home', 'Explore', 'Connect', 'Profile']
          .map((l) => items.indexOf("'$l'"))
          .toList();
      expect(order, everyElement(isNonNegative));
      expect([...order]..sort(), order);
      expect([
        TabRefresh.home,
        TabRefresh.explore,
        TabRefresh.connect,
        TabRefresh.profile,
      ], [0, 1, 2, 3]);
      expect(s, contains('static const int _connectTab = 2;'));
    });

    for (final (file, tab) in [
      ('lib/home_page.dart', 'home'),
      ('lib/explore_page.dart', 'explore'),
      ('lib/profile_page.dart', 'profile'),
      ('lib/connect_page.dart', 'connect'),
    ]) {
      test('$file answers a hold on its own tab, with its pull', () {
        final s = read(file);
        expect(s, contains('TabRefresh.request.addListener(_onTabRefresh)'));
        expect(s, contains('TabRefresh.request.removeListener(_onTabRefresh)'),
            reason: 'a disposed page must stop listening');
        expect(s, contains('TabRefresh.isFor(TabRefresh.$tab)'));
        expect(s, contains('key: _pullKey'),
            reason: "the hold shows the pull's own spinner");
      });
    }
  });

  group('Home answers a hold on its tab', () {
    const email = 'ada@example.com';
    final cache = ApiCache.instance;
    final feed = jsonEncode({
      'highlights': <Object>[],
      'destinations': <Object>[],
      'config': {
        'categories': ['Waterfalls'],
      },
    });
    late Future<http.Response> Function() home;
    late int homeRequests;

    setUp(() {
      GeolocatorPlatform.instance = _NoLocation();
      homeRequests = 0;
      home = () async => http.Response(feed, 200);
      cache.resetForTest();
      cache.fetcher = (uri, {headers}) async {
        if (uri.path == '/api/app/home') {
          homeRequests++;
          return home();
        }
        return http.Response(
            '{"notifications":[],"updates":[],"itineraries":[]}', 200);
      };
      SharedPreferences.setMockInitialValues({'user_email': email});
      SessionGuard.instance.resetForTest();
      SessionGuard.instance.reportEnded = (reason, trigger, ageDays) {};
    });

    tearDown(() {
      cache.resetForTest();
      SessionGuard.instance.resetForTest();
    });

    Future<void> settle(WidgetTester tester) async {
      for (var i = 0; i < 8; i++) {
        await tester.pump(const Duration(milliseconds: 50));
      }
    }

    Future<void> pumpHome(WidgetTester tester) async {
      tester.view.physicalSize = const Size(412, 1000);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(MaterialApp(
        theme:
            buildGoYoTheme(dark: false, systemBars: SystemUiOverlayStyle.dark),
        home: const Scaffold(body: HomePage(active: false)),
      ));
      await settle(tester);
    }

    testWidgets("with the pull's spinner and a fresh feed", (tester) async {
      await pumpHome(tester);
      expect(find.text('Waterfalls'), findsOneWidget);
      final before = homeRequests;

      TabRefresh.ask(TabRefresh.home);
      // The pull's own snap (150 ms) brings the spinner in, then it stays
      // until the feed is back.
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 200));
      expect(find.byType(RefreshProgressIndicator), findsOneWidget);

      await settle(tester);
      expect(homeRequests, before + 1, reason: 'forced past the cache');
    });

    testWidgets('and not to a hold on another tab', (tester) async {
      await pumpHome(tester);
      final before = homeRequests;

      TabRefresh.ask(TabRefresh.explore);
      await settle(tester);

      expect(find.byType(RefreshProgressIndicator), findsNothing);
      expect(homeRequests, before);
    });

    testWidgets('on the failure card too, which has no pull',
        (tester) async {
      home = () async => throw const SocketException('Failed host lookup');
      await pumpHome(tester);
      expect(find.text("You're offline"), findsOneWidget);
      final before = homeRequests;

      home = () async => http.Response(feed, 200);
      TabRefresh.ask(TabRefresh.home);
      await settle(tester);

      expect(homeRequests, before + 1);
      expect(find.text('Waterfalls'), findsOneWidget);
    });
  });
  /// Asked for on 2026-12-05: scrolled far down "Top Places to Visit", a hold
  /// on Explore's tab is the way back to the top and to the map.
  group('Explore answers a hold on its tab', () {
    test('a sheet pulled up comes down to where Explore opens', () {
      expect(exploreSheetTargetAfterHold(1.0, 0.4), 0.4);
      expect(exploreSheetTargetAfterHold(0.7, 0.4), 0.4);
    });

    test('a sheet at rest, or tucked to show more map, stays put', () {
      expect(exploreSheetTargetAfterHold(0.4, 0.4), isNull);
      expect(exploreSheetTargetAfterHold(0.2, 0.4), isNull);
    });

    test('both moves come before the refresh', () {
      final s = File('lib/explore_page.dart')
          .readAsStringSync()
          .replaceAll('\r\n', '\n');
      final start = s.indexOf('Future<void> _onTabRefresh()');
      expect(start, isNonNegative);
      final body = s.substring(start, s.indexOf('\n  }\n', start));
      final scroll = body.indexOf('list.animateTo(0');
      final sheet = body.indexOf('_sheetController.animateTo(target');
      final show = body.indexOf('pull.show()');
      expect([scroll, sheet, show], everyElement(isNonNegative));
      expect(scroll, lessThan(show));
      expect(sheet, lessThan(show));
      expect(body, contains('disableAnimations'),
          reason: 'reduced motion jumps instead of animating');
    });

    final cache = ApiCache.instance;
    final store = SavedSpotsStore.instance;

    setUp(() {
      SharedPreferences.setMockInitialValues({'user_email': 'ada@example.com'});
      cache.resetForTest();
      cache.fetcher = (uri, {headers}) async => http.Response(
            uri.path == '/api/app/places'
                ? jsonEncode([
                    for (var i = 1; i <= 30; i++)
                      {
                        'id': i,
                        'latitude': 51.5 + i / 100,
                        'longitude': -0.07 - i / 100,
                        'place_name': 'Spot $i',
                      },
                  ])
                : '[]',
            200,
          );
      store.resetForTest();
      store.client =
          MockClient((req) async => http.Response(jsonEncode([]), 200));
    });

    tearDown(() {
      cache.resetForTest();
      store.resetForTest();
    });

    Future<void> settle(WidgetTester tester, [int frames = 6]) async {
      for (var i = 0; i < frames; i++) {
        await tester.pump(const Duration(milliseconds: 50));
      }
    }

    testWidgets('scrolled far down: back to the top, the map, then refresh',
        (tester) async {
      tester.view.physicalSize = const Size(412, 914);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(MaterialApp(
        theme:
            buildGoYoTheme(dark: false, systemBars: SystemUiOverlayStyle.dark),
        home: const Scaffold(body: ExplorePage(active: false)),
      ));
      await settle(tester);

      final sheet = find.byType(DraggableScrollableSheet);
      final list =
          find.descendant(of: sheet, matching: find.byType(Scrollable)).first;
      double sheetTop() => tester.getTopLeft(find.descendant(
              of: sheet, matching: find.byType(RefreshIndicator)))
          .dy;
      ScrollPosition position() =>
          tester.state<ScrollableState>(list).position;

      final restTop = sheetTop();
      // Pull the sheet all the way up, then scroll well down the list.
      await tester.drag(find.text('Top Places to Visit'), const Offset(0, -700));
      await settle(tester, 12);
      await tester.drag(find.text('Spot 3'), const Offset(0, -1500));
      await settle(tester, 12);
      expect(sheetTop(), lessThan(restTop - 200), reason: 'pulled up');
      expect(position().pixels, greaterThan(500), reason: 'scrolled down');

      TabRefresh.ask(TabRefresh.explore);
      // The two moves take GoYoMotion.settle each; then the pull's snap brings the
      // spinner in.
      await settle(tester, 16);
      expect(position().pixels, 0, reason: 'back at the first place');
      expect(sheetTop(), closeTo(restTop, 2), reason: 'the map shows again');
      await tester.pump(const Duration(milliseconds: 200));
      expect(find.byType(RefreshProgressIndicator), findsOneWidget);
      await settle(tester, 20);
    });
  });
}

class _NoLocation extends GeolocatorPlatform {
  @override
  Future<bool> isLocationServiceEnabled() async => false;

  @override
  Future<LocationPermission> checkPermission() async =>
      LocationPermission.denied;
}
