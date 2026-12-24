import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_app/groups/group_api.dart';
import 'package:flutter_app/services/app_routing.dart';
import 'package:flutter_app/services/connect_service.dart';
import 'package:flutter_app/services/secure_http.dart' as http;
import 'package:flutter_app/trips/shared_trip_page.dart';
import 'package:flutter_app/trips/trip_link_api.dart';
import 'package:flutter_app/trips/trip_link_page.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'fake_group_server.dart';
import 'fake_trip.dart';

/// What somebody sees who opens a link to a trip.
void main() {
  setUpAll(() => GoogleFonts.config.allowRuntimeFetching = false);

  const token = 'AAAAAAAAAAAAAAAAAAAAAA';
  late List<String> asked;
  late http.Response Function(String what) answer;
  late bool mine;

  http.Response state(String state) => http.Response(
      json.encode(state == 'open'
          ? {'state': state, 'ref': 't-1'}
          : {'state': state, 'from': {'name': 'Asha', 'photo_url': null}}),
      200);

  setUp(() async {
    await FakeGroupServer().start();
    asked = [];
    mine = false;
    answer = (what) => state(what == 'ask' ? 'waiting' : 'ask');
    AppRouting.consumeTab();
    GroupApi.client = MockClient((request) async {
      final path = request.url.path;
      if (path == '/api/connect/trips/t-1') {
        asked.add('trip');
        return http.Response(json.encode(tripBody(mine: mine)), 200);
      }
      if (path == '/api/connect/trips/t-1/report') {
        asked.add('report ${json.decode(request.body)['reason']}');
        return http.Response('{"status": "received"}', 200);
      }
      if (!path.startsWith('/api/connect/trip-links/$token/')) {
        throw StateError(path);
      }
      final what = request.url.pathSegments.last;
      asked.add(what);
      return answer(what);
    });
  });

  Future<void> open(WidgetTester tester,
          {Size size = const Size(400, 800), double text = 1}) =>
      openOver(tester,
          () => const TripLinkPage(token: token, email: 'dee@example.com'),
          size: size, text: text);

  Future<void> tap(WidgetTester tester, Finder what) async {
    await tester.tap(what);
    await settle(tester);
  }

  testWidgets('somebody connected gets the trip in its place', (tester) async {
    answer = (_) => state('open');
    await open(tester);
    expect(find.text('Skye in spring'), findsOneWidget);
    expect(find.text('Discuss'), findsNothing);
    expect(find.text('Save'), findsOneWidget);
    await tap(tester, find.byTooltip('More'));
    await tap(tester, find.text('Report'));
    await tap(tester, find.text('Harassment or abuse'));
    expect(asked, ['open', 'trip', 'report Harassment or abuse']);
    expect(find.textContaining('Reported.'), findsOneWidget);
    await tap(tester, find.byTooltip('Back'));
    expect(find.text('open'), findsOneWidget);
  });

  testWidgets('their own has nothing to report', (tester) async {
    answer = (_) => state('open');
    mine = true;
    await open(tester);
    expect(find.text('Skye in spring'), findsOneWidget);
    expect(find.byTooltip('More'), findsNothing);
    expect(find.text('Save'), findsNothing);
  });

  testWidgets('a stranger asks, waits, and gets it once accepted',
      (tester) async {
    await open(tester);
    expect(find.text('Asha shared a trip with you'), findsOneWidget);
    expect(find.textContaining('Skye'), findsNothing);
    expect(asked, ['open'], reason: 'nobody is asked by opening it');
    await tap(tester, find.text('Ask to connect'));
    expect(asked, ['open', 'ask']);
    expect(find.text('Waiting for Asha to accept'), findsOneWidget);
    expect(find.text('Ask to connect'), findsNothing);

    ConnectService.instance.receive('{"type": "message", "match_id": 1}');
    await settle(tester);
    expect(asked, hasLength(2));
    // Another connection first, and a moment without signal.
    answer = (_) => state('waiting');
    ConnectService.instance.receive('{"type": "match", "match_id": 1}');
    await settle(tester);
    answer = (_) => throw http.ClientException('no signal');
    ConnectService.instance.receive('{"type": "match", "match_id": 1}');
    await settle(tester);
    expect(find.text('Waiting for Asha to accept'), findsOneWidget);
    answer = (_) => state('open');
    ConnectService.instance.receive('{"type": "match", "match_id": 2}');
    await settle(tester);
    expect(find.byType(SharedTripPage), findsOneWidget);
  });

  testWidgets('it looks again when the app comes back', (tester) async {
    await open(tester);
    answer = (_) => state('open');
    for (final now in [
      AppLifecycleState.inactive, AppLifecycleState.hidden,
      AppLifecycleState.paused, AppLifecycleState.hidden,
      AppLifecycleState.inactive, AppLifecycleState.resumed,
    ]) {
      tester.binding.handleAppLifecycleStateChanged(now);
    }
    await settle(tester);
    expect(find.byType(SharedTripPage), findsOneWidget);
  });

  testWidgets('what was missed while there was no connection is asked for',
      (tester) async {
    await open(tester);
    await tap(tester, find.text('Ask to connect'));
    answer = (_) => state('open');
    ConnectService.instance.receive('{"type": "ready"}');
    await settle(tester);
    expect(find.text('Skye in spring'), findsOneWidget);
  });

  testWidgets('asking too often says so, and can be tried again',
      (tester) async {
    await open(tester);
    answer = (_) => FakeGroupServer.refuse(429, 'Try again tomorrow.');
    await tap(tester, find.text('Ask to connect'));
    expect(find.text('Try again tomorrow.'), findsOneWidget);
    expect(find.text('Ask to connect'), findsOneWidget);
  });

  testWidgets('one that does not work says only that', (tester) async {
    answer = (_) =>
        FakeGroupServer.refuse(404, "This link doesn't work any more");
    await open(tester);
    expect(find.text("This link doesn't work any more"), findsOneWidget);
    expect(await WaitingTripLink.take(), isNull);
  });

  testWidgets('without a card it waits for one', (tester) async {
    answer = (_) => FakeGroupServer.refuse(404, 'Profile not found');
    await open(tester);
    await tap(tester, find.text('Make my card'));
    expect(AppRouting.openTab.value, NotificationTarget.connect);
    expect(await WaitingTripLink.take(forCard: false), isNull);
    expect(await WaitingTripLink.take(), token);
  });

  testWidgets('a session that turns out to be over does not cost the link',
      (tester) async {
    answer = (_) => FakeGroupServer.refuse(401, 'Please sign in again.');
    await open(tester);
    expect(await WaitingTripLink.take(forCard: false), token);
    // Or by the time they ask.
    answer = (_) => state('ask');
    await tap(tester, find.text('Try again'));
    expect(await WaitingTripLink.take(), isNull);
    answer = (_) => FakeGroupServer.refuse(401, 'Please sign in again.');
    await tap(tester, find.text('Ask to connect'));
    expect(await WaitingTripLink.take(forCard: false), token);
  });

  testWidgets('no signal can be tried again', (tester) async {
    answer = (_) => throw http.ClientException('no signal');
    await open(tester);
    expect(find.text(GroupFailure.offlineMessage), findsOneWidget);
    answer = (_) => state('ask');
    await tap(tester, find.text('Try again'));
    expect(find.text('Ask to connect'), findsOneWidget);
  });

  testWidgets('it fits a small phone with the largest text', (tester) async {
    for (final now in ['ask', 'waiting']) {
      answer = (_) => state(now);
      await open(tester, size: const Size(320, 640), text: 3);
      expect(find.text('Asha shared a trip with you'), findsOneWidget);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
    }
  });

  group('the link that waits', () {
    test('is given once, and to one of two', () async {
      await WaitingTripLink.hold(token);
      expect(
          await Future.wait([WaitingTripLink.take(), WaitingTripLink.take()]),
          [token, null]);
    });

    test('for a day', () async {
      final prefs = await SharedPreferences.getInstance();
      Future<void> held(Object? value) =>
          prefs.setString('waiting_trip_link', json.encode(value));
      int ago(Duration d) =>
          DateTime.now().subtract(d).millisecondsSinceEpoch;
      await held({'token': token, 'at': ago(const Duration(hours: 23))});
      expect(await WaitingTripLink.take(), token);
      for (final odd in [
        {'token': token, 'at': ago(const Duration(hours: 25))},
        {'token': token, 'at': ago(const Duration(hours: -2))},
        {'token': 7, 'at': ago(Duration.zero)},
        {'token': token},
        'x',
      ]) {
        await held(odd);
        expect(await WaitingTripLink.take(), isNull, reason: '$odd');
      }
      await prefs.setString('waiting_trip_link', 'not json');
      expect(await WaitingTripLink.take(), isNull);
    });
  });
}
