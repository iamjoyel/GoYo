import 'package:flutter_app/services/support_service.dart';
import 'package:flutter_test/flutter_test.dart';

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
}
