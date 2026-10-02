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

/// Home on a cold start. Its feed URL carries lat/lon, so the cache could not
/// be read until a location fix (up to 5 s) had built the URL; past the 2-min
/// TTL, which is nearly every launch, it then waited on the network too; and a
/// move of about a kilometre missed the cache altogether, which offline meant
/// the full-page "We couldn't reach GoYo" over a feed the phone still held.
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

    String fetchData() => method(source(), 'Future<void> fetchData()');

    test('the last feed is read before the location is asked for', () {
      final f = fetchData();
      final peek = f.indexOf('ApiCache.instance.peek(');
      final locate = f.indexOf('_quietPosition()');
      expect(peek, isNonNegative,
          reason: 'without a peek nothing paints until the URL can be built');
      expect(locate, isNonNegative);
      expect(peek, lessThan(locate),
          reason: 'the location fix can take 5 s; the feed must not wait');
    });

    test('the feed is cached under the account, not the URL', () {
      final f = fetchData();
      final get = f.indexOf('ApiCache.instance.get(');
      expect(get, isNonNegative);
      final call = f.substring(get, f.indexOf(');', get));
      expect(call, contains('cacheKey:'),
          reason: 'keyed by URL, a move of ~1 km missed the cache and left a '
              'permanent prefs entry per cell');
      // The peek reads what the get writes; two spellings would never meet.
      expect(call, contains(r"cacheKey: 'home:$email'"));
      expect(f, contains(r"ApiCache.instance.peek('home:$email')"));
    });

    test('the upcoming trip loads beside the feed, not after it', () {
      final f = fetchData();
      final trip = f.indexOf('_loadUpcomingTrip()');
      expect(trip, isNonNegative);
      expect(trip, lessThan(f.indexOf('ApiCache.instance.get(')),
          reason: 'it used to start only once the whole feed fetch was done');
      expect('_loadUpcomingTrip()'.allMatches(f).length, 1);
    });

    test('the old per-location entries are dropped', () {
      expect(source(), contains("invalidate('/api/app/home')"),
          reason: 'each ~1 km cell left a prefs entry, and SharedPreferences '
              'is loaded whole before the first frame');
    });

    test('an identical feed does not rebuild Home', () {
      expect(method(source(), 'void _applyHome(String body)'),
          contains('_homeBody'),
          reason: 'every 30-second poll rebuilt the carousel, and '
              'carousel_slider 5.1.2 leaks a PageController per rebuild');
    });
  });

  group('cold start', () {
    const email = 'ada@example.com';
    final cache = ApiCache.instance;
    late _FakeGeolocator geo;
    late List<Uri> requests;

    /// The feed the phone kept from an earlier session. No highlights or
    /// destinations, because those paint network photos the test cannot load.
    final lastFeed = jsonEncode({
      'highlights': <Object>[],
      'destinations': <Object>[],
      'config': {
        'categories': ['Waterfalls'],
      },
    });

    setUp(() {
      geo = _FakeGeolocator();
      GeolocatorPlatform.instance = geo;
      requests = [];
      cache.resetForTest();
      SharedPreferences.setMockInitialValues({
        'user_email': email,
        // Hours old: past the 2-min TTL, as on nearly every launch.
        'api_cache:home:$email':
            '${DateTime.now().subtract(const Duration(hours: 3)).millisecondsSinceEpoch}'
            '|$lastFeed',
      });
    });

    tearDown(() => cache.resetForTest());

    Future<void> pumpHome(WidgetTester tester) async {
      // A tall phone: the loading skeleton is a fixed column taller than the
      // test's default 600 dp screen.
      tester.view.physicalSize = const Size(412, 1000);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(MaterialApp(
        theme:
            buildGoYoTheme(dark: false, systemBars: SystemUiOverlayStyle.dark),
        // Not active: the 30-second poll is ForegroundPoller's own business.
        home: const Scaffold(body: HomePage(active: false)),
      ));
      for (var i = 0; i < 5; i++) {
        await tester.pump(const Duration(milliseconds: 50));
      }
    }

    testWidgets('paints the last feed while the location is still pending',
        (tester) async {
      geo.services = Completer<bool>().future; // the fix never comes
      cache.fetcher = (uri, {headers}) {
        requests.add(uri);
        return Completer<http.Response>().future; // nor does the network
      };

      await pumpHome(tester);

      expect(find.text('Waterfalls'), findsOneWidget,
          reason: 'the feed on disk was not painted before the location fix');
      expect(find.bySemanticsLabel('Loading'), findsNothing);
      expect(
        requests.where((u) => u.path == '/api/app/home'),
        isEmpty,
        reason: 'the feed URL cannot exist before the location answers',
      );
      expect(tester.takeException(), isNull);
    });

    testWidgets('offline, the last feed stays instead of the error page',
        (tester) async {
      geo.services = Future.value(false); // no fix: the URL has no lat/lon
      cache.fetcher = (uri, {headers}) async {
        requests.add(uri);
        throw const SocketException('Failed host lookup');
      };

      await pumpHome(tester);

      expect(
        requests.where((u) => u.path == '/api/app/home'),
        hasLength(1),
        reason: 'past its TTL the feed is still refreshed',
      );
      expect(find.text("We couldn't reach GoYo"), findsNothing);
      expect(find.text('Waterfalls'), findsOneWidget);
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
