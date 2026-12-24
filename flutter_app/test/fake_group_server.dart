import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_app/groups/group_api.dart';
import 'package:flutter_app/services/connect_crypto.dart';
import 'package:flutter_app/services/connect_service.dart';
import 'package:flutter_app/services/secure_http.dart' as http;
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// One group, "Skye" (g-1), as its server would answer about it. Ada is the
/// traveller; Ben and Cy are in it too. It keeps what it is sent, and
/// remembers a client_id as the server does.
class FakeGroupServer {
  FakeGroupServer({this.role = 'admin'});

  String role;
  String name = 'Skye';
  String? photo;
  bool muted = false;

  /// 'left' or 'removed' once Ada is out of it: she still has its chat, and
  /// every other question about it is answered as if there were none.
  String? out;

  /// What they called it when she went. It may be another by now.
  String nameThen = 'Skye';
  bool blockedCy = false;
  List<Map<String, Object?>> others = [
    person('u-ben', 'Ben'),
    person('u-cy', 'Cy'),
  ];
  List<Map<String, Object?>> invited = [];
  List<Map<String, Object?>> friends = [
    person('u-ben', 'Ben'),
    person('u-dee', 'Dee'),
  ];

  /// Rows as they would arrive, oldest first.
  final List<Map<String, Object?>> messages = [];
  int version = 1;
  int lastRead = 0;

  /// "METHOD path" of everything asked, the path after the group.
  final List<String> asked = [];
  final List<Object?> bodies = [];

  /// Asked before anything is answered. It may throw, or answer instead.
  http.Response? Function(String what)? instead;

  /// Waited for once an answer is made, so that it can arrive late.
  Future<void>? Function(String what)? slow;

  static Map<String, Object?> person(String id, String name) =>
      {'public_id': id, 'name': name, 'role': 'member'};

  static String key(int version) =>
      base64Encode(List.generate(32, (i) => (i * 7 + version) % 256));

  Map<String, Object?> get summary => {
        'ref': 'g-1',
        'name': name,
        'photo_url': photo,
        'people': others.length + 1 + invited.length,
        'role': role,
        'muted': muted,
      };

  /// Add a message as somebody would send it, sealed.
  Future<Map<String, Object?>> say(String? who, String words,
      {int? replyTo, String? at}) async {
    final sealed = await ConnectCrypto.encryptGroup('g-1', words);
    return add({
      'text': sealed.text,
      'encrypted': true,
      'key_version': sealed.keyVersion,
      'mine': who == null,
      'sender': who == null
          ? person('u-ada', 'Ada')
          : person('u-${who.toLowerCase()}', who),
      'reply_to_id': replyTo,
      'created_at': ?at,
    });
  }

  Map<String, Object?> add(Map<String, Object?> row) {
    final full = {
      'id': messages.length + 1,
      'kind': 'text',
      'mine': false,
      'likes': 0,
      'liked': false,
      'created_at': DateTime.now().toUtc().toIso8601String().split('.').first
          .replaceFirst('T', ' '),
      ...row,
    };
    messages.add(full);
    return full;
  }

  void tell(String type, [Map<String, Object?> more = const {}]) =>
      ConnectService.instance
          .receive(json.encode({'type': type, 'ref': 'g-1', ...more}));

  http.Response _ok(Object body) => http.Response.bytes(
      utf8.encode(json.encode(body)), 200,
      headers: {'content-type': 'application/json; charset=utf-8'});

  static http.Response refuse(int status, Object detail) =>
      http.Response(json.encode({'detail': detail}), status);

  Future<http.Response> answer(http.Request request) async {
    final before = asked.length;
    final made = await _made(request);
    if (asked.length > before) await slow?.call(asked[before]);
    return made;
  }

