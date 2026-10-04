import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:flutter_app/services/app_sync.dart';

/// `GET /users/{email}/progress` was asked twice for every open of the app:
/// once by Explore (a raw GET with the email pasted into the path unencoded)
/// and once by Profile's refresh, neither knowing about the other. Both now go
/// through [ProgressSync.refresh]. These pin that it sends one encoded request
/// for any number of callers, trusts an answer applied under a minute ago (a
/// visit claim's included, once this account's own request has answered),
/// keeps what it had through a failure, and never applies a reply to an
/// account that has since signed out, nor one older than a claim.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  final sync = ProgressSync.instance;
  late http.Client original;

  const email = 'a@b.com';

  Map<String, dynamic> payload(int level) => {
        'total_xp': level * 20,
        'level': level,
        'xp_into_level': 5,
        'xp_for_next_level': 40,
        'level_progress': 0.125,
        'completed_count': level + 1,
        'completed_place_ids': [1, 2, 3],
      };

  /// Every URL the client was asked for, in order.
  late List<String> urls;

  /// A client answering every request with [level]'s payload, held on [gate]
  /// when one is given.
  http.Client answering(int level, {Completer<void>? gate}) =>
      MockClient((req) async {
        urls.add(req.url.toString());
        if (gate != null) await gate.future;
        return http.Response(jsonEncode(payload(level)), 200);
      });

  setUpAll(() => original = sync.client);

  setUp(() {
    SharedPreferences.setMockInitialValues({'user_email': email});
    sync.clear();
    urls = [];
    sync.client = answering(4);
  });

  tearDown(() {
    sync.clear();
    sync.client = original;
  });

  test('two callers at once share one request, sent with the email encoded',
      () async {
    final gate = Completer<void>();
    sync.client = answering(4, gate: gate);

    final first = sync.refresh(email);
    final second = sync.refresh(email);
    gate.complete();
    final results = await Future.wait([first, second]);

    expect(urls, hasLength(1));
    expect(urls.single, contains('/api/app/users/a%40b.com/progress'));
    expect(urls.single, isNot(contains('a@b.com')),
        reason: "an email is not a path segment: a '/', '?' or '#' in one "
            'names a different resource');
    expect(results[0]?['level'], 4);
    expect(results[1]?['level'], 4);
    expect(sync.hasData, isTrue);
    expect(sync.level, 4);
    expect(sync.completedPlaceIds, {1, 2, 3});
  });

  test('a second refresh within a minute sends nothing', () async {
    await sync.refresh(email);
    expect(urls, hasLength(1));

    await sync.refresh(email);

    expect(urls, hasLength(1),
        reason: 'Explore and Profile opening a second apart ask once');
  });

  test('maxAge zero asks again', () async {
    await sync.refresh(email);
    sync.client = answering(6);

    final result = await sync.refresh(email, maxAge: Duration.zero);

    expect(urls, hasLength(2));
    expect(result?['level'], 6);
    expect(sync.level, 6);
  });

  test('maxAge zero still joins a request in flight', () async {
    final gate = Completer<void>();
    sync.client = answering(4, gate: gate);

    final first = sync.refresh(email);
    final second = sync.refresh(email, maxAge: Duration.zero);
    gate.complete();
    await Future.wait([first, second]);

    expect(urls, hasLength(1),
        reason: 'a request sent a moment ago is as fresh as a new one');
  });

  test("a visit claim's apply restarts the minute", () async {
    await sync.refresh(email);
    await Future<void>.delayed(const Duration(milliseconds: 200));
    sync.apply(payload(5));

    // 200 ms since the refresh, a moment since the claim.
    await sync.refresh(email, maxAge: const Duration(milliseconds: 100));

    expect(urls, hasLength(1),
        reason: 'the claim response already carried the new totals');
    expect(sync.level, 5);
  });

  test('a claim applied after clear() is not fresh for the next account',
      () async {
    // The offline queue's sync and a late claim response can both apply the
    // signed-out account's totals after clear(). Taken as fresh, Explore
    // skipped the next account's request and painted the old level.
    sync.clear();
    sync.apply(payload(9));

    await sync.refresh(email);

    expect(urls, hasLength(1));
    expect(sync.level, 4);
  });

  test('a reply sent before a claim does not overwrite it', () async {
    final gate = Completer<void>();
    sync.client = answering(4, gate: gate);
    final pending = sync.refresh(email);

    sync.apply(payload(5));
    gate.complete();

    expect(await pending, isNull,
        reason: 'null, or Profile would apply the older totals itself');
    expect(sync.level, 5);
  });

  test('a 500 returns null and keeps what was there', () async {
    sync.apply(payload(5));
    sync.client = MockClient((req) async {
      urls.add(req.url.toString());
      return http.Response('boom', 500);
    });

    expect(await sync.refresh(email, maxAge: Duration.zero), isNull);

    expect(urls, hasLength(1));
    expect(sync.hasData, isTrue);
    expect(sync.level, 5,
        reason: 'a network failure is not news about the traveller');
  });

  test('a request that throws returns null and is not fresh', () async {
    sync.client = MockClient((req) async {
      urls.add(req.url.toString());
      throw http.ClientException('offline');
    });

    expect(await sync.refresh(email), isNull);
    expect(sync.hasData, isFalse);

    sync.client = answering(4);
    await sync.refresh(email);

    expect(urls, hasLength(2),
        reason: 'only an answer applied is fresh; a failure asks again');
    expect(sync.level, 4);
  });

  test('a payload apply rejects is still handed back, not thrown', () async {
    // apply() is strictly typed (a non-int id throws). Profile shows a
    // payload like this on its own page; a throw would escape its unawaited
    // load as a crash.
    sync.client = MockClient((req) async => http.Response(
        jsonEncode({...payload(7), 'completed_place_ids': ['x']}), 200));

    final result = await sync.refresh(email);

    expect(result?['level'], 7);
  });

  test('a reply for an account that has signed out is dropped', () async {
    final gate = Completer<void>();
    sync.client = answering(4, gate: gate);

    final pending = sync.refresh(email);
    await (await SharedPreferences.getInstance())
        .setString('user_email', 'someone@else.com');
    gate.complete();

    expect(await pending, isNull);
    expect(sync.hasData, isFalse,
        reason: "the previous account's level must not reach the next one");
    expect(sync.level, 0);
  });

  test('clear() forgets a request in flight and drops its reply', () async {
    // _logOut calls clear() before prefs.clear(): in between, prefs still name
    // the account, so only clear() itself can stop the old reply.
    final gate = Completer<void>();
    sync.client = answering(4, gate: gate);
    final old = sync.refresh(email);

    sync.clear();
    sync.client = answering(8);
    await sync.refresh(email);
    expect(urls, hasLength(2), reason: 'the new request must not join the old');
    expect(sync.level, 8);

    gate.complete();
    expect(await old, isNull);
    expect(sync.level, 8);
  });

  test('clear() forgets freshness', () async {
    await sync.refresh(email);
    sync.clear();

    await sync.refresh(email);

    expect(urls, hasLength(2));
  });

  test('Explore sends no /progress request of its own', () {
    final code = File('lib/explore_page.dart')
        .readAsStringSync()
        .replaceAll('\r\n', '\n')
        .split('\n')
        .map((line) => line.replaceFirst(RegExp(r'//.*$'), ''))
        .join('\n');

    expect(code, isNot(contains('/progress')),
        reason: 'it fetched with the email unencoded, and alongside Profile');
    expect(code, contains('ProgressSync.instance.refresh('));
  });
}
