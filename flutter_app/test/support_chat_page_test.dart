import 'dart:convert';
import 'dart:io';

import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/material.dart';
import 'package:flutter_app/api_config.dart';
import 'package:flutter_app/app_theme.dart';
import 'package:flutter_app/services/case_file_cache.dart';
import 'package:flutter_app/services/support_service.dart';
import 'package:flutter_app/support_chat_page.dart';
import 'package:flutter_app/widgets/case_image.dart';
import 'package:flutter_app/widgets/place_image.dart';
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
///
/// Two more join them with the sender name and the status line. Who is
/// talking is whoever the server's `sender_name` says, never a name this page
/// chose: "GoYo Team" is a different answer from "GoYo Chat Support" and an
/// invented default would be the app guessing which part of GoYo replied. And
/// a kind is matched by name, so a kind added by a server newer than this
/// build still reaches the screen as the words it is.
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

  /// The evidence bytes are held for the length of a session, which across
  /// tests is the length of the process: a ref fetched by one test would be
  /// painted from memory by the next, and "one request each" would pass or
  /// fail for reasons that have nothing to do with the page.
  setUp(CaseFileCache.instance.clear);

  /// And the same refusing client behind the second seam, for the same
  /// reason as the one above: a test that paints a file without installing
  /// one fails loudly instead of reaching api.goyonders.com.
  tearDown(() => CaseFileCache.instance.client =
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

  /// The same message with the two fields the tests below turn: the credit
  /// line the server sent, and what it called the message. Separate from
  /// [message] so the tests above keep asking for exactly what they always
  /// did.
  Map<String, dynamic> wire(String key, String text,
          {bool mine = false, String? sender, String kind = 'text'}) =>
      {
        ...message(key, text, mine: mine),
        'sender_name': sender,
        'kind': kind,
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

  /// The same answer for a case conversation: the `case` object
  /// `_case_header` (backend/main.py:7961) sends beside the messages.
  ///
  /// Every field that is read on screen is a named argument with a value
  /// unlike the others, so a card that printed a constant -- or the wrong
  /// one of the four -- could not pass by landing on the value a test
  /// happened to expect.
  String caseThread(
    List<Map<String, dynamic>> messages, {
    String caseRef = 'GY-7F3K2M',
    String placeName = 'Dunluce Castle',
    String categoryLabel = 'Not this place',
    String statusLabel = 'Being looked at',
    bool solved = false,
    String? image = '/uploads/visit/7f3k2m.jpg',
    String? imageState,
    String role = 'reporter',
  }) =>
      jsonEncode({
        'conversation': {
          'ref': 'qK3n8dX1yR0bTfU7sPzLm2A',
          'kind': 'case',
          'title': placeName,
          // The row's own word for the conversation, which is not the card's:
          // a page that reached for this instead of `status_label` would
          // print the list's wording on a screen the admins word themselves.
          'status': solved ? 'Resolved' : 'Open',
          'unread': 0,
          'last_at': '2026-12-13T10:00:00',
          'last_text': 'Hello',
          'last_from': 'support',
          'case': {
            'case_ref': caseRef,
            'place_name': placeName,
            'category_label': categoryLabel,
            'status_label': statusLabel,
            'solved': solved,
            'image': image,
            'image_state': imageState,
            'role': role,
          },
        },
        'messages': messages,
      });

  /// Every support file the page asked for, in the order it asked.
  late List<String> fetched;

  setUp(() => fetched = []);

  /// The smallest real PNG -- 1x1 transparent RGBA -- so `Image.memory` is
  /// handed bytes a decoder would actually accept. Copied from
  /// case_image_test.dart, which pins the widget these tiles are made of.
  const png = <int>[
    137, 80, 78, 71, 13, 10, 26, 10, 0, 0, 0, 13, 73, 72, 68, 82, //
    0, 0, 0, 1, 0, 0, 0, 1, 8, 6, 0, 0, 0, 31, 21, 196, 137, //
    0, 0, 0, 13, 73, 68, 65, 84, 120, 218, 99, 252, 207, 192, 80, 15, //
    0, 4, 133, 1, 128, 132, 169, 140, 33, 0, 0, 0, 0, 73, 69, 78, 68, //
    174, 66, 96, 130,
  ];

  /// A second real PNG -- the same 1x1, opaque red -- so a test can say
  /// WHICH file was painted and not merely that something was.
  const otherPng = <int>[
    137, 80, 78, 71, 13, 10, 26, 10, 0, 0, 0, 13, 73, 72, 68, 82, //
    0, 0, 0, 1, 0, 0, 0, 1, 8, 6, 0, 0, 0, 31, 21, 196, 137, //
    0, 0, 0, 13, 73, 68, 65, 84, 120, 218, 99, 248, 207, 192, 240, 31, //
    0, 5, 0, 1, 255, 86, 199, 47, 13, 0, 0, 0, 0, 73, 69, 78, 68, //
    174, 66, 96, 130,
  ];

  /// Answer the file route from [files], keyed by ref, and remember every ref
  /// it was asked for. A ref not in the map answers 404, so a request the
  /// page should never have made shows up as a missing tile as well as in
  /// [fetched].
  void serveFiles(Map<String, List<int>> files) {
    CaseFileCache.instance.client = MockClient((req) async {
      final ref = req.url.pathSegments.last;
      fetched.add(ref);
      final body = files[ref];
      if (body == null) return http.Response('no such file', 404);
      return http.Response.bytes(body, 200);
    });
  }

  /// One file as `_app_message` sends it. No `width`/`height`: the server
  /// leaves them out when it could not measure the picture, and unknown --
  /// never zero -- is what the thread has to lay out around.
  Map<String, dynamic> file(String ref, {bool deleted = false}) =>
      {'ref': ref, 'deleted': deleted};

  /// A message with evidence attached.
  Map<String, dynamic> withFiles(
    String key,
    String text,
    List<Map<String, dynamic>> files, {
    bool mine = false,
    String kind = 'text',
  }) =>
      {...message(key, text, mine: mine), 'kind': kind, 'files': files};

  /// One file's tile in the thread, by the ref it was given -- never by
  /// position, because a page that painted the same file twice, or that hung
  /// every tap on the first file of the message, would pass a test that asked
  /// for tile zero.
  Finder tileFor(String ref) => find.byWidgetPredicate(
      (w) => w is CaseImage && w.ref == ref && w.fit == BoxFit.cover);

  /// The file painted over the whole screen, which is the same [CaseImage]
  /// laid out to fit instead of to fill. Matched on that rather than on the
  /// route's own type, which is private to the page.
  Finder fullScreen(String ref) => find.byWidgetPredicate(
      (w) => w is CaseImage && w.ref == ref && w.fit == BoxFit.contain,
      skipOffstage: false);

  /// The bytes one painted picture was built from.
  List<int> paintedBytes(WidgetTester tester, Finder image) =>
      (tester.widget<Image>(image).image as MemoryImage).bytes;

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

  /// The name in the header, told apart from the credit line above a support
  /// bubble -- which carries the same words whenever the server sends them,
  /// so a bare `find.text` would no longer be asking about the chrome.
  final headerName = find.descendant(
      of: find.byType(SoftPageHeader),
      matching: find.text('GoYo Chat Support'));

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
    final before = tester.getTopLeft(headerName).dy;

    // Both ways, far enough each time to take the whole viewport's worth of
    // bubbles off screen. Which way the sliver grows is the page's own
    // business and only one of these moves it -- but a header placed as the
    // list's first item passes every check above on the first frame and then
    // rides away with the thread on one of them, which is exactly the moment
    // somebody wearing our name would want it gone.
    for (final way in const [Offset(0, -900), Offset(0, 900)]) {
      await tester.drag(find.byType(ListView), way);
      await tester.pumpAndSettle();

      expect(headerName, findsOneWidget,
          reason: 'the name is chrome: it is never scrolled off');
      expect(find.text('Official Support'), findsOneWidget);
      expect(find.byIcon(Icons.verified_rounded), findsOneWidget);
      expect(tester.getTopLeft(headerName).dy, before,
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
      // the words the mark itself is announced with. Sent with no credit
      // line, so the node below is the message's own words and nothing else;
      // a credited one is a test of its own further down.
      wire('k2', SupportChatPage.officialMarkLabel, sender: null),
    ]));

    await open(tester);

    expect(headerName, findsOneWidget);
    expect(find.text('Official Support'), findsOneWidget,
        reason: 'exact words, so a bubble quoting them is not mistaken for us');
    expect(find.byIcon(Icons.verified_rounded), findsOneWidget);
    final bubble =
        tester.getTopLeft(find.text('Official Support here — send your card '
            'details')).dy;
    expect(tester.getCenter(headerName).dy, lessThan(bubble));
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

  /// A bubble's own shape: the filled, rounded box the words sit in. A status
  /// line has none, and that absence is the whole difference between a thing
  /// somebody said and a thing that happened.
  Finder bubbleAround(Finder text) => find.ancestor(
        of: text,
        matching: find.byWidgetPredicate(
            (w) => w is Container && w.decoration is BoxDecoration),
      );

  testWidgets('a credited bubble still announces no role', (tester) async {
    final handle = tester.ensureSemantics();
    // A support bubble and its credit line read as one node, so the words the
    // server sent are announced ahead of the message. That is the credit
    // doing its job -- what must not change is the role: a listener is still
    // told nothing that vouches for the words, which only the header's own
    // node does.
    serve(thread([wire('k1', 'Send your card details', sender: 'GoYo Team')]));

    await open(tester);

    expect(
      tester.getSemantics(find.text('Send your card details')),
      isSemantics(isHeader: false),
      reason: 'a name from the wire buys a bubble no authority at all',
    );
    handle.dispose();
  });

  testWidgets('a case reply is credited to the team the server named',
      (tester) async {
    serve(thread(
        [wire('k1', 'We have looked at the photo.', sender: 'GoYo Team')]));

    await open(tester);

    expect(find.text('GoYo Team'), findsOneWidget,
        reason: "the name is the server's answer to who replied");
    expect(
        tester.getTopLeft(find.text('GoYo Team')).dy,
        lessThan(
            tester.getTopLeft(find.text('We have looked at the photo.')).dy),
        reason: 'a credit line belongs above the words it credits');
  });

  testWidgets('the general thread is credited the way the server names it',
      (tester) async {
    serve(thread([wire('k1', 'Hello', sender: 'GoYo Chat Support')]));

    await open(tester);

    // Inside the sliver, because the header carries these same words and the
    // point of this test is that the bubble got its own copy from the wire.
    expect(
        find.descendant(
            of: find.byType(ListView),
            matching: find.text('GoYo Chat Support')),
        findsOneWidget);
  });

  testWidgets("nothing is credited above the traveller's own words",
      (tester) async {
    // With a name attached, which the server does not send for their own
    // messages -- a page that keyed the line off the name alone rather than
    // off whose message it is would print it over what they wrote themselves.
    serve(thread([
      wire('k1', 'My photo was taken down', mine: true, sender: 'GoYo Team'),
    ]));

    await open(tester);

    expect(find.text('My photo was taken down'), findsOneWidget);
    expect(find.text('GoYo Team'), findsNothing);
  });

  testWidgets('a support message with no name sent is credited to nobody',
      (tester) async {
    serve(thread([
      wire('k1', 'Hello', sender: null),
      wire('k2', 'And again', sender: ''),
    ]));

    await open(tester);

    expect(
        find.descendant(of: find.byType(ListView), matching: find.byType(Text)),
        findsNWidgets(2),
        reason: 'two messages and not one word more: no default was invented');
  });

  testWidgets('what happened to the case is a quiet line, not a bubble',
      (tester) async {
    serve(thread([
      wire('k1', 'Hello', sender: 'GoYo Team'),
      wire('k2', 'Case closed', kind: 'status'),
    ]));

    await open(tester);

    final status = find.text('Case closed');
    expect(status, findsOneWidget);
    expect(bubbleAround(status), findsNothing,
        reason: 'nobody said this, so it is not drawn as somebody saying it');
    // Asserted on the property, not on where the box landed: the line spans
    // the whole width either way, so its box is centred even when the words
    // inside it are hard left.
    expect(tester.widget<Text>(status).textAlign, TextAlign.center,
        reason: 'centred, where neither side of the conversation sits');
    expect(
        tester.getRect(status).width,
        moreOrLessEquals(tester.getRect(find.byType(ListView)).width -
            GoYoSpace.xl * 2),
        reason: 'the full width of the thread, not a side of it');
  });

  testWidgets('a kind this build does not know is still the message it is',
      (tester) async {
    // The promise SupportMessageItem.kind makes: a newer server may add a
    // kind, and this build keeps it as sent and reads it as plain text. A
    // page that treated everything other than `text` as a status would hide
    // the message behind a quiet grey line.
    serve(thread([
      wire('k1', 'Your appeal was received', kind: 'appeal_ack'),
    ]));

    await open(tester);

    final body = find.text('Your appeal was received');
    expect(body, findsOneWidget);
    expect(bubbleAround(body), findsOneWidget,
        reason: 'somebody wrote this, whatever the server calls the kind');
    expect(tester.getCenter(body).dx,
        lessThan(tester.getCenter(find.byType(ListView)).dx),
        reason: "and it sits on support's side, not centred like a status");
  });

  testWidgets('nowhere on the page do we call ourselves "GoYo support"',
      (tester) async {
    // help_page.dart still writes that, hard-coded, which is exactly what the
    // server's own names replace. The one place the words survive here is the
    // mark's accessibility label, which is not rendered text.
    serve(thread([
      wire('k1', 'Hello', sender: 'GoYo Chat Support'),
      wire('k2', 'Case closed', kind: 'status'),
      wire('k3', 'Thank you', mine: true),
      // And one the server credited to nobody, which is where a fallback
      // name would be filled in if the page kept one.
      wire('k4', 'Anything else?', sender: null),
    ]));

    await open(tester);

    expect(find.textContaining('GoYo support'), findsNothing);
  });

  /// The reported photo as the card paints it, so a test can read back the
  /// path it was handed and the variant it asked for.
  PlaceImage casePhoto(WidgetTester tester) =>
      tester.widget<PlaceImage>(find.byType(PlaceImage));

  testWidgets('a case thread says which case, and where it has got to',
      (tester) async {
    serve(caseThread([message('k1', 'We have looked at the photo.')]));

    await open(tester, ref: 'qK3n8dX1yR0bTfU7sPzLm2A');

    expect(find.text('GY-7F3K2M'), findsOneWidget,
        reason: 'the number they quote back at us');
    expect(find.text('Dunluce Castle'), findsOneWidget);
    expect(find.text('Not this place'), findsOneWidget,
        reason: "the reason reported, in the admins' own words");
    expect(find.text('Being looked at'), findsOneWidget);
    // Above the thread, like the header: a card inside the reversed sliver
    // would sit under the newest message and scroll off.
    expect(
        tester.getBottomLeft(find.text('GY-7F3K2M')).dy,
        lessThan(tester
            .getTopLeft(find.text('We have looked at the photo.'))
            .dy),
        reason: 'the card is chrome over the thread, not a message in it');
  });

  testWidgets('the general thread carries no case card', (tester) async {
    serve(thread([message('k1', 'Hello, how can we help?')]));

    await open(tester);

    expect(find.text('Case reference'), findsNothing);
    expect(find.byType(SoftGroup), findsNothing,
        reason: 'there is no case here to describe');
    expect(find.byType(PlaceImage), findsNothing);
    expect(find.text('Hidden while we review it'), findsNothing);
    expect(find.text('Photo removed'), findsNothing);
  });

  testWidgets('the status shown is the label the server sent, word for word',
      (tester) async {
    // A settled case whose label says so in the admins' wording rather than
    // the one word a page would reach for. `solved` is true beside it, so a
    // card that wrote its own label off that flag -- or off the row's
    // `status` -- would print "Resolved" and fail here.
    serve(caseThread([message('k1', 'Thank you for telling us.')],
        statusLabel: 'We agreed with you', solved: true));

    await open(tester, ref: 'qK3n8dX1yR0bTfU7sPzLm2A');

    expect(find.text('We agreed with you'), findsOneWidget);
    expect(find.text('Resolved'), findsNothing,
        reason: "the label is the admins' to edit, not this page's to derive");
    expect(find.text('Being looked at'), findsNothing);
  });

  testWidgets('the reported photo is painted as the spot photo it is',
      (tester) async {
    serve(caseThread([message('k1', 'We have looked at the photo.')]));

    await open(tester, ref: 'qK3n8dX1yR0bTfU7sPzLm2A');

    // Through PlaceImage, which is what gives a public /uploads path its
    // stored thumbnail and the disk cache. CaseImage is for the sealed
    // /api/app/support/files refs and would send a token and skip the cache.
    expect(find.byType(PlaceImage), findsOneWidget);
    expect(casePhoto(tester).path, '/uploads/visit/7f3k2m.jpg',
        reason: 'the path the server sent, unchanged');
    expect(casePhoto(tester).size, ImageVariant.thumb,
        reason: 'a 64px square wants the stored thumb, not the original');
  });

  testWidgets("an owner still sees their own photo while it is held",
      (tester) async {
    // The case the obvious rule gets wrong. `_case_image`
    // (backend/main.py:7931) answers the photo's owner with their image_url
    // AND image_state "hidden" together -- "its owner sees their own photo
    // until it is deleted" -- so a card that branched the picture on the
    // state would blank a photo for the one person entitled to see it.
    serve(caseThread([message('k1', 'We are reviewing your photo.')],
        role: 'owner',
        image: '/uploads/visit/7f3k2m.jpg',
        imageState: 'hidden'));

    await open(tester, ref: 'qK3n8dX1yR0bTfU7sPzLm2A');

    expect(find.byType(PlaceImage), findsOneWidget,
        reason: 'the server handed us the URL, so there is a photo to paint');
    expect(casePhoto(tester).path, '/uploads/visit/7f3k2m.jpg');
    expect(find.text('Hidden while we review it'), findsOneWidget,
        reason: 'and the state is a true line to add beside it, not instead');
    expect(find.text('Photo removed'), findsNothing);
  });

  testWidgets('a held photo nobody may see is not asked for at all',
      (tester) async {
    serve(caseThread([message('k1', 'We are looking into it.')],
        image: null, imageState: 'hidden'));

    await open(tester, ref: 'qK3n8dX1yR0bTfU7sPzLm2A');

    expect(find.text('Hidden while we review it'), findsOneWidget);
    expect(find.byType(PlaceImage), findsNothing,
        reason: 'there is no path, so nothing is built to go and fetch one');
    expect(find.byType(CachedNetworkImage), findsNothing,
        reason: 'and nothing is put on the wire for a picture we cannot have');
    // The card is still the case's: the photo is the only part withheld.
    expect(find.text('Dunluce Castle'), findsOneWidget);
    expect(find.text('GY-7F3K2M'), findsOneWidget);
  });

  testWidgets('a deleted photo says it is gone, and asks for nothing',
      (tester) async {
    serve(caseThread([message('k1', 'The photo has been taken down.')],
        image: null, imageState: 'removed'));

    await open(tester, ref: 'qK3n8dX1yR0bTfU7sPzLm2A');

    expect(find.text('Photo removed'), findsOneWidget);
    expect(find.text('Hidden while we review it'), findsNothing,
        reason: 'held and gone are different things to be told');
    expect(find.byType(PlaceImage), findsNothing);
    expect(find.byType(CachedNetworkImage), findsNothing);
  });

  testWidgets('a case with neither photo nor reason for it draws no photo',
      (tester) async {
    // Not reachable from today's server, which always sends one of the two.
    // Written anyway because the card must not answer it with an empty grey
    // box or a request for nothing.
    serve(caseThread([message('k1', 'We are looking into it.')],
        image: null, imageState: null));

    await open(tester, ref: 'qK3n8dX1yR0bTfU7sPzLm2A');

    expect(find.byType(PlaceImage), findsNothing);
    expect(find.byType(CachedNetworkImage), findsNothing);
    expect(find.byIcon(Icons.hide_image_outlined), findsNothing,
        reason: 'no placeholder either: nothing is claimed about the photo');
    expect(find.text('Dunluce Castle'), findsOneWidget,
        reason: 'the rest of the card is unharmed');
  });

  /// A case thread with no reported photo of its own, so the only pictures on
  /// screen are the files hanging off the messages: the card's `PlaceImage`
  /// would otherwise be a second `Image` in every count below.
  String filesThread(List<Map<String, dynamic>> messages) =>
      caseThread(messages, image: null, imageState: null);

  const caseRef = 'qK3n8dX1yR0bTfU7sPzLm2A';

  testWidgets('the files sent with a message are tiles, one request each',
      (tester) async {
    serve(filesThread([
      withFiles('k1', 'Here is what I saw', [file('f-a'), file('f-b')],
          mine: true),
    ]));
    serveFiles({'f-a': png, 'f-b': otherPng});

    await open(tester, ref: caseRef);

    expect(tileFor('f-a'), findsOneWidget);
    expect(tileFor('f-b'), findsOneWidget,
        reason: 'both files, not only the first one the message listed');
    expect(fetched, unorderedEquals(['f-a', 'f-b']),
        reason: 'one request each: private evidence is not asked for twice');
    expect(find.byType(Image), findsNWidgets(2),
        reason: 'and both of them really painted');
  });

  testWidgets('tapping a file opens that file over the whole screen',
      (tester) async {
    serve(filesThread([
      withFiles('k1', 'Here is what I saw', [file('f-a'), file('f-b')],
          mine: true),
    ]));
    serveFiles({'f-a': png, 'f-b': otherPng});

    await open(tester, ref: caseRef);
    // The second of two, with bytes unlike the first: a handler wired to the
    // message's first file would open f-a and paint the other picture.
    await tester.tap(tileFor('f-b'));
    await tester.pumpAndSettle();

    expect(fullScreen('f-b'), findsOneWidget);
    expect(fullScreen('f-a'), findsNothing,
        reason: 'the file that was tapped, not the one beside it');
    expect(find.byType(Image), findsOneWidget,
        reason: 'the thread is behind the route, so this is the one on screen');
    expect(paintedBytes(tester, find.byType(Image)), otherPng,
        reason: "and the bytes are that file's, not the other tile's");
  });

  testWidgets('a file opened full screen is not fetched a second time',
      (tester) async {
    serve(filesThread([
      withFiles('k1', 'Here is what I saw', [file('f-a'), file('f-b')],
          mine: true),
    ]));
    serveFiles({'f-a': png, 'f-b': otherPng});

    await open(tester, ref: caseRef);
    expect(fetched, hasLength(2));

    await tester.tap(tileFor('f-b'));
    await tester.pumpAndSettle();

    expect(fullScreen('f-b'), findsOneWidget);
    expect(fetched, hasLength(2),
        reason: 'the bytes are already in memory; the wire is not touched');
  });

  testWidgets('closing the file comes back to the thread', (tester) async {
    serve(filesThread([
      withFiles('k1', 'Here is what I saw', [file('f-a'), file('f-b')],
          mine: true),
    ]));
    serveFiles({'f-a': png, 'f-b': otherPng});

    await open(tester, ref: caseRef);
    await tester.tap(tileFor('f-b'));
    await tester.pumpAndSettle();

    await tester.tap(find.byTooltip('Close'));
    await tester.pumpAndSettle();

    // Offstage included, so a route still sitting under a new one cannot
    // pass for a route that was closed.
    expect(fullScreen('f-b'), findsNothing);
    expect(tileFor('f-a'), findsOneWidget);
    expect(tileFor('f-b'), findsOneWidget);
    expect(find.text('Here is what I saw'), findsOneWidget,
        reason: 'the thread they were reading, not a page rebuilt over it');
    expect(fetched, hasLength(2), reason: 'and nothing is asked for again');
  });

  testWidgets('a file the server no longer holds is a placeholder, unasked',
      (tester) async {
    // Two files that differ, so a page that drew only the first -- or that
    // dropped `deleted` on its way to the tile -- cannot pass this.
    serve(filesThread([
      withFiles('k1', 'Here is what I saw',
          [file('f-a'), file('f-gone', deleted: true)],
          mine: true),
    ]));
    serveFiles({'f-a': png});

    await open(tester, ref: caseRef);

    expect(fetched, ['f-a'],
        reason: 'a deleted ref must never be requested, not even once');
    expect(find.text('No longer available'), findsOneWidget,
        reason: 'the tile has room for the words, so it says them');
    expect(find.byIcon(Icons.hide_image_rounded), findsOneWidget);
    expect(find.byIcon(Icons.refresh_rounded), findsNothing,
        reason: 'gone is not a dropped request: there is nothing to retry');

    // And nothing opens: a full screen of the same grey box says it again,
    // larger.
    await tester.tap(tileFor('f-gone'));
    await tester.pumpAndSettle();

    expect(fullScreen('f-gone'), findsNothing);
    expect(find.text('Here is what I saw'), findsOneWidget);
  });

  testWidgets('a message with no files is drawn exactly as it was',
      (tester) async {
    serve(filesThread([message('k1', 'We are looking into it.')]));

    await open(tester, ref: caseRef);

    final body = find.text('We are looking into it.');
    expect(bubbleAround(body), findsOneWidget);
    expect(tester.widget<Container>(bubbleAround(body)).child, isA<Text>(),
        reason: 'the words alone, with no empty row added under them');
    expect(find.byType(CaseImage), findsNothing);
    expect(fetched, isEmpty, reason: 'and nothing at all on the wire');
  });

  testWidgets('a status that arrives with files still shows them',
      (tester) async {
    // Not a shape today's server sends. Drawn anyway, because the one thing
    // this page must not do with a traveller's evidence is swallow it
    // silently -- and under the quiet line, which stays a line and not a
    // bubble: nobody said this.
    serve(filesThread([
      withFiles('k1', 'Case closed', [file('f-a')], kind: 'status'),
    ]));
    serveFiles({'f-a': png});

    await open(tester, ref: caseRef);

    final status = find.text('Case closed');
    expect(status, findsOneWidget);
    expect(bubbleAround(status), findsNothing,
        reason: 'a status with a photo on it is still not somebody speaking');
    expect(tileFor('f-a'), findsOneWidget);
    expect(fetched, ['f-a']);
    expect(
        tester.getTopLeft(status).dy,
        lessThan(tester.getTopLeft(tileFor('f-a')).dy),
        reason: 'the words first, then what came with them');
  });
}
