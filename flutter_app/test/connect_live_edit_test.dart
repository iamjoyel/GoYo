import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_app/connect_page.dart';
import 'package:flutter_app/services/connect_service.dart';
import 'package:flutter_app/services/secure_http.dart' as http;
import 'package:flutter_test/flutter_test.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:http/testing.dart';

import 'fake_group_server.dart';

/// A chat of two that is open while messages are sent, changed and liked at
/// both ends: it reads itself again, and loses nothing by it.
void main() {
  setUpAll(() => GoogleFonts.config.allowRuntimeFetching = false);

  /// Oldest first, as the server has them.
  late List<Map<String, Object?>> rows;

  /// Waited for once an answer is made, so that it can arrive late.
  Future<void>? Function(String what)? slow;
  late int reads;

  Map<String, Object?> add(String text, {bool mine = false}) {
    final row = <String, Object?>{
      'id': rows.length + 1, 'text': text, 'mine': mine, 'encrypted': false,
      'likes': 0, 'liked_by_me': false,
      'created_at': DateTime.now().toUtc().toIso8601String().split('.').first
          .replaceFirst('T', ' '),
    };
    rows.add(row);
    return row;
  }

  setUp(() async {
    await FakeGroupServer().start();
    // Leaving a chat stops the recorder, which a test has not got.
    for (final name in const ['com.llfbandit.record/messages']) {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(MethodChannel(name), (_) async => null);
    }
    rows = [];
    slow = null;
    reads = 0;
  });

  Future<http.Response> made(http.Request request) async {
    final path = request.url.pathSegments.skip(2).toList();
    Object body = {'ok': true};
    if (path.first == 'chat') {
      final row = path.length > 3 ? rows[int.parse(path[3]) - 1] : null;
      switch (request.method) {
        case 'GET':
          reads++;
          body = {'messages': rows};
        case 'POST' when row != null:
          row.addAll({'liked_by_me': true, 'likes': 1});
          body = {'liked': true, 'likes': 1};
        case 'POST':
          body = add((json.decode(request.body) as Map)['text'] as String,
              mine: true);
        case 'PATCH':
          row!.addAll({
            'text': (json.decode(request.body) as Map)['text'], 'edited': true,
          });
        case 'DELETE':
          row!.addAll({'deleted': true, 'text': ''});
      }
    } else {
      body = {
        'matches': [
          {
            'match_id': 7, 'matched_at': '2026-12-01 08:00:00', 'unread': 0,
            'other': {'id': 'u-ben', 'display_name': 'Ben', 'images': {}},
          },
        ],
        'intros': [], 'profiles': [],
      };
    }
    // Made now, whenever it arrives.
    final answer = http.Response(json.encode(body), 200);
    if (path.first == 'chat') {
      await slow?.call('${request.method} ${path.skip(2).join('/')}');
    }
    return answer;
  }

  Future<void> open(WidgetTester tester) async {
    tester.view.physicalSize = const Size(400, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(MaterialApp(
        home: Scaffold(
            body: connectChatsForTest('ada@example.com', MockClient(made)))));
    await settle(tester);
    await tester.tap(find.text('Ben'));
    await settle(tester);
  }

  /// Hold back the next answer to [what].
  Completer<void> hold(String what) {
    final gate = Completer<void>();
    var first = true;
    slow = (asked) {
      if (asked != what || !first) return null;
      first = false;
      return gate.future;
    };
    return gate;
  }

  void tell(String type, [Map<String, Object?> more = const {}]) =>
      ConnectService.instance
          .receive(json.encode({'type': type, 'match_id': 7, ...more}));

  Future<void> menu(WidgetTester tester, String words, String action) async {
    await tester.longPress(find.text(words));
    await settle(tester);
    await tester.tap(find.text(action));
    await settle(tester);
  }

  testWidgets('what the other one changes shows by itself', (tester) async {
    final m = add('helo');
    await open(tester);
    expect(find.text('helo'), findsOneWidget);
    m.addAll({'text': 'hello', 'edited': true});
    tell('message_changed', {'message_id': 1});
    await settle(tester);
    expect(find.text('hello'), findsOneWidget);
    // Of another chat: nothing to read here.
    tell('message_changed', {'match_id': 8, 'message_id': 1});
    await settle(tester);
    expect(reads, 2);
  });

  testWidgets('one that arrives while it reads again stays', (tester) async {
    add('first');
    await open(tester);
    final answer = hold('GET messages');
    tell(ConnectService.ready);
    await settle(tester);
    tell('message', {'message': add('second')});
    await settle(tester);
    expect(find.text('second'), findsOneWidget);
    answer.complete();
    await settle(tester);
    expect(find.text('first'), findsOneWidget);
    expect(find.text('second'), findsOneWidget);
  });

  testWidgets('an answer that was overtaken changes nothing', (tester) async {
    final m = add('helo');
    await open(tester);
    final answer = hold('GET messages');
    tell(ConnectService.ready);
    await settle(tester);
    m['text'] = 'hello';
    tell('message_changed', {'message_id': 1});
    await settle(tester);
    expect(find.text('hello'), findsOneWidget);
    answer.complete();
    await settle(tester);
    expect(find.text('hello'), findsOneWidget);
  });

  testWidgets('one they send meanwhile shows once', (tester) async {
    add('first');
    await open(tester);
    final answer = hold('POST messages');
    await tester.enterText(find.byType(TextField), 'mine');
    await tester.pump();
    await tester.tap(find.byTooltip('Send'));
    await settle(tester);
    expect(rows, hasLength(2));
    tell('message_changed', {'message_id': 1});
    await settle(tester);
    answer.complete();
    await settle(tester);
    expect(find.text('mine'), findsOneWidget);
  });

  testWidgets('an edit shows though the chat was read again meanwhile',
      (tester) async {
    add('helo', mine: true);
    await open(tester);
    await menu(tester, 'helo', 'Edit');
    tell('message_changed', {'message_id': 1});
    await settle(tester);
    await tester.enterText(find.byType(TextField).last, 'hello');
    await tester.tap(find.text('Save'));
    await settle(tester);
    expect(rows.single['text'], 'hello');
    expect(find.text('hello'), findsOneWidget);
    expect(find.text('helo'), findsNothing);
  });

  testWidgets('and so does a delete, also over an older answer',
      (tester) async {
    add('oops', mine: true);
    await open(tester);
    await menu(tester, 'oops', 'Delete');
    final answer = hold('GET messages');
    tell('message_changed', {'message_id': 1});
    await settle(tester);
    await tester.tap(find.text('Delete'));
    await settle(tester);
    expect(find.text('oops'), findsNothing);
    answer.complete();
    await settle(tester);
    await settle(tester);
    expect(find.text('oops'), findsNothing);
  });
}
