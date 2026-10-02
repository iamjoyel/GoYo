import 'dart:async';
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:flutter_app/api_config.dart';
import 'package:flutter_app/services/app_sync.dart';
import 'package:flutter_app/services/profile_cache.dart';

/// The Profile tab cached nothing. Every open made three SEQUENTIAL GETs --
/// `/user`, `/saved-places`, `/progress` -- each on the default 30 s deadline,
/// with the email pasted into the path unencoded, and painted "Level 0" and
/// "0 saved spots" until all three had come back. ProfileCache keeps the last
/// numbers on disk so the page can paint from them, and refreshes all three at
/// once. These tests pin what it may keep (never the coin vault), whose numbers
/// it may show (only the account that wrote them), that "never measured" stays
/// null instead of zero, and that the three requests really overlap.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  final cache = ProfileCache.instance;
  late http.Client original;
  late http.Client originalProgress;

  /// A full `/progress` payload, including the two fields that must never be
  /// written to disk.
  const progressPayload = <String, dynamic>{
    'total_xp': 140,
    'level': 7,
    'xp_into_level': 20,
    'xp_for_next_level': 80,
    'level_progress': 0.25,
    'completed_count': 12,
    'completed_place_ids': [1, 2, 3],
    'vault': 'opaque-coin-vault',
  };

  const displayFields = <String, dynamic>{
    'total_xp': 140,
    'level': 7,
    'xp_into_level': 20,
    'xp_for_next_level': 80,
    'level_progress': 0.25,
    'completed_count': 12,
  };

  /// What a healthy backend answers for each of the three Profile requests.
  http.Response healthy(http.Request req) {
    final path = req.url.path;
    if (path.endsWith('/progress')) {
      return http.Response(jsonEncode(progressPayload), 200);
    }
    if (path.endsWith('/saved-places')) {
      return http.Response(jsonEncode([{}, {}, {}]), 200);
    }
    if (path.startsWith('/api/app/user/')) {
      return http.Response(
          jsonEncode({'profile_image_url': '/uploads/me.jpg'}), 200);
    }
    return http.Response('not found', 404);
  }

  Future<String?> rawStored() async =>
      (await SharedPreferences.getInstance()).getString('profile_cache_v1');

  /// Writes are only ever for the account signed in now, so a test that
  /// expects something on disk signs that account in first.
  void signIn(String email) =>
      SharedPreferences.setMockInitialValues({'user_email': email});

  setUpAll(() {
    original = cache.client;
    originalProgress = ProgressSync.instance.client;
  });

  setUp(() {
    signIn('ada@example.com');
    cache.client = MockClient((req) async => healthy(req));
    // /progress now goes out through ProgressSync's client. Forwarded to
    // whatever cache.client is at the time, so each test's routing still
    // answers all three requests.
    ProgressSync.instance.clear();
    ProgressSync.instance.client =
        MockClient((req) => cache.client.get(req.url, headers: req.headers));
  });

  tearDown(() {
    cache.client = original;
    ProgressSync.instance.client = originalProgress;
    ProgressSync.instance.clear();
  });

  group('on disk', () {
    test('write then read round-trips the six display fields', () async {
      await cache.writeProgress('ada@example.com', progressPayload);

      final snap = await cache.read('ada@example.com');
      expect(snap, isNotNull);
      expect(snap!.progress, displayFields);
    });

    test('another account never sees these numbers', () async {
      await cache.writeProgress('ada@example.com', progressPayload);
      await cache.writeSavedCount('ada@example.com', 4);
      expect(await cache.read('ada@example.com'), isNotNull,
          reason: 'precondition: without it the null below proves nothing');

      expect(await cache.read('bob@example.com'), isNull,
          reason: 'one account must never paint with another\'s level');
    });

    test('the same account in different case or with whitespace is found',
        () async {
      await cache.writeProgress('Ada@Example.com', progressPayload);

      final snap = await cache.read('  ada@example.COM ');
      expect(snap, isNotNull);
      expect(snap!.progress!['level'], 7);
    });

    test('a saved count never written reads back as null, not zero',
        () async {
      await cache.writeProgress('ada@example.com', progressPayload);

      final snap = await cache.read('ada@example.com');
      expect(snap!.savedCount, isNull,
          reason: 'not measured is not zero -- "0 saved spots" would be a '
              'claim about the traveller');
    });

    test('progress and saved count are written independently and both kept',
        () async {
      await cache.writeProgress('ada@example.com', progressPayload);
      await cache.writeSavedCount('ada@example.com', 9);

      final snap = await cache.read('ada@example.com');
      expect(snap!.savedCount, 9);
      expect(snap.progress, displayFields,
          reason: 'writing the count must not drop the progress beside it');
    });

    test('the stored JSON holds neither the vault nor the completed ids',
        () async {
      await cache.writeProgress('ada@example.com', progressPayload);
      await cache.writeSavedCount('ada@example.com', 2);

      final raw = await rawStored();
      expect(raw, isNotNull);
      expect(raw, isNot(contains('vault')));
      expect(raw, isNot(contains('opaque-coin-vault')));
      expect(raw, isNot(contains('completed_place_ids')));
    });

    test('sign-out\'s prefs.clear() leaves nothing to read', () async {
      await cache.writeProgress('ada@example.com', progressPayload);
      await cache.writeSavedCount('ada@example.com', 2);
      expect(await cache.read('ada@example.com'), isNotNull,
          reason: 'precondition: without it the null below proves nothing');

      await (await SharedPreferences.getInstance()).clear();

      expect(await cache.read('ada@example.com'), isNull);
    });

    test('a write for an email that is not the signed-in one stores nothing',
        () async {
      // Ada is signed in (setUp).
      await cache.writeProgress('bob@example.com', progressPayload);
      await cache.writeSavedCount('bob@example.com', 4);

      expect(await rawStored(), isNull);
      expect(await cache.read('bob@example.com'), isNull);
    });
  });

  group('refresh', () {
    test('sends the three requests at once, not one after another', () async {
      // Each request is held until all three have arrived. A sequential
      // implementation never sends the second, so it times out here instead
      // of hanging the suite.
      // Signed in: ProgressSync drops a /progress reply for anyone else.
      signIn('gate@example.com');
      final gate = Completer<void>();
      var arrived = 0;
      cache.client = MockClient((req) async {
        arrived++;
        if (arrived == 3) gate.complete();
        await gate.future;
        return healthy(req);
      });

      final result = await cache
          .refresh('gate@example.com')
          .timeout(const Duration(seconds: 2));

      expect(arrived, 3);
      expect(result.savedCount, 3);
      expect(result.progress!['level'], 7);
    });

    test('URL-encodes the email in every path', () async {
      final paths = <String>[];
      cache.client = MockClient((req) async {
        paths.add(req.url.toString());
        return healthy(req);
      });

      await cache.refresh('a@b.com');

      expect(paths, hasLength(3));
      for (final p in paths) {
        expect(p, contains('a%40b.com'));
        expect(p, isNot(contains('a@b.com')));
      }
    });

    test('returns the full /progress payload but persists only the six '
        'display fields', () async {
      final result = await cache.refresh('ada@example.com');

      // ProgressSync.apply needs completed_place_ids and vault from this.
      expect(result.progress!['vault'], 'opaque-coin-vault');
      expect(result.progress!['completed_place_ids'], [1, 2, 3]);

      final snap = await cache.read('ada@example.com');
      expect(snap!.progress, displayFields);
      expect(snap.savedCount, 3);
      final raw = await rawStored();
      expect(raw, isNot(contains('vault')));
      expect(raw, isNot(contains('completed_place_ids')));
    });

    test('a 500 on /progress fails only that part and keeps the cached '
        'progress', () async {
      await cache.writeProgress('ada@example.com', progressPayload);
      cache.client = MockClient((req) async {
        if (req.url.path.endsWith('/progress')) {
          return http.Response('boom', 500);
        }
        return healthy(req);
      });

      final result = await cache.refresh('ada@example.com');

      expect(result.progress, isNull);
      expect(result.avatarPath, '/uploads/me.jpg');
      expect(result.savedCount, 3);

      final snap = await cache.read('ada@example.com');
      expect(snap!.progress, displayFields,
          reason: 'a network failure is not news about the traveller');
      expect(snap.savedCount, 3);
    });

    test('a request that throws fails only that part', () async {
      cache.client = MockClient((req) async {
        if (req.url.path.endsWith('/saved-places')) {
          throw http.ClientException('offline');
        }
        return healthy(req);
      });

      final result = await cache.refresh('ada@example.com');

      expect(result.savedCount, isNull);
      expect(result.progress, isNotNull);
      expect(result.avatarPath, isNotNull);
      expect((await cache.read('ada@example.com'))!.savedCount, isNull);
    });

    test('a CDN avatar URL comes back in canonical /uploads/ form', () async {
      cache.client = MockClient((req) async {
        if (req.url.path.startsWith('/api/app/user/')) {
          return http.Response(
              jsonEncode(
                  {'profile_image_url': '${ApiConfig.mediaBase}/abc.jpg'}),
              200);
        }
        return healthy(req);
      });

      final result = await cache.refresh('ada@example.com');

      expect(result.avatarPath, '/uploads/abc.jpg');
    });

    test('a blank avatar is null, not an empty path', () async {
      cache.client = MockClient((req) async {
        if (req.url.path.startsWith('/api/app/user/')) {
          return http.Response(jsonEncode({'profile_image_url': ' '}), 200);
        }
        return healthy(req);
      });

      expect((await cache.refresh('ada@example.com')).avatarPath, isNull);
    });

    test('a refresh that lands after sign-out writes nothing back', () async {
      final gate = Completer<void>();
      cache.client = MockClient((req) async {
        await gate.future;
        return healthy(req);
      });

      final pending = cache.refresh('ada@example.com');
      // _logOut wipes every pref while the three requests are still out.
      await (await SharedPreferences.getInstance()).clear();
      gate.complete();
      final result = await pending;

      expect(result.savedCount, isNotNull,
          reason: 'the answer still reaches whoever asked');
      expect(result.avatarPath, isNotNull);
      // Except /progress: ProgressSync drops a reply for an account no longer
      // signed in, so the signed-out level cannot reach the shared state the
      // next account paints from -- through this page's apply() either.
      expect(result.progress, isNull);
      expect(await rawStored(), isNull,
          reason: 'the signed-out account must not be written back onto a '
              'phone that was just wiped of it');
    });

    test('a disk write that throws does not cost the refresh its network '
        'result', () async {
      // A non-String under the key makes prefs' getString throw inside the
      // write: a failing write with no seam added for it.
      SharedPreferences.setMockInitialValues(
          {'user_email': 'ada@example.com', 'profile_cache_v1': 42});
      await expectLater(cache.writeProgress('ada@example.com', progressPayload),
          throwsA(isA<TypeError>()),
          reason: 'precondition: this setup must make a write throw, or the '
              'test below proves nothing');

      final result = await cache.refresh('ada@example.com');

      // ProgressSync.apply needs these even when the disk copy cannot be kept.
      expect(result.progress!['vault'], 'opaque-coin-vault');
      expect(result.savedCount, 3);
      expect(result.avatarPath, '/uploads/me.jpg');
    });

    testWidgets('a request that never answers is given up on after 10 s, and '
        'only that part is lost', (tester) async {
      cache.client = MockClient((req) {
        if (req.url.path.endsWith('/progress')) {
          return Completer<http.Response>().future; // never answers
        }
        return Future.value(healthy(req));
      });

      ProfileRefresh? result;
      unawaited(cache.refresh('slow@example.com').then((r) => result = r));

      await tester.pump(const Duration(seconds: 9));
      expect(result, isNull, reason: 'still inside the deadline');

      await tester.pump(const Duration(seconds: 2));
      expect(result, isNotNull,
          reason: 'one stalled endpoint must not hold the other two hostage');
      expect(result!.progress, isNull);
      expect(result!.savedCount, 3);
      expect(result!.avatarPath, '/uploads/me.jpg');
    });

    test('two overlapping refreshes share one set of three requests',
        () async {
      final gate = Completer<void>();
      var sent = 0;
      cache.client = MockClient((req) async {
        sent++;
        await gate.future;
        return healthy(req);
      });

      final first = cache.refresh('dup@example.com');
      final second = cache.refresh('dup@example.com');
      expect(identical(first, second), isTrue);

      gate.complete();
      await Future.wait([first, second]);
      expect(sent, 3);

      // Only while in flight: a later open still asks the server again.
      await cache.refresh('dup@example.com');
      expect(sent, 6);
    });

    test('/progress joins the request Explore already has in flight',
        () async {
      final gate = Completer<void>();
      var progressSent = 0;
      cache.client = MockClient((req) async {
        if (req.url.path.endsWith('/progress')) {
          progressSent++;
          await gate.future;
        }
        return healthy(req);
      });

      final explore = ProgressSync.instance.refresh('ada@example.com');
      final profile = cache.refresh('ada@example.com');
      gate.complete();
      await explore;
      final result = await profile;

      expect(progressSent, 1, reason: 'one answer serves both tabs');
      expect(result.progress!['level'], 7);
    });

    test("/progress is asked again even just after Explore's answer",
        () async {
      await ProgressSync.instance.refresh('ada@example.com');
      final paths = <String>[];
      cache.client = MockClient((req) async {
        paths.add(req.url.path);
        return healthy(req);
      });

      final result = await cache.refresh('ada@example.com');

      expect(paths.where((p) => p.endsWith('/progress')), hasLength(1),
          reason: 'opening or pulling Profile wants a fresh answer');
      expect(result.progress!['level'], 7);
    });
  });

  group('refreshSavedCount', () {
    test('fetches the encoded saved-places path and writes the count',
        () async {
      signIn('a@b.com');
      await cache.writeProgress('a@b.com', progressPayload);
      final urls = <String>[];
      cache.client = MockClient((req) async {
        urls.add(req.url.toString());
        return healthy(req);
      });

      expect(await cache.refreshSavedCount('a@b.com'), 3);

      expect(urls, hasLength(1));
      expect(urls.single, contains('/api/app/users/a%40b.com/saved-places'));
      final snap = await cache.read('a@b.com');
      expect(snap!.savedCount, 3);
      expect(snap.progress, displayFields);
    });

    test('a failure returns null and keeps the last count', () async {
      await cache.writeSavedCount('ada@example.com', 5);
      cache.client = MockClient((_) async => http.Response('boom', 503));

      expect(await cache.refreshSavedCount('ada@example.com'), isNull);
      expect((await cache.read('ada@example.com'))!.savedCount, 5);
    });

    test('a disk write that throws still returns the measured count',
        () async {
      SharedPreferences.setMockInitialValues(
          {'user_email': 'ada@example.com', 'profile_cache_v1': 42});
      await expectLater(cache.writeSavedCount('ada@example.com', 1),
          throwsA(isA<TypeError>()),
          reason: 'precondition: this setup must make a write throw');

      expect(await cache.refreshSavedCount('ada@example.com'), 3);
    });
  });
}