  Future<http.Response> _made(http.Request request) async {
    if (request.url.path.startsWith('/api/connect/matches/')) {
      return _ok({
        'matches': [
          for (final f in friends)
            {'other': {'id': f['public_id'], 'display_name': f['name']}},
        ],
      });
    }
    final path =
        request.url.path.replaceFirst('/api/connect/groups/g-1', '');
    final what = '${request.method} $path';
    asked.add(what);
    final isJson =
        request.headers['content-type']?.contains('json') ?? false;
    final body = isJson && request.body.isNotEmpty
        ? json.decode(request.body) as Map
        : const {};
    bodies.add(body);
    final other = instead?.call(what);
    if (other != null) return other;
    if (out != null &&
        !const {'GET /messages', 'POST /key', 'DELETE /kept'}.contains(what) &&
        !(request.method == 'POST' && path.endsWith('/report'))) {
      return refuse(404, 'Group not found');
    }

    if (what == 'GET ') {
      return _ok({
        ...summary,
        'created_at': '2026-12-01 10:00:00',
        'members': [
          {'public_id': 'u-ada', 'name': 'Ada', 'role': role, 'me': true},
          for (final o in others)
            {...o, 'blocked': blockedCy && o['name'] == 'Cy'},
        ],
        'invited': invited,
      });
    }
    if (what == 'POST /key') {
      return _ok({
        'version': version,
        'keys': {for (var v = 1; v <= version; v++) '$v': key(v)},
      });
    }
    if (what == 'GET /messages') {
      final before = int.tryParse(request.url.queryParameters['before'] ?? '');
      final seen = [
        for (final m in messages)
          if (before == null || (m['id'] as int) < before) m,
      ];
      final page = seen.skip(seen.length > 50 ? seen.length - 50 : 0).toList();
      final here = {for (final m in page) m['id']};
      return _ok({
        'messages': page,
        'replies': {
          for (final m in page)
            if (m['reply_to_id'] != null && !here.contains(m['reply_to_id']))
              '${m['reply_to_id']}': messages
                  .firstWhere((q) => q['id'] == m['reply_to_id']),
        },
        'has_more': page.length < seen.length,
        'last_read_id': out == null ? lastRead : null,
        if (out != null)
          'kept': {
            'name': nameThen, 'how': out, 'left_at': '2026-12-02 10:00:00',
          },
      });
    }
    if (what == 'POST /messages') {
      if (body['key_version'] != version) {
        return refuse(409, {'code': 'key_changed'});
      }
      for (final m in messages) {
        if (m['client_id'] == body['client_id']) return _ok(m);
      }
      return _ok(add({
        'text': body['text'],
        'encrypted': true,
        'key_version': body['key_version'],
        'client_id': body['client_id'],
        'reply_to_id': body['reply_to_id'],
        'mine': true,
        'sender': person('u-ada', 'Ada'),
      }));
    }
    if (what == 'POST /read') {
      lastRead = body['message_id'] as int;
      return _ok({'ok': true});
    }
    final one = RegExp(r'/messages/(\d+)(/like)?$').firstMatch(path);
    if (one != null) {
      final m = messages[int.parse(one[1]!) - 1];
      if (one[2] != null) {
        m['liked'] = body['like'] ?? body['liked'] ?? true;
        m['likes'] = m['liked'] == true ? 1 : 0;
        return _ok({'liked': m['liked']!, 'likes': m['likes']!});
      }
      if (request.method == 'PATCH') {
        m.addAll({
          'text': body['text'],
          'key_version': body['key_version'],
          'edited_at': '2026-12-01 10:00:00',
        });
        return _ok(m);
      }
      m.addAll({'deleted': true, 'text': null, 'encrypted': false});
      return _ok({'ok': true});
    }
    if (path == '/mute') muted = request.method == 'PUT';
    if (what == 'PATCH ') name = body['name'] as String;
    if (const {'', '/photo', '/accept'}.contains(path)) return _ok(summary);
    return _ok({'ok': true});
  }

  /// Point the app at this server, signed in and unlocked. In setUp.
  Future<void> start() async {
    SharedPreferences.setMockInitialValues({'user_email': 'ada@example.com'});
    GroupApi.client = MockClient(answer);
    FlutterSecureStorage.setMockInitialValues({});
    await ConnectCrypto.bindAccount(null);
    await ConnectCrypto.bindAccount('ada@example.com');
    await ConnectCrypto.setGateEnabled(true);
    await ConnectCrypto.unlock();
  }
}

/// Open [page] over another, so that it can be left.
Future<void> openOver(WidgetTester tester, Widget Function() page,
    {Size size = const Size(400, 800), double text = 1}) async {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1;
  tester.platformDispatcher.textScaleFactorTestValue = text;
  addTearDown(tester.view.reset);
  addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
  await tester.pumpWidget(MaterialApp(
    home: Builder(
      builder: (context) => Scaffold(
        body: TextButton(
          onPressed: () => Navigator.push(
              context, MaterialPageRoute<void>(builder: (_) => page())),
          child: const Text('open'),
        ),
      ),
    ),
  ));
  await tester.tap(find.text('open'));
  await tester.pump();
  // Whose account it is was settled in setUp, outside the fake clock, and only
  // out there does anything that waits for that go on.
  await tester.runAsync(() => pumpEventQueue(times: 3));
  await settle(tester);
}

/// Long enough for answers, their decoding and what they set in motion. Not
/// pumpAndSettle: a spinner that stays would hang it instead of failing.
Future<void> settle(WidgetTester tester) async {
  for (var i = 0; i < 12; i++) {
    await tester.pump(const Duration(milliseconds: 60));
  }
}
