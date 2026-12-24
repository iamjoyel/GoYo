import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_app/groups/group_api.dart';
import 'package:flutter_app/services/secure_http.dart' as http;
import 'package:flutter_app/trips/share_trip_page.dart';
import 'package:flutter_app/trips/shared_trip.dart';
import 'package:flutter_app/trips/trip_outside.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:http/testing.dart';

import 'fake_group_server.dart';
import 'fake_trip.dart';

/// Making a link to a trip, and stopping one, on the page that shares it.
void main() {
  setUpAll(() => GoogleFonts.config.allowRuntimeFetching = false);

  late List<Map<String, Object?>> links;
  late List<Map<String, dynamic>> made;
  late List<String> stopped, shared;
  late List<Uint8List?> pictures;
  late List<SharedTripCard> drawn;

  /// Answers in place of the usual, for one call.
  http.Response? Function(http.BaseRequest)? instead;
  int cardStatus = 200;

  /// Waited for before a list, as it was when it was asked for, arrives.
  Future<void>? slow;

  Map<String, Object?> link(int n, {String title = 'Skye'}) => {
        'token': 'T$n', 'url': 'https://goyonders.com/t/T$n', 'title': title,
        'destination': 'As the server has it',
        'created_at': '2026-12-20 10:00:00',
        'expires_at': '2027-01-19 10:00:00',
      };

  setUp(() async {
    await FakeGroupServer().start();
    links = [];
    made = [];
    stopped = [];
    shared = [];
    instead = null;
    cardStatus = 200;
    slow = null;
    pictures = [];
    drawn = [];
    sendOutside = (text, picture, origin) async {
      expect(origin, isNotNull);
      shared.add(text);
      pictures.add(picture);
    };
    drawTrip = (context, trip) async {
      drawn.add(trip);
      return Uint8List.fromList([1, 2, 3]);
    };
    addTearDown(() {
      sendOutside = systemSend;
      drawTrip = tripPicture;
    });
    GroupApi.client = MockClient((request) async {
      final path = request.url.path;
      if (path.startsWith('/api/connect/matches/')) {
        return http.Response(json.encode({'matches': []}), cardStatus);
      }
      if (path == '/api/connect/groups') {
        return http.Response(
            json.encode({'groups': [], 'invitations': []}), 200);
      }
      if (instead?.call(request) case final other?) return other;
      if (path == '/api/connect/trip-links') {
        if (request.method == 'GET') {
          final now = json.encode({'links': links});
          await slow;
          return http.Response(now, 200);
        }
        made.add(json.decode(request.body) as Map<String, dynamic>);
        // The same attempt again is the same link.
        final ids = {for (final m in made) m['client_id']}.toList();
        return http.Response(
            json.encode(link(100 + ids.indexOf(made.last['client_id']),
                title: made.last['title'] as String)),
            200);
      }
      expect(request.method, 'DELETE');
      stopped.add(request.url.pathSegments.last);
      return http.Response('{"ok": true}', 200);
    });
  });

  Future<void> open(WidgetTester tester,
          {Size size = const Size(400, 1600), double text = 1}) =>
      openOver(
          tester,
          () => ShareTripPage(
              email: 'ada@example.com', plan: aTrip(), payload: tripRequest),
          size: size,
          text: text);

  Future<void> tap(WidgetTester tester, Finder what) async {
    await tester.ensureVisible(what);
    await tester.tap(what);
    await settle(tester);
  }

  final share = find.text('Share outside GoYo');

  testWidgets('a link is made and handed to the phone', (tester) async {
    await open(tester);
    expect(find.textContaining('working link'), findsNothing);
    await tap(tester, share);
    expect(made.single['include_stay'], isFalse);
    expect(made.single['title'], contains('Isle of Skye'));
    expect(made.single, isNot(contains('targets')));
    // The words say nothing of the trip. The picture is of the card above.
    expect(shared, [
      'I planned a trip on GoYo. Open it here: https://goyonders.com/t/T100',
    ]);
    expect(pictures.single, [1, 2, 3]);
    expect(drawn.single.title, made.single['title']);
    // The phone's own may say where they are staying.
    expect(drawn.single.destination, 'As the server has it');
    expect(drawn.single.when, '12–13 Mar 2027 · 2 days');
    expect(find.text('Until 19 Jan 2027'), findsNothing);
    await tap(tester, find.text('1 working link'));
    expect(find.text('Until 19 Jan 2027'), findsOneWidget);
    expect(find.byType(ShareTripPage), findsOneWidget);
  });

  testWidgets('the same trip again is the same link, a changed one is not',
      (tester) async {
    await open(tester);
    await tap(tester, share);
    await tap(tester, share);
    expect(made, hasLength(1));
    expect(shared, hasLength(2));
    await tap(tester, find.text("Include where we're staying"));
    await tap(tester, share);
    expect(made, hasLength(2));
    expect(made.last['include_stay'], isTrue);
    expect(shared.last, endsWith('T101'));
  });

  testWidgets('a try whose answer was lost is asked for again as itself',
      (tester) async {
    await open(tester);
    instead = (request) {
      if (request.method != 'POST') return null;
      made.add(json.decode((request as http.Request).body)
          as Map<String, dynamic>);
      instead = null;
      throw http.ClientException('no signal');
    };
    await tap(tester, share);
    expect(find.text(GroupFailure.offlineMessage), findsOneWidget);
    expect(shared, isEmpty);
    await tap(tester, share);
    expect(made.first['client_id'], made.last['client_id']);
    expect(shared, hasLength(1));
    expect(find.text(GroupFailure.offlineMessage), findsNothing);
  });

  testWidgets('without a picture the link still goes', (tester) async {
    drawTrip = (_, _) => throw StateError('no picture');
    await open(tester);
    await tap(tester, share);
    expect(shared, hasLength(1));
    expect(pictures, [null]);
  });

  testWidgets('no picture is drawn of a trip that got no link', (tester) async {
    instead = (request) => request.method == 'POST'
        ? FakeGroupServer.refuse(400, "The title says where you're staying.")
        : null;
    await open(tester);
    await tap(tester, share);
    expect(find.text("The title says where you're staying."), findsOneWidget);
    expect(drawn, isEmpty);
    expect(shared, isEmpty);
  });

  testWidgets('an iPhone gets the link alone', (tester) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
    await open(tester);
    expect(find.textContaining('The card above'), findsNothing);
    await tap(tester, share);
    debugDefaultTargetPlatformOverride = null;
    expect(shared, hasLength(1));
    expect(pictures, [null]);
  });

  testWidgets('a link is stopped, asked first', (tester) async {
    links = [link(1), link(2, title: 'Goa')];
    await open(tester);
    await tap(tester, find.text('2 working links'));
    await tap(tester, find.text('Stop link').first);
    await tap(tester, find.text('Cancel'));
    expect(stopped, isEmpty);
    instead = (request) => request.method == 'DELETE'
        ? FakeGroupServer.refuse(503, 'Try again in a moment.')
        : null;
    await tap(tester, find.text('Stop link').first);
    await tap(tester, find.text('Stop'));
    expect(find.text('Still working. Try again in a moment.'), findsOneWidget);
    expect(find.text('Skye'), findsOneWidget);
    // Ended by itself meanwhile, which is as good.
    instead = (request) => request.method == 'DELETE'
        ? FakeGroupServer.refuse(404, "This link doesn't work any more")
        : null;
    await tap(tester, find.text('Stop link').first);
    await tap(tester, find.text('Stop'));
    expect(find.text('Skye'), findsNothing);
    expect(find.text('Goa'), findsOneWidget);
  });

  testWidgets('after stopping the one just made, the next is new',
      (tester) async {
    await open(tester);
    await tap(tester, share);
    await tap(tester, find.text('1 working link'));
    await tap(tester, find.text('Stop link'));
    await tap(tester, find.text('Stop'));
    expect(stopped, ['T100']);
    await tap(tester, share);
    expect(shared.last, endsWith('T101'));
  });

  testWidgets('nor is a stopped one made again when its answer was lost',
      (tester) async {
    Object? lost;
    instead = (request) {
      if (request is http.Request && request.method == 'POST') {
        lost = json.decode(request.body)['client_id'];
      }
      throw http.ClientException('no signal');
    };
    await open(tester);
    await tap(tester, share);
    links = [link(100)];
    instead = null;
    await tap(tester, find.text('Load links'));
    await tap(tester, find.text('1 working link'));
    await tap(tester, find.text('Stop link'));
    await tap(tester, find.text('Stop'));
    expect(lost, isNotNull);
    await tap(tester, share);
    expect(made.single['client_id'], isNot(lost));
  });

  testWidgets('a list that was read before one was made does not hide it',
      (tester) async {
    final late = Completer<void>();
    slow = late.future;
    await open(tester);
    await tap(tester, share);
    expect(find.text('1 working link'), findsOneWidget);
    links = [link(100)];
    late.complete();
    await settle(tester);
    expect(find.text('1 working link'), findsOneWidget);
  });

  testWidgets('they are folded away, and a failure can be tried again',
      (tester) async {
    links = [for (var i = 0; i < 6; i++) link(i, title: 'Trip $i')];
    instead = (request) => request.url.path.endsWith('/trip-links')
        ? FakeGroupServer.refuse(503, 'x')
        : null;
    await open(tester);
    expect(find.text('6 working links'), findsNothing);
    instead = null;
    await tap(tester, find.text('Load links'));
    expect(find.text('Trip 5'), findsNothing);
    await tap(tester, find.text('6 working links'));
    expect(find.text('Trip 5'), findsOneWidget);
    await tap(tester, find.text('6 working links'));
    expect(find.text('Trip 5'), findsNothing);
  });

  testWidgets('without a card, or a title, there is nothing to make',
      (tester) async {
    await open(tester);
    await tester.enterText(find.byType(TextField).first, ' ');
    await settle(tester);
    await tap(tester, share);
    expect(made, isEmpty);
    await tester.pumpWidget(const SizedBox());
    cardStatus = 404;
    await open(tester);
    expect(find.text('Make your traveller card first'), findsOneWidget);
    expect(share, findsNothing);
  });

  testWidgets('it fits a narrow phone with the largest text', (tester) async {
    links = [link(1, title: 'A' * 80)];
    await open(tester, size: const Size(320, 9000), text: 3);
    await tap(tester, find.text('1 working link'));
    await tap(tester, find.text('Stop link'));
    expect(find.text('Stop this link?'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}
