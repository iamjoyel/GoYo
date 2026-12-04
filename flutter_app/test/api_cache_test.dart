import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';

import 'package:flutter_app/services/api_cache.dart';
import 'package:flutter_app/services/load_state.dart';

/// Home's feed URL carries lat/lon to two decimals, so its cache could not be
/// read until a location fix had built the URL, missed whenever the traveller
/// moved about a kilometre, and left a new permanent prefs entry per cell.
/// These pin the pieces Home is rebuilt on — `peek` (the last answer with no
/// URL and no network) and a `cacheKey` that outlives the coordinates — and,
/// first, characterise the TTL and offline fallback every other caller still
/// relies on, so the new paths cannot quietly change them.
void main() {
  final cache = ApiCache.instance;

  const homeKey = 'home:x@y.com';
  final here = Uri.parse(
    'https://host/api/app/home?lat=1.00&lon=2.00&email=x@y.com',
  );
  final aKmAway = Uri.parse(
    'https://host/api/app/home?lat=1.01&lon=2.00&email=x@y.com',
  );

  late List<Uri> requests;
  late List<Map<String, String>> sent;

  /// Answers every request with [body] (tagged [etag], if given), counting
  /// what was asked for and the headers it was asked with.
  void serve(String body, {int status = 200, String? etag}) {
    cache.fetcher = (uri, {headers}) async {
      requests.add(uri);
      sent.add(headers ?? const {});
      return http.Response(body, status, headers: {'etag': ?etag});
    };
  }

  /// Every request waits for [reply], so callers can overlap.
  void hold(Completer<http.Response> reply) {
    cache.fetcher = (uri, {headers}) {
      requests.add(uri);
      sent.add(headers ?? const {});
      return reply.future;
    };
  }

  /// A phone with no connection: every request throws as the socket would.
  void offline() {
    cache.fetcher = (uri, {headers}) async {
      requests.add(uri);
      sent.add(headers ?? const {});
      throw const SocketException('Failed host lookup');
    };
  }

  /// The If-None-Match the [i]th request carried, whatever its case.
  String? tagSent(int i) => sent[i].entries
      .where((h) => h.key.toLowerCase() == 'if-none-match')
      .map((h) => h.value)
      .firstOrNull;

  String stored(Duration age, String body) =>
      '${DateTime.now().subtract(age).millisecondsSinceEpoch}|$body';

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    cache.resetForTest();
    requests = [];
    sent = [];
  });

  tearDown(() => cache.resetForTest());

  group('characterisation (unchanged for callers without a cacheKey)', () {
    test('a second get within the TTL makes no network call', () async {
      serve('fresh');

      expect(await cache.get(here), 'fresh');
      expect(await cache.get(here), 'fresh');

      expect(requests, [here]);
    });

    test(
      'past the TTL an offline get falls back to the stale persisted copy',
      () async {
        SharedPreferences.setMockInitialValues({
          'api_cache:$here': stored(const Duration(hours: 2), 'stale'),
        });
        offline();

        expect(await cache.get(here, persist: true), 'stale');
        expect(requests, [
          here,
        ], reason: 'past the TTL it must try the network');
        expect(cache.failureFor(here), LoadFailure.offline);
      },
    );
  });

  group('onExpired', () {
    test('gets the expired copy before the server answers', () async {
      SharedPreferences.setMockInitialValues({
        'api_cache:$here': stored(const Duration(hours: 2), 'old'),
      });
      final reply = Completer<http.Response>();
      hold(reply);
      final shown = <String>[];

      final got = cache.get(here, persist: true, onExpired: shown.add);
      await pumpEventQueue();
      expect(shown, ['old']);

      reply.complete(http.Response('new', 200));
      expect(await got, 'new');
      expect(shown, ['old']);
    });

    test('is left alone by a fresh copy, a forced get and an empty cache',
        () async {
      serve('new');
      final shown = <String>[];
      await cache.get(here, onExpired: shown.add); // nothing saved
      await cache.get(here, onExpired: shown.add); // fresh
      cache.now = () => DateTime.now().add(const Duration(hours: 1));
      await cache.get(here, force: true, onExpired: shown.add);
      expect(shown, isEmpty);
    });

    test('a copy that cannot be read does not stop the fetch', () async {
      SharedPreferences.setMockInitialValues({
        'api_cache:$here': stored(const Duration(hours: 2), '<html>'),
      });
      serve('new');
      expect(
        await cache.get(here,
            persist: true, onExpired: (_) => throw const FormatException()),
        'new',
      );
    });
  });

  group('peek', () {
    test(
      'returns a three-day-old persisted body without the network',
      () async {
        SharedPreferences.setMockInitialValues({
          'api_cache:$homeKey': stored(const Duration(days: 3), 'last feed'),
        });
        serve('never asked');

        expect(await cache.peek(homeKey), 'last feed');
        expect(requests, isEmpty);
      },
    );

    test('returns null for a copy older than maxAge', () async {
      SharedPreferences.setMockInitialValues({
        'api_cache:$homeKey': stored(const Duration(days: 15), 'ancient'),
      });
      serve('never asked');

      expect(await cache.peek(homeKey), isNull);
      expect(
        await cache.peek(homeKey, maxAge: const Duration(days: 30)),
        'ancient',
      );
      expect(requests, isEmpty);
    });

    test('returns null when nothing was ever stored', () async {
      serve('never asked');

      expect(await cache.peek(homeKey), isNull);
      expect(requests, isEmpty);
    });

    test('keeps no copy it rejected for an offline get to return', () async {
      SharedPreferences.setMockInitialValues({
        'api_cache:$homeKey': stored(const Duration(days: 15), 'ancient'),
      });
      expect(await cache.peek(homeKey), isNull);

      offline();
      expect(await cache.get(here, cacheKey: homeKey, force: true), isNull);
      expect(await cache.get(here, cacheKey: homeKey), isNull);
    });

    test('fills memory, so a get within the TTL is answered from it', () async {
      SharedPreferences.setMockInitialValues({
        'api_cache:$homeKey': stored(const Duration(seconds: 10), 'peeked'),
      });
      expect(await cache.peek(homeKey), 'peeked');

      // Wipe the disk: a non-persisted get can now only be served by the
      // memory entry peek left behind.
      SharedPreferences.setMockInitialValues({});
      serve('network');

      expect(await cache.get(here, cacheKey: homeKey), 'peeked');
      expect(requests, isEmpty);
    });
  });

  group('cacheKey', () {
    test(
      'two URLs under one cacheKey share an entry: one network call',
      () async {
        serve('feed');

        expect(await cache.get(here, persist: true, cacheKey: homeKey), 'feed');
        expect(
          await cache.get(aKmAway, persist: true, cacheKey: homeKey),
          'feed',
        );

        expect(requests, [
          here,
        ], reason: 'the request itself still uses the URL');
        final prefs = await SharedPreferences.getInstance();
        expect(prefs.getString('api_cache:$homeKey'), endsWith('|feed'));
        expect(
          prefs.getKeys().where((k) => k.contains('lat=')),
          isEmpty,
          reason: 'no per-location entry may be written',
        );
      },
    );

    test('a forced get under a cacheKey requests its own URL', () async {
      serve('feed');
      await cache.get(here, cacheKey: homeKey);

      serve('moved');
      expect(await cache.get(aKmAway, cacheKey: homeKey, force: true), 'moved');
      expect(requests, [here, aKmAway]);
      expect(await cache.peek(homeKey), 'moved');
    });

    test('failureFor reads the failure recorded under the cacheKey', () async {
      serve('down', status: 500);

      expect(await cache.get(here, cacheKey: homeKey), isNull);

      expect(cache.failureFor(here, cacheKey: homeKey), LoadFailure.server);
      expect(
        cache.failureFor(here),
        isNull,
        reason: 'the failure belongs to the key, not the URL',
      );
    });
  });

  group('invalidate', () {
    test(
      'a URL fragment drops legacy per-location keys, not the cacheKey',
      () async {
        SharedPreferences.setMockInitialValues({
          'api_cache:https://host/api/app/home?lat=1.00&lon=2.00&email=a':
              stored(const Duration(hours: 1), 'old cell'),
          'api_cache:https://host/api/app/home': stored(
            const Duration(hours: 1),
            'old bare',
          ),
          'api_cache:$homeKey': stored(const Duration(hours: 1), 'kept'),
        });

        await cache.invalidate('/api/app/home');

        final prefs = await SharedPreferences.getInstance();
        expect(
          prefs.getKeys().where((k) => k.startsWith('api_cache:')).toList(),
          ['api_cache:$homeKey'],
        );
        expect(await cache.peek(homeKey), 'kept');
      },
    );

    test('only a fragment of the cacheKey removes a cacheKey entry', () async {
      serve('feed');
      await cache.get(here, persist: true, cacheKey: homeKey);

      await cache.invalidate('/api/app/home');
      expect(await cache.peek(homeKey), 'feed');

      await cache.invalidate(homeKey);
      expect(await cache.peek(homeKey), isNull);
      final prefs = await SharedPreferences.getInstance();
      expect(prefs.getString('api_cache:$homeKey'), isNull);
    });

    // Left behind, the tag would let a 304 vouch for a body the mutation
    // made wrong.
    test('drops the ETag with the entry, in memory and on disk', () async {
      serve('list', etag: 'W/"v1"');
      await cache.get(here, persist: true);
      final prefs = await SharedPreferences.getInstance();
      expect(prefs.getString('api_etag:$here'), 'W/"v1" $here');

      await cache.invalidate('/api/app/home');

      expect(prefs.getString('api_etag:$here'), isNull);
      serve('list v2');
      expect(await cache.get(here, persist: true), 'list v2');
      expect(requests, hasLength(2));
      expect(tagSent(1), isNull);
    });

    test('a request in flight across it is not joined and stores nothing',
        () async {
      final before = Completer<http.Response>();
      hold(before);
      final early = cache.get(here, persist: true);
      await pumpEventQueue(); // past the disk read, into the request
      expect(requests, hasLength(1));

      await cache.invalidate('/api/app/home');
      serve('after');
      expect(
        await cache.get(here, persist: true),
        'after',
        reason: 'the get after a mutation must not wait on one sent before it',
      );

      before.complete(http.Response('before', 200));
      expect(await early, 'before');
      expect(await cache.peek(here.toString()), 'after');
      final prefs = await SharedPreferences.getInstance();
      expect(prefs.getString('api_cache:$here'), endsWith('|after'));
      expect(requests, hasLength(2));
    });
  });

  // `/api/app/places` is ETagged, yet past its TTL the unchanged list was
  // downloaded in full every time, and the 304 the server can answer with
  // counted as a server failure.
  group('ETag revalidation', () {
    const tag = 'W/"v1"';

    test('a held ETag is sent and a 304 answers with the held body', () async {
      serve('list', etag: tag);
      expect(await cache.get(here, ttl: Duration.zero), 'list');

      serve('', status: 304);
      expect(await cache.get(here, ttl: Duration.zero), 'list');

      expect(requests, hasLength(2));
      expect(tagSent(0), isNull, reason: 'nothing was held yet');
      expect(tagSent(1), tag);
      expect(
        cache.failureFor(here),
        isNull,
        reason: 'a 304 is an answer, not a failure',
      );
    });

    test('a 304 makes the held copy fresh again, in memory and on disk',
        () async {
      SharedPreferences.setMockInitialValues({
        'api_cache:$here': stored(const Duration(hours: 2), 'held'),
        'api_etag:$here': '$tag $here',
      });
      serve('', status: 304);

      expect(await cache.get(here, persist: true), 'held');
      expect(tagSent(0), tag);
      expect(await cache.get(here, persist: true), 'held');
      expect(requests, hasLength(1), reason: 'its age restarted in memory');

      cache.resetForTest(); // a restart: memory gone, prefs kept
      serve('', status: 304);
      expect(await cache.get(here, persist: true), 'held');
      expect(requests, hasLength(1), reason: 'its age restarted on disk');
    });

    test('a persisted ETag survives a restart and is sent', () async {
      serve('list', etag: tag);
      await cache.get(here, persist: true, ttl: Duration.zero);

      cache.resetForTest(); // a restart: memory gone, prefs kept
      serve('', status: 304);

      expect(await cache.get(here, persist: true, ttl: Duration.zero), 'list');
      expect(tagSent(1), tag);
    });

    test('a background 304 does not call onRefresh', () async {
      SharedPreferences.setMockInitialValues({
        'api_cache:$here': stored(const Duration(seconds: 40), 'held'),
        'api_etag:$here': '$tag $here',
      });
      serve('', status: 304);
      final refreshed = <String>[];

      expect(
        await cache.get(here, persist: true, onRefresh: refreshed.add),
        'held',
      );
      await pumpEventQueue();

      expect(requests, hasLength(1), reason: 'past half its TTL it refreshes');
      expect(tagSent(0), tag);
      expect(refreshed, isEmpty, reason: 'nothing changed');
    });

    // Home's feed lives under one cacheKey whatever the lat/lon in its URL;
    // a 304 for one URL says nothing about another URL's body.
    test('a tag is sent only to the URL it came from', () async {
      serve('feed here', etag: tag);
      await cache.get(here, persist: true, cacheKey: homeKey);

      cache.resetForTest(); // a restart: the tag comes back from disk
      serve('', status: 304);
      expect(
        await cache.get(here,
            persist: true, cacheKey: homeKey, ttl: Duration.zero),
        'feed here',
      );
      expect(tagSent(1), tag);

      serve('feed away');
      expect(
        await cache.get(aKmAway,
            persist: true, cacheKey: homeKey, ttl: Duration.zero),
        'feed away',
      );
      expect(tagSent(2), isNull);
    });

    test('no ETag held, no If-None-Match', () async {
      serve('list');
      await cache.get(here, ttl: Duration.zero);
      await cache.get(here, ttl: Duration.zero);

      expect(requests, hasLength(2));
      expect(tagSent(0), isNull);
      expect(tagSent(1), isNull);
    });

    test('a 200 without an ETag forgets the previous one', () async {
      serve('v1', etag: tag);
      await cache.get(here, persist: true, ttl: Duration.zero);
      serve('v2');
      await cache.get(here, persist: true, ttl: Duration.zero);
      await cache.get(here, persist: true, ttl: Duration.zero);

      expect(tagSent(1), tag);
      expect(tagSent(2), isNull, reason: 'the tag belonged to v1');
      final prefs = await SharedPreferences.getInstance();
      expect(prefs.getString('api_etag:$here'), isNull);
    });

    test('an old-format entry with no stored ETag still reads', () async {
      SharedPreferences.setMockInitialValues({
        'api_cache:$here': stored(const Duration(seconds: 10), 'old format'),
      });
      serve('fetched');

      expect(await cache.get(here, persist: true), 'old format');
      expect(requests, isEmpty);
      expect(
        await cache.get(here, persist: true, ttl: Duration.zero),
        'fetched',
      );
      expect(tagSent(0), isNull, reason: 'there is no tag to revalidate');
    });

    test('a 304 with nothing held is a failure', () async {
      serve('', status: 304);

      expect(await cache.get(here), isNull);
      expect(cache.failureFor(here), LoadFailure.server);
    });
  });

  // Only background refreshes were deduplicated: two screens asking for one
  // expired entry at once each downloaded it.
  group('shared in-flight fetches', () {
    test('two gets of one expired key make one request', () async {
      SharedPreferences.setMockInitialValues({
        'api_cache:$here': stored(const Duration(hours: 2), 'stale'),
      });
      final reply = Completer<http.Response>();
      hold(reply);

      final first = cache.get(here, persist: true);
      final second = cache.get(here, persist: true);
      await pumpEventQueue();
      reply.complete(http.Response('fresh', 200));

      expect(await first, 'fresh');
      expect(await second, 'fresh');
      expect(requests, hasLength(1));
    });

    // A forced get is how a caller refetches after a mutation (Explore's
    // submitted spot, a rating): joining a request sent before the mutation
    // returned, and stored with a fresh timestamp, the list from before it.
    test('a forced get starts its own request; only its answer is stored',
        () async {
      final replies = [Completer<http.Response>(), Completer<http.Response>()];
      cache.fetcher = (uri, {headers}) {
        requests.add(uri);
        sent.add(headers ?? const {});
        return replies[requests.length - 1].future;
      };

      final early = cache.get(here, persist: true);
      await pumpEventQueue(); // past the disk read, into the request
      final forced = cache.get(here, persist: true, force: true);
      await pumpEventQueue();
      expect(requests, hasLength(2));

      replies[1].complete(http.Response('after', 200));
      expect(await forced, 'after');
      replies[0].complete(http.Response('before', 200));
      expect(await early, 'before', reason: 'its own caller is still answered');

      expect(await cache.peek(here.toString()), 'after');
      final prefs = await SharedPreferences.getInstance();
      expect(prefs.getString('api_cache:$here'), endsWith('|after'));
    });
  });

  // Cut loose only before its first write, a request could still write after
  // it: an invalidate landing between the writes got the old body back on
  // disk, a deleted itinerary returning for its TTL across restarts.
  group('a detached request writes nothing', () {
    test('when the invalidate lands before the first write', () async {
      final reply = Completer<http.Response>();
      hold(reply);
      final early = cache.get(here, persist: true);
      await pumpEventQueue();

      final gate = Completer<void>();
      cache.prefsForWrites = () async {
        await gate.future;
        return SharedPreferences.getInstance();
      };
      // No tag either side, so the body is the first and only write.
      reply.complete(http.Response('old', 200));
      await pumpEventQueue(); // landed, waiting to write
      await cache.invalidate('/api/app/home');
      gate.complete();
      await early;

      final prefs = await SharedPreferences.getInstance();
      expect(prefs.getString('api_cache:$here'), isNull);
      expect(await cache.peek(here.toString()), isNull);
    });

    // Each pauses after one write so the invalidate lands right behind it.
    for (final (name, pauseAfter) in [
      ('the old tag is removed', 'api_etag:$here'),
      ('the body is written', 'api_cache:$here'),
    ]) {
      test('when the invalidate lands after $name', () async {
        SharedPreferences.setMockInitialValues({
          'api_cache:$here': stored(const Duration(hours: 2), 'v0'),
          'api_etag:$here': 'W/"v0" $here',
        });
        final reply = Completer<http.Response>();
        hold(reply);
        final early = cache.get(here, persist: true);
        await pumpEventQueue();

        final gate = Completer<void>();
        final real = await SharedPreferences.getInstance();
        cache.prefsForWrites =
            () async => _PausingPrefs(real, pauseAfter, gate.future);
        reply.complete(http.Response('v1', 200, headers: {'etag': 'W/"v1"'}));
        await pumpEventQueue(); // paused behind that write
        await cache.invalidate('/api/app/home');
        gate.complete();
        await early;

        expect(real.getString('api_cache:$here'), isNull);
        expect(real.getString('api_etag:$here'), isNull);
      });
    }
  });

  // A refresh cut loose by a mutation, a sign-out or a pull-to-refresh
  // brings back a body that is no longer the page's to show.
  group('a detached background refresh', () {
    final detachers = <String, void Function()>{
      'invalidate': () => unawaited(cache.invalidate('/api/app/home')),
      'clearMemory': () => cache.clearMemory(),
      'a forced get': () =>
          unawaited(cache.get(here, persist: true, force: true)),
    };
    for (final MapEntry(key: name, value: detach) in detachers.entries) {
      test('calls no onRefresh after $name', () async {
        SharedPreferences.setMockInitialValues({
          'api_cache:$here': stored(const Duration(seconds: 40), 'held'),
        });
        final reply = Completer<http.Response>();
        hold(reply);
        final refreshed = <String>[];

        expect(
          await cache.get(here, persist: true, onRefresh: refreshed.add),
          'held',
        );
        expect(requests, hasLength(1), reason: 'past half its TTL it refreshes');

        detach();
        reply.complete(http.Response('newer', 200));
        await pumpEventQueue();

        expect(refreshed, isEmpty);
      });
    }
  });

  // Sign-out's prefs.clear() wipes the disk copies; the previous account's
  // answers stayed readable in memory for the rest of the process.
  group('clearMemory', () {
    test('a non-persisted answer is gone: peek misses, get fetches', () async {
      serve('mine');
      await cache.get(here);

      cache.clearMemory();

      expect(await cache.peek(here.toString()), isNull);
      serve('theirs');
      expect(await cache.get(here), 'theirs');
      expect(requests, hasLength(2));
    });

    test('failures and held ETags are gone too', () async {
      serve('mine', etag: 'W/"v1"');
      await cache.get(here, ttl: Duration.zero);
      serve('down', status: 500);
      await cache.get(aKmAway);
      expect(cache.failureFor(aKmAway), LoadFailure.server);

      cache.clearMemory();

      expect(cache.failureFor(aKmAway), isNull);
      serve('theirs');
      await cache.get(here, ttl: Duration.zero);
      expect(tagSent(2), isNull);
    });

    test('a request in flight across it is not joined and stores nothing',
        () async {
      final before = Completer<http.Response>();
      hold(before);
      final early = cache.get(here);

      cache.clearMemory();
      serve('theirs');
      expect(await cache.get(here), 'theirs');

      before.complete(http.Response('mine', 200));
      await early;
      expect(await cache.peek(here.toString()), 'theirs');
      expect(requests, hasLength(2));
    });
  });

  // Home's bell polls every 30 s with no TTL, and each answer was written
  // back to disk even when nothing in it had changed: on Android every
  // write rewrites the whole prefs file, the places list and feed with it.
  group('an unchanged answer is not rewritten to disk', () {
    const tag = 'W/"v1"';
    late List<String> writes;
    late DateTime t;

    setUp(() {
      writes = [];
      t = DateTime.now();
      cache.now = () => t;
      cache.prefsForWrites = () async =>
          _CountingPrefs(await SharedPreferences.getInstance(), writes);
    });

    /// One poll of Home's bell: no TTL, so every get asks the network.
    Future<String?> poll() =>
        cache.get(here, persist: true, ttl: Duration.zero);

    int bodyWrites() => writes.where((w) => w == 'api_cache:$here').length;

    Future<String?> onDisk(String prefix) async =>
        (await SharedPreferences.getInstance()).getString('$prefix$here');

    test('the same body twice within the window is written once', () async {
      serve('list');
      await poll();
      final first = await onDisk('api_cache:');
      t = t.add(const Duration(seconds: 30));

      expect(await poll(), 'list');
      expect(requests, hasLength(2));
      expect(bodyWrites(), 1);
      expect(await onDisk('api_cache:'), first,
          reason: 'the disk keeps the stamp it was written with');
    });

    test('a changed body is written', () async {
      serve('v1');
      await poll();
      await poll();
      serve('v2');
      await poll();

      expect(bodyWrites(), 2);
      expect(await onDisk('api_cache:'), endsWith('|v2'));
    });

    test('a changed tag is written, with its body', () async {
      serve('list', etag: tag);
      await poll();
      await poll();
      serve('list', etag: 'W/"v2"');
      await poll();

      expect(bodyWrites(), 2);
      expect(await onDisk('api_etag:'), 'W/"v2" $here');
    });

    test('past the window the same body is written again', () async {
      serve('list');
      await poll();
      t = t.add(const Duration(minutes: 9));
      await poll();
      expect(bodyWrites(), 1);

      t = t.add(const Duration(minutes: 2));
      await poll();
      expect(bodyWrites(), 2);
      expect(await onDisk('api_cache:'),
          startsWith('${t.millisecondsSinceEpoch}|'));
    });

    // Kept, a stamp in the future would outlive the clock's correction for
    // as long as the body stayed the same.
    test('a clock set back writes the same body again', () async {
      serve('list');
      await poll();
      t = t.subtract(const Duration(hours: 1));
      await poll();

      expect(requests, hasLength(2));
      expect(bodyWrites(), 2);
      expect(await onDisk('api_cache:'),
          startsWith('${t.millisecondsSinceEpoch}|'));
    });

    // A negative age read as fresh under any TTL, zero included: after the
    // clock was set back the bell stopped asking until it caught up.
    for (final ttl in [Duration.zero, const Duration(minutes: 1)]) {
      test('a stamp in the future is not fresh (ttl: $ttl)', () async {
        SharedPreferences.setMockInitialValues({
          'api_cache:$here':
              '${t.add(const Duration(hours: 1)).millisecondsSinceEpoch}|held',
        });
        serve('fresh');

        expect(await cache.peek(here.toString()), 'held',
            reason: 'peek only paints it; the fetch still follows');
        expect(await cache.get(here, persist: true, ttl: ttl), 'fresh');
        expect(requests, hasLength(1));
      });
    }

    test('a 304 within the window writes nothing, yet is fresh in memory',
        () async {
      serve('list', etag: tag);
      expect(await poll(), 'list');
      final first = await onDisk('api_cache:');
      final written = writes.length;

      t = t.add(const Duration(minutes: 5));
      serve('', status: 304);
      expect(await poll(), 'list');
      expect(tagSent(1), tag);
      expect(writes.sublist(written), isEmpty);
      expect(await onDisk('api_cache:'), first);

      expect(
        await cache.get(here,
            persist: true, ttl: const Duration(minutes: 1)),
        'list',
      );
      expect(requests, hasLength(2),
          reason: 'the 304 restarted its age in memory');
    });

    // Explore's places: a 2 min TTL, revalidated by its 5 min poller. Left at
    // the first write, the disk stamp made a cold start at 6.5 min wait on
    // the network before a single pin.
    test('a TTL-bound 304 still restamps disk; a cold start paints at once',
        () async {
      const ttl = Duration(minutes: 2);
      serve('list', etag: tag);
      await cache.get(here, persist: true, ttl: ttl);

      t = t.add(const Duration(minutes: 5));
      serve('', status: 304);
      expect(await cache.get(here, persist: true, ttl: ttl), 'list');
      expect(bodyWrites(), 2);
      expect(await onDisk('api_cache:'),
          startsWith('${t.millisecondsSinceEpoch}|'));

      cache.clearMemory(); // a restart: memory gone, prefs kept
      t = t.add(const Duration(seconds: 90));
      serve('newer');
      expect(await cache.get(here, persist: true, ttl: ttl), 'list',
          reason: 'aged 1.5 min since the 304, not 6.5: no wait on the network');
      await pumpEventQueue();
      expect(requests, hasLength(3), reason: 'past half its TTL it refreshes');
      expect(tagSent(2), tag);
    });

    // Home's upcoming trip is kept fresh by background refreshes that mostly
    // come back unchanged, and pull-to-refresh forces one: each carries the
    // caller's TTL, so each must restamp disk as a foreground get does.
    test('a TTL-bound background 304 restamps disk', () async {
      const ttl = Duration(minutes: 2);
      serve('list', etag: tag);
      await cache.get(here, persist: true, ttl: ttl);

      t = t.add(const Duration(seconds: 90)); // past half its TTL
      serve('', status: 304);
      expect(await cache.get(here, persist: true, ttl: ttl), 'list');
      await pumpEventQueue();

      expect(requests, hasLength(2));
      expect(tagSent(1), tag);
      expect(await onDisk('api_cache:'),
          startsWith('${t.millisecondsSinceEpoch}|'));
    });

    test('a TTL-bound forced 304 restamps disk', () async {
      const ttl = Duration(minutes: 2);
      serve('list', etag: tag);
      await cache.get(here, persist: true, ttl: ttl);

      t = t.add(const Duration(minutes: 1));
      serve('', status: 304);
      expect(
        await cache.get(here, persist: true, ttl: ttl, force: true),
        'list',
      );

      expect(tagSent(1), tag);
      expect(await onDisk('api_cache:'),
          startsWith('${t.millisecondsSinceEpoch}|'));
    });

    test('after invalidate the same body is written', () async {
      serve('list');
      await poll();
      await poll();
      await cache.invalidate('/api/app/home');
      await poll();

      expect(bodyWrites(), 2);
      expect(await onDisk('api_cache:'), endsWith('|list'));
    });

    test('after clearMemory the same body is written', () async {
      serve('list');
      await poll();
      await poll();
      cache.clearMemory();
      await poll();

      expect(bodyWrites(), 2);
    });

    // Sign-out's prefs.clear() wipes the disk without telling the cache.
    for (final etag in [null, tag]) {
      test('after the prefs are wiped behind its back it is written '
          '(tag: $etag)', () async {
        serve('list', etag: etag);
        await poll();
        await poll();
        await (await SharedPreferences.getInstance()).clear();
        await poll();

        expect(bodyWrites(), 2);
        expect(await onDisk('api_cache:'), endsWith('|list'));
        expect(await onDisk('api_etag:'), etag == null ? null : '$tag $here');
      });
    }
  });
}

