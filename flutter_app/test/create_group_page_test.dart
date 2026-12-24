import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_app/groups/create_group_page.dart';
import 'package:flutter_app/groups/group_api.dart';
import 'package:flutter_app/groups/group_models.dart';
import 'package:flutter_app/groups/group_photo.dart';
import 'package:flutter_app/services/photo_safety.dart';
import 'package:flutter_app/services/secure_http.dart' as http;
import 'package:flutter_app/widgets/soft.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:http/testing.dart';

/// The smallest PNG there is, so that Image.memory has something to draw.
final _png = base64Decode('iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlE'
    'QVR42mNk+M9QDwADhgGAWjR9awAAAABJRU5ErkJggg==');

void main() {
  setUpAll(() => GoogleFonts.config.allowRuntimeFetching = false);

  late List<http.BaseRequest> asked;
  late List<Object?> bodies;

  /// What each request is answered with, by "METHOD /path after groups". A
  /// value may be an error to throw. Taken from the front of its list while
  /// there is more than one.
  late Map<String, List<Object>> answers;
  late List<Map<String, Object?>> friends;
  GroupSummary? made;

  const group = {'ref': 'g-1', 'name': 'Skye', 'people': 1, 'role': 'admin'};

  setUp(() {
    asked = [];
    bodies = [];
    made = null;
    friends = [
      for (final (id, name) in [('u-2', 'Cy'), ('u-1', 'Ben'), ('u-3', 'Dee')])
        {'match_id': 1, 'other': {'id': id, 'display_name': name}},
    ];
    answers = {
      'POST ': [group],
      'POST /g-1/photo': [group],
    };
    PhotoSafety.resetForTest();
    PhotoSafety.classifierOverride = (_) async => [0, 0, 1, 0, 0];
    GroupApi.client = MockClient((request) async {
      if (request.url.path.startsWith('/api/connect/matches/')) {
        return http.Response(json.encode({'matches': friends}), 200);
      }
      asked.add(request);
      bodies.add(request.headers['content-type']?.contains('json') ?? false
          ? json.decode(request.body)
          : null);
      final path = request.url.path.replaceFirst('/api/connect/groups', '');
      final next = answers['${request.method} $path']!;
      final answer = next.length > 1 ? next.removeAt(0) : next.first;
      if (answer is Exception) throw answer;
      if (answer is http.Response) return answer;
      return http.Response(json.encode(answer), 200);
    });
  });
  tearDown(PhotoSafety.resetForTest);

  Future<void> open(WidgetTester tester,
      {Size size = const Size(360, 740), double text = 1}) async {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1;
    tester.platformDispatcher.textScaleFactorTestValue = text;
    addTearDown(tester.view.reset);
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    await tester.pumpWidget(MaterialApp(
      home: Builder(
        builder: (context) => Scaffold(
          body: TextButton(
            onPressed: () async => made = await Navigator.push<GroupSummary>(
                context,
                MaterialPageRoute(
                    builder: (_) =>
                        CreateGroupPage(email: 'ada@example.com'))),
            child: const Text('open'),
          ),
        ),
      ),
    ));
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
  }

  Finder create() => find.widgetWithText(SoftButton, 'Create group');
  bool ready(WidgetTester tester) =>
      tester.widget<SoftButton>(create()).onPressed != null;

  Future<void> fill(WidgetTester tester) async {
    await tester.enterText(find.byType(TextField).first, ' Skye ');
    await tester.pump();
    await tester.ensureVisible(find.text('Ben'));
    await tester.tap(find.text('Ben'));
    await tester.pumpAndSettle();
  }

  testWidgets('a name and a friend are what it takes', (tester) async {
    await open(tester);
    expect(ready(tester), isFalse);
    // By name, whatever order they came in.
    expect(tester.getTopLeft(find.text('Ben')).dy,
        lessThan(tester.getTopLeft(find.text('Cy')).dy));
    await tester.enterText(find.byType(TextField).first, '   ');
    await tester.tap(find.text('Ben'));
    await tester.pumpAndSettle();
    expect(ready(tester), isFalse, reason: 'spaces are no name');
    expect(find.text('Invite friends · 2 of 50'), findsOneWidget);
    await tester.enterText(find.byType(TextField).first, ' Skye ');
    await tester.pump();
    expect(ready(tester), isTrue);

    await tester.tap(create());
    await tester.pumpAndSettle();
    expect(made!.ref, 'g-1');
    final body = bodies.single as Map;
    expect(body['name'], 'Skye');
    expect(body['invite_ids'], ['u-1']);
    expect(body['client_id'], matches(r'^[0-9a-f]{32}$'));
  });

  testWidgets('a failed create keeps what was typed, and asks the same again',
      (tester) async {
    answers['POST '] = [
      http.Response('{"detail": "Please try again."}', 429),
      group,
    ];
    await open(tester);
    await fill(tester);
    await tester.tap(create());
    await tester.pumpAndSettle();
    expect(find.text('Please try again.'), findsOneWidget);
    expect(find.text(' Skye '), findsOneWidget);
    expect(find.text('Invite friends · 2 of 50'), findsOneWidget);

    await tester.tap(create());
    await tester.pumpAndSettle();
    expect(made, isNotNull);
    expect(bodies, [bodies.first, bodies.first], reason: 'the same client_id');
  });

  testWidgets('what they changed after a lost answer is not lost', (tester) async {
    answers = {
      // The first one was made, and nobody heard.
      'POST ': [http.ClientException('gone'), group],
      'GET /g-1': [
        {...group, 'members': [{'public_id': 'me', 'me': true}],
          'invited': [{'public_id': 'u-1', 'name': 'Ben'}]},
      ],
      'DELETE /g-1/invites/u-1': [{'ok': true}],
      'POST /g-1/invites': [{'invited': ['u-2']}],
      'PATCH /g-1': [{...group, 'name': 'Goa'}],
    };
    await open(tester);
    await fill(tester);
    await tester.tap(create());
    await tester.pumpAndSettle();
    expect(find.text(GroupFailure.offlineMessage), findsOneWidget);
    await tester.enterText(find.byType(TextField).first, 'Goa');
    for (final name in ['Ben', 'Cy']) {
      await tester.ensureVisible(find.text(name));
      await tester.pumpAndSettle();
      await tester.tap(find.text(name));
      await tester.pumpAndSettle();
    }
    await tester.tap(create());
    await tester.pumpAndSettle();
    expect(made!.name, 'Goa');
    expect([for (final r in asked) '${r.method} ${r.url.pathSegments.skip(3).join('/')}'],
        ['POST ', 'POST ', 'GET g-1', 'DELETE g-1/invites/u-1',
          'POST g-1/invites', 'PATCH g-1']);
  });

  testWidgets('a gateway that gave up may have made it too', (tester) async {
    answers = {
      'POST ': [http.Response('<html>', 504), group],
      'GET /g-1': [
        {...group, 'members': [{'public_id': 'me', 'me': true}],
          'invited': [for (final (id, name) in [('u-1', 'Ben'), ('u-3', 'Dee')])
            {'public_id': id, 'name': name}]},
      ],
      'DELETE /g-1/invites/u-1': [{'ok': true}],
    };
    await open(tester);
    await fill(tester);
    await tester.ensureVisible(find.text('Dee'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Dee'));
    await tester.pumpAndSettle();
    await tester.tap(create());
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.text('Ben'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Ben'));
    await tester.pumpAndSettle();
    await tester.tap(create());
    await tester.pumpAndSettle();
    expect(made!.ref, 'g-1');
    expect(asked.last.method, 'DELETE');
    expect(asked.last.url.path, endsWith('/g-1/invites/u-1'));
  });

  testWidgets('a photo that is refused does not cost them the group',
      (tester) async {
    answers['POST /g-1/photo'] = [
      http.Response('{"detail": "This photo cannot be used."}', 400),
    ];
    groupPhotoPicker = (_) async => _png;
    await open(tester);
    await tester.tap(find.bySemanticsLabel('Add a group photo'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Choose from gallery'));
    await tester.pumpAndSettle();
    expect(find.bySemanticsLabel('Change the group photo'), findsOneWidget);
    await fill(tester);
    await tester.tap(create());
    await tester.pumpAndSettle();
    expect(made!.ref, 'g-1');
    expect(find.textContaining('This photo cannot be used.'), findsOneWidget);
    expect(asked.last.url.path, endsWith('/g-1/photo'));
  });

  testWidgets('a photo that is not safe is never sent', (tester) async {
    PhotoSafety.classifierOverride = (_) async => [0, 0, 0, 1, 0];
    groupPhotoPicker = (_) async => Uint8List.fromList(_png);
    await open(tester);
    await tester.tap(find.bySemanticsLabel('Add a group photo'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Choose from gallery'));
    await tester.pumpAndSettle();
    expect(find.bySemanticsLabel('Add a group photo'), findsOneWidget);
    expect(find.byType(SnackBar), findsOneWidget);
  });

  testWidgets('friends that could not be loaded are not "no friends"',
      (tester) async {
    final whole = GroupApi.client;
    GroupApi.client = MockClient((_) async => http.Response('', 500));
    await open(tester);
    expect(find.text("Couldn't load your friends"), findsOneWidget);
    expect(find.text('No friends to invite yet'), findsNothing);
    GroupApi.client = whole;
    await tester.tap(find.text('Try again'));
    await tester.pumpAndSettle();
    expect(find.text('Ben'), findsOneWidget);
  });

  testWidgets('with no friends it says where to find some', (tester) async {
    friends = [];
    await open(tester);
    expect(find.text('No friends to invite yet'), findsOneWidget);
  });

  testWidgets('searching keeps who was ticked', (tester) async {
    await open(tester);
    await fill(tester);
    await tester.enterText(find.byType(TextField).last, 'cy');
    await tester.pumpAndSettle();
    expect(find.text('Ben'), findsNothing);
    await tester.tap(find.text('Cy'));
    await tester.pumpAndSettle();
    expect(find.text('Invite friends · 3 of 50'), findsOneWidget);
    await tester.enterText(find.byType(TextField).last, 'nobody');
    await tester.pumpAndSettle();
    expect(find.text('No friend by that name.'), findsOneWidget);
  });

  testWidgets('49 friends and no more', (tester) async {
    friends = [
      for (var i = 0; i < 50; i++)
        {'other': {'id': 'u-$i', 'display_name': 'Friend $i'.padLeft(3)}},
    ];
    await open(tester, size: const Size(800, 6000));
    for (var i = 0; i < 50; i++) {
      await tester.tap(find.text('Friend $i'));
      await tester.pump();
    }
    await tester.pumpAndSettle();
    expect(find.text('Invite friends · 50 of 50'), findsOneWidget);
    expect(find.textContaining('up to 50 people'), findsOneWidget);
  });

  for (final (what, size, text) in [
    ('a small phone', const Size(320, 568), 1.0),
    ('a small phone, largest text', const Size(360, 640), 3.0),
    ('a tablet', const Size(1280, 800), 1.0),
  ]) {
    testWidgets('it fits $what', (tester) async {
      friends.first['other'] = {
        'id': 'u-2',
        'display_name': 'Maximiliana-Alexandrina Featherstonehaugh',
      };
      await open(tester, size: size, text: text);
      expect(tester.takeException(), isNull);
      final width = tester.getSize(find.byType(TextField).first).width;
      expect(width, lessThanOrEqualTo(600));
      await tester.drag(
          find.byType(CustomScrollView), const Offset(0, -400));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
    });
  }
}
