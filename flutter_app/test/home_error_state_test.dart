import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_app/app_theme.dart';
import 'package:flutter_app/home_page.dart';
import 'package:flutter_app/services/api_cache.dart';
import 'package:flutter_app/services/session_guard.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:geolocator/geolocator.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';

/// Home with nothing cached and a feed that will not load.
///
/// It used to say "We couldn't reach GoYo -- Check your connection" whatever
/// went wrong. Two testers whose connections worked were told that for a
/// week in October 2026: the server was refusing their 30-day-old session,
/// "Try again" re-sent the same dead token, and they reinstalled. Offline,
/// the server, and the session are three different problems with three
/// different ways out.
void main() {
  setUpAll(() => GoogleFonts.config.allowRuntimeFetching = false);

  const email = 'ada@example.com';
  final cache = ApiCache.instance;
  final feed = jsonEncode({
    'highlights': <Object>[],
    'destinations': <Object>[],
    'config': {
      'categories': ['Waterfalls'],
    },
  });

  /// How /api/app/home answers; everything else (the bell, trips) is empty.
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

  Future<void> pumpHome(WidgetTester tester) async {
    tester.view.physicalSize = const Size(412, 1000);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(MaterialApp(
      theme: buildGoYoTheme(dark: false, systemBars: SystemUiOverlayStyle.dark),
      // Not active: the 30-second poll is ForegroundPoller's own business.
      home: const Scaffold(body: HomePage(active: false)),
    ));
    for (var i = 0; i < 6; i++) {
      await tester.pump(const Duration(milliseconds: 50));
    }
  }

  void expectCard(String title, IconData icon, String action) {
    expect(find.text(title), findsOneWidget);
    expect(find.byIcon(icon), findsOneWidget);
    expect(find.text(action), findsOneWidget);
    expect(find.text("We couldn't reach GoYo"), findsNothing);
  }

  group('each failure says what it is', () {
    final offline = <String, Object>{
      'no DNS': const SocketException("Failed host lookup: 'api.goyonders.com'"),
      'a timeout': TimeoutException('too slow'),
      'a refused connection': const SocketException('Connection refused'),
    };
    for (final e in offline.entries) {
      testWidgets('${e.key} is offline', (tester) async {
        home = () async => throw e.value;
        await pumpHome(tester);
        expectCard("You're offline", Icons.wifi_off_rounded, 'Try again');
      });
    }

    testWidgets('a TLS failure is not called offline', (tester) async {
      home = () async => throw const HandshakeException('bad certificate');
      await pumpHome(tester);
      expectCard("GoYo isn't answering right now", Icons.cloud_off_rounded,
          'Try again');
    });

    for (final status in [429, 500, 502, 503, 504]) {
      testWidgets('$status is the server, not the connection', (tester) async {
        home = () async => http.Response('nope', status);
        await pumpHome(tester);
        expectCard("GoYo isn't answering right now", Icons.cloud_off_rounded,
            'Try again');
      });
    }

    for (final status in [401, 403]) {
      testWidgets('$status is the session', (tester) async {
        home = () async =>
            http.Response('{"detail":"Please sign in again to continue"}',
                status);
        await pumpHome(tester);
        expectCard('Please sign in again', Icons.lock_outline_rounded,
            'Sign in');
      });
    }
  });

  testWidgets('Try again asks again', (tester) async {
    home = () async => throw const SocketException('Failed host lookup');
    await pumpHome(tester);
    final before = homeRequests;

    await tester.tap(find.text('Try again'));
    for (var i = 0; i < 6; i++) {
      await tester.pump(const Duration(milliseconds: 50));
    }

    expect(homeRequests, before + 1);
  });

  testWidgets('Sign in lets the session go, keeping what the phone holds',
      (tester) async {
    home = () async => http.Response('{"detail":"x"}', 401);
    SharedPreferences.setMockInitialValues({
      'user_email': email,
      'session_token': 'dead',
      'local_saved_itineraries': '[{"id":-1}]',
    });
    await pumpHome(tester);

    await tester.tap(find.text('Sign in'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));

    final prefs = await SharedPreferences.getInstance();
    expect(prefs.getString('user_email'), isNull);
    expect(prefs.getString(SessionGuard.endedEmailKey), email);
    expect(prefs.getString('local_saved_itineraries'), '[{"id":-1}]');
    expect(SessionGuard.instance.takeSignInRequest(), isTrue,
        reason: 'the shell should open the sign-in tab');
  });

  testWidgets('the connection coming back clears the card on the next poll',
      (tester) async {
    home = () async => throw const SocketException('Failed host lookup');
    await pumpHome(tester);
    expect(find.text("You're offline"), findsOneWidget);

    home = () async => http.Response(feed, 200);
    // What the 30-second ForegroundPoller tick calls.
    (tester.state(find.byType(HomePage)) as dynamic).fetchData();
    for (var i = 0; i < 6; i++) {
      await tester.pump(const Duration(milliseconds: 50));
    }

    expect(find.text("You're offline"), findsNothing);
    expect(find.text('Waterfalls'), findsOneWidget);
  });

  testWidgets('a feed that loads shows no card at all', (tester) async {
    await pumpHome(tester);
    expect(find.text('Waterfalls'), findsOneWidget);
    expect(find.byType(SnackBar), findsNothing);
    for (final t in ["You're offline", "GoYo isn't answering right now",
        'Please sign in again', "We couldn't reach GoYo"]) {
      expect(find.text(t), findsNothing);
    }
  });
}

/// Location services off: Home's quiet lookup gives up at once.
class _NoLocation extends GeolocatorPlatform {
  @override
  Future<bool> isLocationServiceEnabled() async => false;

  @override
  Future<LocationPermission> checkPermission() async =>
      LocationPermission.denied;
}
