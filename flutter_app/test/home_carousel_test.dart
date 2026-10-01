import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:carousel_slider/carousel_slider.dart';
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

/// Home's highlights carousel. Home lives in MainScreen's IndexedStack, which
/// keeps hidden tabs' tickers running, and carousel_slider 5.1.2 only pauses
/// when its route is not current, so it animated a page every 5 s behind
/// Explore, Profile, Connect and the Saved/Itinerary overlays. And the package
/// creates a new PageController on every rebuild of its parent without
/// disposing the old one, so each 30-second poll leaked one.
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

    test('the carousel is told whether Home is on screen', () {
      final s = source();
      final at = s.indexOf('_carousel = _HighlightsCarousel(');
      expect(at, isNonNegative, reason: 'the memoised carousel is not built');
      expect(s.substring(at, s.indexOf('onTap:', at)),
          contains('active: widget.active'),
          reason: 'without it the carousel plays on every other tab');
    });

    test('it only plays while active', () {
      final options = method(source(), 'class _HighlightsCarousel');
      final autoPlay = RegExp(r'autoPlay:\s*([^,]+),').firstMatch(options);
      expect(autoPlay, isNotNull);
      expect(autoPlay!.group(1), contains('active &&'),
          reason: 'IndexedStack keeps a hidden tab ticking, and the overlays '
              'share the route, so the package never pauses on its own');
    });

    test('Home reuses the carousel while its inputs are unchanged', () {
      final s = source();
      final memo = method(s, 'Widget _highlightsCarousel()');
      expect(memo, contains('identical(last.highlights, highlights)'));
      expect(memo, contains('last.active == widget.active'));
      expect(memo, contains('return last;'));
      // The palette is static getters; a reused instance restyles on a theme
      // flip only through its own dependency on the theme.
      expect(method(s, 'class _HighlightsCarousel'),
          contains('Theme.of(context);'));
      // The build path goes through it rather than building its own.
      final build = method(s, '  @override\n  Widget build(BuildContext context) {\n'
          '    // Home\'s column');
      expect(build, contains('_highlightsCarousel()'));
      expect(build, isNot(contains('_HighlightsCarousel(')),
          reason: 'a new instance per build re-runs the package\'s '
              'didUpdateWidget, which leaks a PageController');
    });
  });

  group('on screen', () {
    const email = 'ada@example.com';
    final cache = ApiCache.instance;

    /// Two highlights, so the carousel has something to play. Their photos
    /// never load in a test; the cards' own fallback covers that.
    final lastFeed = jsonEncode({
      'highlights': [
        {'title': 'Falls', 'image_url': '/uploads/falls.jpg', 'place_id': 1},
        {'title': 'Ridge', 'image_url': '/uploads/ridge.jpg', 'place_id': 2},
      ],
      'destinations': <Object>[],
      'config': <String, Object>{},
    });

    setUp(() {
      final geo = _FakeGeolocator();
      geo.services = Completer<bool>().future; // the fix never comes
      GeolocatorPlatform.instance = geo;
      cache.resetForTest();
      // Nor does the network: the feed on screen stays the peeked one.
      cache.fetcher = (uri) => Completer<http.Response>().future;
      SharedPreferences.setMockInitialValues({
        'user_email': email,
        'api_cache:home:$email':
            '${DateTime.now().subtract(const Duration(hours: 3)).millisecondsSinceEpoch}'
            '|$lastFeed',
      });
    });

    tearDown(() => cache.resetForTest());

    // Built once per test, as the app does between theme flips: a fresh theme
    // on each pump is a theme change, which rebuilds the carousel on purpose.
    late ThemeData theme;
    setUp(() => theme =
        buildGoYoTheme(dark: false, systemBars: SystemUiOverlayStyle.dark));

    Widget app({required bool active}) => MaterialApp(
          theme: theme,
          // Not const: MainScreen hands Home a new widget on every rebuild.
          home: Scaffold(body: HomePage(active: active)),
        );

    Future<void> pumpHome(WidgetTester tester, {required bool active}) async {
      tester.view.physicalSize = const Size(412, 1000);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(app(active: active));
      for (var i = 0; i < 5; i++) {
        await tester.pump(const Duration(milliseconds: 50));
      }
    }

    final carousel = find.byWidgetPredicate(
        (w) => w.runtimeType.toString() == '_HighlightsCarousel');

    CarouselSliderState slider(WidgetTester tester) =>
        tester.state<CarouselSliderState>(find.byType(CarouselSlider));

    testWidgets('a rebuild with the same feed keeps the carousel as it is',
        (tester) async {
      await pumpHome(tester, active: false);
      expect(carousel, findsOneWidget);
      final widget = tester.widget(carousel);
      final controller = slider(tester).pageController;
      expect(controller, isNotNull);

      // What a poll's setState does.
      tester.element(find.byType(HomePage)).markNeedsBuild();
      await tester.pump();
      // What MainScreen's own rebuilds do.
      await tester.pumpWidget(app(active: false));
      await tester.pump();

      expect(identical(tester.widget(carousel), widget), isTrue,
          reason: 'a new instance re-runs the package\'s didUpdateWidget');
      expect(identical(slider(tester).pageController, controller), isTrue,
          reason: 'carousel_slider 5.1.2 made a new PageController per '
              'rebuild and never disposed the old one');
      expect(tester.takeException(), isNull);
    });

    testWidgets('the carousel only plays while Home is on screen',
        (tester) async {
      bool autoPlay() =>
          tester.widget<CarouselSlider>(find.byType(CarouselSlider))
              .options
              .autoPlay;

      await pumpHome(tester, active: false);
      expect(autoPlay(), isFalse,
          reason: 'it animated a page every 5 s behind the other tabs');
      expect(slider(tester).timer, isNull);

      await tester.pumpWidget(app(active: true));
      await tester.pump();
      expect(autoPlay(), isTrue, reason: 'back on Home it plays again');
      expect(slider(tester).timer, isNotNull);

      await tester.pumpWidget(app(active: false));
      await tester.pump();
      expect(autoPlay(), isFalse);
      expect(slider(tester).timer, isNull);
      expect(tester.takeException(), isNull);
    });
  });
}

/// Extends rather than implements the platform, which is what passes its
/// token check. Only what Home's quiet lookup asks before giving up.
class _FakeGeolocator extends GeolocatorPlatform {
  Future<bool> services = Future.value(false);

  @override
  Future<bool> isLocationServiceEnabled() => services;

  @override
  Future<LocationPermission> checkPermission() async =>
      LocationPermission.denied;
}
