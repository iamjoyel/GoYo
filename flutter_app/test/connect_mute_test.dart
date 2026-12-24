import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_app/connect_page.dart';
import 'package:flutter_app/groups/group_api.dart';
import 'package:flutter_app/services/secure_http.dart' as http;
import 'package:flutter_test/flutter_test.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:http/testing.dart';

import 'fake_group_server.dart';

/// Silencing a chat of two from its ⋯ menu, and how the list shows it.
void main() {
  setUpAll(() => GoogleFonts.config.allowRuntimeFetching = false);

  late bool muted;
  late List<(String, Object?)> asked;
  http.Response? Function()? instead;

  setUp(() async {
    await FakeGroupServer().start();
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
            const MethodChannel('com.llfbandit.record/messages'),
            (_) async => null);
    muted = false;
    asked = [];
    instead = null;
    GroupApi.client = MockClient((request) async {
      if (request.url.path == '/api/connect/groups') {
        return http.Response(
            json.encode({'groups': [], 'invitations': []}), 200);
      }
      expect(request.url.path, '/api/connect/mutes/7');
      asked.add((
        request.method,
        request.body.isEmpty ? null : json.decode(request.body),
      ));
      final other = instead?.call();
      if (other != null) return other;
      muted = request.method == 'PUT';
      return http.Response(json.encode({'match_id': 7, 'until': null}), 200);
    });
  });

  Future<void> open(WidgetTester tester,
      {Size size = const Size(400, 800), double text = 1}) async {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1;
    tester.platformDispatcher.textScaleFactorTestValue = text;
    addTearDown(tester.view.reset);
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    final client = MockClient((request) async => http.Response(
        json.encode({
          'matches': [
            {
              'match_id': 7, 'matched_at': '2026-12-01 08:00:00', 'unread': 3,
              'muted': muted,
              'other': {'id': 'u-ben', 'display_name': 'Ben', 'images': {}},
            },
          ],
          'intros': [], 'profiles': [], 'messages': [],
        }),
        200));
    await tester.pumpWidget(MaterialApp(
        home: Scaffold(body: connectChatsForTest('ada@example.com', client))));
    await settle(tester);
  }

  Future<void> tap(WidgetTester tester, Finder what) async {
    await tester.tap(what);
    await settle(tester);
  }

  Future<void> menu(WidgetTester tester) => tap(tester, find.byTooltip('More'));

  for (final (choice, hours, said) in [
    ('For 8 hours', 8.0, 'Muted for 8 hours.'),
    ('For a week', 168.0, 'Muted for a week.'),
    ('Until I turn it back on', null, 'Muted until you turn it back on.'),
  ]) {
    testWidgets('muted: $choice', (tester) async {
      await open(tester);
      expect(find.byIcon(Icons.notifications_off_rounded), findsNothing);
      await tap(tester, find.text('Ben'));
      await menu(tester);
      await tap(tester, find.text('Mute notifications'));
      await tap(tester, find.text(choice));
      expect(asked.single.$1, 'PUT');
      expect(asked.single.$2, {'hours': hours});
      expect(find.text(said), findsOneWidget);
      await menu(tester);
      expect(find.text('Mute notifications'), findsNothing);
      expect(find.text('Turn notifications back on'), findsOneWidget);
      expect(find.text('Block'), findsOneWidget);
      // The list says so, and still counts what waits.
      await tester.tapAt(const Offset(5, 790));
      await settle(tester);
      await tap(tester, find.byTooltip('Back'));
      expect(find.byIcon(Icons.notifications_off_rounded), findsOneWidget);
      expect(find.text('3'), findsOneWidget);
    });
  }

  testWidgets('and back on', (tester) async {
    muted = true;
    await open(tester);
    await tap(tester, find.text('Ben'));
    await menu(tester);
    await tap(tester, find.text('Turn notifications back on'));
    expect(asked, [('DELETE', null)]);
    expect(find.text('Notifications are back on for this chat.'),
        findsOneWidget);
    await menu(tester);
    expect(find.text('Mute notifications'), findsOneWidget);
  });

  testWidgets('what did not work is said, and changes nothing', (tester) async {
    await open(tester);
    await tap(tester, find.text('Ben'));
    instead = () => throw http.ClientException('no signal');
    await menu(tester);
    await tap(tester, find.text('Mute notifications'));
    await tap(tester, find.text('For 8 hours'));
    expect(find.text('Not muted. ${GroupFailure.offlineMessage}'),
        findsOneWidget);
    await menu(tester);
    expect(find.text('Mute notifications'), findsOneWidget);
  });

  testWidgets('choosing nothing asks nothing', (tester) async {
    await open(tester);
    await tap(tester, find.text('Ben'));
    await menu(tester);
    await tap(tester, find.text('Mute notifications'));
    await tester.tapAt(const Offset(5, 790));
    await settle(tester);
    expect(find.text('For a week'), findsNothing);
    expect(asked, isEmpty);
  });

  test('no banner over the rest of Connect for a muted chat', () {
    // Read as text: the page itself cannot be mounted here, for the reasons
    // support_route_test.dart gives about the shell.
    final source = File('lib/connect_page.dart').readAsStringSync();
    final from = source.indexOf("event['type'] == 'message') {");
    final banner = source.indexOf('showSnackBar', from);
    expect(source.substring(from, banner),
        contains('ConnectService.isUnread(event)'));
  });

  testWidgets('the menu fits a small phone with the largest text',
      (tester) async {
    muted = true;
    await open(tester, size: const Size(320, 1800), text: 3);
    await tap(tester, find.text('Ben'));
    tester.view.physicalSize = const Size(320, 640);
    await settle(tester);
    await menu(tester);
    expect(find.text('Turn notifications back on'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}
