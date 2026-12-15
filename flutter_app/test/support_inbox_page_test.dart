import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_app/services/support_service.dart';
import 'package:flutter_app/support_chat_page.dart';
import 'package:flutter_app/support_inbox_page.dart';
import 'package:flutter_app/widgets/soft.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

/// The list of the traveller's support conversations.
///
/// Four things are pinned here because each one, got wrong, loses them their
/// own reports. The heading of a case row, because `_conversation_items`
/// (backend/main.py:7996) puts `"title": "GoYo Chat Support"` on every row
/// alike -- so a list built from it reads as five copies of one conversation
/// and the spot name is the only thing that tells a report apart. The order,
/// because the server holds the conversations in the order it means them to
/// be read and a second sort here would disagree with it. The failure,
/// because a list that could not be read drawn as an empty one tells them
/// they have filed nothing. And the redirect, because a traveller with one
/// conversation should never see a list of one -- and must never be able to
/// press Back out of the chat into it.
void main() {
  setUpAll(() => GoogleFonts.config.allowRuntimeFetching = false);

  /// Every request the page put on the wire, so a test can count the asks and
  /// read what was asked for.
  late List<http.Request> sent;

  setUp(() => sent = []);

  /// Every test installs its own client, so there is nothing to put back:
  /// reading the shipped field even once would build the real `IOClient` that
  /// the lazy seam exists to avoid. What is left behind refuses instead, so a
  /// test added later that forgets `serve` fails loudly rather than reaching
  /// api.goyonders.com.
  tearDown(() => SupportService.client =
      MockClient((_) async => http.Response('no client in this test', 503)));

  /// The general thread as `_conversation_items` sends it: always present,
  /// always first, never a status, and carrying our own name as its title --
  /// the title every other row carries too, which is the whole trap.
  Map<String, dynamic> general({
    int unread = 0,
    String? lastAt = '2026-12-13T10:00:00',
    String? lastText = 'How can we help?',
    String? lastFrom = 'support',
  }) =>
      {
        'ref': 'general',
        'kind': 'general',
        'title': 'GoYo Chat Support',
        'status': null,
        'unread': unread,
        'last_at': lastAt,
        'last_text': lastText,
        'last_from': lastFrom,
        'case': null,
      };

  /// One report's conversation. Every field a row could read is a named
  /// argument with a value unlike the others, so a row that printed a
  /// constant -- or reached for the wrong one of them -- cannot pass by
  /// landing on the value a test happened to expect.
  ///
  /// [header] false is the row `_case_header` (backend/main.py:7960) answers
  /// `None` for: a case conversation whose report row has gone, which arrives
  /// with `kind: case` and no case object at all.
  Map<String, dynamic> report({
    required String ref,
    required String placeName,
    String caseRef = 'GY-7F3K2M',
    String categoryLabel = 'Not this place',
    String status = 'Open',
    bool solved = false,
    int unread = 0,
    String? lastAt = '2026-12-12T09:00:00',
    String? lastText = 'We are looking into it.',
    String? lastFrom = 'support',
    bool header = true,
  }) =>
      {
        'ref': ref,
        'kind': 'case',
        'title': 'GoYo Chat Support',
        'status': status,
        'unread': unread,
        'last_at': lastAt,
        'last_text': lastText,
        'last_from': lastFrom,
        'case': header
            ? {
                'case_ref': caseRef,
                'place_name': placeName,
                'category_label': categoryLabel,
                'status_label': 'Being looked at',
                'solved': solved,
                'image': null,
                'image_state': null,
                'role': 'reporter',
              }
            : null,
      };

  String list(List<Map<String, dynamic>> rows) =>
      jsonEncode({'conversations': rows});

  /// Answer every request with [body] and [status].
  void serve(String body, {int status = 200}) {
    SupportService.client = MockClient((req) async {
      sent.add(req);
      return http.Response(body, status,
          headers: {'content-type': 'application/json; charset=utf-8'});
    });
  }

  /// Fail the first [failures] requests the way a dead zone does, then serve
  /// [body]. One client, so a retry goes through the same seam the first ask
  /// did and the count in [sent] is the whole story.
  void serveAfter(int failures, String body) {
    SupportService.client = MockClient((req) async {
      sent.add(req);
      if (sent.length <= failures) {
        throw const SocketException('no route to host');
      }
      return http.Response(body, 200,
          headers: {'content-type': 'application/json; charset=utf-8'});
    });
  }

  /// The page, pumped until its first answer has landed.
  ///
  /// Plain pumps, never `pumpAndSettle`: the page starts on a progress
  /// indicator, so a frame is always scheduled and settling would run to its
  /// deadline instead -- and a request held open would then fail inside the
  /// fake clock with the offline line, which is the trap this feature's other
  /// suites already fell into.
  Future<void> open(WidgetTester tester) async {
    await tester.pumpWidget(const MaterialApp(home: SupportInboxPage()));
    await tester.pump();
    await tester.pump();
  }

  /// Take the tree down, which disposes whatever was pushed.
  ///
  /// The chat page the inbox opens starts a [ForegroundPoller], whose live
  /// timer `flutter_test` refuses to end a test on. Its own `dispose` cancels
  /// it, so the way to end a test that opened one is to let the page be
  /// disposed.
  Future<void> close(WidgetTester tester) =>
      tester.pumpWidget(const SizedBox());

  /// Every row's heading, in the order they are on screen. Read off the rows
  /// themselves rather than by searching for text, because what is being
  /// pinned is which string each row chose -- a list that showed the right
  /// words in the wrong rows would pass any `find.text`.
  List<String> headings(WidgetTester tester) =>
      tester.widgetList<SoftListRow>(find.byType(SoftListRow))
          .map((r) => r.title)
          .toList();

  /// One row by its heading, for asking what else it carries.
  SoftListRow rowFor(WidgetTester tester, String title) =>
      tester.widgetList<SoftListRow>(find.byType(SoftListRow))
          .firstWhere((r) => r.title == title);

  /// The conversation screen that was opened, if one was. `skipOffstage:
  /// false` is the point of it: a route under an opaque one is offstage and
  /// the default finder skips it, so `findsNothing` alone cannot tell a push
  /// from a replacement.
  Finder chat = find.byType(SupportChatPage, skipOffstage: false);
  Finder inbox = find.byType(SupportInboxPage, skipOffstage: false);

  testWidgets('both conversations are listed, each headed for itself',
      (tester) async {
    serve(list([
      general(),
      report(ref: 'cOnV1', placeName: 'Dunluce Castle'),
      report(
          ref: 'cOnV2',
          placeName: "Giant's Causeway",
          caseRef: 'GY-2B9Q4T',
          categoryLabel: 'Not a real photo',
          status: 'Resolved',
          solved: true),
    ]));

    await open(tester);

    expect(headings(tester),
        ['GoYo Chat Support', 'Dunluce Castle', "Giant's Causeway"]);
    expect(find.text('Your reports'), findsOneWidget,
        reason: 'the reports are a group of their own, and said to be');
    // The detail under each heading is that case's own, not the other's.
    expect(rowFor(tester, 'Dunluce Castle').subtitle,
        contains('Not this place \u00b7 GY-7F3K2M'));
    expect(rowFor(tester, "Giant's Causeway").subtitle,
        contains('Not a real photo \u00b7 GY-2B9Q4T'));
    // The status is the server's word for the conversation, shown as it came.
    expect(find.text('Open'), findsOneWidget);
    expect(find.text('Resolved'), findsOneWidget);
  });

  testWidgets('a case row is headed by its spot, not by our own name',
      (tester) async {
    // Two cases at two spots: a heading hardcoded to one of them, or taken
    // from the wrong row, cannot pass this.
    serve(list([
      general(),
      report(ref: 'cOnV1', placeName: 'Dunluce Castle'),
      report(ref: 'cOnV2', placeName: "Giant's Causeway"),
    ]));

    await open(tester);

    expect(find.text('GoYo Chat Support'), findsOneWidget,
        reason: 'every row carries that title; only one row is that '
            'conversation');
    expect(find.text('Dunluce Castle'), findsOneWidget);
    expect(find.text("Giant's Causeway"), findsOneWidget);
  });

  testWidgets('the unread pill is shown only where there is something unread',
      (tester) async {
    serve(list([
      general(),
      report(ref: 'cOnV1', placeName: 'Dunluce Castle', unread: 3),
    ]));

    await open(tester);

    expect(find.text('3 new'), findsOneWidget);
    expect(find.textContaining('new'), findsOneWidget,
        reason: 'the general thread has nothing unread, and a badge saying 0 '
            'means nothing');
  });

  testWidgets('a conversation nobody has written in shows no preview',
      (tester) async {
    serve(list([
      general(lastAt: null, lastText: null, lastFrom: null),
      report(ref: 'cOnV1', placeName: 'Dunluce Castle'),
    ]));

    await open(tester);

    expect(rowFor(tester, 'GoYo Chat Support').subtitle, isNull,
        reason: 'null is an empty conversation, not a quiet one');
    expect(find.textContaining('null'), findsNothing);
  });

  testWidgets('a stamp with no words still says something happened',
      (tester) async {
    // The three can part company: the server previews a picture-only message
    // as "Image", and a message with nothing to preview would leave the stamp
    // standing alone.
    serve(list([
      general(lastText: null),
      report(ref: 'cOnV1', placeName: 'Dunluce Castle'),
    ]));

    await open(tester);

    expect(rowFor(tester, 'GoYo Chat Support').subtitle, '13 Dec');
  });

  testWidgets("the last stamp is read as the UTC the server wrote",
      (tester) async {
    serve(list([
      general(),
      report(ref: 'cOnV1', placeName: 'Dunluce Castle'),
    ]));

    await open(tester);

    expect(rowFor(tester, 'GoYo Chat Support').subtitle,
        '13 Dec \u00b7 How can we help?');
    expect(find.textContaining('2026-12-13'), findsNothing,
        reason: 'a raw server stamp on screen is one that never went through '
            'ServerTime');
  });

  testWidgets("the order on screen is the server's", (tester) async {
    // Sent oldest-activity first, which is not what a local sort by `last_at`
    // would do with them: the server holds them in the order it means them to
    // be read.
    serve(list([
      general(),
      report(
          ref: 'cOnV1',
          placeName: 'Dunluce Castle',
          lastAt: '2026-12-01T09:00:00'),
      report(
          ref: 'cOnV2',
          placeName: "Giant's Causeway",
          lastAt: '2026-12-12T09:00:00'),
    ]));

    await open(tester);

    expect(headings(tester),
        ['GoYo Chat Support', 'Dunluce Castle', "Giant's Causeway"]);
  });

  testWidgets('one conversation opens the chat with no list behind it',
      (tester) async {
    serve(list([general()]));

    await open(tester);
    expect(find.byType(SoftListRow, skipOffstage: false), findsNothing,
        reason: 'the list never painted a row on the way through: the rows '
            'are never written into state on this path, so there is no '
            'one-row list to flash');
    // Long enough for the replacement to finish: the route it replaced is
    // taken off the stack when the transition ends, and until then it is
    // still mounted -- so asserting too early would call a push a
    // replacement.
    await tester.pump(const Duration(seconds: 1));

    expect(chat, findsOneWidget);
    expect(tester.widget<SupportChatPage>(chat).ref, 'general');
    expect(inbox, findsNothing,
        reason: 'the list replaced itself, so Back from the chat lands on '
            'whatever opened it');
    await close(tester);
  });

  testWidgets('a dead zone offers the ask again and opens nothing',
      (tester) async {
    serveAfter(
        1,
        list([
          general(),
          report(ref: 'cOnV1', placeName: 'Dunluce Castle'),
        ]));

    await open(tester);

    expect(find.text(SupportFailure.offlineMessage), findsOneWidget);
    expect(find.text('Try again'), findsOneWidget);
    expect(chat, findsNothing,
        reason: 'a request that never arrived says nothing about how many '
            'conversations they have');

    await tester.tap(find.text('Try again'));
    await tester.pump();
    await tester.pump();

    expect(headings(tester), ['GoYo Chat Support', 'Dunluce Castle']);
  });

  testWidgets('a settled refusal ends the screen with no button',
      (tester) async {
    serve(jsonEncode({'detail': 'Your account is suspended.'}), status: 403);

    await open(tester);

    expect(find.text("Your conversations aren't available"), findsOneWidget);
    expect(find.text('Your account is suspended.'), findsOneWidget,
        reason: 'why, in the words the server chose');
    expect(find.text('Try again'), findsNothing,
        reason: 'the same ask is refused the same way every time');
    expect(chat, findsNothing);
  });

  testWidgets('tapping a report opens that report', (tester) async {
    // The second of two, with two different refs: a page that hung every row
    // on the first conversation -- or on the general thread -- would pass a
    // test that tapped row zero.
    serve(list([
      general(),
      report(ref: 'cOnV1', placeName: 'Dunluce Castle'),
      report(ref: 'cOnV2', placeName: "Giant's Causeway"),
    ]));

    await open(tester);
    await tester.tap(find.text("Giant's Causeway"));
    await tester.pump();

    expect(tester.widget<SupportChatPage>(chat).ref, 'cOnV2');
    expect(inbox, findsOneWidget,
        reason: 'the list is still under it: Back comes back to the list');
    await close(tester);
  });

  testWidgets('a case with no case object still has a row that reads',
      (tester) async {
    serve(list([
      general(),
      report(ref: 'cOnV1', placeName: 'Dunluce Castle', header: false),
    ]));

    await open(tester);

    expect(headings(tester),
        ['GoYo Chat Support', SupportInboxPage.untitledCase]);
    expect(find.text('GoYo Chat Support'), findsOneWidget,
        reason: 'a row with nothing of its own to say still may not borrow '
            'our name');
    expect(find.text('Open'), findsOneWidget,
        reason: "the conversation's own status does not come from the case "
            'object, so it survives its absence');
  });
}
