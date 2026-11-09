// Offline Nearby reports are queued on the phone and posted when the network
// returns. Every non-200 used to delete the report, so a deploy's 502, a 429
// or a flaky gateway quietly threw away a safety report the server never saw.
//
// What /api/app/mesh-reports really answers (backend/main.py,
// create_mesh_report and the middleware in front of it):
//   200  received -- including a duplicate, which the route answers as 200
//   400  no node id after sanitising, or the sanitiser refused the body
//   401  not signed in as the reporter (missing, expired or someone else's
//        token)
//   413  body over the JSON cap
//   422  schema validation (a field missing or the wrong type)
//   429 / 5xx  rate limiting, the proxy during a deploy, a crash
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_app/services/mesh_report_queue.dart';
import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';

class _Server {
  final List<Object> answers; // http.Response, or an Object to throw
  final Object Function(Map<String, dynamic> body)? byBody;
  final List<Map<String, dynamic>> bodies = [];
  _Server(this.answers) : byBody = null;
  _Server.by(this.byBody) : answers = [];

  int get calls => bodies.length;

  Future<http.Response> post(Uri url,
      {Map<String, String>? headers, Object? body}) async {
    final decoded = jsonDecode(body as String) as Map<String, dynamic>;
    bodies.add(decoded);
    final next = byBody != null
        ? byBody!(decoded)
        : answers.length > 1
            ? answers.removeAt(0)
            : answers.first;
    if (next is http.Response) return next;
    throw next;
  }
}

http.Response _r(int status, {Map<String, String> headers = const {}}) =>
    http.Response('{}', status, headers: headers);

