import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_app/groups/group_api.dart';
import 'package:flutter_app/services/secure_http.dart' as http;
import 'package:flutter_app/trips/share_trip_page.dart';
import 'package:flutter_app/widgets/soft.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:http/testing.dart';

import 'fake_group_server.dart';
import 'fake_trip.dart';

void main() {
  setUpAll(() => GoogleFonts.config.allowRuntimeFetching = false);

  late List<Map<String, dynamic>> sent;
  late List<String> friends;

  /// Answers to a send, in turn. After the last it is accepted.
  late List<http.Response Function()> answers;
  http.Response? groups, matches, keys;

  setUp(() async {
    final server = FakeGroupServer();
    await server.start();
    sent = [];
    answers = [];
    friends = ['Ben', 'Cy'];
    groups = matches = keys = null;
    GroupApi.client = MockClient((request) async {
      final path = request.url.path;
      if (path.startsWith('/api/connect/matches/')) {
        return matches ??
            http.Response(
                json.encode({
                  'matches': [
                    for (final (i, name) in friends.indexed)
                      {
                        'match_id': i + 1,
                        'other': {'id': 'u-$i', 'display_name': name},
                      },
                  ],
                }),
                200);
      }
      if (path == '/api/connect/groups') {
        return groups ??
            http.Response(
                json.encode({
                  'groups': [
                    {'ref': 'g-1', 'name': 'Walkers', 'people': 3},
                  ],
                  'invitations': [],
                }),
                200);
      }
      if (path == '/api/connect/trip-links') {
        return http.Response(json.encode({'links': []}), 200);
      }
      if (path == '/api/connect/trips') {
        sent.add(json.decode(request.body) as Map<String, dynamic>);
        if (answers.isNotEmpty) return answers.removeAt(0)();
        return http.Response(
            json.encode({
              'sent': [
                for (final _ in sent.last['targets'] as List) {'message': {}},
              ],
            }),
            200);
      }
      if (path.endsWith('/groups/g-1/key') && keys != null) return keys!;
      return server.answer(request);
    });
  });

  Future<void> open(WidgetTester tester,
          {Size size = const Size(400, 1400), double text = 1}) =>
      openOver(
          tester,
          () => ShareTripPage(
              email: 'ada@example.com', plan: aTrip(), payload: tripRequest),
          size: size,
          text: text);

  Future<void> tap(WidgetTester tester, String words) async {
    await tester.ensureVisible(find.text(words));
    await tester.tap(find.text(words));
    await settle(tester);
  }

  // It used to end at the gutter, and the shadows of its cards with it.
  testWidgets('what scrolls reaches both edges of the screen', (tester) async {
    await open(tester);
    expect(tester.getSize(find.byType(CustomScrollView)).width, 400);
    expect(tester.getTopLeft(find.byType(SoftGroup).first).dx, greaterThan(15));
  });

  testWidgets('it goes to a friend, without the stay', (tester) async {
    await open(tester);
    expect(find.text('View itinerary'), findsNothing);
    await tap(tester, 'Send');
    expect(sent, isEmpty, reason: 'nobody was chosen');
    await tap(tester, 'Ben');
    await tap(tester, 'Send');
    expect(sent.single['include_stay'], isFalse);
    expect(sent.single['title'], contains('Isle of Skye'));
    expect((sent.single['targets'] as List).single['match_id'], 1);
    expect(find.text('open'), findsOneWidget, reason: 'the page is closed');
    expect(find.text('Shared with Ben'), findsOneWidget);
  });

  testWidgets('the stay goes along when they say so', (tester) async {
    await open(tester);
    await tap(tester, "Include where we're staying");
    await tap(tester, 'Walkers');
    await tap(tester, 'Ben');
    await tap(tester, 'Send to 2 chats');
    expect(sent.single['include_stay'], isTrue);
    expect(sent.single['targets'], hasLength(2));
  });

  testWidgets('a refusal is shown, and what they chose can be changed',
      (tester) async {
    answers.add(() => FakeGroupServer.refuse(400, 'Choose another title.'));
    await open(tester);
    await tap(tester, 'Ben');
    await tap(tester, 'Send');
    expect(find.text('Choose another title.'), findsOneWidget);
    await tap(tester, 'Cy');
    await tap(tester, 'Send to 2 chats');
    expect(sent.last['targets'], hasLength(2));
  });

  testWidgets('after a lost answer the same is sent again, and nothing else',
      (tester) async {
    answers.add(() => throw TimeoutException('gone'));
    await open(tester);
    await tap(tester, 'Ben');
    await tap(tester, 'Send');
    expect(find.textContaining('may have been sent already'), findsOneWidget);
    // Cy would be left out without a word if the first one did arrive.
    await tap(tester, 'Cy');
    await tap(tester, 'Try again');
    expect(sent, hasLength(2));
    expect(sent[1]['client_id'], sent[0]['client_id']);
    expect(sent[1]['targets'], hasLength(1));
  });

  testWidgets('a group whose key does not come can be left out',
      (tester) async {
    keys = http.Response('', 500);
    await open(tester);
    await tap(tester, 'Ben');
    await tap(tester, 'Walkers');
    await tap(tester, 'Send to 2 chats');
    expect(sent, isEmpty);
    expect(find.textContaining('may have been sent already'), findsNothing);
    await tap(tester, 'Walkers');
    await tap(tester, 'Send');
    expect((sent.single['targets'] as List).single['match_id'], 1);
  });

  testWidgets('being asked to wait does not settle a lost answer',
      (tester) async {
    answers
      ..add(() => http.Response('', 502))
      ..add(() => FakeGroupServer.refuse(429, 'Too many tries.'))
      ..add(() => FakeGroupServer.refuse(400, 'Choose another title.'));
    await open(tester);
    await tap(tester, 'Ben');
    await tap(tester, 'Send');
    await tap(tester, 'Try again');
    expect(find.text('Try again'), findsOneWidget);
    // This one looked for the first and did not find it.
    await tap(tester, 'Try again');
    expect(find.text('Send'), findsOneWidget);
  });

  testWidgets('up to ten chats', (tester) async {
    friends = [for (var i = 0; i < 11; i++) 'Friend $i.'];
    await open(tester, size: const Size(400, 2400));
    for (final f in friends) {
      await tap(tester, f);
    }
    expect(find.text('Send to 10 chats'), findsOneWidget);
    expect(find.textContaining('up to 10 chats'), findsOneWidget);
  });

  testWidgets('no groups because they failed is said, and friends still show',
      (tester) async {
    groups = http.Response('', 500);
    await open(tester);
    expect(find.text("Couldn't load your groups"), findsOneWidget);
    expect(find.text('Ben'), findsOneWidget);
  });

  testWidgets('without a card they are told to make one', (tester) async {
    matches = FakeGroupServer.refuse(404, 'Profile not found');
    await open(tester);
    expect(find.text('Make your traveller card first'), findsOneWidget);
  });

  testWidgets('a failure is not "nobody to share with"', (tester) async {
    matches = http.Response('', 500);
    await open(tester);
    expect(find.text("Couldn't load your chats"), findsOneWidget);
    expect(find.text('Nobody to share with yet'), findsNothing);
  });

  testWidgets('it fits a small phone at the largest text', (tester) async {
    await open(tester, size: const Size(360, 640), text: 2);
    expect(tester.takeException(), isNull);
  });
}
