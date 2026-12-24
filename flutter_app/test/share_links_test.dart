import 'dart:async';

import 'package:flutter_app/services/app_routing.dart';
import 'package:flutter_app/services/app_sync.dart';
import 'package:flutter_app/services/secure_http.dart' as http;
import 'package:flutter_app/services/share_links.dart';
import 'package:flutter_app/trips/trip_link_api.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Share links: only the exact shape the backend mints is accepted, every
/// server answer maps to one outcome the sheet can explain, and an opened
/// link lands on Explore with its spot requested — once, even when the
/// platform delivers the launch link twice.
void main() {
  const token = 'Ab3_-Ab3_-Ab3_-x';
  final link = Uri.parse('https://goyonders.com/p/$token');

  ShareGet answering(int status, String body, {List<Uri>? seen}) =>
      (Uri url) async {
        seen?.add(url);
        return http.Response(body, status);
      };

  group('placeTokenFromUri', () {
    test('accepts the minted shape, with or without a query', () {
      expect(placeTokenFromUri(link), token);
      expect(placeTokenFromUri(Uri.parse('$link?stay=1')), token);
    });

    test('rejects everything else', () {
      for (final bad in [
        'http://goyonders.com/p/$token',
        'https://www.goyonders.com/p/$token',
        'https://goyonders.com.evil.test/p/$token',
        'https://evil.test/p/$token',
        'https://goyonders.com:8443/p/$token',
        'https://goyonders.com/p/',
        'https://goyonders.com/p/short',
        'https://goyonders.com/p/${token}x',
        'https://goyonders.com/p/$token/',
        'https://goyonders.com/p/$token/more',
        'https://goyonders.com/x/$token',
        'https://goyonders.com/p/Ab3_-Ab3_-Ab3_-%21',
        'goyo://p/$token',
      ]) {
        expect(placeTokenFromUri(Uri.parse(bad)), isNull, reason: bad);
      }
    });
  });

  group('fetchShareLink', () {
    test('a minted link comes back as is', () async {
      final seen = <Uri>[];
      final r = await fetchShareLink(42,
          get: answering(200, '{"url":"$link"}', seen: seen));
      expect(r, isA<ShareLinkOk>());
      expect((r as ShareLinkOk).url, link.toString());
      expect(seen.single.path, '/api/app/places/42/share-link');
    });

    test('a link that is not ours is not shared', () async {
      final r = await fetchShareLink(42,
          get: answering(200, '{"url":"https://evil.test/p/$token"}'));
      expect(r, isA<ShareLinkOffline>());
    });

    test('statuses map to what the sheet can say', () async {
      expect(await fetchShareLink(1, get: answering(403, '{}')),
          isA<ShareLinkNotVisited>());
      expect(await fetchShareLink(1, get: answering(401, '{}')),
          isA<ShareLinkSignedOut>());
      expect(await fetchShareLink(1, get: answering(404, '{}')),
          isA<ShareLinkUnavailable>());
      expect(await fetchShareLink(1, get: answering(503, '{}')),
          isA<ShareLinkOffline>());
      expect(await fetchShareLink(1, get: answering(200, 'not json')),
          isA<ShareLinkOffline>());
      expect(
          await fetchShareLink(1,
              get: (_) async => throw TimeoutException('slow')),
          isA<ShareLinkOffline>());
    });
  });

  group('resolveSharedPlace', () {
    test('found, gone and offline', () async {
      final seen = <Uri>[];
      final found = await resolveSharedPlace(token,
          get: answering(200, '{"id":7}', seen: seen));
      expect((found as SharedPlaceFound).placeId, 7);
      expect(seen.single.path, '/api/app/places/shared/$token');
      expect(await resolveSharedPlace(token, get: answering(404, '{}')),
          isA<SharedPlaceGone>());
      expect(await resolveSharedPlace(token, get: answering(500, '{}')),
          isA<SharedPlaceOffline>());
      expect(await resolveSharedPlace(token, get: answering(200, '{"id":"7"}')),
          isA<SharedPlaceOffline>());
      expect(
          await resolveSharedPlace(token,
              get: (_) async => throw StateError('offline')),
          isA<SharedPlaceOffline>());
    });
  });

  group('ShareLinkRouter', () {
    setUp(() {
      ExploreFocus.instance.takePlace();
      AppRouting.consumeTab();
    });

    test('a found spot is requested on Explore', () async {
      final router = ShareLinkRouter(
          resolve: (t) async => const SharedPlaceFound(7));
      final snacks = <String>[];
      final source = _FakeLinks(initial: link);
      await router.start(source: source, snack: snacks.add);
      await pumpEventQueue();
      expect(ExploreFocus.instance.pendingPlaceId, 7);
      expect(AppRouting.openTab.value, NotificationTarget.explore);
      expect(snacks, isEmpty);
      await router.stop();
    });

    test('the launch link delivered twice opens once', () async {
      var calls = 0;
      final router = ShareLinkRouter(resolve: (t) async {
        calls++;
        return const SharedPlaceFound(7);
      });
      final source = _FakeLinks(initial: link);
      await router.start(source: source, snack: (_) {});
      await pumpEventQueue();
      // A platform repeating the delivery right after must not stack sheets.
      source.emit(link);
      await pumpEventQueue();
      expect(calls, 1);
      await router.stop();
    });

    test('a gone spot and no connection each say so', () async {
      final snacks = <String>[];
      final gone = ShareLinkRouter(resolve: (t) async => const SharedPlaceGone());
      await gone.handle(link);
      final offline =
          ShareLinkRouter(resolve: (t) async => const SharedPlaceOffline());
      await offline.start(source: _FakeLinks(), snack: snacks.add);
      await offline.handle(link);
      expect(snacks, ["Couldn't open that link. Check your connection."]);
      await gone.start(source: _FakeLinks(), snack: snacks.add);
      await gone.handle(Uri.parse('https://goyonders.com/p/Zz9_-Zz9_-Zz9_-y'));
      expect(snacks.last, "That spot isn't available any more");
      expect(ExploreFocus.instance.pendingPlaceId, isNull);
      expect(AppRouting.openTab.value, isNull);
      await gone.stop();
      await offline.stop();
    });

    test('a router restarted without waiting keeps listening', () async {
      var calls = 0;
      final router = ShareLinkRouter(resolve: (t) async {
        calls++;
        return const SharedPlaceFound(7);
      });
      final first = _FakeLinks();
      await router.start(source: first, snack: (_) {});
      // Stop and start again without waiting, as a rebuilt shell does.
      final stopping = router.stop();
      final again = _FakeLinks();
      await router.start(source: again, snack: (_) {});
      await stopping;
      again.emit(link);
      await pumpEventQueue();
      expect(calls, 1, reason: 'the new subscription is still listening');
      await router.stop();
    });

    test('a link to a trip waits for the shell, and asks nothing', () async {
      SharedPreferences.setMockInitialValues({});
      const trip = 'AbCdEfGhIjKlMnOpQr-_12';
      expect(tripTokenFromUri(Uri.parse('https://goyonders.com/t/$trip?x=1')),
          trip);
      for (final odd in [
        'https://goyonders.com/t/$token',
        'https://goyonders.com/p/$trip',
        'https://goyonders.com/t/$trip/x',
        'http://goyonders.com/t/$trip',
        'https://goyonders.com.evil.test/t/$trip',
        'https://goyonders.com:8443/t/$trip',
      ]) {
        expect(tripTokenFromUri(Uri.parse(odd)), isNull, reason: odd);
      }
      final router = ShareLinkRouter(
          resolve: (_) async => throw StateError('not a place'));
      await router.handle(Uri.parse('https://goyonders.com/t/$trip'));
      expect(AppRouting.openTab.value, NotificationTarget.tripLink);
      expect(ExploreFocus.instance.pendingPlaceId, isNull);
      expect(await WaitingTripLink.take(forCard: false), trip);
    });

    test('other links are ignored without asking the server', () async {
      var calls = 0;
      final router = ShareLinkRouter(resolve: (t) async {
        calls++;
        return const SharedPlaceFound(7);
      });
      await router.handle(Uri.parse('https://goyonders.com/about'));
      await router.handle(Uri.parse('https://evil.test/p/$token'));
      expect(calls, 0);
    });
  });
}

/// Like app_links: the launch link arrives on the stream, to its listener.
class _FakeLinks implements LinkSource {
  _FakeLinks({this.initial});
  final Uri? initial;
  late final StreamController<Uri> _controller =
      StreamController<Uri>.broadcast(onListen: () {
    if (initial != null) scheduleMicrotask(() => _controller.add(initial!));
  });

  void emit(Uri uri) => _controller.add(uri);

  @override
  Stream<Uri> get links => _controller.stream;
}
