import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_app/help_page.dart';
import 'package:flutter_app/services/support_service.dart';
import 'package:flutter_app/support_chat_page.dart';
import 'package:flutter_app/support_inbox_page.dart';
import 'package:flutter_app/widgets/soft.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Get help, after the hand-rolled support thread under its FAQ became GoYo
/// Chat Support.
///
/// Three things are pinned here because each one, got wrong, costs the
/// traveller the thing the page is for. The FAQ, because it is the answer
/// most of them came for and it was meant to survive the rebuild untouched.
/// The way in, because a row that opened the wrong screen would hide the
/// reports they have filed -- or show a list of one to somebody who has only
/// ever had the general thread. And the draft, because the "?" beside a date
/// of birth exists to put a request they cannot make themselves in front of
/// support: a draft dropped in the hand-over is a traveller typing their own
/// date of birth out again, if they work out that they have to.
void main() {
  setUpAll(() => GoogleFonts.config.allowRuntimeFetching = false);

  /// Signed out unless a test says otherwise: the page reads `user_email` to
  /// decide whether there is an account to converse from.
  setUp(() => SharedPreferences.setMockInitialValues({}));

  void signedIn() =>
      SharedPreferences.setMockInitialValues({'user_email': 'ada@example.com'});

  /// What the support screens put on the wire, so a test can say which
  /// question was asked.
  late List<http.Request> sent;

  setUp(() => sent = []);

  /// The same refusing client this feature's other suites leave behind, for
  /// the same reason: reading the shipped field even once builds the real
  /// `IOClient`, so a test that forgets to install one must fail loudly
  /// rather than reach api.goyonders.com.
  tearDown(() => SupportService.client =
      MockClient((_) async => http.Response('no client in this test', 503)));

  void serve(String body) {
    SupportService.client = MockClient((req) async {
      sent.add(req);
      return http.Response(body, 200,
          headers: {'content-type': 'application/json; charset=utf-8'});
    });
  }

  /// One conversation as `_conversation_items` (backend/main.py:7996) lists
  /// it. Every row carries our own name as its title, the cases included.
  Map<String, dynamic> row(String ref, String kind) => {
        'ref': ref,
        'kind': kind,
        'title': 'GoYo Chat Support',
        'status': kind == 'case' ? 'Open' : null,
        'unread': 0,
        'last_at': '2026-12-13T10:00:00',
        'last_text': 'How can we help?',
        'last_from': 'support',
        'case': kind == 'case'
            ? {
                'case_ref': 'GY-7F3K2M',
                'place_name': 'Dunluce Castle',
                'category_label': 'Not this place',
                'status_label': 'Being looked at',
                'solved': false,
                'image': null,
                'image_state': null,
                'role': 'reporter',
              }
            : null,
      };

  /// The list answer. With a case in it the inbox draws a list; with the
  /// general thread alone it hands straight over to the chat, which is the
  /// behaviour two of the tests below lean on.
  String conversations({bool withCase = false}) => jsonEncode({
        'conversations': [
          row('general', 'general'),
          if (withCase) row('qK3n8dX1yR0bTfU7sPzLm2A', 'case'),
        ],
      });

  /// An empty general thread, which is how the general thread starts.
  String thread() => jsonEncode({
        'conversation': {
          'ref': 'general',
          'kind': 'general',
          'title': 'GoYo Chat Support',
          'status': null,
          'unread': 0,
          'last_at': null,
          'last_text': null,
          'last_from': null,
          'case': null,
        },
        'messages': const [],
      });

  /// Answer the list route and the messages route from the one client, so a
  /// test can follow a tap all the way into a conversation.
  void serveBoth() {
    SupportService.client = MockClient((req) async {
      sent.add(req);
      final body =
          req.url.path.endsWith('/messages') ? thread() : conversations();
      return http.Response(body, 200,
          headers: {'content-type': 'application/json; charset=utf-8'});
    });
  }

  /// The page on a tall screen, so the whole FAQ and the row below it are
  /// laid out rather than scrolled off and reported missing.
  ///
  /// Plain pumps, never `pumpAndSettle`: the chat these taps can reach holds
  /// a request with a sixty-second deadline that falls due inside the fake
  /// clock, and settling waits long enough for it to fail with the offline
  /// line. Two are enough for the one local read this page makes.
  Future<void> open(WidgetTester tester, {String? draft}) async {
    tester.view.physicalSize = const Size(1080, 4000);
    tester.view.devicePixelRatio = 3;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(MaterialApp(home: HelpPage(draft: draft)));
    await tester.pump();
    await tester.pump();
  }

  /// Take the tree down, which disposes whatever was pushed. The chat starts
  /// a [ForegroundPoller], whose live timer `flutter_test` refuses to end a
  /// test on; its own `dispose` cancels it.
  Future<void> close(WidgetTester tester) =>
      tester.pumpWidget(const SizedBox());

  /// The conversation screen, if one was opened. `skipOffstage: false`
  /// because a route under an opaque one is offstage, so the default finder
  /// cannot tell a push from a replacement.
  final chat = find.byType(SupportChatPage, skipOffstage: false);
  final inbox = find.byType(SupportInboxPage, skipOffstage: false);

  /// What is in the chat's composer. Read off the field's own controller
  /// rather than by searching for the words, because what is being pinned is
  /// that the box starts with them -- text painted anywhere else on the page
  /// would satisfy a `find.text`.
  String composer(WidgetTester tester) => tester
      .widget<SoftField>(find.byWidgetPredicate(
          (w) => w is SoftField && w.hint == 'Write a message'))
      .controller!
      .text;

  /// The row that opens support, by the name it carries.
  final supportRow = find.byWidgetPredicate(
      (w) => w is SoftListRow && w.title == 'GoYo Chat Support');

  group('the FAQ', () {
    testWidgets('still answers the questions it always did', (tester) async {
      await open(tester);

      // Four of the ten, chosen across the list so a block dropped from
      // either end or the middle shows up here. The answers are the product:
      // they are what most travellers came for.
      expect(find.text('How do I check in to a place?'), findsOneWidget);
      expect(find.text('What are XP, levels and GoYo Coins?'), findsOneWidget);
      expect(find.text('A place is wrong, or missing'), findsOneWidget);
      expect(find.text('Why does GoYo want my location?'), findsOneWidget);
      expect(find.byType(ExpansionTile), findsNWidgets(10));
    });

    testWidgets('opens an answer when a question is tapped', (tester) async {
      await open(tester);

      await tester.tap(find.text('How do I delete my account?'));
      await tester.pumpAndSettle();

      expect(find.textContaining('within 30 days'), findsOneWidget);
    });
  });

  group('the way in to support', () {
    testWidgets('a guest is offered feedback and the mailbox, not a chat',
        (tester) async {
      await open(tester);

      expect(find.textContaining('send feedback below'), findsOneWidget);
      expect(find.text('Send feedback'), findsOneWidget);
      // A row to a screen that could only answer "sign in" is worse than the
      // address of somebody who will read it.
      expect(supportRow, findsNothing);
    });

    testWidgets('an account gets a row that opens the conversations list',
        (tester) async {
      signedIn();
      serve(conversations(withCase: true));

      await open(tester);
      expect(supportRow, findsOneWidget);

      await tester.tap(supportRow);
      await tester.pump();
      await tester.pump();

      // The inbox and not the chat: this row cannot know whether they have
      // reported anything without asking the question the inbox asks, and
      // opening the chat would be the page answering it without looking.
      expect(inbox, findsOneWidget);
      expect(chat, findsNothing);
      expect(find.text('Dunluce Castle'), findsOneWidget);
      await close(tester);
    });

    testWidgets('with nothing but the general thread it reaches the chat '
        'with an empty box', (tester) async {
      signedIn();
      serveBoth();

      await open(tester, draft: null);
      await tester.tap(supportRow);
      await tester.pump();
      await tester.pump();
      await tester.pump();

      expect(chat, findsOneWidget);
      expect(composer(tester), isEmpty,
          reason: 'nobody asked for anything to be written for them');
      await close(tester);
    });
  });

  group('a request the app already wrote', () {
    testWidgets('lands in the composer', (tester) async {
      signedIn();
      serveBoth();

      await open(tester, draft: 'Please correct my date of birth.');
      await tester.pump();

      expect(chat, findsOneWidget);
      expect(composer(tester), 'Please correct my date of birth.');
      await close(tester);
    });

    testWidgets('goes straight to the conversation, leaving no Get help '
        'behind it', (tester) async {
      signedIn();
      serveBoth();

      await open(tester, draft: 'Please correct my date of birth.');
      // Long enough for the route transition to end: a replaced route stays
      // mounted until it does, so `findsNothing` straight after the
      // replacement would be asking the question too early. Timed pumps
      // rather than `pumpAndSettle`, which would also run the fake clock past
      // the chat's request deadline.
      await tester.pump(const Duration(milliseconds: 400));
      await tester.pump(const Duration(milliseconds: 400));

      // Replaced, not pushed over: Back from the chat belongs on Personal
      // information, where the "?" was tapped, and not on a Get help page
      // they never chose to open. The inbox is skipped for the same reason --
      // one general message to send is not a list to read first.
      expect(find.byType(HelpPage, skipOffstage: false), findsNothing);
      expect(inbox, findsNothing);
      await close(tester);
    });

    testWidgets('a guest keeps the FAQ instead', (tester) async {
      await open(tester, draft: 'Please correct my date of birth.');
      await tester.pump();

      expect(chat, findsNothing);
      expect(find.text('How do I check in to a place?'), findsOneWidget);
    });
  });

  test('the endpoint only this page ever spoke to is gone', () {
    final src = File('lib/help_page.dart').readAsStringSync();

    // `/api/app/support/messages` was the hand-rolled thread's own pair of
    // routes. Everything support now goes through SupportService, and a
    // second way to read or post a message is a second thing to keep in step
    // with the server.
    expect(src, isNot(contains('support/messages')));
    expect(src, isNot(contains('ApiConfig')));
  });
}
