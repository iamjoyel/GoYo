import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_app/connect_page.dart';
import 'package:flutter_app/groups/group_api.dart';
import 'package:flutter_app/groups/group_chat_page.dart';
import 'package:flutter_app/services/app_routing.dart';
import 'package:flutter_app/services/connect_crypto.dart';
import 'package:flutter_app/services/local_itinerary_store.dart';
import 'package:flutter_app/services/secure_http.dart' as http;
import 'package:flutter_app/trips/share_trip_page.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:http/testing.dart';

import 'fake_group_server.dart';
import 'fake_trip.dart';

/// The + beside the text field of both kinds of chat.
void main() {
  setUpAll(() => GoogleFonts.config.allowRuntimeFetching = false);

  late FakeGroupServer server;
  late List<Map<String, dynamic>> sent;

  setUp(() async {
    server = FakeGroupServer();
    await server.start();
    sent = [];
    GroupApi.client = MockClient((request) async {
      if (request.url.path != '/api/connect/trips') {
        return server.answer(request);
      }
      sent.add(json.decode(request.body) as Map<String, dynamic>);
      server.add({'text': 'x', 'mine': true, 'trip': tripCard(mine: true)});
      return http.Response(
          json.encode({'sent': [{'message': {}}]}), 200);
    });
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
            const MethodChannel('com.llfbandit.record/messages'),
            (_) async => null);
    AppRouting.consumeTab();
  });

  Future<void> keep(String name, {Map<String, dynamic>? plan}) =>
      LocalItineraryStore.save(
          name: name, payload: tripRequest, plan: plan ?? tripPlan());

  Future<void> tap(WidgetTester tester, Finder what) async {
    await tester.tap(what);
    await settle(tester);
  }

  final plus = find.byTooltip('Share a saved trip');

  Future<void> group(WidgetTester tester,
          {Size size = const Size(400, 800), double text = 1}) =>
      openOver(tester, () => const GroupChatPage(ref: 'g-1'),
          size: size, text: text);

  Future<void> chat(WidgetTester tester,
      {Size size = const Size(400, 800), double text = 1}) async {
    final client = MockClient((request) async => http.Response(
        json.encode({
          'matches': [
            {
              'match_id': 7, 'matched_at': '2026-12-01 08:00:00', 'unread': 0,
              'other': {'id': 'u-ben', 'display_name': 'Ben', 'images': {}},
            },
          ],
          'intros': [], 'profiles': [], 'messages': [],
        }),
        200));
    await openOver(
        tester,
        () => Scaffold(body: connectChatsForTest('ada@example.com', client)),
        size: size,
        text: text);
    await tap(tester, find.text('Ben'));
  }

  testWidgets('in a group, newest first, sent to that group alone',
      (tester) async {
    await keep('Skye with Mum');
    await keep('A week in Goa');
    await group(tester);
    await tap(tester, plus);
    expect(find.text('Share a saved trip'), findsOneWidget);
    expect(tester.getTopLeft(find.text('A week in Goa')).dy,
        lessThan(tester.getTopLeft(find.text('Skye with Mum')).dy));
    await tap(tester, find.text('Skye with Mum'));

    expect(find.byType(ShareTripPage), findsOneWidget);
    expect(find.text('Sharing with'), findsOneWidget);
    expect(find.text('Search friends and groups'), findsNothing);
    expect(find.text('Share outside GoYo'), findsNothing);
    // What they called it for themselves may say where they stay.
    expect(find.textContaining('Mum'), findsNothing);
    await tap(tester, find.text('Send'));
    expect([for (final t in sent.single['targets'] as List) t['group_ref']],
        ['g-1']);
    expect(find.byType(GroupChatPage), findsOneWidget);
    expect(find.text('Skye in spring'), findsOneWidget);
  });

  testWidgets('in a chat of two', (tester) async {
    await keep('Skye');
    await chat(tester);
    await tap(tester, plus);
    await tap(tester, find.text('Skye'));
    expect(find.text('Ben'), findsOneWidget);
    await tap(tester, find.text('Send'));
    expect([for (final t in sent.single['targets'] as List) t['match_id']],
        [7]);
    expect(find.text('Shared with Ben'), findsOneWidget);
    expect(find.byType(ShareTripPage), findsNothing);
  });

  testWidgets('with none saved it leads to the planner', (tester) async {
    await group(tester);
    await tap(tester, plus);
    expect(find.textContaining('You have no saved trips yet'), findsOneWidget);
    await tap(tester, find.text('Plan a trip'));
    expect(AppRouting.openTab.value, NotificationTarget.planner);
  });

  testWidgets('one that cannot be read says so', (tester) async {
    await keep('Empty', plan: {'days': []});
    await keep('Broken', plan: {'days': 'x'});
    await group(tester);
    for (final name in ['Empty', 'Broken']) {
      await tap(tester, plus);
      await tap(tester, find.text(name));
      expect(find.byType(ShareTripPage), findsNothing);
      expect(find.text("That saved trip can't be read."), findsOneWidget);
      // It lies over the text bar until it goes.
      await tester.pump(const Duration(seconds: 5));
      await settle(tester);
    }
  });

  testWidgets('choosing nothing, or coming back, sends nothing',
      (tester) async {
    await keep('Skye');
    await group(tester);
    await tap(tester, plus);
    await tester.tapAt(const Offset(5, 5));
    await settle(tester);
    expect(find.byType(ShareTripPage), findsNothing);
    await tap(tester, plus);
    // The group is called so as well.
    await tap(tester, find.text('Skye').last);
    await tap(tester, find.byTooltip('Back'));
    expect(find.byType(GroupChatPage), findsOneWidget);
    expect(sent, isEmpty);
  });

  testWidgets('it is not there while there is nothing to send it from',
      (tester) async {
    ConnectCrypto.lock();
    await group(tester);
    expect(plus, findsNothing);
    await tester.pumpWidget(const SizedBox());
    server.out = 'left';
    await group(tester);
    expect(plus, findsNothing);
  });

  testWidgets('many of them scroll, and it all fits a small phone',
      (tester) async {
    for (var i = 0; i < 25; i++) {
      await keep('Trip number $i with quite a long name');
    }
    for (final open in [group, chat]) {
      await open(tester, size: const Size(320, 1800), text: 3);
      tester.view.physicalSize = const Size(320, 640);
      await settle(tester);
      expect(tester.takeException(), isNull);
      expect(tester.getSize(find.byType(TextField)).width, greaterThan(120));
      expect(tester.getSize(plus).height, greaterThanOrEqualTo(44));
      await tap(tester, plus);
      expect(tester.takeException(), isNull);
      await tester.dragUntilVisible(
          find.text('Trip number 0 with quite a long name'),
          find.byType(SingleChildScrollView).last,
          const Offset(0, -300));
      await settle(tester);
      await tap(tester, find.text('Trip number 0 with quite a long name'));
      expect(find.byType(ShareTripPage), findsOneWidget);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
    }
  });
}
