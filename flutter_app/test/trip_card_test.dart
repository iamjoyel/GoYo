import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_app/app_theme.dart';
import 'package:flutter_app/connect_page.dart';
import 'package:flutter_app/groups/group_api.dart';
import 'package:flutter_app/groups/group_chat_page.dart';
import 'package:flutter_app/services/connect_service.dart';
import 'package:flutter_app/services/secure_http.dart' as http;
import 'package:flutter_app/trips/shared_trip.dart';
import 'package:flutter_app/trips/trip_card.dart';
import 'package:flutter_app/trips/trip_outside.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:http/testing.dart';

import 'fake_group_server.dart';
import 'fake_trip.dart';

/// A shared trip in a chat of two and in a group.
void main() {
  setUpAll(() => GoogleFonts.config.allowRuntimeFetching = false);

  late FakeGroupServer server;
  late Map<String, Object?> row;
  late List<String> asked;
  late List<Map<String, dynamic>> bodies;
  late List<String> sent;
  late List<int> working;
  http.Response? Function(http.Request)? instead;

  setUp(() async {
    sent = [];
    working = [];
    instead = null;
    forgetOutsideLinks();
    sendOutside = (text, picture, origin) async {
      expect(picture, isNotNull);
      expect(origin, isNotNull);
      sent.add(text.split(' ').last);
    };
    drawTrip = (_, trip) async => utf8.encode(trip.title);
    addTearDown(() {
      sendOutside = systemSend;
      drawTrip = tripPicture;
    });
    server = FakeGroupServer();
    await server.start();
    asked = [];
    bodies = [];
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
            const MethodChannel('com.llfbandit.record/messages'),
            (_) async => null);
    row = {
      'id': 5, 'mine': false, 'encrypted': false, 'likes': 0,
      'text': tripWordsForOldApps('Skye in spring', 2),
      'liked_by_me': false, 'trip': tripCard(),
      'created_at': DateTime.now().toUtc().toIso8601String().split('.').first
          .replaceFirst('T', ' '),
    };
  });

  Future<http.Response> answer(http.Request request) async {
    final path = request.url.path;
    if (path.startsWith('/api/connect/groups/')) return server.answer(request);
    asked.add('${request.method} $path');
    if (request.body.isNotEmpty) {
      bodies.add(json.decode(request.body) as Map<String, dynamic>);
    }
    if (instead?.call(request) case final other?) return other;
    Object body = {'ok': true};
    Map<String, Object> link(int n) => {
          'token': 'T$n', 'url': 'https://goyonders.com/t/T$n', 'title': 'x',
          'destination': 'Isle of Skye',
          'expires_at': '2027-01-19 10:00:00',
        };
    if (path == '/api/connect/trip-links') {
      if (request.method == 'GET') {
        body = {'links': [for (final n in working) link(n)]};
      } else {
        final n = {
          for (final b in bodies)
            if (b.containsKey('include_stay')) b['client_id']
        }.length;
        working = {...working, n}.toList();
        body = link(n);
      }
    }
    if (path == '/api/connect/trips/t-1') body = tripBody();
    if (path.startsWith('/api/connect/chat/')) body = {'messages': [row]};
    if (path.startsWith('/api/connect/matches/') ||
        path.contains('intros') || path.contains('likes')) {
      body = {
        'matches': [
          {
            'match_id': 7, 'matched_at': '2026-12-01 08:00:00', 'unread': 0,
            'last_message': {'text': row['text'], 'mine': false},
            'other': {'id': 'u-ben', 'display_name': 'Ben', 'images': {}},
          },
        ],
        'intros': [], 'profiles': [],
      };
    }
    return http.Response.bytes(utf8.encode(json.encode(body)), 200);
  }

  Future<void> openChat(WidgetTester tester) async {
    GroupApi.client = MockClient(answer);
    tester.view.physicalSize = const Size(400, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(MaterialApp(
        home: Scaffold(
            body: connectChatsForTest(
                'ada@example.com', MockClient(answer)))));
    await settle(tester);
    expect(find.textContaining('Shared a trip: Skye in spring, 2 days.'),
        findsOneWidget);
    expect(find.textContaining('Update GoYo'), findsNothing);
    await tester.tap(find.text('Ben'));
    await settle(tester);
  }

  Future<void> openGroup(WidgetTester tester, {bool mine = false}) async {
    GroupApi.client = MockClient(answer);
    await tester.runAsync(() async {
      final m = await server.say(mine ? null : 'Ben', tripWords('Skye', 2));
      m['trip'] = tripCard(mine: mine);
    });
    await openOver(tester, () => GroupChatPage(ref: 'g-1'));
    await tester.runAsync(() => pumpEventQueue());
    await settle(tester);
  }

  Future<void> menu(WidgetTester tester) async {
    await tester.longPress(find.text('Skye in spring'));
    await settle(tester);
  }

  testWidgets('in a chat of two: open it, and discuss it', (tester) async {
    await openChat(tester);
    expect(find.text('Skye in spring'), findsOneWidget);
    expect(find.text('12–13 Mar 2027 · 2 days'), findsOneWidget);
    expect(find.textContaining('Shared a trip'), findsNothing);
    await tester.tap(find.text('View itinerary'));
    await settle(tester);
    expect(find.text('Fairy Pools'), findsOneWidget);
    await tester.tap(find.text('Discuss'));
    await settle(tester);
    // Quoted over the field they write in.
    expect(find.textContaining('Shared a trip: Skye in spring'), findsOneWidget);
  });

  testWidgets('a friend can save or report it, not copy or edit it',
      (tester) async {
    await openChat(tester);
    await menu(tester);
    expect(find.text('Save trip'), findsOneWidget);
    expect(find.text('Report'), findsOneWidget);
    for (final not in [
      'Copy', 'Edit', 'Stop sharing', 'Delete', 'Share outside GoYo',
    ]) {
      expect(find.text(not), findsNothing, reason: not);
    }
  });

  testWidgets('the sender stops sharing, and the card says so',
      (tester) async {
    row.addAll({'mine': true, 'trip': tripCard(mine: true)});
    await openChat(tester);
    await menu(tester);
    expect(find.text('Save trip'), findsNothing);
    await tester.tap(find.text('Stop sharing'));
    await settle(tester);
    await tester.tap(find.text('Stop sharing').last);
    await settle(tester);
    expect(asked, contains('DELETE /api/connect/trips/t-1/targets/chat/5'));
    expect(find.text('This trip is no longer shared'), findsOneWidget);
    expect(find.text('View itinerary'), findsNothing);
  });

  Future<void> outside(WidgetTester tester) async {
    await menu(tester);
    await tester.tap(find.text('Share outside GoYo'));
    await settle(tester);
  }

  List<Map<String, dynamic>> asks() =>
      [for (final b in bodies) if (b.containsKey('include_stay')) b];

  testWidgets('held, their own trip is shared outside, without the stay',
      (tester) async {
    row.addAll({'mine': true, 'trip': tripCard(mine: true)});
    await openChat(tester);
    await outside(tester);
    expect(sent, ['https://goyonders.com/t/T1']);
    expect(asks().single, containsPair('include_stay', false));
    expect(asks().single, containsPair('title', 'Skye in spring'));
    // Which a copy without its request does not say.
    expect(asks().single, containsPair('destination', 'Isle of Skye'));
    expect(find.textContaining('works for 30 days'), findsOneWidget);
  });

  testWidgets('again it is the same link, until that one is stopped',
      (tester) async {
    row.addAll({'mine': true, 'trip': tripCard(mine: true)});
    await openChat(tester);
    await outside(tester);
    await outside(tester);
    expect(asks(), hasLength(1));
    expect(sent.toSet(), {'https://goyonders.com/t/T1'});
    working = [];
    await outside(tester);
    expect(sent.last, 'https://goyonders.com/t/T2');
  });

  testWidgets('a try whose answer was lost makes no second link',
      (tester) async {
    row.addAll({'mine': true, 'trip': tripCard(mine: true)});
    await openChat(tester);
    instead = (request) => request.method == 'POST' &&
            request.url.path.endsWith('/trip-links')
        ? throw http.ClientException('no signal')
        : null;
    await outside(tester);
    expect(find.text('Not shared. ${GroupFailure.offlineMessage}'),
        findsOneWidget);
    expect(sent, isEmpty);
    instead = null;
    await outside(tester);
    expect(sent, ['https://goyonders.com/t/T1']);
    expect(asks().first['client_id'], asks().last['client_id']);
  });

  testWidgets('in a group, too', (tester) async {
    await openGroup(tester, mine: true);
    await outside(tester);
    expect(sent, ['https://goyonders.com/t/T1']);
  });

  testWidgets('one told of without its trip is read again', (tester) async {
    final trip = row.remove('trip');
    final text = row['text'];
    row['text'] = 'hello';
    await openChatWithout(tester, answer);
    row.addAll({'id': 6, 'text': text});
    final live = {...row};
    row['trip'] = trip;
    ConnectService.instance.receive(
        json.encode({'type': 'message', 'match_id': 7, 'message': live}));
    await settle(tester);
    await settle(tester);
    expect(find.text('View itinerary'), findsOneWidget);
  });

  testWidgets('in a group: the card, and its menu', (tester) async {
    await openGroup(tester);
    expect(find.text('View itinerary'), findsOneWidget);
    await menu(tester);
    expect(find.text('Save trip'), findsOneWidget);
    expect(find.text('Copy'), findsNothing);
    await tester.tap(find.text('Save trip'));
    await settle(tester);
    expect(find.textContaining('Saved on this device'), findsOneWidget);
  });

  testWidgets('in a group: stopping names the group', (tester) async {
    await openGroup(tester, mine: true);
    await menu(tester);
    await tester.tap(find.text('Stop sharing'));
    await settle(tester);
    await tester.tap(find.text('Stop sharing').last);
    await settle(tester);
    expect(asked, contains('DELETE /api/connect/trips/t-1/targets/group/1'));
  });

  for (final dark in [false, true]) {
    testWidgets('it fits and reads, ${dark ? 'dark' : 'light'}',
        (tester) async {
      tester.view.physicalSize = const Size(320, 900);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      GoYo.dark = dark;
      addTearDown(() => GoYo.dark = false);
      await tester.pumpWidget(MaterialApp(
        theme: buildGoYoTheme(
            dark: dark, systemBars: SystemUiOverlayStyle.dark),
        home: MediaQuery(
          data: const MediaQueryData(textScaler: TextScaler.linear(2)),
          child: Scaffold(
            body: SingleChildScrollView(
              child: Column(children: [
                for (final shared in [true, false])
                  TripCard(
                    trip: SharedTripCard.fromJson(tripCard(shared: shared))!,
                    onOpen: () {},
                  ),
              ]),
            ),
          ),
        ),
      ));
      await tester.pump();
      expect(tester.takeException(), isNull);
      final title = tester.widget<Text>(find.text('Skye in spring'));
      final (a, b) = (
        title.style!.color!.computeLuminance(),
        GoYo.card.computeLuminance(),
      );
      expect(((a > b ? a : b) + .05) / ((a > b ? b : a) + .05),
          greaterThan(4.5));
    });
  }
}

/// As the chat list opens it, when its last words are not a trip.
Future<void> openChatWithout(WidgetTester tester,
    Future<http.Response> Function(http.Request) answer) async {
  tester.view.physicalSize = const Size(400, 900);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(MaterialApp(
      home: Scaffold(
          body: connectChatsForTest('ada@example.com', MockClient(answer)))));
  await settle(tester);
  await tester.tap(find.text('Ben'));
  await settle(tester);
}