void main() {
  late DateTime now;
  late List<String> dropped;

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    now = DateTime.utc(2026, 11, 9, 12);
    dropped = [];
  });

  MeshReportQueue queueFor(_Server server) => MeshReportQueue.forTest(
        post: server.post,
        now: () => now,
        onDropped: (name, detail) => dropped.add('$name: $detail'),
      );

  Future<void> file(MeshReportQueue q, {String nodeId = 'node-1'}) async {
    await q.fileReport(
      reporterEmail: 'a@example.com',
      nodeId: nodeId,
      peerName: 'Peer',
      reason: 'Scam or spam',
      context: 'chat',
      messageText: 'buy now',
    );
    await q.syncNow(); // waits for the sync fileReport started
  }

  test('a 200 removes the report, and only the report fields are posted',
      () async {
    final server = _Server([_r(200)]);
    final q = queueFor(server);
    await file(q);
    expect(server.calls, 1);
    expect(q.pending.value, 0);
    expect(server.bodies.single.keys.toSet(), {
      'reporter_email', 'node_id', 'peer_name', 'reason', 'context',
      'message_text', 'captured_at',
    });
  });

  test('a 500 keeps the report and backs off before trying again', () async {
    final server = _Server([_r(500), _r(500), _r(200)]);
    final q = queueFor(server);
    await file(q);
    expect(server.calls, 1);
    expect(q.pending.value, 1);

    await q.syncNow(); // still inside the first backoff
    expect(server.calls, 1);

    now = now.add(const Duration(seconds: 31));
    await q.syncNow();
    expect(server.calls, 2, reason: 'first backoff is about 30 seconds');
    expect(q.pending.value, 1);

    now = now.add(const Duration(seconds: 45));
    await q.syncNow();
    expect(server.calls, 2, reason: 'the second backoff is longer');

    now = now.add(const Duration(seconds: 20));
    await q.syncNow();
    expect(server.calls, 3);
    expect(q.pending.value, 0);
    expect(dropped, isEmpty);
  });

  test('a 429 keeps the report and honours Retry-After in seconds', () async {
    final server = _Server([
      _r(429, headers: {'retry-after': '120'}),
      _r(200),
    ]);
    final q = queueFor(server);
    await file(q);
    expect(q.pending.value, 1);

    now = now.add(const Duration(seconds: 90));
    await q.syncNow();
    expect(server.calls, 1, reason: 'the server asked for 120 seconds');

    now = now.add(const Duration(seconds: 31));
    await q.syncNow();
    expect(server.calls, 2);
    expect(q.pending.value, 0);
  });

  test('a 429 honours Retry-After as an HTTP date', () async {
    final server = _Server([
      _r(429, headers: {
        'retry-after': HttpDate.format(now.add(const Duration(minutes: 10))),
      }),
      _r(200),
    ]);
    final q = queueFor(server);
    await file(q);

    now = now.add(const Duration(minutes: 9));
    await q.syncNow();
    expect(server.calls, 1);

    now = now.add(const Duration(minutes: 2));
    await q.syncNow();
    expect(server.calls, 2);
    expect(q.pending.value, 0);
  });

  for (final status in [400, 413, 422]) {
    test('a $status is a permanent rejection: removed, and said so', () async {
      final server = _Server([_r(status)]);
      final q = queueFor(server);
      await file(q);
      expect(q.pending.value, 0);
      expect(dropped, hasLength(1));
      expect(dropped.single, contains('$status'));
    });
  }

  for (final error in <Object>[
    const SocketException('no route to host'),
    http.ClientException('connection closed'),
    TimeoutException('deadline'),
  ]) {
    test('a network failure (${error.runtimeType}) keeps the report',
        () async {
      final server = _Server([error, _r(200)]);
      final q = queueFor(server);
      await file(q);
      expect(q.pending.value, 1);
      expect(dropped, isEmpty);

      now = now.add(const Duration(minutes: 2));
      await q.syncNow();
      expect(server.calls, 2);
      expect(q.pending.value, 0);
    });
  }

  test('coming back online retries at once after a network failure', () async {
    final server = _Server([const SocketException('offline'), _r(200)]);
    final q = queueFor(server);
    await file(q);
    await q.syncNow();
    expect(server.calls, 1, reason: 'held after the network failure');

    await q.onlineAgain();
    expect(server.calls, 2);
    expect(q.pending.value, 0);
  });

  test('a report and its backoff survive an app restart', () async {
    final first = _Server([_r(503)]);
    await file(queueFor(first));

    final second = _Server([_r(200)]);
    final restarted = queueFor(second);
    await restarted.syncNow();
    expect(restarted.pending.value, 1);
    expect(second.calls, 0, reason: 'the backoff was saved with the report');

    now = now.add(const Duration(minutes: 1));
    await restarted.syncNow();
    expect(second.calls, 1);
    expect(restarted.pending.value, 0);
  });

  test('a backoff set under a wrong clock does not strand the report',
      () async {
    now = DateTime.utc(2030, 1, 1); // booted with a bad clock
    final first = _Server([_r(500)]);
    await file(queueFor(first));

    now = DateTime.utc(2026, 11, 9, 12, 1); // the clock is corrected
    final second = _Server([_r(200)]);
    final restarted = queueFor(second);
    await restarted.syncNow();
    expect(second.calls, 1);
    expect(restarted.pending.value, 0);
  });

  test('a report queued by an older build (no retry state) still sends',
      () async {
    SharedPreferences.setMockInitialValues({
      'mesh_report_queue': jsonEncode([
        {
          'reporter_email': 'a@example.com',
          'node_id': 'n',
          'peer_name': 'P',
          'reason': 'Other',
          'context': 'chat',
          'message_text': '',
          'captured_at': '2026-11-01T00:00:00.000Z',
        }
      ]),
    });
    final server = _Server([_r(200)]);
    final q = queueFor(server);
    await q.syncNow();
    expect(server.calls, 1);
    expect(q.pending.value, 0);
  });

  test('one report the server keeps failing does not starve the others',
      () async {
    final server = _Server.by(
        (b) => b['node_id'] == 'poison' ? _r(500) : _r(200));
    final q = queueFor(server);
    await file(q, nodeId: 'poison');
    await file(q, nodeId: 'fine'); // filed while the queue is held
    for (var i = 0; i < 4; i++) {
      now = now.add(const Duration(minutes: 2));
      await q.syncNow();
    }
    expect(server.bodies.map((b) => b['node_id']), contains('fine'));
    expect(q.pending.value, 1, reason: 'only the failing report is left');
  });

  test('a 401 for one report does not stop the pass for the next', () async {
    final server = _Server.by(
        (b) => b['node_id'] == 'old-account' ? _r(401) : _r(200));
    final q = queueFor(server);
    await file(q, nodeId: 'old-account');
    now = now.add(const Duration(minutes: 1)); // its backoff has passed
    await file(q, nodeId: 'current');
    expect(server.bodies.map((b) => b['node_id']),
        ['old-account', 'old-account', 'current']);
    expect(q.pending.value, 1);
  });

  group('the cap', () {
    Future<void> refuseFor(MeshReportQueue q, Duration span) async {
      final end = now.add(span);
      while (now.isBefore(end)) {
        now = now.add(const Duration(hours: 7)); // past the longest backoff
        await q.syncNow();
      }
    }

    test('a report refused for over 30 days is dropped, and said so',
        () async {
      final server = _Server([_r(500)]);
      final q = queueFor(server);
      await file(q);
      await refuseFor(q, const Duration(days: 29));
      expect(q.pending.value, 1, reason: 'many refusals, but not 30 days');

      await refuseFor(q, const Duration(days: 2));
      expect(q.pending.value, 0);
      expect(dropped.single, contains('mesh_report_expired'));
      expect(dropped.single, contains('500'));
    });

    test('many refusals in a short outage never drop a report', () async {
      final server = _Server([_r(502)]);
      final q = queueFor(server);
      await file(q);
      for (var i = 0; i < 60; i++) {
        now = now.add(const Duration(hours: 7));
        await q.syncNow();
      }
      // 60 refusals over about 17 days: a long outage, still deliverable.
      expect(q.pending.value, 1);
      expect(dropped, isEmpty);
    });

    test('days offline never count towards the cap', () async {
      final server = _Server([const SocketException('offline')]);
      final q = queueFor(server);
      await file(q);
      await refuseFor(q, const Duration(days: 60));
      expect(q.pending.value, 1);
      expect(dropped, isEmpty);
    });

    test('a 401 (not signed in as the reporter) never expires', () async {
      final server = _Server([_r(401)]);
      final q = queueFor(server);
      await file(q);
      await refuseFor(q, const Duration(days: 45));
      expect(q.pending.value, 1);
      expect(dropped, isEmpty);
    });
  });
}