/// The real prefs, except that a write to [_pauseAfter], once made, waits for
/// [_gate]: the window in which an invalidate or a sign-out lands between two
/// writes.
class _PausingPrefs implements SharedPreferences {
  _PausingPrefs(this._real, this._pauseAfter, this._gate);
  final SharedPreferences _real;
  final String _pauseAfter;
  final Future<void> _gate;

  @override
  String? getString(String key) => _real.getString(key);

  @override
  Future<bool> remove(String key) async {
    final ok = await _real.remove(key);
    if (key == _pauseAfter) await _gate;
    return ok;
  }

  @override
  Future<bool> setString(String key, String value) async {
    final ok = await _real.setString(key, value);
    if (key == _pauseAfter) await _gate;
    return ok;
  }

  @override
  Object? noSuchMethod(Invocation invocation) =>
      throw UnimplementedError('${invocation.memberName}');
}

/// The real prefs, logging into [_writes] the key of every write: a set as
/// the key, a removal as `-<key>`.
class _CountingPrefs implements SharedPreferences {
  _CountingPrefs(this._real, this._writes);
  final SharedPreferences _real;
  final List<String> _writes;

  @override
  String? getString(String key) => _real.getString(key);

  @override
  Future<bool> remove(String key) {
    _writes.add('-$key');
    return _real.remove(key);
  }

  @override
  Future<bool> setString(String key, String value) {
    _writes.add(key);
    return _real.setString(key, value);
  }

  @override
  Object? noSuchMethod(Invocation invocation) =>
      throw UnimplementedError('${invocation.memberName}');
}
