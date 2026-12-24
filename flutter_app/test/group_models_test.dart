import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter_app/api_config.dart';
import 'package:flutter_app/groups/group_api.dart';
import 'package:flutter_app/groups/group_models.dart';
import 'package:flutter_app/services/secure_http.dart' as http;
import 'package:flutter_test/flutter_test.dart';
import 'package:http/testing.dart';

/// Values no field of ours should ever hold, and that a newer or a broken
/// server could send all the same.
const _odd = <Object?>[
  null, '', '   ', 'x', 0, -1, 1.5, true, <Object?>[], <String, Object?>{},
  [null, 1, 'x'], {'id': 'x'},
];

const _person = {'public_id': 'u-1', 'name': 'Ben', 'photo_url': '/uploads/b.jpg'};

const _message = <String, Object?>{
  'id': 9, 'kind': 'text', 'mine': false, 'sender': _person, 'subject': null,
  'text': 'c2VhbGVk', 'encrypted': true, 'key_version': 2, 'deleted': false,
  'hidden': false, 'client_id': null, 'reply_to_id': 4,
  'created_at': '2026-12-23 10:00:00', 'edited_at': null, 'likes': 3,
  'liked': true,
};

const _group = <String, Object?>{
  'ref': 'g-1', 'name': 'Skye', 'photo_url': '/uploads/g.jpg', 'people': 3,
  'role': 'admin', 'muted': true, 'unread': 5,
  'last_message': {
    'id': 9, 'kind': 'text', 'text': 'c2VhbGVk', 'encrypted': true,
    'key_version': 2, 'deleted': false, 'hidden': false, 'mine': false,
    'sender_name': 'Ben', 'created_at': '2026-12-23 10:00:00',
  },
};

const _invitation = <String, Object?>{
  'ref': 'g-2', 'name': 'Goa', 'photo_url': null, 'people': 2,
  'invited_at': '2026-12-23 09:00:00', 'invited_by': _person,
  'has_blocked': true,
};

const _details = <String, Object?>{
  'ref': 'g-1', 'name': 'Skye', 'photo_url': null, 'people': 2,
  'role': 'member', 'muted': true, 'muted_until': '2026-12-24T10:00:00',
  'created_at': '2026-12-20 10:00:00',
  'members': [
    {..._person, 'role': 'admin', 'me': false, 'blocked': true},
    {'public_id': 'u-2', 'name': 'Asha', 'photo_url': null, 'role': 'member',
      'me': true, 'blocked': false},
  ],
  'invited': [{'public_id': 'u-3', 'name': 'Cy', 'invited_at': 'x'}],
};

