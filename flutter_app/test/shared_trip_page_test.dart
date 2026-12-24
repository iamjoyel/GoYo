import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_app/groups/group_api.dart';
import 'package:flutter_app/models/itinerary_state.dart';
import 'package:flutter_app/services/local_itinerary_store.dart';
import 'package:flutter_app/services/secure_http.dart' as http;
import 'package:flutter_app/trips/shared_trip_page.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:http/testing.dart';

import 'fake_group_server.dart';
import 'fake_trip.dart';

void main() {
  setUpAll(() => GoogleFonts.config.allowRuntimeFetching = false);

  late http.Response Function() answer;

  setUp(() async {
    await FakeGroupServer().start();
    answer = () => http.Response(json.encode(tripBody()), 200);
    GroupApi.client = MockClient((_) async => answer());
  });

  Future<void> open(WidgetTester tester,
          {Size size = const Size(400, 1200), double text = 1,
          bool byLink = false}) =>
      openOver(tester,
          () => SharedTripPage(
              ref: 't-1', email: 'ada@example.com', byLink: byLink),
          size: size, text: text);

  testWidgets('every day and stop shows, and no time is made up',
      (tester) async {
    await open(tester);
    expect(find.text('Skye in spring'), findsOneWidget);
    expect(find.textContaining('Day 1'), findsOneWidget);
    expect(find.textContaining('Day 2'), findsOneWidget);
    expect(find.text('Fairy Pools'), findsOneWidget);
    expect(find.text('Old Man of Storr'), findsOneWidget);
    expect(find.text('Free to explore'), findsNWidgets(2));
    expect(find.textContaining(' am'), findsNothing);
    expect(find.textContaining('km'), findsNothing);
    expect(find.text('drive'), findsNothing);
  });

  testWidgets("the map of somebody else's trip has nothing to complete",
      (tester) async {
    await open(tester);
    await tester.tap(find.bySemanticsLabel('Map').first);
    await settle(tester);
    expect(find.text('Day 1 · tap a spot to see it'), findsOneWidget);
    expect(find.textContaining('done'), findsNothing);
  });

  testWidgets('a copy is saved, and their own open trip stays as it was',
      (tester) async {
    final g = ItineraryGlobalState.instance;
    final own = g.builtPlan = aTrip();
    g.areaName = 'Paris';
    addTearDown(g.clear);
    await open(tester);
    await tester.tap(find.text('Save'));
    await settle(tester);
    expect(find.text('Saved'), findsOneWidget);
    expect(await LocalItineraryStore.hasShared('t-1'), isTrue);
    expect(g.builtPlan, same(own));
    expect(g.areaName, 'Paris');
  });

  testWidgets('their own is not offered to save', (tester) async {
    answer = () => http.Response(json.encode(tripBody(mine: true)), 200);
    await open(tester);
    expect(find.text('Save'), findsNothing);
    expect(find.text('Discuss'), findsOneWidget);
  });

  testWidgets('nothing to discuss in a chat that can only be read',
      (tester) async {
    await openOver(
        tester,
        () => SharedTripPage(
            ref: 't-1', email: 'ada@example.com', canDiscuss: false));
    expect(find.text('Skye in spring'), findsOneWidget);
    expect(find.text('Discuss'), findsNothing);
  });

  testWidgets('by a link there is no chat to discuss it in', (tester) async {
    await open(tester, byLink: true);
    expect(find.text('Save'), findsOneWidget);
    expect(find.byTooltip('More'), findsOneWidget);
    expect(find.text('Discuss'), findsNothing);
  });

  testWidgets('nor anything to do with their own', (tester) async {
    answer = () => http.Response(json.encode(tripBody(mine: true)), 200);
    await open(tester, byLink: true);
    expect(find.text('Skye in spring'), findsOneWidget);
    for (final what in ['Save', 'Discuss']) {
      expect(find.text(what), findsNothing);
    }
    expect(find.byTooltip('More'), findsNothing);
  });

  testWidgets('a link that ended does not speak of a chat', (tester) async {
    answer = () => FakeGroupServer.refuse(404, 'Trip not found');
    await open(tester, byLink: true);
    expect(find.textContaining('The link to it was stopped'), findsOneWidget);
    expect(find.textContaining('chat'), findsNothing);
  });

  testWidgets('taken back and not loaded are told apart', (tester) async {
    answer = () => FakeGroupServer.refuse(404, 'Trip not found');
    await open(tester);
    expect(find.text('This trip is no longer shared'), findsOneWidget);
    expect(find.text('Try again'), findsNothing);
  });

  testWidgets('not loaded can be tried again', (tester) async {
    final good = answer;
    answer = () => http.Response('', 500);
    await open(tester);
    expect(find.text("Couldn't load this trip"), findsOneWidget);
    answer = good;
    await tester.tap(find.text('Try again'));
    await settle(tester);
    expect(find.text('Fairy Pools'), findsOneWidget);
  });

  testWidgets('it fits a small phone at the largest text', (tester) async {
    await open(tester, size: const Size(360, 640), text: 2);
    expect(tester.takeException(), isNull);
  });
}
