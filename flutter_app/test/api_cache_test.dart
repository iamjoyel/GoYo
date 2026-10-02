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

  /// Answers every request with [body], counting what was asked for.
  void serve(String body, {int status = 200}) {
    cache.fetcher = (uri) async {
      requests.add(uri);
      return http.Response(body, status);
    };
  }

  /// A phone with no connection: every request throws as the socket would.
  void offline() {
    cache.fetcher = (uri) async {
      requests.add(uri);
      throw const SocketException('Failed host lookup');
    };
  }

  String stored(Duration age, String body) =>
      '${DateTime.now().subtract(age).millisecondsSinceEpoch}|$body';

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    cache.resetForTest();
    requests = [];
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
  });
}
