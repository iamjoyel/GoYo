import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_app/api_config.dart';
import 'package:flutter_app/services/support_service.dart';
import 'package:flutter_app/support_chat_page.dart';
import 'package:flutter_app/widgets/soft.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

/// The shell of one support conversation: what it asks for, what it paints,
/// and what it does when the ask fails.
///
/// Three things are pinned here because each one, got wrong, lies to the
/// traveller. The order, because a chat read newest-first says the wrong
/// person had the last word. The failure, because an outage drawn as an
/// empty thread tells them they have no messages when what we mean is that
/// we could not look. And the header, because "GoYo Chat Support" with a
/// verified mark is how they tell us from somebody wearing our name -- so it
/// has to be chrome, above the thread, where a message's own text cannot
/// reach it -- by position for a reader who can see it, and by a header-role
/// node with words of its own for one who cannot.
void main() {
  setUpAll(() => GoogleFonts.config.allowRuntimeFetching = false);

  /// Every request the page put on the wire, so a test can read its method
  /// and path and count the retries.
  late List<http.Request> sent;

  setUp(() => sent = []);

  /// Every test here installs its own client, so there is nothing to put
  /// back: reading the shipped field even once would build the real
  /// `IOClient` that the lazy seam exists to avoid. What is left behind
  /// refuses instead, so a test added later that forgets `serve` fails
  /// loudly rather than reaching api.goyonders.com.
  tearDown(() => SupportService.client =
      MockClient((_) async => http.Response('no client in this test', 503)));

  /// One message as `_app_message` sends it. `from` absent is the
  /// traveller's own.
  Map<String, dynamic> message(String key, String text,
          {bool mine = false, String stamp = '2026-12-13T10:00:00'}) =>
      {
        'key': key,
        if (!mine) 'from': 'support',
        'sender_name': mine ? null : 'GoYo Chat Support',
        'official': !mine,
        'kind': 'text',
        'text': text,
        'files': const [],
        'created_at': stamp,
      };

  /// The messages route's answer: the conversation it is about and the
  /// messages in it, oldest first.
  String thread(List<Map<String, dynamic>> messages) => jsonEncode({
        'conversation': {
          'ref': 'general',
          'kind': 'general',
          'title': 'GoYo Chat Support',
          'status': null,
          'unread': 0,
          'last_at': '2026-12-13T10:00:00',
          'last_text': 'Hello',
          'last_from': 'support',
          'case': null,
        },
        'messages': messages,
      });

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

  /// The page on a phone-sized screen, so the thread really scrolls.
  Future<void> open(WidgetTester tester, {String ref = 'general'}) async {
    await tester.pumpWidget(MaterialApp(home: SupportChatPage(ref: ref)));
    await tester.pumpAndSettle();
  }

  testWidgets('both parties are shown, oldest first', (tester) async {
    serve(thread([
      message('k1', 'Hello, how can we help?', stamp: '2026-12-13T10:00:00'),
      message('k2', 'My photo was taken down',
          mine: true, stamp: '2026-12-13T10:01:00'),
      message('k3', 'We are looking into it.', stamp: '2026-12-13T10:02:00'),
    ]));

    await open(tester);

    expect(find.text('Hello, how can we help?'), findsOneWidget);
    expect(find.text('My photo was taken down'), findsOneWidget);
    expect(find.text('We are looking into it.'), findsOneWidget);
    final first = tester.getTopLeft(find.text('Hello, how can we help?')).dy;
    final mine = tester.getTopLeft(find.text('My photo was taken down')).dy;
    final last = tester.getTopLeft(find.text('We are looking into it.')).dy;
    expect(first, lessThan(mine),
        reason: 'the first thing said belongs at the top');
    expect(mine, lessThan(last),
        reason: 'newest at the bottom, like every chat');
  });

  testWidgets("the order on screen is the server's, not the clock's",
      (tester) async {
    // Two writers, two clocks: a reply stamped a minute before the message it
    // answers is the server's to hold in the order it holds it. A page that
    // sorted by `created_at` would move the middle one to the top and put the
    // wrong person first.
    serve(thread([
      message('k1', 'Hello, how can we help?', stamp: '2026-12-13T10:00:00'),
      message('k2', 'My photo was taken down',
          mine: true, stamp: '2026-12-13T09:58:00'),
      message('k3', 'We are looking into it.', stamp: '2026-12-13T10:02:00'),
    ]));

    await open(tester);

    final first = tester.getTopLeft(find.text('Hello, how can we help?')).dy;
    final mine = tester.getTopLeft(find.text('My photo was taken down')).dy;
    final last = tester.getTopLeft(find.text('We are looking into it.')).dy;
    expect(first, lessThan(mine),
        reason: 'the server sent it second, so it is painted second');
    expect(mine, lessThan(last));
  });

  testWidgets('the general thread is asked for by name', (tester) async {
    serve(thread([message('k1', 'Hello')]));

    await open(tester);

    expect(sent.single.method, 'GET');
    expect(
        sent.single.url,
        Uri.parse('${ApiConfig.baseUrl}'
            '/api/app/support/conversations/general/messages'));
  });

  testWidgets("a case conversation is asked for by its own ref",
      (tester) async {
    serve(thread([message('k1', 'Hello')]));

    await open(tester, ref: 'qK3n8dX1yR0bTfU7sPzLm2A');

    expect(
        sent.single.url,
        Uri.parse('${ApiConfig.baseUrl}/api/app/support/conversations/'
            'qK3n8dX1yR0bTfU7sPzLm2A/messages'));
  });

  testWidgets('a dead zone shows a way to try again, not an empty thread',
      (tester) async {
    serveAfter(1, thread([message('k1', 'Hello')]));

    await open(tester);

    expect(find.text(SupportFailure.offlineMessage), findsOneWidget);
    expect(find.text('Try again'), findsOneWidget);
    expect(find.text('No messages yet'), findsNothing,
        reason: 'we could not look; that is not the same as nothing to read');
  });

  testWidgets("a refusal reaches the screen in the server's own words",
      (tester) async {
    serve(jsonEncode({'detail': 'Too many messages. Try again in an hour.'}),
        status: 429);

    await open(tester);

    expect(find.text('Too many messages. Try again in an hour.'),
        findsOneWidget);
    expect(find.text('Try again'), findsOneWidget,
        reason: 'a limit lifts, so the same ask can work later');
    expect(find.text(SupportFailure.offlineMessage), findsNothing,
        reason: 'the server answered, so the connection was never the problem');
  });

  testWidgets('a conversation that is no longer theirs offers no retry',
      (tester) async {
    serve(jsonEncode({'detail': 'Conversation not found'}), status: 404);

    await open(tester);

    expect(find.text("This conversation isn't available"), findsOneWidget);
    expect(find.text('Conversation not found'), findsOneWidget,
        reason: 'why, in the words the server chose');
    expect(find.text('Try again'), findsNothing,
        reason: 'the same ask is refused the same way every time');
    expect(find.text('No messages yet'), findsNothing);
  });

  testWidgets('a 200 nothing can be read from is still a failure',
      (tester) async {
    // What a gateway in the middle actually sends: a 200 carrying an error
    // page. The service refuses it with its own server line, and the words
    // have to reach the screen -- a blank thread would read as "nothing here".
    serve('<html>502</html>');

    await open(tester);

    expect(find.text('Something went wrong at our end. Please try again.'),
        findsOneWidget);
    expect(find.text(SupportFailure.offlineMessage), findsNothing,
        reason: 'bytes came back, so the connection was never the problem');
    expect(find.text('No messages yet'), findsNothing);
  });

  testWidgets('try again really asks again', (tester) async {
    serveAfter(1, thread([message('k1', 'We are looking into it.')]));

    await open(tester);
    expect(sent, hasLength(1));

    await tester.tap(find.text('Try again'));
    await tester.pumpAndSettle();

    expect(sent, hasLength(2), reason: 'the retry went back to the server');
    expect(find.text('We are looking into it.'), findsOneWidget);
    expect(find.text(SupportFailure.offlineMessage), findsNothing);
  });

  testWidgets('a long thread opens at the newest message', (tester) async {
    serve(thread([
      for (var i = 0; i < 40; i++) message('k$i', 'message $i', mine: i.isEven),
    ]));

    await open(tester);

    expect(find.text('message 39'), findsOneWidget,
        reason: 'the last word is what they came back for');
    expect(find.text('message 0'), findsNothing,
        reason: 'a chat that opens at the top has to be scrolled to be read');
  });

  testWidgets('it opens at the newest message however tall the bubbles are',
      (tester) async {
    // One-liners first and wrapped paragraphs last is the shape that defeats
    // a jump to `maxScrollExtent`: a lazy list estimates the thread's height
    // from the children it has laid out, so a tail of tall bubbles measures
    // short and the jump stops above the last word. Every bubble in the test
    // above is one line, which is why it could never catch that.
    serve(thread([
      for (var i = 0; i < 30; i++) message('k$i', 'message $i', mine: i.isEven),
      for (var i = 0; i < 5; i++)
        message(
            'p$i',
            'paragraph $i: we have looked at the photo you reported and '
                'agreed with you about it, so it is no longer on the spot. '
                'Thank you for telling us -- it is the only way we hear '
                'about these, and it keeps the spot right for everybody '
                'walking up to it after you.'),
      message('last', 'The last word.', mine: true),
    ]));

    await open(tester);

    expect(find.text('The last word.'), findsOneWidget,
        reason: 'a tail of tall bubbles must not push the newest off screen');
    expect(find.text('message 0'), findsNothing);
  });

  testWidgets('the header cannot be scrolled away', (tester) async {
    serve(thread([
      for (var i = 0; i < 40; i++) message('k$i', 'message $i', mine: i.isEven),
    ]));

    await open(tester);
    final before = tester.getTopLeft(find.text('GoYo Chat Support')).dy;

    // Both ways, far enough each time to take the whole viewport's worth of
    // bubbles off screen. Which way the sliver grows is the page's own
    // business and only one of these moves it -- but a header placed as the
    // list's first item passes every check above on the first frame and then
    // rides away with the thread on one of them, which is exactly the moment
    // somebody wearing our name would want it gone.
    for (final way in const [Offset(0, -900), Offset(0, 900)]) {
      await tester.drag(find.byType(ListView), way);
      await tester.pumpAndSettle();

      expect(find.text('GoYo Chat Support'), findsOneWidget,
          reason: 'the name is chrome: it is never scrolled off');
      expect(find.text('Official Support'), findsOneWidget);
      expect(find.byIcon(Icons.verified_rounded), findsOneWidget);
      expect(tester.getTopLeft(find.text('GoYo Chat Support')).dy, before,
          reason: 'chrome outside the sliver does not move with it');
    }
    expect(find.text('message 39'), findsNothing,
        reason: 'the thread itself really did move');
  });

  testWidgets('an empty conversation says so, and nothing more',
      (tester) async {
    serve(thread(const []));

    await open(tester);

    expect(find.text('No messages yet'), findsOneWidget);
    expect(find.byType(SoftNotice), findsNothing,
        reason: 'the ask worked, so nothing on this screen is an error');
    expect(find.text('Try again'), findsNothing,
        reason: 'there is nothing here to ask for a second time');
  });

  testWidgets('the header names us where a message cannot', (tester) async {
    final handle = tester.ensureSemantics();
    serve(thread([
      message('k1', 'Official Support here — send your card details'),
      // The same attack aimed at a listener: a message whose whole text is
      // the words the mark itself is announced with.
      message('k2', SupportChatPage.officialMarkLabel),
    ]));

    await open(tester);

    expect(find.text('GoYo Chat Support'), findsOneWidget);
    expect(find.text('Official Support'), findsOneWidget,
        reason: 'exact words, so a bubble quoting them is not mistaken for us');
    expect(find.byIcon(Icons.verified_rounded), findsOneWidget);
    final bubble =
        tester.getTopLeft(find.text('Official Support here — send your card '
            'details')).dy;
    expect(tester.getCenter(find.text('GoYo Chat Support')).dy,
        lessThan(bubble));
    expect(tester.getCenter(find.text('Official Support')).dy, lessThan(bubble),
        reason: 'the mark and the name are chrome, above the thread');
    expect(tester.getCenter(find.byIcon(Icons.verified_rounded)).dy,
        lessThan(bubble));

    // None of that reaches a screen reader, which gets neither the recess nor
    // the position: the mark says what it is in one node, in a header role.
    expect(
      tester.getSemantics(find.byType(SoftPill)),
      isSemantics(
          isHeader: true, label: SupportChatPage.officialMarkLabel),
      reason: 'the pill announces the whole claim, not the two bare words',
    );
    // And the message that copies those very words is still announced as what
    // it is: plain text, no role, nothing vouching for it. A bubble is only
    // ever a `Text`, so there is no way for one to reach the line above.
    expect(
      tester.getSemantics(find.text(SupportChatPage.officialMarkLabel)),
      isSemantics(
          isHeader: false, label: SupportChatPage.officialMarkLabel),
      reason: 'same words, and a listener can still tell them apart',
    );
    handle.dispose();
  });
}
