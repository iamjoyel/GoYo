import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/material.dart';
import 'package:flutter_app/api_config.dart';
import 'package:flutter_app/app_theme.dart';
import 'package:flutter_app/services/case_file_cache.dart';
import 'package:flutter_app/services/photo_crop.dart';
import 'package:flutter_app/services/support_service.dart';
import 'package:flutter_app/services/visit_photos.dart';
import 'package:flutter_app/support_chat_page.dart';
import 'package:flutter_app/widgets/appeal_popover.dart';
import 'package:flutter_app/widgets/case_image.dart';
import 'package:flutter_app/widgets/place_image.dart';
import 'package:flutter_app/widgets/soft.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:image_cropper/image_cropper.dart';
import 'package:image_picker/image_picker.dart';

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
/// The composer at the foot of the page is the sixth. What it must never do
/// is lie about what was sent: the bubble that appears when a message goes
/// through is the server's own message object, so its key is the one a
/// re-fetch dedupes against and its clock is the server's, and the pictures
/// go up before the message that names them because a token has to exist
/// before the message can claim it. What it must never do the other way round
/// is offer Send when the server would refuse: the server strips a message
/// before judging it empty, so a draft of spaces is empty here too.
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
    Map<String, dynamic>? action,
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
            // Left out entirely unless a test asks for one: `_case_header`
            // (backend/main.py:7975) adds the key only for an owner, so a
            // reporter's card must be built from a map that simply has no
            // `action` in it.
            'action': ?action,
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

  // -- The composer ---------------------------------------------------------
  //
  // Everything below is about writing INTO the thread: what is offered, what
  // goes on the wire and in which order, and what the page does with the
  // answer.

  /// Every call the page made, in the order it made them: 'thread' for the
  /// load, 'upload' for a picture, 'post' for the message. Two counts cannot
  /// tell "the picture, then the message" from the other way round.
  late List<String> calls;

  /// Every message posted, and every picture sent, in order.
  late List<http.Request> posts;
  late List<http.Request> uploads;

  setUp(() {
    calls = [];
    posts = [];
    uploads = [];
  });

  /// The picker seams go back to refusing after every test, as they do in
  /// photo_report_page_test.dart: one added later that attaches a picture
  /// without installing a seam has to fail loudly rather than open the real
  /// gallery.
  tearDown(() {
    multiPickSeam =
        ({required int limit}) async => throw StateError('no picker here');
    PhotoCrop.pickSeam =
        ({required ImageSource source}) async => throw StateError('no picker');
  });

  /// One picture accepted, as `/api/app/support/files` answers.
  http.Response uploaded(String token) => http.Response(
      json.encode({'file_token': token, 'width': 1, 'height': 1, 'bytes': 70}),
      200,
      headers: {'content-type': 'application/json; charset=utf-8'});

  /// One message stored, as the post route answers: exactly one message, in
  /// the shape `_app_message` sends.
  http.Response stored(Map<String, dynamic> message) => http.Response(
      json.encode({'message': message}), 200,
      headers: {'content-type': 'application/json; charset=utf-8'});

  /// The whole conversation seam: the load, the pictures and the post, from
  /// the one client, so [calls] is the whole story of what left the page.
  ///
  /// [upload] answers the nth picture, counting from 1; the default hands
  /// back a token named after it, so the tokens a message carries say which
  /// upload won them.
  void serveChat(
    String body, {
    FutureOr<http.Response> Function(int nth)? upload,
    FutureOr<http.Response> Function()? post,
  }) {
    SupportService.client = MockClient((req) async {
      sent.add(req);
      if (req.method == 'GET') {
        calls.add('thread');
        return http.Response(body, 200,
            headers: {'content-type': 'application/json; charset=utf-8'});
      }
      if (req.url.path.endsWith('/api/app/support/files')) {
        uploads.add(req);
        calls.add('upload');
        return upload == null
            ? uploaded('tok-${uploads.length}')
            : await upload(uploads.length);
      }
      posts.add(req);
      calls.add('post');
      return post == null
          ? stored(message('srv-1', 'Thanks, we have it.', mine: true))
          : await post();
    });
  }

  Map<String, dynamic> bodyOf(http.Request req) =>
      json.decode(req.body) as Map<String, dynamic>;

  /// The tokens a message named, in order, or null when it named none.
  List<String>? tokensOf(http.Request req) =>
      (bodyOf(req)['file_tokens'] as List?)?.cast<String>();

  /// Send, found by the icon it carries rather than by position: while it is
  /// busy it draws a spinner instead of that icon, so a finder that went
  /// through the [Icon] could not see the one state this page most has to be
  /// asked about.
  final sendButton = find.byWidgetPredicate(
      (w) => w is SoftIconButton && w.icon == Icons.send_rounded,
      skipOffstage: false,
      description: 'the composer\u2019s Send');

  final attachButton = find.byWidgetPredicate(
      (w) =>
          w is SoftIconButton && w.icon == Icons.add_photo_alternate_outlined,
      description: 'the composer\u2019s attach control');

  /// What Send will do if pressed. Asserting this rather than the absence of
  /// a post is the difference between a button that is disabled and a tap
  /// that merely failed to land on it.
  VoidCallback? sendAction(WidgetTester tester) =>
      tester.widget<SoftIconButton>(sendButton).onPressed;

  /// The composer's field, which is the only one on this page. Built with
  /// `skipOffstage: false`, like [sendButton] above: the absence assertions
  /// below are what the composer-state decision rests on, and a finder that
  /// skips what is offstage cannot tell a widget that is not in the tree from
  /// one that is merely behind a route.
  final draftField = find.byType(TextField, skipOffstage: false);

  /// The pictures on the strip. Each is drawn from the bytes in hand, which
  /// is what makes it a [MemoryImage] rather than one of the thread's own
  /// [CaseImage] tiles.
  Finder strip() => find.byWidgetPredicate(
      (w) => w is Image && w.image is MemoryImage,
      description: 'a picked picture');

  /// The gallery hands back [files], whatever it was asked for: pickers do
  /// ignore the limit, which is the whole reason the page re-checks.
  late List<int> limits;
  void serveGallery(List<Uint8List> files) {
    limits = [];
    multiPickSeam = ({required int limit}) async {
      limits.add(limit);
      return [for (final bytes in files) XFile.fromData(bytes)];
    };
  }

  /// The camera hands back [bytes], or nothing when [bytes] is null.
  void serveCamera(Uint8List? bytes) {
    PhotoCrop.pickSeam =
        ({required ImageSource source}) async => XFile('/camera/shot.jpg');
    PhotoCrop.cropSeam = ({
      required String sourcePath,
      int? maxWidth,
      int? maxHeight,
      CropAspectRatio? aspectRatio,
      ImageCompressFormat compressFormat = ImageCompressFormat.jpg,
      int compressQuality = 90,
      List<PlatformUiSettings>? uiSettings,
    }) async =>
        bytes == null ? null : _InMemoryCrop(bytes);
  }

  /// Open the chooser and take [from] -- 'Choose from gallery' or 'Take a
  /// photo'. The popover's own animation has to settle: flutter_test will not
  /// end a test still holding its timer.
  Future<void> attach(WidgetTester tester, String from) async {
    await tester.tap(attachButton);
    await tester.pumpAndSettle();
    expect(find.byType(BottomSheet), findsNothing,
        reason: 'the house rule: a popover, never a sheet');
    await tester.tap(find.text(from));
    await tester.pumpAndSettle();
  }

  /// Let a send's awaits run on while it is still in flight.
  ///
  /// Not `pumpAndSettle`, for the reason photo_report_page_test.dart gives
  /// beside the same helper: Send spins for as long as the post is out, so
  /// settling would pump until the upload's own 60-second deadline
  /// (support_service.dart:345) fell due inside the fake clock and the held
  /// picture failed of thirst -- with the offline line on screen to prove it.
  Future<void> runSend(WidgetTester tester) async {
    for (var frame = 0; frame < 8; frame++) {
      await tester.pump();
    }
  }

  /// Write [text] and press Send.
  Future<void> write(WidgetTester tester, String text) async {
    await tester.enterText(draftField, text);
    await tester.pump();
  }

  final somePng = Uint8List.fromList(png);

  testWidgets('a message with one picture posts one token, the picture first',
      (tester) async {
    // The order is the whole rule: the server can only claim a token that
    // already exists, so a message posted first would arrive saying it
    // carries a picture the server never got.
    serveChat(thread([message('k1', 'How can we help?')]));
    serveGallery([somePng]);

    await open(tester);
    await attach(tester, 'Choose from gallery');
    await write(tester, 'Here is the photo');
    await tester.tap(sendButton);
    await tester.pumpAndSettle();

    expect(calls, ['thread', 'upload', 'post']);
    expect(tokensOf(posts.single), ['tok-1'],
        reason: 'one picture is one token, named once');
    expect(bodyOf(posts.single)['text'], 'Here is the photo');
    expect(limits.single, kSupportFilesPerMessage,
        reason: 'the gallery is asked for what is left');
  });

  testWidgets('a message with no picture posts no upload and no token',
      (tester) async {
    serveChat(thread([message('k1', 'How can we help?')]));

    await open(tester);
    await write(tester, 'Nothing to show, just asking');
    await tester.tap(sendButton);
    await tester.pumpAndSettle();

    expect(uploads, isEmpty);
    expect(bodyOf(posts.single).containsKey('file_tokens'), isFalse,
        reason: 'no pictures is a field left out, not an empty list');
  });

  testWidgets("the bubble that appears is the server's message, not the draft",
      (tester) async {
    // A key no draft could have invented, and words that are not the ones
    // typed: the key is what the list is keyed by and what a re-fetch dedupes
    // against, and `created_at` is the server's stamp. A bubble built here
    // would carry a key nothing dedupes and whatever the phone thinks the
    // time is.
    serveChat(
      thread([message('k1', 'How can we help?')]),
      post: () => stored(message('srv-9f2a', 'Stored as the server has it',
          mine: true, stamp: '2026-12-14T08:30:00')),
    );

    await open(tester);
    await write(tester, 'my photo was taken down');
    await tester.tap(sendButton);
    await tester.pumpAndSettle();

    expect(find.byKey(const ValueKey('srv-9f2a')), findsOneWidget,
        reason: "the server's own key, which the draft never had");
    expect(find.text('Stored as the server has it'), findsOneWidget);
    expect(find.text('my photo was taken down'), findsNothing,
        reason: 'the draft is not the message; the stored one is');
    expect(find.text('How can we help?'), findsOneWidget,
        reason: 'and the thread it joined is still there');
  });

  testWidgets('what was sent leaves the field and the strip', (tester) async {
    serveChat(thread([message('k1', 'How can we help?')]));
    serveGallery([somePng]);

    await open(tester);
    await attach(tester, 'Choose from gallery');
    await write(tester, 'Here is the photo');
    await tester.tap(sendButton);
    await tester.pumpAndSettle();

    expect(tester.widget<TextField>(draftField).controller!.text, isEmpty);
    expect(strip(), findsNothing,
        reason: 'those pictures are in the thread now, not waiting to go');
    expect(sendAction(tester), isNull,
        reason: 'and there is nothing left to send');
  });

  testWidgets('a fourth picture is refused, and the strip still holds three',
      (tester) async {
    // SUPPORT_FILES_PER_MESSAGE = 3 (backend/main.py:7808): the server takes
    // the first three, so a fourth on the strip would be a picture the
    // traveller believes they sent.
    serveChat(thread([message('k1', 'How can we help?')]));
    serveGallery([somePng, somePng, somePng, somePng]);

    await open(tester);
    await attach(tester, 'Choose from gallery');

    expect(strip(), findsNWidgets(3));
    expect(
        find.text('A message carries 3 pictures, so the first 3 were kept.'),
        findsOneWidget);
    expect(tester.widget<SoftIconButton>(attachButton).onPressed, isNull,
        reason: 'a full strip takes no taps');
    expect(find.text('3 pictures is all one message carries.'), findsOneWidget,
        reason: 'and a control that takes no taps has to say why');
  });

  testWidgets('a picture over the limit is left out, the others go in',
      (tester) async {
    // CASE_FILE_MAX_BYTES = 10 MB (backend/main.py:364), said here beside the
    // ones that went in rather than as a 400 against a finished message.
    serveChat(thread([message('k1', 'How can we help?')]));
    serveGallery([somePng, Uint8List(kCaseFileMaxBytes + 1), somePng]);

    await open(tester);
    await attach(tester, 'Choose from gallery');

    expect(strip(), findsNWidgets(2), reason: 'its siblings still went in');
    expect(find.text('One picture was over 10 MB, so it was left out.'),
        findsOneWidget);
  });

  testWidgets('the camera is offered too, and adds exactly one',
      (tester) async {
    serveChat(thread([message('k1', 'How can we help?')]));
    serveCamera(somePng);

    await open(tester);
    await attach(tester, 'Take a photo');

    expect(strip(), findsOneWidget);
    expect(sendAction(tester), isNotNull,
        reason: 'a picture alone is a message worth sending');
  });

  testWidgets('a draft of nothing but spaces does not light Send up',
      (tester) async {
    // The server strips before it judges: `sanitize_text(...).strip()` and
    // then 400 "Message is empty" (backend/main.py:8060). A Send offered here
    // would earn exactly that 400.
    serveChat(thread([message('k1', 'How can we help?')]));

    await open(tester);
    expect(sendAction(tester), isNull, reason: 'an empty draft sends nothing');

    await write(tester, '      ');

    expect(sendAction(tester), isNull);
    expect(find.text('Write a message, or add a picture, to send it.'),
        findsOneWidget,
        reason: 'and the grey control says why it is grey');

    await write(tester, '  hello  ');

    expect(sendAction(tester), isNotNull,
        reason: 'there are words in there now');
  });

  testWidgets('the field stops at the cap the server enforces', (tester) async {
    // SUPPORT_MAX_LEN = 2000 (backend/main.py:7636). Past it the server
    // answers 400 rather than trimming, so the end of a long message would be
    // lost to it -- the field holds the line while it is still being written.
    serveChat(thread([message('k1', 'How can we help?')]));

    await open(tester);

    expect(tester.widget<TextField>(draftField).maxLength, kSupportMaxLen);
    expect(kSupportMaxLen, 2000);
  });

  testWidgets('Send takes no taps while a message is going up', (tester) async {
    final hold = Completer<http.Response>();
    serveChat(thread([message('k1', 'How can we help?')]),
        post: () => hold.future);

    await open(tester);
    await write(tester, 'Please take another look');
    await tester.tap(sendButton);
    await runSend(tester);

    expect(posts, hasLength(1));
    expect(sendAction(tester), isNull, reason: 'one message, one post');
    expect(tester.widget<SoftIconButton>(sendButton).busy, isTrue);
    expect(find.text('Sending your message…'), findsOneWidget);
    expect(tester.widget<TextField>(draftField).enabled, isFalse,
        reason: 'the words going up are not the ones to edit');

    hold.complete(stored(message('srv-1', 'Please take another look',
        mine: true)));
    await tester.pumpAndSettle();

    expect(posts, hasLength(1));
    expect(sendAction(tester), isNull, reason: 'and the field is empty again');
  });

  testWidgets('a picture that will not go up posts no message', (tester) async {
    serveChat(
      thread([message('k1', 'How can we help?')]),
      upload: (nth) async =>
          http.Response('{"detail":"That file is too big."}', 400,
              headers: {'content-type': 'application/json; charset=utf-8'}),
    );
    serveGallery([somePng]);

    await open(tester);
    await attach(tester, 'Choose from gallery');
    await write(tester, 'Here is the photo');
    await tester.tap(sendButton);
    await tester.pumpAndSettle();

    expect(posts, isEmpty,
        reason: 'a message sent now would claim a picture the server has not');
    expect(find.textContaining('Picture 1'), findsOneWidget);
    expect(find.textContaining('That file is too big.'), findsOneWidget);
    expect(strip(), findsOneWidget, reason: 'the picture is still theirs');
    expect(tester.widget<TextField>(draftField).controller!.text,
        'Here is the photo',
        reason: 'and so are the words: nothing here throws them away');
  });

  testWidgets('a limit that lifts keeps the draft and says to try again',
      (tester) async {
    // The rate limit the general thread and a case share: 15 in ten minutes,
    // 60 a day. A real outcome, not a theoretical one -- and one that lifts,
    // so pressing Send again is honest advice.
    serveChat(
      thread([message('k1', 'How can we help?')]),
      post: () => http.Response(
          json.encode({'detail': 'Too many messages. Try again in an hour.'}),
          429,
          headers: {'content-type': 'application/json; charset=utf-8'}),
    );

    await open(tester);
    await write(tester, 'Please take another look');
    await tester.tap(sendButton);
    await tester.pumpAndSettle();

    expect(find.textContaining("Your message wasn't sent."), findsOneWidget);
    expect(find.textContaining('Too many messages. Try again in an hour.'),
        findsOneWidget,
        reason: "in the server's own words");
    expect(tester.widget<TextField>(draftField).controller!.text,
        'Please take another look');
    expect(sendAction(tester), isNotNull,
        reason: 'the same message can go again when the limit lifts');
  });

  testWidgets('a settled refusal does not invite another press',
      (tester) async {
    serveChat(
      thread([message('k1', 'How can we help?')]),
      post: () => http.Response(
          json.encode({'detail': 'Conversation not found'}), 404,
          headers: {'content-type': 'application/json; charset=utf-8'}),
    );

    await open(tester);
    await write(tester, 'Please take another look');
    await tester.tap(sendButton);
    await tester.pumpAndSettle();

    expect(find.textContaining("Your message can't be sent."), findsOneWidget,
        reason: 'the same press would be refused the same way for ever');
    expect(find.textContaining("Your message wasn't sent."), findsNothing);
    expect(tester.widget<TextField>(draftField).controller!.text,
        'Please take another look',
        reason: 'the words are still the traveller\u2019s');
  });

  testWidgets('an empty conversation still has a composer', (tester) async {
    // The general thread starts empty, and starting it is what the composer
    // is for: an empty state with no way to write in it would be a dead end.
    serveChat(thread(const []));

    await open(tester);

    expect(find.text('No messages yet'), findsOneWidget);
    expect(sendButton, findsOneWidget);
  });

  testWidgets('a conversation that could not be opened has no composer',
      (tester) async {
    // Both shapes of failure, because neither has anything to write into: a
    // 404 draws the quiet empty state, and a composer under it would be a box
    // that can only answer 404 again -- with whatever was typed in it lost.
    SupportService.client = MockClient((req) async {
      sent.add(req);
      return http.Response(json.encode({'detail': 'Conversation not found'}),
          404,
          headers: {'content-type': 'application/json; charset=utf-8'});
    });

    await open(tester);

    expect(find.text("This conversation isn't available"), findsOneWidget);
    expect(sendButton, findsNothing);
    expect(draftField, findsNothing);
  });

  testWidgets('a dead zone has no composer either, only the way to try again',
      (tester) async {
    serveAfter(1, thread([message('k1', 'How can we help?')]));

    await open(tester);

    expect(find.text('Try again'), findsOneWidget,
        reason: 'the one control that can change the answer');
    expect(sendButton, findsNothing);
  });

  testWidgets('nothing can be written while the thread is still loading',
      (tester) async {
    final hold = Completer<http.Response>();
    SupportService.client = MockClient((req) async {
      sent.add(req);
      return hold.future;
    });

    await tester.pumpWidget(
        const MaterialApp(home: SupportChatPage(ref: 'general')));
    await tester.pump();

    expect(find.byType(CircularProgressIndicator), findsOneWidget);
    expect(sendButton, findsNothing,
        reason: 'until it answers we do not know this is theirs to write in');

    hold.complete(http.Response(
        thread([message('k1', 'How can we help?')]), 200,
        headers: {'content-type': 'application/json; charset=utf-8'}));
    await tester.pumpAndSettle();

    expect(sendButton, findsOneWidget, reason: 'and then it is there');
  });

  // ── What was done to the owner, and their appeal ──────────────────────────
  //
  // Only an owner's conversation carries an action at all, and this is the
  // most serious thing the page says: what was done to them, in the words
  // written for them, and -- once -- the way to answer it. Three things are
  // pinned hardest. Every kind the server can issue has words a person can
  // read, because the admin panel has already shipped the other outcome: it
  // knew four of the five and printed `undefined` for `photos_restricted`.
  // Appeal and a filed appeal's status are never both on screen, because
  // `can_appeal` IS "no appeal exists yet" and a second Appeal can only earn
  // a 409. And the filed state is re-read from the server rather than
  // written in here, so the day an appeal is triaged to anything but "Open"
  // the card says what actually happened.

  /// An owner's case thread with an action in force on it. Every field a test
  /// below turns is a named argument, and the default is the one shape
  /// today's server sends most: a live restriction, its reason written for
  /// the owner, no end, and no appeal yet.
  String ownerThread(
    List<Map<String, dynamic>> messages, {
    String kind = 'photos_restricted',
    String? reason = 'Your photo showed another traveller close up.',
    String? expiresAt,
    bool canAppeal = true,
    String? appealStatus,
  }) =>
      caseThread(messages, role: 'owner', action: {
        'kind': kind,
        'reason': reason,
        'expires_at': expiresAt,
        'can_appeal': canAppeal,
        'appeal_status': appealStatus,
      });

  /// The same thread with the action already appealed -- which is one state,
  /// not two: `_owner_action` (backend/main.py:7956) sends
  /// `can_appeal: appeal is None` and sets `appeal_status` from the same row.
  String appealedThread(List<Map<String, dynamic>> messages,
          {String status = 'Open'}) =>
      ownerThread(messages, canAppeal: false, appealStatus: status);

  /// A 200 carrying [body], the way the real seam answers.
  http.Response ok(String body) => http.Response(body, 200,
      headers: {'content-type': 'application/json; charset=utf-8'});

  /// A refusal in the server's own words.
  http.Response refused(int status, String detail) => http.Response(
      json.encode({'detail': detail}), status,
      headers: {'content-type': 'application/json; charset=utf-8'});

  /// The appeal seam: [body] for the thread, then the post, then [after] for
  /// every thread asked for once the post has been made.
  ///
  /// [after] is what makes the re-read testable. The card's filed state can
  /// only come from a fetch -- `SupportService.appeal` answers `void` -- so a
  /// page that wrote the state in locally would show the appeal WITHOUT this
  /// second body, and one that re-reads can only ever show what is in it.
  void serveAppeal(
    String body, {
    String? after,
    FutureOr<http.Response> Function()? post,
  }) {
    var posted = false;
    SupportService.client = MockClient((req) async {
      sent.add(req);
      if (req.method == 'GET') {
        calls.add('thread');
        return ok(posted && after != null ? after : body);
      }
      posts.add(req);
      calls.add('post');
      posted = true;
      // What the route really answers, and what the page must not build the
      // card from: a status the screen never reads.
      return post == null ? ok(json.encode({'status': 'Open'})) : await post();
    });
  }

  /// The appeal card's own field, told apart from the composer's by the cap
  /// it carries: two [TextField]s are on screen while the card is open, and
  /// `find.byType` could not say which one a test was writing in.
  final appealField = find.byWidgetPredicate(
      (w) => w is TextField && w.maxLength == kAppealMaxChars,
      description: 'the appeal card\u2019s field');

  final appealRow = find.widgetWithText(SoftListRow, 'Appeal');
  final sendAppeal = find.widgetWithText(SoftButton, 'Send appeal');

  /// What Send appeal will do if pressed -- the difference between a button
  /// that is disabled and a tap that merely missed.
  VoidCallback? appealAction(WidgetTester tester) =>
      tester.widget<SoftButton>(sendAppeal).onPressed;

  /// The pill carrying [label], scoped to the case card: there are two or
  /// more [SoftPill]s on a case thread, so a bare `find.byType` would be
  /// asking about whichever came first.
  Finder pill(String label) =>
      find.byWidgetPredicate((w) => w is SoftPill && w.label == label);

  /// Open the appeal card out of the Appeal row. Its animation has to settle:
  /// flutter_test will not end a test still holding the route's timer.
  Future<void> openAppeal(WidgetTester tester) async {
    await tester.tap(appealRow);
    await tester.pumpAndSettle();
    expect(find.byType(BottomSheet), findsNothing,
        reason: 'the house rule: a popover, never a sheet');
    expect(appealField, findsOneWidget,
        reason: 'the route needs the words, so there is somewhere to write');
  }

  /// Write [text] into the appeal card.
  Future<void> writeAppeal(WidgetTester tester, String text) async {
    await tester.enterText(appealField, text);
    await tester.pump();
  }

  testWidgets('an owner is told what was done and why', (tester) async {
    serve(ownerThread([message('k1', 'We have looked at your photo.')]));

    await open(tester, ref: caseRef);

    expect(find.text('Photo uploads are restricted'), findsOneWidget);
    expect(
        find.textContaining('Your photo showed another traveller close up.'),
        findsOneWidget,
        reason: 'the reason as it was written for them, not an internal note');
    expect(find.textContaining('photos_restricted'), findsNothing,
        reason: 'the key is our word for it, never theirs');
    // Part of the card, above the thread: what happened to the account is
    // chrome, not a message that scrolls away.
    expect(
        tester.getBottomLeft(find.text('Photo uploads are restricted')).dy,
        lessThan(tester
            .getTopLeft(find.text('We have looked at your photo.'))
            .dy));
  });

  testWidgets('every kind the server can issue has words a person can read',
      (tester) async {
    // ACTION_KINDS, all five (backend/main.py:20226). The admin panel listed
    // four and rendered `undefined` for the fifth; the same gap here would
    // leave an owner reading a blank line where their standing should be.
    const labels = {
      'warning': 'A warning on your account',
      'nearby_restricted': 'Nearby is restricted',
      'connect_restricted': 'Connect is restricted',
      'suspended': 'Your account is suspended',
      'photos_restricted': 'Photo uploads are restricted',
    };
    expect(labels, hasLength(5));

    for (final entry in labels.entries) {
      serve(ownerThread([message('k1', 'We have looked at your photo.')],
          kind: entry.key));

      // Cleared between kinds: pumping the same MaterialApp again updates the
      // page in place, and `initState` -- which is the only thing that loads
      // the thread -- would never run a second time. Every iteration after
      // the first would then be asking about the first kind's card.
      await tester.pumpWidget(const SizedBox.shrink());
      await open(tester, ref: caseRef);

      expect(find.text(entry.value), findsOneWidget,
          reason: '${entry.key} has to say something');
      // Exactly, not as a substring: "warning" lives inside the words
      // written for `warning`, and what this is asking is whether the raw
      // key was printed AS the label.
      expect(find.text(entry.key), findsNothing,
          reason: 'and it is never the key itself');
      expect(find.text('Action on your account'), findsNothing,
          reason: 'a kind we DO know is named, not shrugged at');
    }
  });

  testWidgets('a kind this build does not know is named, never blank',
      (tester) async {
    // A sixth kind, from a server newer than this build. Printing the key
    // would put our word in front of a traveller; printing nothing would drop
    // the most serious line on the page. The reason under it still carries
    // what actually happened.
    serve(ownerThread([message('k1', 'We have looked at your photo.')],
        kind: 'shadow_restricted', reason: 'Posting is paused for a week.'));

    await open(tester, ref: caseRef);

    expect(find.text('Action on your account'), findsOneWidget);
    expect(find.textContaining('shadow_restricted'), findsNothing);
    expect(find.textContaining('Posting is paused for a week.'), findsOneWidget,
        reason: 'the reason is the part written for them, and it still shows');
  });

  testWidgets('an action with no end says nothing about when it ends',
      (tester) async {
    // `_live_actions_of` selects `expires_at IS NULL OR expires_at > now`, so
    // a null is an action with NO end -- never one already over. Reading it
    // as expired is the unmeasured-as-zero mistake; "forever" would overclaim
    // a restriction an admin can lift at any time.
    serve(ownerThread([message('k1', 'We have looked at your photo.')]));

    await open(tester, ref: caseRef);

    expect(find.textContaining('Until'), findsNothing);
    expect(find.textContaining('expired'), findsNothing);
    expect(find.text('Photo uploads are restricted'), findsOneWidget,
        reason: 'the rest of the row is unharmed');
  });

  testWidgets("an ending the server sent is shown on the traveller's clock",
      (tester) async {
    // Raw, like every other server stamp: the backend writes UTC with no zone
    // marker, so it goes through ServerTime or the day shifts.
    serve(ownerThread([message('k1', 'We have looked at your photo.')],
        expiresAt: '2026-12-20T09:00:00'));

    await open(tester, ref: caseRef);

    expect(find.textContaining('Until 20 Dec'), findsOneWidget);
  });

  testWidgets('Appeal is offered once, and only while it can be filed',
      (tester) async {
    serve(ownerThread([message('k1', 'We have looked at your photo.')]));

    await open(tester, ref: caseRef);

    expect(appealRow, findsOneWidget);
    expect(find.text('Tell us why you think this is wrong.'), findsOneWidget,
        reason: 'what the row will do, before it is pressed');
    expect(find.text('Your appeal'), findsNothing,
        reason: 'nothing has been filed, so there is no status to show');
  });

  testWidgets('an appeal already filed shows its status, and no second Appeal',
      (tester) async {
    serve(appealedThread([message('k1', 'We have looked at your photo.')],
        status: 'Under review'));

    await open(tester, ref: caseRef);

    expect(find.text('Your appeal'), findsOneWidget);
    expect(pill('Under review'), findsOneWidget,
        reason: 'the status as the server sent it');
    expect(appealRow, findsNothing,
        reason: 'a second appeal could only ever earn a 409');
    expect(find.text('Tell us why you think this is wrong.'), findsNothing);
  });

  testWidgets('an appeal with no status still closes the Appeal',
      (tester) async {
    // Not a shape today's server sends -- `can_appeal` and `appeal_status`
    // come off the same row (`_owner_action`, backend/main.py:7956) -- and
    // written down because the two are only two readings of one fact while
    // the server says so. `can_appeal: false` is the fact that matters: an
    // appeal exists, so there is nothing here to file, whether or not we were
    // told what became of it. A card that read the status instead would offer
    // Appeal again and earn the 409.
    serve(ownerThread([message('k1', 'We have looked at your photo.')],
        canAppeal: false));

    await open(tester, ref: caseRef);

    expect(find.text('Your appeal'), findsOneWidget);
    expect(appealRow, findsNothing);
    expect(
        find.descendant(
            of: find.byType(SoftGroup), matching: find.byType(SoftPill)),
        findsOneWidget,
        reason: "the case's own status, and no empty pill beside it");
  });

  testWidgets('a written appeal is posted to the appeal route',
      (tester) async {
    serveAppeal(ownerThread([message('k1', 'We have looked at your photo.')]),
        after: appealedThread([message('k1', 'We have looked at your photo.')]));

    await open(tester, ref: caseRef);
    await openAppeal(tester);
    await writeAppeal(tester, '  That is my own reflection in the window.  ');
    await tester.tap(sendAppeal);
    await tester.pumpAndSettle();

    expect(calls, ['thread', 'post', 'thread'],
        reason: 'written, posted, and then the card re-read');
    expect(posts.single.url,
        Uri.parse('${ApiConfig.baseUrl}/api/app/support/conversations/'
            '$caseRef/appeal'));
    expect(bodyOf(posts.single)['text'],
        'That is my own reflection in the window.',
        reason: 'trimmed, exactly as the server strips before judging it');
  });

  testWidgets('an appeal of nothing but spaces cannot be sent', (tester) async {
    // The server strips and then answers 422 "Write up to 1000 characters."
    // (backend/main.py:8104). A Send offered here would earn exactly that.
    serveAppeal(ownerThread([message('k1', 'We have looked at your photo.')]));

    await open(tester, ref: caseRef);
    await openAppeal(tester);

    expect(appealAction(tester), isNull, reason: 'nothing written yet');
    expect(find.text('Write your appeal to send it.'), findsOneWidget,
        reason: 'and the grey button says why it is grey');

    await writeAppeal(tester, '      ');

    expect(appealAction(tester), isNull);

    await writeAppeal(tester, '  I was not there.  ');

    expect(appealAction(tester), isNotNull,
        reason: 'there are words in there now');

    // The card is popped and the clock run out before the test ends:
    // flutter_test refuses to finish on a route still holding its timer.
    await tester.tap(find.byTooltip('Close'));
    await tester.pumpAndSettle();
    expect(posts, isEmpty, reason: 'nothing was ever sent');
  });

  testWidgets('the appeal field stops at the cap the server enforces',
      (tester) async {
    serveAppeal(ownerThread([message('k1', 'We have looked at your photo.')]));

    await open(tester, ref: caseRef);
    await openAppeal(tester);

    expect(tester.widget<TextField>(appealField).maxLength, kAppealMaxChars);
    expect(kAppealMaxChars, 1000, reason: 'APPEAL_MAX_CHARS');

    await tester.tap(find.byTooltip('Close'));
    await tester.pumpAndSettle();
  });

  testWidgets('a poll that left before the appeal cannot put Appeal back',
      (tester) async {
    // The guard on _poll stops a poll STARTING beside an appeal; it can do
    // nothing about one already in the air. That one answers with the header
    // as it was before the appeal existed, and _merged takes the
    // conversation whole -- so without a check on which reading it belongs
    // to, it reinstates Appeal over an appeal already with us.
    final held = Completer<http.Response>();
    var gets = 0;
    SupportService.client = MockClient((req) async {
      sent.add(req);
      if (req.method != 'GET') {
        posts.add(req);
        return ok(json.encode({'status': 'Open'}));
      }
      gets++;
      final body = ownerThread([message('k1', 'We have looked at your photo.')]);
      // 1: the page's own first read. 2: the poll, held open across the
      // appeal. 3: the re-read the appeal ends in, which has the news.
      if (gets == 1) return ok(body);
      if (gets == 2) return held.future;
      return ok(appealedThread([message('k1', 'We have looked at your photo.')]));
    });

    await open(tester, ref: caseRef);
    // `tick` itself is declared further down this file, so the poll period
    // is pumped here by hand: ten seconds, then frames enough for the GET to
    // leave. Never `pumpAndSettle`, which would run the clock on through
    // every poll the deadline allows.
    await tester.pump(const Duration(seconds: 10));
    for (var frame = 0; frame < 8; frame++) {
      await tester.pump();
    }
    expect(gets, 2, reason: 'it is in the air before the appeal is written');

    await openAppeal(tester);
    await writeAppeal(tester, 'I was not there.');
    await tester.tap(sendAppeal);
    await tester.pumpAndSettle();
    expect(appealRow, findsNothing, reason: 'the re-read says it is filed');

    // Now the older answer lands.
    held.complete(ok(ownerThread([message('k1', 'We have looked at your photo.')])));
    await tester.pump();
    await tester.pump();

    expect(appealRow, findsNothing,
        reason: 'an answer older than the filing cannot undo it');
    expect(find.text('Your appeal'), findsOneWidget);
  });

  testWidgets('a 409 is the already-appealed state, not an error',
      (tester) async {
    // Both answers mean one thing: an appeal exists. The screen was simply
    // out of date, so it is brought up to date rather than shouted at.
    serveAppeal(
      ownerThread([message('k1', 'We have looked at your photo.')]),
      after: appealedThread([message('k1', 'We have looked at your photo.')]),
      post: () => refused(409, "You've already appealed this."),
    );

    await open(tester, ref: caseRef);
    await openAppeal(tester);
    await writeAppeal(tester, 'I was not there.');
    await tester.tap(sendAppeal);
    await tester.pumpAndSettle();

    expect(find.text('Your appeal'), findsOneWidget,
        reason: 'the card now says what the server says');
    expect(appealRow, findsNothing);
    expect(find.text("You've already appealed this."), findsOneWidget,
        reason: "in the server's own words");
    expect(find.textContaining("Your appeal wasn't sent."), findsNothing,
        reason: 'it was not lost; it is already with us');
    expect(find.textContaining("Your appeal can't be sent."), findsNothing);
    expect(calls, ['thread', 'post', 'thread']);
  });

  testWidgets('a 404 means the card is out of date, and it is re-read',
      (tester) async {
    // "Nothing to appeal": the action is no longer in force. Nothing on this
    // card is true any more, so it is fetched again rather than patched.
    serveAppeal(
      ownerThread([message('k1', 'We have looked at your photo.')]),
      after: caseThread([message('k1', 'We have looked at your photo.')],
          role: 'owner'),
      post: () => refused(404, 'Nothing to appeal'),
    );

    await open(tester, ref: caseRef);
    await openAppeal(tester);
    await writeAppeal(tester, 'I was not there.');
    await tester.tap(sendAppeal);
    await tester.pumpAndSettle();

    expect(calls, ['thread', 'post', 'thread']);
    expect(find.text('Nothing to appeal'), findsOneWidget);
    expect(find.text('Photo uploads are restricted'), findsNothing,
        reason: 'the server no longer sends an action, so none is drawn');
    expect(appealRow, findsNothing);
    expect(find.text('GY-7F3K2M'), findsOneWidget,
        reason: 'the rest of the case is still the case');
  });

  testWidgets('a 422 is about the text, and claims nothing about the card',
      (tester) async {
    // The one refusal that does NOT mean the screen is stale: the page is
    // fine and the words are not. Nothing is re-read, and Appeal stays.
    serveAppeal(
      ownerThread([message('k1', 'We have looked at your photo.')]),
      after: appealedThread([message('k1', 'We have looked at your photo.')]),
      post: () => refused(422, 'Write up to 1000 characters.'),
    );

    await open(tester, ref: caseRef);
    await openAppeal(tester);
    await writeAppeal(tester, 'I was not there.');
    await tester.tap(sendAppeal);
    await tester.pumpAndSettle();

    expect(
        find.text("Your appeal can't be sent. Write up to 1000 characters."),
        findsOneWidget,
        reason: "the server's own words, as a refusal of this text");
    expect(calls, ['thread', 'post'],
        reason: 'nothing was re-read, because nothing here is out of date');
    expect(appealRow, findsOneWidget, reason: 'and the appeal is still theirs');
    expect(find.text('Your appeal'), findsNothing,
        reason: 'no appeal was filed, so no status is invented for one');
  });

  testWidgets('the filed state is the server\u2019s, never "Open" from here',
      (tester) async {
    // `SupportService.appeal` answers void and the route's own `{"status":
    // "Open"}` is discarded, so the card can only learn the state by asking
    // again. Writing 'Open' in here would match today's route exactly and be
    // wrong the first time an appeal is triaged on arrival.
    serveAppeal(
      ownerThread([message('k1', 'We have looked at your photo.')]),
      after: appealedThread([message('k1', 'We have looked at your photo.')],
          status: 'With the safety team'),
    );

    await open(tester, ref: caseRef);
    await openAppeal(tester);
    await writeAppeal(tester, 'I was not there.');
    await tester.tap(sendAppeal);
    await tester.pumpAndSettle();

    expect(pill('With the safety team'), findsOneWidget);
    expect(pill('Open'), findsNothing,
        reason: 'the status on screen came from the fetch, not from here');
    expect(appealRow, findsNothing);
  });

  testWidgets('while an appeal is going up the row says so', (tester) async {
    final hold = Completer<http.Response>();
    serveAppeal(ownerThread([message('k1', 'We have looked at your photo.')]),
        post: () => hold.future);

    await open(tester, ref: caseRef);
    await openAppeal(tester);
    await writeAppeal(tester, 'I was not there.');
    await tester.tap(sendAppeal);
    // Not pumpAndSettle: the post is still out, and settling would pump until
    // its own deadline fell due inside the fake clock.
    await runSend(tester);

    expect(find.text('Sending your appeal\u2026'), findsOneWidget,
        reason: 'a row that goes quiet under the finger reads as broken');
    expect(tester.widget<SoftListRow>(appealRow).enabled, isFalse,
        reason: 'and it takes no second tap while the first is out');

    hold.complete(ok(json.encode({'status': 'Open'})));
    await tester.pumpAndSettle();
  });

  testWidgets('a reporter is shown no action, and offered no appeal',
      (tester) async {
    // `_case_header` adds the key only for an owner, so a reporter's card is
    // built from a map with no `action` in it at all -- exactly as it was
    // before any of this.
    serve(caseThread([message('k1', 'Thank you for telling us.')]));

    await open(tester, ref: caseRef);

    expect(appealRow, findsNothing);
    expect(find.text('Your appeal'), findsNothing);
    expect(find.text('Action on your account'), findsNothing);
    expect(find.text('Photo uploads are restricted'), findsNothing);
    expect(find.byIcon(Icons.shield_outlined), findsNothing);
    expect(find.text('GY-7F3K2M'), findsOneWidget,
        reason: 'the card is still the case card it always was');
  });

  // ── Live while on screen ───────────────────────────────────────────────────
  //
  // A support thread is the one screen in the app whose other half somebody
  // is typing right now, so it re-reads itself every ten seconds while it is
  // on screen. Everything pinned below is about what that refresh must NOT
  // do, because each of those is a way of taking something away from the
  // traveller to replace it with less:
  //
  //  * it must not blink -- no spinner, because nobody asked for one;
  //  * it must not turn a working page into "Try again" when one request
  //    times out, which is the house's "network failure as fact" shape;
  //  * it must not lose a message the traveller has just sent, which a
  //    wholesale replacement does whenever the poll's request left first;
  //  * it must not paint the same message twice, which is a thread that
  //    looks wrong for good;
  //  * and it must stop -- with the app behind something else, and with the
  //    page popped. The second is why the poller is held in a field and
  //    disposed: a WidgetsBinding observer left behind outlives the page.

  /// How often the page re-reads itself. A copy of the page's own private
  /// constant on purpose: a test that imported it could not notice the day
  /// the period changed, and the whole claim here is six reads a minute.
  const pollPeriod = Duration(seconds: 10);

  /// Let one period pass, then let the read it starts run to its answer.
  ///
  /// Not `pumpAndSettle` for the reason [runSend] gives, and doubly so here:
  /// settling pumps the fake clock forward until nothing is scheduled, which
  /// with a ten-second timer is as many polls as the deadline allows.
  Future<void> tick(WidgetTester tester) async {
    await tester.pump(pollPeriod);
    for (var frame = 0; frame < 8; frame++) {
      await tester.pump();
    }
  }

  /// Answer the nth read from [bodies], and go on answering the last one once
  /// they run out -- so a test says what changes between two reads and does
  /// not have to say how many more follow.
  void serveReads(List<String> bodies) {
    SupportService.client = MockClient((req) async {
      sent.add(req);
      final nth = sent.length - 1;
      return ok(bodies[nth < bodies.length ? nth : bodies.length - 1]);
    });
  }

  /// [serveReads] with the composer's own two routes behind it, so one test
  /// can both write a message and let a poll land while it is being written.
  void serveChatReads(List<String> bodies) {
    SupportService.client = MockClient((req) async {
      sent.add(req);
      if (req.method == 'GET') {
        final nth = sent.where((r) => r.method == 'GET').length - 1;
        return ok(bodies[nth < bodies.length ? nth : bodies.length - 1]);
      }
      if (req.url.path.endsWith('/api/app/support/files')) {
        uploads.add(req);
        return uploaded('tok-${uploads.length}');
      }
      posts.add(req);
      return stored(message('srv-1', 'Thanks, we have it.', mine: true));
    });
  }

  /// Every read of the conversation, which on this page is every GET.
  int reads() => sent.where((r) => r.method == 'GET').length;

  /// Put the app behind something else, and bring it back. Through `hidden`
  /// in both directions, because `inactive` alone is a system prompt over a
  /// page that is still on screen and the poller deliberately keeps ticking
  /// through that one.
  void background(WidgetTester tester) {
    for (final state in [
      AppLifecycleState.inactive,
      AppLifecycleState.hidden,
      AppLifecycleState.paused,
    ]) {
      tester.binding.handleAppLifecycleStateChanged(state);
    }
  }

  void foreground(WidgetTester tester) {
    for (final state in [
      AppLifecycleState.hidden,
      AppLifecycleState.inactive,
      AppLifecycleState.resumed,
    ]) {
      tester.binding.handleAppLifecycleStateChanged(state);
    }
  }

  testWidgets('ten seconds on screen is one more read, and nothing else',
      (tester) async {
    serveReads([thread([message('k1', 'How can we help?')])]);

    await open(tester);
    expect(reads(), 1, reason: 'the page loaded itself and nothing more');

    await tick(tester);

    expect(reads(), 2, reason: 'one period, one read');
    expect(find.byType(CircularProgressIndicator), findsNothing,
        reason: 'nobody asked for this read, so nothing may spin for it');
    expect(find.text('How can we help?'), findsOneWidget);
    expect(sendButton, findsOneWidget,
        reason: 'and the composer is where it was');
  });

  testWidgets('a reply written while they are reading arrives on its own',
      (tester) async {
    serveReads([
      thread([message('k1', 'How can we help?')]),
      thread([
        message('k1', 'How can we help?'),
        message('k2', 'We have put your photo back.',
            stamp: '2026-12-13T10:05:00'),
      ]),
    ]);

    await open(tester);
    expect(find.text('We have put your photo back.'), findsNothing);

    await tick(tester);

    expect(find.text('We have put your photo back.'), findsOneWidget);
    expect(
        tester.getTopLeft(find.text('How can we help?')).dy,
        lessThan(
            tester.getTopLeft(find.text('We have put your photo back.')).dy),
        reason: 'the newer message belongs under the older one');
  });

  testWidgets('a message the page already has is not painted twice',
      (tester) async {
    // The same key in both answers, which is every message in every poll:
    // appending what comes back would double the whole thread every ten
    // seconds.
    serveReads([thread([message('k1', 'How can we help?')])]);

    await open(tester);
    await tick(tester);

    expect(find.text('How can we help?'), findsOneWidget);
    expect(find.byKey(const ValueKey('k1')), findsOneWidget);
  });

  testWidgets("the server's copy of a key is the one kept", (tester) async {
    // One key, two texts: the server has edited or redacted the message since
    // we read it. Of the two the server's is the record, so the change has to
    // reach the screen -- and only one of them may be on it.
    serveReads([
      thread([message('k1', 'Your photo showed a car number plate.')]),
      thread([message('k1', 'Your photo showed a vehicle registration.')]),
    ]);

    await open(tester);
    await tick(tester);

    expect(find.text('Your photo showed a vehicle registration.'),
        findsOneWidget);
    expect(find.text('Your photo showed a car number plate.'), findsNothing,
        reason: 'ours was the older reading of the same message');
  });

  testWidgets('a message sent while a poll was in flight survives its answer',
      (tester) async {
    // The shape a wholesale replacement loses: the poll's request left before
    // Send was pressed, so the answer it brings back cannot know about the
    // message -- and the traveller would watch their own words vanish and
    // come back ten seconds later, which reads as a send that failed.
    final hold = Completer<http.Response>();
    SupportService.client = MockClient((req) async {
      sent.add(req);
      if (req.method == 'GET') {
        return reads() == 1
            ? ok(thread([message('k1', 'How can we help?')]))
            : hold.future;
      }
      posts.add(req);
      return stored(message('srv-9f2a', 'My photo was taken down',
          mine: true, stamp: '2026-12-14T08:30:00'));
    });

    await open(tester);
    // The poll leaves first and is still out.
    await tester.pump(pollPeriod);
    expect(reads(), 2);

    await write(tester, 'My photo was taken down');
    await tester.tap(sendButton);
    await runSend(tester);
    expect(posts, hasLength(1));
    expect(find.text('My photo was taken down'), findsOneWidget);

    // And now the poll answers, from before the send.
    hold.complete(ok(thread([message('k1', 'How can we help?')])));
    await runSend(tester);

    expect(find.text('My photo was taken down'), findsOneWidget,
        reason: "the traveller's own message, which the answer never had");
    expect(find.byKey(const ValueKey('srv-9f2a')), findsOneWidget);
    expect(find.text('How can we help?'), findsOneWidget);
  });

  testWidgets('a poll that fails leaves the thread exactly as it was',
      (tester) async {
    // A failed poll is no news, never news. The page in front of the
    // traveller is already proof that this conversation opens, and one
    // request that did not come back is not evidence against it -- replacing
    // the thread with "Try again" would be the unmeasured read as zero, in a
    // lift, mid-sentence.
    SupportService.client = MockClient((req) async {
      sent.add(req);
      if (reads() > 1) throw const SocketException('no route to host');
      return ok(thread([message('k1', 'We have put your photo back.')]));
    });

    await open(tester);
    await tick(tester);

    expect(reads(), 2, reason: 'it did ask');
    expect(find.text('We have put your photo back.'), findsOneWidget,
        reason: 'and nothing it failed to learn may take this away');
    expect(find.text(SupportFailure.offlineMessage), findsNothing);
    expect(find.text('Try again'), findsNothing);
    expect(find.byType(CircularProgressIndicator), findsNothing);
    expect(sendButton, findsOneWidget,
        reason: 'still a conversation to write in');
  });

  testWidgets('nothing is read with the app behind something else',
      (tester) async {
    serveReads([thread([message('k1', 'How can we help?')])]);

    await open(tester);
    background(tester);
    await tick(tester);
    await tick(tester);

    expect(reads(), 1,
        reason: "a screen nobody is looking at is nobody's data to spend");

    foreground(tester);
    await tick(tester);

    expect(reads(), 2, reason: 'and it picks up again when they come back');
  });

  testWidgets('disposing the page stops the timer', (tester) async {
    // The recurring shape this whole page is one exception to: a timer armed
    // in initState and never cancelled. This route IS popped, so the proof is
    // in two halves -- no read after the page is gone, and flutter_test
    // refusing to end any test in this file at all while a timer is still
    // pending, which an undisposed poller would leave behind on every one of
    // them.
    serveReads([thread([message('k1', 'How can we help?')])]);

    await open(tester);
    await tester.pumpWidget(const MaterialApp(home: SizedBox.shrink()));
    await tester.pump();

    await tick(tester);
    await tick(tester);

    expect(reads(), 1, reason: 'the page is gone, and so is its refresh');
  });

  testWidgets('no second read is started while one is still out',
      (tester) async {
    // Ten seconds between reads and sixty before one gives up: without a
    // guard a dead zone stacks six readings of one thread on a connection
    // that is already not answering.
    final hold = Completer<http.Response>();
    SupportService.client = MockClient((req) async {
      sent.add(req);
      return reads() == 1
          ? ok(thread([message('k1', 'How can we help?')]))
          : hold.future;
    });

    await open(tester);
    await tick(tester);
    expect(reads(), 2, reason: 'the first poll is out');

    await tick(tester);
    await tick(tester);

    expect(reads(), 2, reason: 'and no second one is sent after it');

    hold.complete(ok(thread([message('k1', 'How can we help?')])));
    await tester.pumpAndSettle();
  });

  testWidgets('nothing is read while a message is going up', (tester) async {
    // A send is pictures and words on the same wire, and on the weak
    // connection that makes a send slow it is the one request worth the
    // bandwidth.
    final hold = Completer<http.Response>();
    serveChat(thread([message('k1', 'How can we help?')]),
        post: () => hold.future);

    await open(tester);
    await write(tester, 'Please take another look');
    await tester.tap(sendButton);
    await runSend(tester);

    await tick(tester);

    expect(reads(), 1, reason: 'the send has the wire until it answers');

    hold.complete(
        stored(message('srv-1', 'Please take another look', mine: true)));
    await tester.pumpAndSettle();
  });

  testWidgets('nothing is read while an appeal is going up', (tester) async {
    // [_appeal] ends in a re-read of its own, so a poll beside it is two
    // readings of the same card racing -- and the poll's left before the
    // appeal was filed, so half the time it would put Appeal back under an
    // appeal that is already with us.
    final hold = Completer<http.Response>();
    serveAppeal(ownerThread([message('k1', 'We have looked at your photo.')]),
        post: () => hold.future);

    await open(tester, ref: caseRef);
    await openAppeal(tester);
    await writeAppeal(tester, 'I was not there.');
    await tester.tap(sendAppeal);
    await runSend(tester);

    await tick(tester);

    expect(reads(), 1, reason: 'the appeal answers first, then it re-reads');

    hold.complete(ok(json.encode({'status': 'Open'})));
    await tester.pumpAndSettle();
  });

  testWidgets('nothing is read while the thread is being re-read',
      (tester) async {
    // A read is already out and its answer is the newer of the two, so a poll
    // beside it is a second request for the same thing.
    final hold = Completer<http.Response>();
    SupportService.client = MockClient((req) async {
      sent.add(req);
      if (req.method == 'GET') {
        return reads() == 1
            ? ok(ownerThread([message('k1', 'We have looked at your photo.')]))
            : hold.future;
      }
      posts.add(req);
      return ok(json.encode({'status': 'Open'}));
    });

    await open(tester, ref: caseRef);
    await openAppeal(tester);
    await writeAppeal(tester, 'I was not there.');
    await tester.tap(sendAppeal);
    // The appeal has answered and the re-read it asks for is out.
    await runSend(tester);
    expect(reads(), 2);

    await tick(tester);

    expect(reads(), 2,
        reason: 'the re-read already out is the one to wait for');

    hold.complete(ok(
        appealedThread([message('k1', 'We have looked at your photo.')])));
    await tester.pumpAndSettle();
  });

  testWidgets('a conversation that is no longer theirs is not asked again',
      (tester) async {
    // The settled refusal: a 404 for a conversation that is not theirs can
    // only ever answer 404 again, so polling it is six requests a minute for
    // an answer we have already been given.
    serve(jsonEncode({'detail': 'Conversation not found'}), status: 404);

    await open(tester);
    await tick(tester);
    await tick(tester);

    expect(reads(), 1);
    expect(find.text("This conversation isn't available"), findsOneWidget);
  });

  testWidgets('a thread held under a failed re-read is not polled either',
      (tester) async {
    // The state the clause is really for: a re-read that failed leaves the
    // error notice over a thread this page still holds. Try again is the one
    // control that can change that, and a poll healing it underneath would be
    // the page changing which state it is in behind the traveller's back.
    SupportService.client = MockClient((req) async {
      sent.add(req);
      if (req.method == 'GET') {
        if (reads() == 1) {
          return ok(ownerThread([message('k1', 'We have looked at it.')]));
        }
        throw const SocketException('no route to host');
      }
      posts.add(req);
      // "Nothing to appeal" is the card being out of date, which [_appeal]
      // answers with a re-read -- the one that then fails.
      return refused(404, 'Nothing to appeal');
    });

    await open(tester, ref: caseRef);
    await openAppeal(tester);
    await writeAppeal(tester, 'I was not there.');
    await tester.tap(sendAppeal);
    await tester.pumpAndSettle();

    expect(reads(), 2, reason: 'the appeal asked for the re-read that failed');
    expect(find.text('Try again'), findsOneWidget);

    await tick(tester);
    await tick(tester);

    expect(reads(), 2, reason: 'it waits to be asked');
  });

  testWidgets('a poll does not disturb what is being written', (tester) async {
    // The draft and the strip are the traveller's, and a refresh of somebody
    // else's half of the conversation may not reach across and empty them.
    serveChatReads([
      thread([message('k1', 'How can we help?')]),
      thread([
        message('k1', 'How can we help?'),
        message('k2', 'One moment.', stamp: '2026-12-13T10:05:00'),
      ]),
    ]);
    serveGallery([somePng]);

    await open(tester);
    await attach(tester, 'Choose from gallery');
    await write(tester, 'Here is what I meant');

    await tick(tester);

    expect(find.text('One moment.'), findsOneWidget, reason: 'the poll landed');
    expect(tester.widget<TextField>(draftField).controller?.text,
        'Here is what I meant',
        reason: 'the words are theirs, and nothing here may throw them away');
    expect(strip(), findsOneWidget, reason: 'and so is the picture');
    expect(sendAction(tester), isNotNull);
  });
}

/// The cropper's output, without a file on disk: [PhotoCrop.pick] reads the
/// bytes and then deletes the path, and a path that is not there is already
/// handled. The same stand-in photo_report_page_test.dart uses, for the same
/// camera seam.
class _InMemoryCrop implements CroppedFile {
  _InMemoryCrop(this._bytes);

  final Uint8List _bytes;

  @override
  String get path => '/cache/support_message_test.jpg';

  @override
  Future<Uint8List> readAsBytes() async => _bytes;

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}