void main() {
  const api = GroupApi();
  late List<http.Request> asked;

  /// Answer every request with this, and remember what was asked.
  void answer(Object? body, {int status = 200}) {
    GroupApi.client = MockClient((request) async {
      asked.add(request);
      return http.Response(body is String ? body : json.encode(body), status,
          headers: {'content-type': 'application/json; charset=utf-8'});
    });
  }

  setUp(() => asked = []);
  tearDown(() => GroupApi.client =
      MockClient((_) async => throw StateError('no request was expected')));

  group('reading what the server sends', () {
    test('a group, its people and its messages', () {
      final group = GroupSummary.fromJson(_group)!;
      expect((group.ref, group.name, group.photoUrl, group.people),
          ('g-1', 'Skye', '/uploads/g.jpg', 3));
      expect((group.isAdmin, group.muted, group.unread), (true, true, 5));
      final last = group.lastMessage!;
      expect((last.id, last.system, last.text, last.encrypted, last.keyVersion),
          (9, false, 'c2VhbGVk', true, 2));
      expect((last.senderName, last.createdAt), ('Ben', '2026-12-23 10:00:00'));

      final invitation = GroupInvitation.fromJson(_invitation)!;
      expect((invitation.ref, invitation.people, invitation.hasBlocked),
          ('g-2', 2, true));
      expect(invitation.invitedBy!.name, 'Ben');

      final details = GroupDetails.fromJson(_details)!;
      expect((details.group.isAdmin, details.mutedUntil),
          (false, '2026-12-24T10:00:00'));
      expect([for (final m in details.members) (m.person.id, m.isAdmin, m.me,
          m.blocked)], [('u-1', true, false, true), ('u-2', false, true, false)]);
      expect(details.invited.single.name, 'Cy');

      final message = GroupMessage.fromJson(_message)!;
      expect((message.id, message.sender!.id, message.replyToId, message.likes,
          message.liked), (9, 'u-1', 4, 3, true));
    });

    test('a changed message that does not say whether they like it', () {
      final live = {..._message}..remove('liked');
      expect(GroupMessage.fromJson(live)!.liked, isNull);
    });

    test('a page keeps what is answered apart from what is on it', () {
      final page = GroupPage.fromJson({
        'messages': [_message],
        'replies': {'4': {..._message, 'id': 4}},
        'has_more': true, 'last_read_id': 9,
      }, 'g-1')!;
      expect(page.messages.single.id, 9);
      expect(page.replies.keys, [4]);
      expect((page.hasMore, page.lastReadId, page.kept), (true, 9, null));
    });

    test('a chat they kept', () async {
      const row = {'ref': 'g-3', 'name': 'Uist', 'how': 'left',
        'left_at': '2026-12-22 10:00:00', 'last_message': {'id': 3}};
      answer({
        'groups': [], 'invitations': [],
        'kept': [row, {...row, 'ref': 'g-4', 'how': 'removed'}, {'ref': ''},
          'odd'],
      });
      expect([for (final k in (await api.list()).kept)
        (k.ref, k.name, k.how, k.leftAt)], [
        ('g-3', 'Uist', 'You left', '2026-12-22 10:00:00'),
        ('g-4', 'Uist', 'You were removed', '2026-12-22 10:00:00'),
      ]);
      // As a server from before them answers.
      answer({'groups': [], 'invitations': []});
      expect((await api.list()).kept, isEmpty);

      final page = GroupPage.fromJson({
        'messages': [{..._message, 'changed_after': true, 'text': null}],
        'kept': {'name': 'Uist', 'how': 'removed', 'left_at': 'x'},
      }, 'g-3')!;
      expect((page.kept!.ref, page.kept!.name, page.kept!.removed),
          ('g-3', 'Uist', true));
      expect(page.messages.single.changedAfter, isTrue);
      expect(page.messages.single.withLiked(false).changedAfter, isTrue);
    });

    test('deleting one that is gone already is as good', () async {
      answer({'detail': 'Group not found'}, status: 404);
      await api.deleteKept('g-3');
      answer({'detail': 'x'}, status: 503);
      await expectLater(api.deleteKept('g-3'), throwsA(isA<GroupFailure>()));
    });

    test('a missing or a wrong field never throws', () {
      final readers = <Map<String, Object?>, Object? Function(
          Map<String, dynamic>)>{
        _group: GroupSummary.fromJson,
        _invitation: GroupInvitation.fromJson,
        _details: GroupDetails.fromJson,
        _message: GroupMessage.fromJson,
        _person: GroupPerson.fromJson,
        _group['last_message'] as Map<String, Object?>:
            GroupLastMessage.fromJson,
        (_details['members'] as List).first as Map<String, Object?>:
            GroupMember.fromJson,
        const {'messages': [_message], 'replies': {'4': _message},
          'has_more': true, 'last_read_id': 9, 'kept': {'name': 'Uist'}}:
            (json) => GroupPage.fromJson(json, 'g-1'),
        const {'ref': 'g-3', 'name': 'Uist', 'how': 'left', 'left_at': 'x'}:
            KeptGroup.fromJson,
      };
      for (final MapEntry(key: whole, value: read) in readers.entries) {
        for (final field in whole.keys) {
          read({...whole}..remove(field));
          for (final odd in _odd) {
            read({...whole, field: odd});
          }
        }
      }
    });

    test('what could not be opened or shown is left out, and the rest stays',
        () async {
      answer({
        'groups': [null, 'x', {..._group, 'ref': ''}, _group],
        'invitations': [{'name': 'no ref'}, _invitation],
      });
      final list = await api.list();
      expect([for (final g in list.groups) g.ref], ['g-1']);
      expect([for (final i in list.invitations) i.ref], ['g-2']);
      expect(GroupPage.fromJson(
              {'messages': [{'text': 'no id'}, _message]}, 'g-1')!
          .messages.single.id, 9);
    });
  });

  group('failed is never empty', () {
    test('no answer', () async {
      for (final error in [
        const SocketException('down'), TimeoutException('slow'),
        http.ClientException('cut'),
      ]) {
        GroupApi.client = MockClient((_) async => throw error);
        await expectLater(api.list(), throwsA(isA<GroupFailure>()
            .having((f) => f.offline, 'offline', isTrue)
            .having((f) => f.message, 'message', GroupFailure.offlineMessage)));
      }
    });

    test('an answer that is not one', () async {
      for (final body in ['<html>', '[]', '{}', '{"groups": []}',
        '{"groups": null, "invitations": []}']) {
        answer(body);
        await expectLater(api.list(), throwsA(isA<GroupFailure>()
            .having((f) => f.offline, 'offline', isFalse)
            .having((f) => f.message, 'message', GroupFailure.serverMessage)),
            reason: body);
      }
      answer('{}');
      await expectLater(api.messages('g-1'), throwsA(isA<GroupFailure>()));
      await expectLater(api.details('g-1'), throwsA(isA<GroupFailure>()));
      await expectLater(api.like('g-1', 9, liked: true),
          throwsA(isA<GroupFailure>()));
    });

    test('no groups is an answer', () async {
      answer({'groups': [], 'invitations': []});
      final list = await api.list();
      expect([...list.groups, ...list.invitations], isEmpty);
    });

    test('a refusal keeps the words of the server', () async {
      answer({'detail': 'Group not found'}, status: 404);
      await expectLater(api.details('g-1'), throwsA(isA<GroupFailure>()
          .having((f) => f.message, 'message', 'Group not found')
          .having((f) => f.gone, 'gone', isTrue)));
    });

    test('a list of faults is not shown to anybody', () async {
      answer({'detail': [{'msg': 'field required'}]}, status: 422);
      await expectLater(api.rename('g-1', 'Skye'), throwsA(isA<GroupFailure>()
          .having((f) => f.message, 'message', GroupFailure.serverMessage)));
    });

    test('a changed key is a code, and other conflicts are not', () async {
      Future<GroupMessage> send() => api.send('g-1',
          sealed: 'c2VhbGVk', keyVersion: 1, clientId: 'abcdefgh');
      answer({'detail': {'code': 'key_changed'}}, status: 409);
      await expectLater(send(), throwsA(isA<GroupFailure>()
          .having((f) => f.keyChanged, 'keyChanged', isTrue)
          .having((f) => f.message, 'message', GroupFailure.serverMessage)));
      answer({'detail': 'Please try again.'}, status: 409);
      await expectLater(send(), throwsA(isA<GroupFailure>()
          .having((f) => f.keyChanged, 'keyChanged', isFalse)
          .having((f) => f.message, 'message', 'Please try again.')));
    });
  });

  test('each call asks for its own route, and says only what it has to',
      () async {
    final photo = Uint8List.fromList([1, 2, 3]);
    // Every answer at once: each call finds its own in it.
    answer({..._message, ..._group, ..._details, 'role': 'admin',
      'messages': [], 'likes': 1, 'liked': true, 'id': 9});
    final calls = <(Future<Object?> Function(), String, String, Object?)>[
      (() => api.create(name: 'Skye', inviteIds: ['u-1'], clientId: 'abcdefgh'),
        'POST', '',
        {'name': 'Skye', 'invite_ids': ['u-1'], 'client_id': 'abcdefgh'}),
      (() => api.details('g-1'), 'GET', '/g-1', null),
      (() => api.rename('g-1', 'Goa'), 'PATCH', '/g-1', {'name': 'Goa'}),
      (() => api.removePhoto('g-1'), 'DELETE', '/g-1/photo', null),
      (() => api.mute('g-1', hours: 8), 'PUT', '/g-1/mute', {'hours': 8.0}),
      (() => api.mute('g-1'), 'PUT', '/g-1/mute', {'hours': null}),
      (() => api.unmute('g-1'), 'DELETE', '/g-1/mute', null),
      (() => api.close('g-1'), 'DELETE', '/g-1', null),
      (() => api.invite('g-1', ['u-3']), 'POST', '/g-1/invites',
        {'ids': ['u-3']}),
      (() => api.cancelInvite('g-1', 'u/3'), 'DELETE', '/g-1/invites/u%2F3',
        null),
      (() => api.accept('g-1'), 'POST', '/g-1/accept', null),
      (() => api.decline('g-1'), 'POST', '/g-1/decline', null),
      (() => api.leave('g-1'), 'POST', '/g-1/leave', <String, Object?>{}),
      (() => api.deleteKept('g-1'), 'DELETE', '/g-1/kept', null),
      (() => api.leave('g-1', successorId: 'u-1'), 'POST', '/g-1/leave',
        {'successor_id': 'u-1'}),
      (() => api.removeMember('g-1', 'u-1'), 'DELETE', '/g-1/members/u-1',
        null),
      (() => api.setAdmin('g-1', 'u-1', admin: true), 'PUT',
        '/g-1/members/u-1/role', {'role': 'admin'}),
      (() => api.setAdmin('g-1', 'u-1', admin: false), 'PUT',
        '/g-1/members/u-1/role', {'role': 'member'}),
      (() => api.messages('g-1'), 'GET', '/g-1/messages', null),
      (() => api.messages('g-1', before: 9), 'GET', '/g-1/messages?before=9',
        null),
      (() => api.messages('g-1', after: 9), 'GET', '/g-1/messages?after=9',
        null),
      (() => api.send('g-1', sealed: 's', keyVersion: 2, clientId: 'abcdefgh'),
        'POST', '/g-1/messages',
        {'text': 's', 'encrypted': true, 'key_version': 2,
          'client_id': 'abcdefgh'}),
      (() => api.send('g-1', sealed: 's', keyVersion: 2, clientId: 'abcdefgh',
          replyToId: 4), 'POST', '/g-1/messages',
        {'text': 's', 'encrypted': true, 'key_version': 2,
          'client_id': 'abcdefgh', 'reply_to_id': 4}),
      (() => api.edit('g-1', 9, sealed: 's', keyVersion: 2), 'PATCH',
        '/g-1/messages/9', {'text': 's', 'encrypted': true, 'key_version': 2}),
      (() => api.delete('g-1', 9), 'DELETE', '/g-1/messages/9', null),
      (() => api.like('g-1', 9, liked: false), 'POST', '/g-1/messages/9/like',
        {'liked': false}),
      (() => api.read('g-1', 9), 'POST', '/g-1/read', {'message_id': 9}),
      (() => api.reportMessage('g-1', 9, reason: 'Spam'), 'POST',
        '/g-1/messages/9/report', {'reason': 'Spam'}),
      (() => api.reportName('g-1', 'Skye', reason: 'Spam', note: 'n'), 'POST',
        '/g-1/report',
        {'about': 'name', 'shown': 'Skye', 'reason': 'Spam', 'note': 'n'}),
      (() => api.reportPhoto('g-1', '/uploads/g.jpg', reason: 'Spam'), 'POST',
        '/g-1/report',
        {'about': 'photo', 'shown': '/uploads/g.jpg', 'reason': 'Spam'}),
    ];
    for (final (call, method, path, body) in calls) {
      asked.clear();
      await call();
      final request = asked.single;
      expect(request.method, method, reason: path);
      expect('${request.url}', '${ApiConfig.baseUrl}/api/connect/groups$path');
      expect(request.body.isEmpty ? null : json.decode(request.body), body,
          reason: path);
    }

    asked.clear();
    await api.setPhoto('g-1', photo);
    expect(asked.single.method, 'POST');
    expect(asked.single.url.path, '/api/connect/groups/g-1/photo');
    expect(latin1.decode(asked.single.bodyBytes), contains('name="file"'));
  });

  test('a like that was counted by others too', () async {
    answer({'liked': true, 'likes': 4});
    expect(await api.like('g-1', 9, liked: true), (liked: true, likes: 4));
  });
}
