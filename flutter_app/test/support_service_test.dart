import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_app/api_config.dart';
import 'package:flutter_app/services/support_service.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

/// The wire types behind GoYo Chat Support: GET /api/app/support/conversations
/// and .../conversations/{ref}/messages, as backend/main.py sends them.
///
/// The server has already decided what the traveller may see -- a held photo
/// arrives as `image: null` with an `image_state` saying why -- so these types
/// only read what they are sent. A field they do not recognise is kept as it
/// came, never guessed at, and a field that is missing never throws inside the
/// list builder that paints the conversation.
void main() {
  /// The general thread, as `_conversation_items` sends it (main.py:7984).
  /// Every account has one, whether or not a case exists: it is where a
  /// question is asked.
  Map<String, dynamic> generalItem() => {
        'ref': 'general',
        'kind': 'general',
        'title': 'GoYo Chat Support',
        'status': null,
        'unread': 0,
        'last_at': '2026-12-13T10:00:00',
        'last_text': 'Hello',
        'last_from': 'support',
        'case': null,
      };

  /// A reporter's case conversation. `ref` is the opaque conversation name
  /// (token_urlsafe(18)); `case_ref` is the GY- number the traveller quotes.
  Map<String, dynamic> caseItem({Map<String, dynamic>? header}) => {
        'ref': 'qK3n8dX1yR0bTfU7sPzLm2A',
        'kind': 'case',
        'title': 'GoYo Chat Support',
        'status': 'Open',
        'unread': 2,
        'last_at': '2026-12-13T11:30:00',
        'last_text': 'We are looking into it.',
        'last_from': 'support',
        'case': header ??
            {
              'case_ref': 'GY-7K2M4Q',
              'place_name': 'Old Harbour',
              'category_label': 'Spam',
              'status_label': 'Under review',
              'solved': false,
              'image': '/uploads/visits/x.jpg',
              'image_state': null,
              'role': 'reporter',
            },
      };

  /// One message from support, with a file (main.py:7828).
  Map<String, dynamic> supportMessage() => {
        'key': 'a1b2c3d4e5f6a7b8c9d0',
        'from': 'support',
        'sender_name': 'GoYo Chat Support',
        'official': true,
        'kind': 'text',
        'text': 'Hello',
        'files': [
          {'ref': 'abc123', 'width': 1200, 'height': 900, 'deleted': false},
        ],
        'created_at': '2026-12-13T10:00:00',
      };

  group('SupportConversationSummary', () {
    test('the general thread has no case, no status and is not a case', () {
      final c = SupportConversationSummary.fromJson(generalItem());

      expect(c.ref, 'general');
      expect(c.isCase, isFalse);
      expect(c.title, 'GoYo Chat Support');
      expect(c.status, isNull);
      expect(c.unread, 0);
      expect(c.lastAt, '2026-12-13T10:00:00');
      expect(c.lastText, 'Hello');
      expect(c.lastFrom, 'support');
      expect(c.caseHeader, isNull);
    });

    test('a case item carries its reference and status label', () {
      final c = SupportConversationSummary.fromJson(caseItem());

      expect(c.ref, 'qK3n8dX1yR0bTfU7sPzLm2A');
      expect(c.isCase, isTrue);
      expect(c.status, 'Open');
      expect(c.unread, 2);
      expect(c.lastText, 'We are looking into it.');

      final h = c.caseHeader!;
      expect(h.caseRef, 'GY-7K2M4Q');
      expect(h.placeName, 'Old Harbour');
      expect(h.categoryLabel, 'Spam');
      expect(h.statusLabel, 'Under review');
      expect(h.solved, isFalse);
      expect(h.image, '/uploads/visits/x.jpg');
      expect(h.imageState, isNull);
      expect(h.role, 'reporter');
      expect(h.action, isNull);
    });

    test('a held photo arrives as a state with no image', () {
      final c = SupportConversationSummary.fromJson(caseItem(header: {
        'case_ref': 'GY-7K2M4Q',
        'place_name': 'Old Harbour',
        'category_label': 'Spam',
        'status_label': 'Under review',
        'solved': false,
        'image': null,
        'image_state': 'hidden',
        'role': 'reporter',
      }));

      expect(c.caseHeader!.image, isNull);
      expect(c.caseHeader!.imageState, 'hidden');
    });

    test("an owner's case carries the action in force", () {
      final c = SupportConversationSummary.fromJson(caseItem(header: {
        'case_ref': 'GY-7K2M4Q',
        'place_name': 'Old Harbour',
        'category_label': 'Spam',
        'status_label': 'Action taken',
        'solved': true,
        'image': '/uploads/visits/x.jpg',
        'image_state': null,
        'role': 'owner',
        'action': {
          'kind': 'photos_restricted',
          'reason': 'why, written for them',
          'expires_at': '2026-12-20T10:00:00',
          'can_appeal': true,
          'appeal_status': null,
        },
      }));

      final h = c.caseHeader!;
      expect(h.role, 'owner');
      expect(h.solved, isTrue);
      final a = h.action!;
      expect(a.kind, 'photos_restricted');
      expect(a.reason, 'why, written for them');
      expect(a.expiresAt, '2026-12-20T10:00:00');
      expect(a.canAppeal, isTrue);
      expect(a.appealStatus, isNull);
    });

    test('an appealed action says so and cannot be appealed again', () {
      final c = SupportConversationSummary.fromJson(caseItem(header: {
        'case_ref': 'GY-7K2M4Q',
        'place_name': 'Old Harbour',
        'category_label': 'Spam',
        'status_label': 'Action taken',
        'solved': true,
        'image': null,
        'image_state': 'removed',
        'role': 'owner',
        'action': {
          'kind': 'photos_restricted',
          'reason': 'why, written for them',
          'expires_at': null,
          'can_appeal': false,
          'appeal_status': 'Under review',
        },
      }));

      final a = c.caseHeader!.action!;
      expect(a.canAppeal, isFalse);
      expect(a.appealStatus, 'Under review');
      expect(a.expiresAt, isNull);
    });

    test("an owner with no action in force has none, and that is not a case "
        'without a header', () {
      final c = SupportConversationSummary.fromJson(caseItem(header: {
        'case_ref': 'GY-7K2M4Q',
        'place_name': 'Old Harbour',
        'category_label': 'Spam',
        'status_label': 'Under review',
        'solved': false,
        'image': '/uploads/visits/x.jpg',
        'image_state': null,
        'role': 'owner',
        'action': null,
      }));

      expect(c.caseHeader, isNotNull);
      expect(c.caseHeader!.action, isNull);
    });

    test('a conversation with nothing said in it yet reads as empty, not zero',
        () {
      final c = SupportConversationSummary.fromJson({
        'ref': 'general',
        'kind': 'general',
        'title': 'GoYo Chat Support',
        'status': null,
        'unread': 0,
        'last_at': null,
        'last_text': null,
        'last_from': null,
        'case': null,
      });

      expect(c.lastAt, isNull);
      expect(c.lastText, isNull);
      expect(c.lastFrom, isNull);
    });

    test('an unread count is never negative: it is drawn as a badge', () {
      expect(
        SupportConversationSummary.fromJson({...caseItem(), 'unread': -4})
            .unread,
        0,
      );
    });

    test('an unread count that is not a whole number is still a count', () {
      // NaN is the one that matters: it passes every `>` and `<` comparison,
      // so a badge drawn straight from it reads "NaN" (bug shape 9).
      expect(
        SupportConversationSummary.fromJson({...caseItem(), 'unread': 3.7})
            .unread,
        3,
      );
      expect(
        SupportConversationSummary.fromJson(
                {...caseItem(), 'unread': double.nan})
            .unread,
        0,
      );
    });

    test('a case that arrives with untyped keys is still read', () {
      // A payload that has been through a `dynamic` decode or a cast comes
      // back as Map<dynamic, dynamic>. Refusing it would drop the whole
      // header -- reference, place, status -- out of the row.
      final untyped = <dynamic, dynamic>{
        'case_ref': 'GY-7K2M4Q',
        'place_name': 'Old Harbour',
        'category_label': 'Spam',
        'status_label': 'Under review',
        'solved': false,
        'role': 'reporter',
      };
      final back =
          SupportConversationSummary.fromJson({...caseItem(), 'case': untyped});

      expect(back.caseHeader?.caseRef, 'GY-7K2M4Q');
      expect(back.caseHeader?.placeName, 'Old Harbour');
    });

    test('a payload missing every key parses rather than throwing', () {
      final c = SupportConversationSummary.fromJson({});

      expect(c.ref, '');
      expect(c.isCase, isFalse);
      expect(c.unread, 0);
      expect(c.caseHeader, isNull);
    });
  });

  group('SupportMessageItem', () {
    test('a support message carries its sender, its words and its file', () {
      final m = SupportMessageItem.fromJson(supportMessage());

      expect(m.key, 'a1b2c3d4e5f6a7b8c9d0');
      expect(m.fromMe, isFalse);
      expect(m.senderName, 'GoYo Chat Support');
      expect(m.official, isTrue);
      expect(m.kind, 'text');
      expect(m.text, 'Hello');
      expect(m.createdAt, '2026-12-13T10:00:00');
      expect(m.files, hasLength(1));
      expect(m.files.first.ref, 'abc123');
    });

    test('the traveller\'s own message has no sender name and no files', () {
      final m = SupportMessageItem.fromJson({
        'key': 'ffeeddccbbaa99887766',
        'from': 'me',
        'sender_name': null,
        'official': false,
        'kind': 'text',
        'text': 'It is still there.',
        'files': <dynamic>[],
        'created_at': '2026-12-13T10:05:00',
      });

      expect(m.fromMe, isTrue);
      expect(m.senderName, isNull);
      expect(m.official, isFalse);
      expect(m.files, isEmpty);
    });

    test('a message with no sender_name and no files at all parses', () {
      final m = SupportMessageItem.fromJson({
        'key': 'ffeeddccbbaa99887766',
        'from': 'me',
        'kind': 'text',
        'text': 'It is still there.',
        'files': <dynamic>[],
        'created_at': '2026-12-13T10:05:00',
      });

      expect(m.senderName, isNull);
      expect(m.files, isEmpty);
      expect(m.text, 'It is still there.');
    });

    test('a status line keeps its kind, so it can be painted as one', () {
      final m = SupportMessageItem.fromJson({
        ...supportMessage(),
        'kind': 'status',
        'text': 'Your case is now under review.',
      });

      expect(m.kind, 'status');
    });

    test('a kind this build has never heard of is kept, not guessed', () {
      final m = SupportMessageItem.fromJson({...supportMessage(), 'kind': 'voice'});

      expect(m.kind, 'voice');
    });

    test('only an absent kind falls back to text', () {
      final absent = Map<String, dynamic>.from(supportMessage())..remove('kind');

      expect(SupportMessageItem.fromJson(absent).kind, 'text');
    });

    test('only an absent from counts as the traveller\'s own', () {
      final absent = Map<String, dynamic>.from(supportMessage())..remove('from');

      expect(SupportMessageItem.fromJson(absent).fromMe, isTrue);
      expect(
        SupportMessageItem.fromJson({...supportMessage(), 'from': 'bot'}).fromMe,
        isFalse,
      );
    });

    test('an empty kind falls back to text, as an absent one does', () {
      expect(SupportMessageItem.fromJson({...supportMessage(), 'kind': ''}).kind,
          'text');
    });

    test('a from that is not even a string is not read as the traveller\'s',
        () {
      // Absent means the thread is their own and it reads as theirs. A
      // present-but-odd value is not absent, and painting support's words in
      // the traveller's own bubble is the worse of the two mistakes.
      expect(
        SupportMessageItem.fromJson({...supportMessage(), 'from': 0}).fromMe,
        isFalse,
      );
      expect(
        SupportMessageItem.fromJson(
            {...supportMessage(), 'from': const ['support']}).fromMe,
        isFalse,
      );
    });

    test('a message missing every key parses rather than throwing', () {
      final m = SupportMessageItem.fromJson({});

      expect(m.key, '');
      expect(m.text, '');
      expect(m.files, isEmpty);
      expect(m.createdAt, '');
    });
  });

  group('SupportFileRef', () {
    test('a file carries the size the picture should be laid out at', () {
      final f = SupportFileRef.fromJson(
          {'ref': 'abc123', 'width': 1200, 'height': 900, 'deleted': false});

      expect(f.ref, 'abc123');
      expect(f.width, 1200);
      expect(f.height, 900);
      expect(f.deleted, isFalse);
    });

    test('a deleted file still names itself, so the timeline can say so', () {
      final f = SupportFileRef.fromJson(
          {'ref': 'abc123', 'width': 1200, 'height': 900, 'deleted': true});

      expect(f.ref, 'abc123');
      expect(f.deleted, isTrue);
    });

    test('an unmeasured size is null, never zero', () {
      final f = SupportFileRef.fromJson({'ref': 'abc123', 'deleted': false});

      expect(f.width, isNull);
      expect(f.height, isNull);
    });

    test('a file that does not say it is deleted is not a tombstone', () {
      expect(SupportFileRef.fromJson({'ref': 'abc123'}).deleted, isFalse);
    });

    test('a size that is not a real measurement is null, not a number', () {
      // NaN passes `> 0`, so without the isFinite guard the picture would be
      // laid out at no size at all (bug shape 9).
      expect(SupportFileRef.fromJson({'ref': 'a', 'width': double.nan}).width,
          isNull);
      expect(
        SupportFileRef.fromJson({'ref': 'a', 'width': double.infinity}).width,
        isNull,
      );
      expect(SupportFileRef.fromJson({'ref': 'a', 'width': 0}).width, isNull);
      expect(
          SupportFileRef.fromJson({'ref': 'a', 'width': -800}).width, isNull);
    });

    test('a file with no ref is dropped from the message, not drawn', () {
      final m = SupportMessageItem.fromJson({
        ...supportMessage(),
        'files': [
          {'width': 1200, 'height': 900, 'deleted': false},
          {'ref': 'abc123', 'width': 1200, 'height': 900, 'deleted': false},
        ],
      });

      expect(m.files, hasLength(1));
      expect(m.files.first.ref, 'abc123');
    });
  });

  /// The calls themselves: what each one puts on the wire, and what the
  /// traveller is told when the answer is not a 200. The whole point of
  /// [SupportFailure] is that the server's own wording -- a rate limit, an
  /// appeal already filed -- reaches the person who needs to read it, so these
  /// pin the message as well as the status the page branches on.
  group('SupportService calls', () {
    const service = SupportService();

    /// Every request the service sent, in order, so a test can read the
    /// method, the path and the body it put on the wire.
    late List<http.Request> sent;

    setUp(() => sent = []);

    /// Every test here installs its own client, so there is nothing to put
    /// back: reading the shipped field even once would build the real
    /// `IOClient` that the lazy seam exists to avoid. What is left behind
    /// refuses instead, so a test added later that forgets `serve` fails
    /// loudly rather than reaching api.goyonders.com.
    tearDown(() => SupportService.client =
        MockClient((_) async => http.Response('no client in this test', 503)));

    /// Answer every request with [body] and [status].
    void serve(String body, {int status = 200}) {
      SupportService.client = MockClient((req) async {
        sent.add(req);
        return http.Response(body, status,
            headers: {'content-type': 'application/json; charset=utf-8'});
      });
    }

    /// Fail every request the way a dead zone does.
    void breakDown(Object error) {
      SupportService.client = MockClient((req) async {
        sent.add(req);
        throw error;
      });
    }

    Map<String, dynamic> bodyOf(http.Request req) =>
        jsonDecode(req.body) as Map<String, dynamic>;

    test('conversations() reads the list the server sends', () async {
      serve(jsonEncode({
        'conversations': [generalItem(), caseItem()],
      }));

      final rows = await service.conversations();

      expect(sent.single.method, 'GET');
      expect(sent.single.url,
          Uri.parse('${ApiConfig.baseUrl}/api/app/support/conversations'));
      expect(rows.map((c) => c.ref), ['general', 'qK3n8dX1yR0bTfU7sPzLm2A']);
      expect(rows.last.caseHeader?.caseRef, 'GY-7K2M4Q');
    });

    test('messages() asks for one conversation and reads both halves',
        () async {
      serve(jsonEncode({
        'conversation': caseItem(),
        'messages': [supportMessage()],
      }));

      final thread = await service.messages('qK3n8dX1yR0bTfU7sPzLm2A');

      expect(sent.single.method, 'GET');
      expect(sent.single.url.path,
          '/api/app/support/conversations/qK3n8dX1yR0bTfU7sPzLm2A/messages');
      expect(thread.conversation.caseHeader?.placeName, 'Old Harbour');
      expect(thread.messages.single.text, 'Hello');
      expect(thread.messages.single.files.single.ref, 'abc123');
    });

    test("send() posts the words and the tokens under the server's own keys",
        () async {
      serve(jsonEncode({'message': supportMessage()}));

      final msg = await service.send('general',
          text: 'Hello', fileTokens: ['tok1', 'tok2']);

      expect(sent.single.method, 'POST');
      expect(sent.single.url.path,
          '/api/app/support/conversations/general/messages');
      expect(bodyOf(sent.single), {
        'text': 'Hello',
        'file_tokens': ['tok1', 'tok2'],
      });
      expect(msg.key, 'a1b2c3d4e5f6a7b8c9d0');
    });

    test('a message with no attachment sends no file_tokens', () async {
      serve(jsonEncode({'message': supportMessage()}));

      await service.send('general', text: 'Hello');

      expect(bodyOf(sent.single), {'text': 'Hello'});
    });

    test('a message with neither words nor files never leaves the phone',
        () async {
      serve(jsonEncode({'message': supportMessage()}));

      await expectLater(
        service.send('general', text: '   '),
        throwsA(isA<SupportFailure>().having((f) => f.status, 'status', 400)),
      );
      expect(sent, isEmpty, reason: 'the server would only 400 it');
    });

    test("appeal() posts the owner's words to the appeal route", () async {
      serve(jsonEncode({'status': 'Open'}));

      await service.appeal('qK3n8dX1yR0bTfU7sPzLm2A', 'It was my own photo.');

      expect(sent.single.method, 'POST');
      expect(sent.single.url.path,
          '/api/app/support/conversations/qK3n8dX1yR0bTfU7sPzLm2A/appeal');
      expect(bodyOf(sent.single), {'text': 'It was my own photo.'});
    });

    test('reportCategories() reads the reasons as the admins set them',
        () async {
      serve(jsonEncode({
        'categories': [
          {'key': 'spam', 'label': 'Spam'},
          {'key': 'dangerous', 'label': 'Dangerous activity'},
        ],
      }));

      final categories = await service.reportCategories();

      expect(sent.single.method, 'GET');
      expect(sent.single.url.path, '/api/app/report-categories');
      expect(categories.map((c) => c.key), ['spam', 'dangerous']);
      expect(categories.last.label, 'Dangerous activity');
    });

    test("a 429 surfaces the rate limit in the server's own words", () async {
      serve(jsonEncode({'detail': 'Too many messages. Try again in a bit.'}),
          status: 429);

      await expectLater(
        service.send('general', text: 'Hello'),
        throwsA(isA<SupportFailure>()
            .having((f) => f.message, 'message',
                'Too many messages. Try again in a bit.')
            .having((f) => f.status, 'status', 429)),
      );
    });

    test('a 404 carries its status, so the page can tell the thread is gone',
        () async {
      serve(jsonEncode({'detail': 'Conversation not found'}), status: 404);

      await expectLater(
        service.messages('qK3n8dX1yR0bTfU7sPzLm2A'),
        throwsA(isA<SupportFailure>()
            .having((f) => f.message, 'message', 'Conversation not found')
            .having((f) => f.status, 'status', 404)),
      );
    });

    test('a 409 on an appeal carries both the wording and the status',
        () async {
      serve(jsonEncode({'detail': "You've already appealed this."}),
          status: 409);

      await expectLater(
        service.appeal('qK3n8dX1yR0bTfU7sPzLm2A', 'Please look again.'),
        throwsA(isA<SupportFailure>()
            .having(
                (f) => f.message, 'message', "You've already appealed this.")
            .having((f) => f.status, 'status', 409)),
      );
    });

    test('a dead zone reads as one, and no SocketException escapes', () async {
      breakDown(const SocketException('Failed host lookup'));

      await expectLater(
        service.conversations(),
        throwsA(isA<SupportFailure>()
            .having((f) => f.message, 'message', SupportFailure.offlineMessage)
            .having((f) => f.status, 'status', isNull)),
      );
    });

    test('a request that never answered reads as a dead zone too', () async {
      breakDown(TimeoutException('no answer'));

      await expectLater(
        service.messages('general'),
        throwsA(isA<SupportFailure>().having(
            (f) => f.message, 'message', SupportFailure.offlineMessage)),
      );
    });

    test('a server that answers is never read as a dead zone', () async {
      // An error page is not JSON, so there is no detail to show -- but the
      // server DID answer, and reading that as a connection problem is the
      // bug json_body.dart exists to prevent.
      serve('<html><body>502 Bad Gateway</body></html>', status: 502);

      await expectLater(
        service.conversations(),
        throwsA(isA<SupportFailure>()
            .having((f) => f.message, 'message',
                isNot(SupportFailure.offlineMessage))
            .having((f) => f.status, 'status', 502)),
      );
    });

    test('a 200 nothing can be read from is a failure, not an empty list',
        () async {
      // An empty list here would read as "you have no conversations", which
      // is a different thing entirely from "we could not read the answer".
      serve('[]');

      await expectLater(
        service.conversations(),
        throwsA(isA<SupportFailure>().having((f) => f.status, 'status', 200)),
      );

      // Readable as an object, but with no list where the rows belong, which
      // is the same unusable answer one step further in.
      serve(jsonEncode({'ok': true}));

      await expectLater(
        service.conversations(),
        throwsA(isA<SupportFailure>().having((f) => f.status, 'status', 200)),
      );
    });

    test('a message of nothing but pictures still sends', () async {
      // The case conversation's own action: answering support with a photo
      // and no words at all. The server accepts it (SupportPostSchema's text
      // defaults to empty), so a guard on the words alone would refuse the
      // one message a traveller most often has to send.
      serve(jsonEncode({'message': supportMessage()}));

      await service.send('general', fileTokens: ['tok1']);

      expect(jsonDecode(sent.single.body), {
        'text': '',
        'file_tokens': ['tok1'],
      });
    });

    test('a 200 with no conversation in it is a failure, not a blank thread',
        () async {
      // The messages route answers with the header and the messages together.
      // Reading a missing header as an empty one would paint a thread with no
      // case above it, which is how an owner loses sight of the action they
      // are answering about.
      serve(jsonEncode({'messages': <dynamic>[]}));

      await expectLater(
        service.messages('general'),
        throwsA(isA<SupportFailure>().having((f) => f.status, 'status', 200)),
      );
    });

    test('a reason with no key is not offered as a choice', () async {
      // Reporting under it could only ever be refused: the key is the whole
      // of what the server is told.
      serve(jsonEncode({
        'categories': [
          {'label': 'No key at all'},
          {'key': 'spam', 'label': 'Spam'},
        ],
      }));

      expect(await service.reportCategories(), [(key: 'spam', label: 'Spam')]);
    });

    test('a body that is not the text it claims to be is still a failure',
        () async {
      // Bytes that are not UTF-8 under a header that says they are: a page
      // from something in the middle, not from us. Reading them throws, and
      // thrown from in here it would leave this class altogether -- past the
      // report sheet's fallback, which catches a SupportFailure and nothing
      // else, straight into the builder painting the screen.
      SupportService.client = MockClient((req) async {
        sent.add(req);
        return http.Response.bytes([0xFF, 0xFE, 0xFF], 502,
            headers: {'content-type': 'application/json; charset=utf-8'});
      });

      await expectLater(
        service.conversations(),
        throwsA(isA<SupportFailure>()
            .having((f) => f.status, 'status', 502)
            .having((f) => f.offline, 'offline', isFalse)),
      );
    });

    /// The first eight bytes of a PNG, used as the picture throughout the
    /// upload tests: short enough to look for in the payload byte for byte,
    /// and recognisable in a failure message when it is not there.
    final picture = Uint8List.fromList([137, 80, 78, 71, 13, 10, 26, 10]);

    /// The multipart payload as written, read back as text. latin1 maps every
    /// byte to the code unit of the same value, so the part headers read as
    /// themselves and the picture's own bytes can still be looked for.
    String payloadOf(http.Request req) => latin1.decode(req.bodyBytes);

    test('uploadFile() posts the picture as one part named file', () async {
      serve(jsonEncode({
        'file_token': 'HhY2nQ',
        'width': 1200,
        'height': 900,
        'bytes': 348112,
      }));

      final file = await service.uploadFile(picture);

      expect(sent.single.method, 'POST');
      expect(sent.single.url,
          Uri.parse('${ApiConfig.baseUrl}/api/app/support/files'));
      expect(sent.single.headers['content-type'],
          startsWith('multipart/form-data'));

      final payload = payloadOf(sent.single);
      // The field name the route binds its UploadFile to. Any other name is
      // a 422 the traveller can do nothing about.
      expect(payload, contains('name="file"'));
      expect(payload, contains(String.fromCharCodes(picture)));
      // And nothing else: one part, so no thumbnail, no stray field and no
      // second copy of the picture goes up with it. Counted by the part
      // headers rather than by `name="`, which `filename="` also contains.
      expect('content-disposition'.allMatches(payload.toLowerCase()),
          hasLength(1));
      // Only metadata -- the server reads the real type from the bytes -- but
      // it is what an admin sees in the case's file list.
      expect(payload, contains('filename="photo.jpg"'));

      expect(file.token, 'HhY2nQ');
      expect(file.width, 1200);
      expect(file.height, 900);
      expect(file.bytes, 348112);
    });

    test('a filename the caller chose travels as given', () async {
      serve(jsonEncode({'file_token': 'HhY2nQ', 'bytes': 12}));

      await service.uploadFile(picture, filename: 'screenshot.png');

      expect(payloadOf(sent.single), contains('filename="screenshot.png"'));
    });

    test('a size the server could not measure is null, never zero', () async {
      // The CaseFile columns are nullable, so an unmeasured picture arrives
      // as null -- and a thumbnail laid out at zero is a tile that is not
      // there at all, which is why this is not read as a size.
      serve(jsonEncode({
        'file_token': 'HhY2nQ',
        'width': null,
        'height': null,
        'bytes': 348112,
      }));

      final file = await service.uploadFile(picture);

      expect(file.width, isNull);
      expect(file.height, isNull);
      expect(file.bytes, 348112);
    });

    test("a picture past the size cap surfaces the server's 413", () async {
      serve(jsonEncode({'detail': 'That image is too large'}), status: 413);

      await expectLater(
        service.uploadFile(picture),
        throwsA(isA<SupportFailure>()
            .having((f) => f.message, 'message', 'That image is too large')
            .having((f) => f.status, 'status', 413)),
      );
    });

    test('too many uploads in an hour surfaces the 429 as support worded it',
        () async {
      serve(jsonEncode({'detail': 'Too many uploads. Try again in a bit.'}),
          status: 429);

      await expectLater(
        service.uploadFile(picture),
        throwsA(isA<SupportFailure>()
            .having((f) => f.message, 'message',
                'Too many uploads. Try again in a bit.')
            .having((f) => f.status, 'status', 429)),
      );
    });

    test('an upload in a dead zone reads as one', () async {
      breakDown(const SocketException('Connection reset by peer'));

      await expectLater(
        service.uploadFile(picture),
        throwsA(isA<SupportFailure>()
            .having((f) => f.message, 'message', SupportFailure.offlineMessage)
            .having((f) => f.status, 'status', isNull)),
      );
    });

    test('a 200 with no token is a failure, not a sent attachment', () async {
      // The picture is on the server and nothing can ever claim it. Painting
      // that as an attachment would put a tile in the report that the report
      // does not carry.
      serve(jsonEncode({'width': 1200, 'height': 900, 'bytes': 348112}));

      await expectLater(
        service.uploadFile(picture),
        throwsA(isA<SupportFailure>().having((f) => f.status, 'status', 200)),
      );
    });
  });

  group('SupportService deadlines', () {
    /// The upload's second half: the picture went up, the server accepted it
    /// and then stopped talking. A plain MockClient cannot reach this -- it
    /// hands back bytes that are already complete, so only the deadline on
    /// the send is ever exercised -- which is how the one the spec warned
    /// about came to be written and never checked.
    testWidgets('an answer whose body never finishes arriving gives up too',
        (tester) async {
      SupportService.client = MockClient.streaming((_, _) async =>
          http.StreamedResponse(StreamController<List<int>>().stream, 200));
      addTearDown(() => SupportService.client = MockClient(
          (_) async => http.Response('no client in this test', 503)));

      Object? caught;
      unawaited(const SupportService()
          .uploadFile(Uint8List.fromList([137, 80, 78, 71]))
          .then((_) {}, onError: (Object e) => caught = e));

      await tester.pump(const Duration(seconds: 61));

      expect(
        caught,
        isA<SupportFailure>().having((f) => f.offline, 'offline', isTrue),
        reason: 'a body that stops arriving must not hang for ever',
      );
    });

    /// A half-open socket answers nothing and never will. Without the
    /// deadline the support screen spins for as long as the traveller is
    /// willing to watch it -- which secure_http's own header records as
    /// having happened, and is why kRequestTimeout exists.
    ///
    /// testWidgets, in a file of plain tests, only for its fake clock: the
    /// thirty seconds have to pass somehow.
    testWidgets('a request nothing ever answers gives up, and says so',
        (tester) async {
      SupportService.client =
          MockClient((_) => Completer<http.Response>().future);
      addTearDown(() => SupportService.client = MockClient(
          (_) async => http.Response('no client in this test', 503)));

      Object? caught;
      unawaited(const SupportService()
          .conversations()
          .then((_) {}, onError: (Object e) => caught = e));

      await tester.pump(const Duration(seconds: 31));

      expect(
        caught,
        isA<SupportFailure>()
            .having((f) => f.offline, 'offline', isTrue)
            .having((f) => f.message, 'message', SupportFailure.offlineMessage),
      );
    });

    /// An upload is given twice as long as a plain request, because what goes
    /// up is a phone photo on a phone connection. Both halves of the figure
    /// are asserted: still waiting past the thirty seconds a request gets,
    /// and given up by sixty.
    testWidgets('an upload is waited on longer than a request', (tester) async {
      SupportService.client =
          MockClient((_) => Completer<http.Response>().future);
      addTearDown(() => SupportService.client = MockClient(
          (_) async => http.Response('no client in this test', 503)));

      Object? caught;
      unawaited(const SupportService()
          .uploadFile(Uint8List.fromList([137, 80, 78, 71]))
          .then((_) {}, onError: (Object e) => caught = e));

      await tester.pump(const Duration(seconds: 31));
      expect(caught, isNull,
          reason: 'kRequestTimeout is too short a deadline for a photo');

      await tester.pump(const Duration(seconds: 30));
      expect(
        caught,
        isA<SupportFailure>()
            .having((f) => f.offline, 'offline', isTrue)
            .having((f) => f.message, 'message', SupportFailure.offlineMessage),
      );
    });
  });
}
