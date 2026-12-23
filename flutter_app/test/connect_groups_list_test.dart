import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_app/connect_page.dart';
import 'package:flutter_app/groups/create_group_page.dart';
import 'package:flutter_app/groups/group_api.dart';
import 'package:flutter_app/groups/group_chat_page.dart';
import 'package:flutter_app/groups/group_lines.dart';
import 'package:flutter_app/groups/group_models.dart';
import 'package:flutter_app/groups/group_tiles.dart';
import 'package:flutter_app/services/connect_crypto.dart';
import 'package:flutter_app/services/secure_http.dart' as http;
import 'package:flutter_test/flutter_test.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:http/testing.dart';

import 'fake_group_server.dart';

/// Groups in the Chats list: invitations on top, then chats and groups as one
/// list, and never "nothing here" for what could not be asked.
void main() {
  setUpAll(() => GoogleFonts.config.allowRuntimeFetching = false);

  late FakeGroupServer server;
  late List<Map<String, Object?>> matches;
  late List<Map<String, Object?>> groups;
  late List<Map<String, Object?>> invitations;
  late bool groupsDown;
  late bool matchesDown;
  final asked = <String>[];

  Map<String, Object?> match(String name, String? at) => {
        'match_id': 7,
        'matched_at': '2026-12-01 08:00:00',
        'other': {'id': 'u-ben', 'display_name': name, 'images': {}},
        'last_message':
            at == null ? null : {'text': 'hi', 'mine': false, 'created_at': at},
        'unread': 0,
      };

  Map<String, Object?> group(String name, String at,
          {Map<String, Object?> last = const {}, int unread = 0,
          bool muted = false}) =>
      {
        'ref': 'g-1', 'name': name, 'people': 3, 'role': 'member',
        'unread': unread, 'muted': muted,
        'last_message': {
          'id': 3, 'kind': 'text', 'text': 'x', 'created_at': at,
          'sender_name': 'Cy', ...last,
        },
      };

  setUp(() async {
    server = FakeGroupServer();
    await server.start();
    matches = [];
    groups = [];
    invitations = [];
    groupsDown = matchesDown = false;
    asked.clear();
    GroupApi.client = MockClient((request) async {
      final path = request.url.path;
      asked.add('${request.method} $path');
      if (path == '/api/connect/groups') {
        if (groupsDown) throw http.ClientException('no signal');
        return http.Response(
            json.encode({'groups': groups, 'invitations': invitations}), 200);
      }
      return server.answer(request);
    });
  });

  Future<void> open(WidgetTester tester,
      {Size size = const Size(360, 760), double text = 1}) async {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1;
    tester.platformDispatcher.textScaleFactorTestValue = text;
    addTearDown(tester.view.reset);
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    final client = MockClient((request) async {
      final what = request.url.pathSegments[2];
      if (what == 'matches' && matchesDown) return http.Response('', 500);
      return http.Response(
          json.encode({
            'matches': matches, 'intros': [], 'profiles': [],
          }),
          200);
    });
    await tester.pumpWidget(MaterialApp(
        home: Scaffold(body: connectChatsForTest('ada@example.com', client))));
    await settle(tester);
  }

  double top(WidgetTester tester, String text) =>
      tester.getTopLeft(find.text(text)).dy;

  testWidgets('chats and groups are one list, the latest first',
      (tester) async {
    matches = [
      match('Ben', '2026-12-03 10:00:00'),
      match('Dee', '2026-12-01 10:00:00'),
    ];
    groups = [group('Skye', '2026-12-02 10:00:00', unread: 4, muted: true)];
    await open(tester);
    expect(top(tester, 'Ben'), lessThan(top(tester, 'Skye')));
    expect(top(tester, 'Skye'), lessThan(top(tester, 'Dee')));
    expect(find.text('Cy: x'), findsOneWidget);
    expect(find.text('4'), findsOneWidget);
    expect(find.byIcon(Icons.notifications_off_rounded), findsOneWidget);
    await tester.tap(find.text('Skye'));
    await settle(tester);
    expect(find.byType(GroupChatPage), findsOneWidget);
  });

  testWidgets('with nothing at all it says so, and offers a group',
      (tester) async {
    await open(tester);
    expect(find.text('No chats yet'), findsOneWidget);
    await tester.tap(find.text('New group'));
    await settle(tester);
    expect(find.byType(CreateGroupPage), findsOneWidget);
  });

  testWidgets('what could not be loaded is not nothing', (tester) async {
    groupsDown = true;
    await open(tester);
    expect(find.text('No chats yet'), findsNothing);
    expect(find.textContaining("groups couldn't be loaded"), findsOneWidget);
    groupsDown = false;
    groups = [group('Skye', '2026-12-02 10:00:00')];
    await tester.tap(find.text('Try again'));
    await settle(tester);
    expect(find.text('Skye'), findsOneWidget);
    expect(find.text('Try again'), findsNothing);
  });

  testWidgets('groups show though the chats did not come', (tester) async {
    matchesDown = true;
    groups = [group('Skye', '2026-12-02 10:00:00')];
    await open(tester);
    expect(find.text('Skye'), findsOneWidget);
    expect(find.textContaining("chats couldn't be loaded"), findsOneWidget);
  });

  Map<String, Object?> invitation({bool blocked = false}) => {
        'ref': 'g-1', 'name': 'Goa', 'people': 4,
        'invited_at': '2026-12-02 10:00:00',
        'invited_by': {'public_id': 'u-ben', 'name': 'Ben'},
        'has_blocked': blocked,
      };

  testWidgets('an invitation is accepted, and the group opens',
      (tester) async {
    invitations = [invitation(blocked: true)];
    await open(tester);
    expect(find.text('Ben invited you · 4 people'), findsOneWidget);
    expect(find.textContaining('Someone you blocked'), findsOneWidget);
    await tester.tap(find.text('Join'));
    await settle(tester);
    expect(server.asked.first, 'POST /accept');
    expect(find.byType(GroupChatPage), findsOneWidget);
  });

  testWidgets('or declined, and it is gone', (tester) async {
    invitations = [invitation()];
    await open(tester);
    server.instead = (what) {
      if (what == 'POST /decline') invitations = [];
      return null;
    };
    await tester.tap(find.text('Decline'));
    await settle(tester);
    expect(server.asked, contains('POST /decline'));
    expect(find.text('Goa'), findsNothing);
    expect(find.byType(GroupChatPage), findsNothing);
  });

  testWidgets('one that was taken back says so', (tester) async {
    invitations = [invitation()];
    await open(tester);
    server.instead = (_) {
      invitations = [];
      return FakeGroupServer.refuse(404, 'Group not found');
    };
    await tester.tap(find.text('Join'));
    await settle(tester);
    expect(find.text('This invitation is no longer open.'), findsOneWidget);
    expect(find.text('Goa'), findsNothing);
  });

  // The support row above the list, which came before it, needs the height.
  testWidgets('it fits a phone with the largest text', (tester) async {
    invitations = [invitation(blocked: true)];
    matches = [match('Maximiliana-Alexandrina Featherstonehaugh', null)];
    groups = [group('A' * 60, '2026-12-02 10:00:00', unread: 120)];
    await open(tester, size: const Size(360, 1000), text: 3);
    expect(tester.takeException(), isNull);
    await tester.drag(find.byType(ListView), const Offset(0, -1500));
    await settle(tester);
    expect(tester.takeException(), isNull);
  });

  group_() => GroupSummary.fromJson;

  test('two of the same second keep their order', () {
    final g = group_()(group('Skye', '2026-12-02 10:00:00'))!;
    final rows = [
      for (var i = 0; i < 40; i++) match('m$i', '2026-12-02 10:00:00'),
    ].cast<Map<String, dynamic>>();
    expect(latestFirst(rows, [g]), [...rows, g]);
    expect(latestFirst(rows, []), same(rows));
  });

  test('the line under a group says what happened, and opens nothing locked',
      () async {
    final sealed = await ConnectCrypto.encryptGroup('g-1', 'see you');
    GroupSummary with_(Map<String, Object?> last) => GroupSummary.fromJson(
        group('Skye', '2026-12-02 10:00:00', last: last))!;
    Future<String?> line(Map<String, Object?> last) async =>
        (await groupPreviews([with_(last)]))['g-1'];
    final words = {
      'text': sealed.text, 'encrypted': true, 'key_version': 1,
    };
    expect(await line(words), 'Cy: see you');
    expect(await line({...words, 'mine': true}), 'You: see you');
    expect(await line({'kind': 'system', 'text': 'joined'}),
        contains('Cy joined'));
    expect(await line({'hidden': true, 'text': null}),
        'Message from someone you blocked');
    ConnectCrypto.lock();
    expect(await line(words), isNot(contains('see you')));
  });

  test('live events and taps reach the list and the group', () {
    final src = File('lib/connect_page.dart')
        .readAsStringSync()
        .replaceAll('\r\n', '\n');
    expect(src, contains('openGroupRef.addListener(_handleGroupIntent)'));
    expect(src, contains('openGroupRef.removeListener(_handleGroupIntent)'));
    for (final type in [
      'message_changed', 'group_message', 'group_message_changed',
      'group_changed', 'group_invite',
    ]) {
      expect(src, contains("'$type'"));
    }
  });
}
