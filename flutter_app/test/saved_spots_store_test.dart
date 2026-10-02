import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:flutter_app/services/saved_spots_store.dart';

/// Four pages fetched `/saved-places` on their own and kept nothing, so one
/// bookmark cost three or four GETs, and offline the Saved page said "No
/// saved spots yet" because the IDs were stored nowhere -- a network failure
/// shown as a fact about the traveller. SavedSpotsStore is the one owner of
/// those IDs. These tests pin that it paints from disk before the network,
/// sends one request however many pages ask, keeps the last IDs when the
/// network fails, never shows one account's IDs to another, never writes for
/// an account that has signed out, and claims "empty" only once something
/// real said so.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  final store = SavedSpotsStore.instance;

  /// A disk entry in the shape the store writes.
  String diskEntry(String email, List<int> ids) => jsonEncode({
    'email': email,
    'ids': ids,
    'at': DateTime(2026).millisecondsSinceEpoch,
  });

  Future<Map<String, dynamic>?> stored() async {
    final raw = (await SharedPreferences.getInstance()).getString(
      'saved_spots_v1',
    );
    return raw == null ? null : jsonDecode(raw) as Map<String, dynamic>;
  }

  /// A network that answers only when the test says so, and reports each
  /// request as it arrives.
  late Completer<http.Response> gate;
  late Completer<void> requested;
  late List<String> urls;

  void holdNetwork() {
    gate = Completer<http.Response>();
    requested = Completer<void>();
    store.client = MockClient((req) async {
      urls.add(req.url.toString());
      if (!requested.isCompleted) requested.complete();
      return gate.future;
    });
  }

  void answer(List<int> ids) =>
      gate.complete(http.Response(jsonEncode(ids), 200));

  setUp(() {
    store.resetForTest();
    urls = [];
    SharedPreferences.setMockInitialValues({'user_email': 'a@b.com'});
  });

  tearDown(store.resetForTest);

  group('signed in', () {
    test('paints the disk copy before the network answers, then replaces '
        'and persists it', () async {
      SharedPreferences.setMockInitialValues({
        'user_email': 'a@b.com',
        'saved_spots_v1': diskEntry('a@b.com', [1, 2]),
      });
      holdNetwork();

      final loading = store.load();
      await requested.future;

      expect(
        store.ids,
        {1, 2},
        reason: 'the saved copy must be on screen while the request runs',
      );
      expect(store.status, SavedSpotsStatus.loaded);

      answer([2, 3]);
      await loading;

      expect(store.ids, {2, 3});
      expect(store.status, SavedSpotsStatus.loaded);
      expect(store.lastLoadFailed, isFalse);
      final disk = await stored();
      expect(disk!['email'], 'a@b.com');
      expect((disk['ids'] as List).toSet(), {2, 3});
    });

    test('nothing on disk: unknown until the network answers, never a '
        'measured empty', () async {
      holdNetwork();

      final loading = store.load();
      await requested.future;

      expect(
        store.status,
        SavedSpotsStatus.unknown,
        reason: 'no answer yet is not "no saved spots"',
      );
      expect(store.ids, isEmpty);

      answer([]);
      await loading;

      expect(
        store.status,
        SavedSpotsStatus.loaded,
        reason: 'a 200 [] is a real answer: now empty is a fact',
      );
      expect(store.ids, isEmpty);
    });

    test('concurrent loads share one request', () async {
      holdNetwork();

      final first = store.load();
      final second = store.load();
      await requested.future;
      final third = store.load();
      answer([7]);
      await Future.wait([first, second, third]);

      expect(urls, hasLength(1));
      expect(store.ids, {7});
    });

    test('a load after the first has answered asks again', () async {
      store.client = MockClient((req) async {
        urls.add(req.url.toString());
        return http.Response('[1]', 200);
      });

      await store.load();
      await store.load();

      expect(urls, hasLength(2));
    });

    test('force does not join a request already running, and that older '
        'reply is dropped', () async {
      // The caller has just changed something (a migration upload): a
      // request sent before the change cannot speak for after it.
      final gates = <Completer<http.Response>>[];
      store.client = MockClient((req) async {
        urls.add(req.url.toString());
        final c = Completer<http.Response>();
        gates.add(c);
        return c.future;
      });

      final older = store.load();
      await Future<void>.delayed(Duration.zero);
      final forced = store.load(force: true);
      await Future<void>.delayed(Duration.zero);
      expect(gates, hasLength(2));

      gates[1].complete(http.Response('[1,2]', 200));
      await forced;
      gates[0].complete(http.Response('[1]', 200));
      await older;

      expect(
        store.ids,
        {1, 2},
        reason: 'the reply to the older request arrived last but is stale',
      );
    });

    test('force: an older reply arriving first is dropped, the forced one '
        'wins', () async {
      final gates = <Completer<http.Response>>[];
      store.client = MockClient((req) async {
        urls.add(req.url.toString());
        final c = Completer<http.Response>();
        gates.add(c);
        return c.future;
      });

      final older = store.load();
      await Future<void>.delayed(Duration.zero);
      final forced = store.load(force: true);
      await Future<void>.delayed(Duration.zero);
      expect(gates, hasLength(2));

      gates[0].complete(http.Response('[1]', 200));
      await older;
      expect(
        store.ids,
        isEmpty,
        reason: 'sent before the forced load, so it cannot speak for after',
      );
      expect(store.status, SavedSpotsStatus.unknown);
      expect(await stored(), isNull);

      gates[1].complete(http.Response('[1,2]', 200));
      await forced;
      expect(store.ids, {1, 2});
      expect((await stored())!['ids'], [1, 2]);
    });

    test('the email is URL-encoded in the path', () async {
      store.client = MockClient((req) async {
        urls.add(req.url.toString());
        return http.Response('[]', 200);
      });

      await store.load();

      expect(urls.single, contains('/api/app/users/a%40b.com/saved-places'));
      expect(urls.single, isNot(contains('a@b.com')));
    });

    test('a disk entry written for another account is ignored', () async {
      SharedPreferences.setMockInitialValues({
        'user_email': 'a@b.com',
        'saved_spots_v1': diskEntry('other@b.com', [9]),
      });
      holdNetwork();

      final loading = store.load();
      await requested.future;

      expect(store.ids, isEmpty);
      expect(store.status, SavedSpotsStatus.unknown);

      answer([1]);
      await loading;
      expect(store.ids, {1});
    });

    test('the disk entry matches the account in another case or with '
        'whitespace', () async {
      SharedPreferences.setMockInitialValues({
        'user_email': ' A@B.com ',
        'saved_spots_v1': diskEntry('a@b.COM', [4]),
      });
      holdNetwork();

      final loading = store.load();
      await requested.future;
      expect(store.ids, {4});

      answer([4]);
      await loading;
    });
  });

  group('failure keeps what is known', () {
    final failures = <String, Future<http.Response> Function()>{
      '500': () async => http.Response('boom', 500),
      'a thrown SocketException': () async =>
          throw const SocketException('Failed host lookup'),
      'a body that is not a list': () async =>
          http.Response('{"detail":"x"}', 200),
      'a list that is not all ints': () async => http.Response('[1,"2"]', 200),
    };

    for (final entry in failures.entries) {
      test('${entry.key} with nothing on disk: failed, not empty', () async {
        store.client = MockClient((_) => entry.value());

        await store.load();

        expect(
          store.status,
          SavedSpotsStatus.failed,
          reason: 'a failure is not "No saved spots yet"',
        );
        expect(store.ids, isEmpty);
        expect(store.lastLoadFailed, isTrue);
        expect(await stored(), isNull);
      });

      test('${entry.key} with a disk copy: keeps it, says so', () async {
        SharedPreferences.setMockInitialValues({
          'user_email': 'a@b.com',
          'saved_spots_v1': diskEntry('a@b.com', [1, 2]),
        });
        store.client = MockClient((_) => entry.value());

        await store.load();

        expect(store.status, SavedSpotsStatus.loaded);
        expect(store.ids, {1, 2});
        expect(
          store.lastLoadFailed,
          isTrue,
          reason: 'the UI must be able to say this is a saved copy',
        );
      });
    }

    test('a failure after a good load keeps the IDs; the next good load '
        'clears the flag', () async {
      var fail = false;
      store.client = MockClient(
        (_) async =>
            fail ? http.Response('boom', 503) : http.Response('[5]', 200),
      );

      await store.load();
      fail = true;
      await store.load();

      expect(store.ids, {5});
      expect(store.status, SavedSpotsStatus.loaded);
      expect(store.lastLoadFailed, isTrue);

      fail = false;
      await store.load();
      expect(store.lastLoadFailed, isFalse);
    });
  });

  group('the account changes under it', () {
    test(
      'a reply landing after sign-out is dropped and not persisted',
      () async {
        holdNetwork();

        final loading = store.load();
        await requested.future;
        // Sign-out: _logOut wipes prefs while the request is still out.
        await (await SharedPreferences.getInstance()).clear();
        answer([1, 2]);
        await loading;

        expect(store.ids, isEmpty);
        expect(store.status, isNot(SavedSpotsStatus.loaded));
        expect(
          await stored(),
          isNull,
          reason: 'a phone just wiped of this account must stay wiped',
        );
      },
    );

    test(
      'a reply landing after a switch to another account is dropped',
      () async {
        holdNetwork();

        final loading = store.load();
        await requested.future;
        await (await SharedPreferences.getInstance()).setString(
          'user_email',
          'c@d.com',
        );
        answer([1, 2]);
        await loading;

        expect(store.ids, isEmpty);
        expect(await stored(), isNull);
      },
    );

    test('a reply landing after clear() is dropped even while prefs still '
        'name the account', () async {
      // _logOut may clear the store before it wipes prefs.
      holdNetwork();

      final loading = store.load();
      await requested.future;
      store.clear();
      answer([1, 2]);
      await loading;

      expect(store.ids, isEmpty);
      expect(store.status, SavedSpotsStatus.unknown);
      expect(await stored(), isNull);
    });

    test(
      'a load for a different account never shows the previous one\'s IDs',
      () async {
        store.client = MockClient((_) async => http.Response('[1,2]', 200));
        await store.load();
        expect(store.ids, {1, 2});

        final prefs = await SharedPreferences.getInstance();
        await prefs.setString('user_email', 'c@d.com');
        holdNetwork();

        final loading = store.load();
        await requested.future;
        expect(
          store.ids,
          isEmpty,
          reason: 'a@b.com\'s spots on c@d.com\'s screen',
        );
        expect(store.status, SavedSpotsStatus.unknown);

        answer([3]);
        await loading;
        expect(store.ids, {3});
      },
    );

    test('back to an account whose older request is still out: a new '
        'request, never the account in between', () async {
      // A's first request hangs; c@d.com answers [9]; back on A, joining
      // that first request would leave c's IDs on A's screen and send
      // nothing for A.
      final aFirst = Completer<http.Response>();
      final aSecond = Completer<http.Response>();
      var aCalls = 0;
      store.client = MockClient((req) async {
        final url = req.url.toString();
        urls.add(url);
        if (url.contains('c%40d.com')) return http.Response('[9]', 200);
        aCalls++;
        return aCalls == 1 ? aFirst.future : aSecond.future;
      });
      final prefs = await SharedPreferences.getInstance();

      final first = store.load();
      await Future<void>.delayed(Duration.zero);
      await prefs.setString('user_email', 'c@d.com');
      await store.load();
      expect(store.ids, {9});

      await prefs.setString('user_email', 'a@b.com');
      final back = store.load();
      await Future<void>.delayed(Duration.zero);
      expect(
        store.ids,
        isEmpty,
        reason: 'c@d.com\'s spots on a@b.com\'s screen',
      );
      expect(store.status, SavedSpotsStatus.unknown);
      expect(aCalls, 2, reason: 'a@b.com must be asked again');

      aSecond.complete(http.Response('[1]', 200));
      await back;
      expect(store.ids, {1});

      aFirst.complete(http.Response('[5]', 200));
      await first;
      expect(store.ids, {1}, reason: 'the first request is stale');
    });

    test('back to an account after a guest load while its request is still '
        'out: a new request, never the guest\'s IDs', () async {
      final aFirst = Completer<http.Response>();
      final aSecond = Completer<http.Response>();
      var aCalls = 0;
      store.client = MockClient((req) async {
        urls.add(req.url.toString());
        aCalls++;
        return aCalls == 1 ? aFirst.future : aSecond.future;
      });
      final prefs = await SharedPreferences.getInstance();

      final first = store.load();
      await Future<void>.delayed(Duration.zero);
      await prefs.remove('user_email');
      await prefs.setStringList('guest_saved_place_ids', ['6']);
      await store.load();
      expect(store.ids, {6});
      expect(store.isGuest, isTrue);

      await prefs.setString('user_email', 'a@b.com');
      final back = store.load();
      await Future<void>.delayed(Duration.zero);
      expect(store.ids, isEmpty, reason: 'guest spots under an account');
      expect(store.isGuest, isFalse);
      expect(aCalls, 2, reason: 'a@b.com must be asked again');

      aSecond.complete(http.Response('[1]', 200));
      await back;
      expect(store.ids, {1});
      expect(store.isGuest, isFalse);

      aFirst.complete(http.Response('[5]', 200));
      await first;
      expect(store.ids, {1});
    });

    test('guest to signed in: the guest IDs are replaced in one step, never '
        'shown under the account', () async {
      SharedPreferences.setMockInitialValues({
        'guest_saved_place_ids': ['6'],
      });
      store.client = MockClient((req) async {
        fail('a guest has no account to ask: ${req.url}');
      });
      await store.load();
      expect(store.ids, {6});

      final seen = <String>[];
      void listener() => seen.add('${store.ids}|${store.isGuest}');
      store.addListener(listener);
      addTearDown(() => store.removeListener(listener));
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString('user_email', 'a@b.com');
      await prefs.setString('saved_spots_v1', diskEntry('a@b.com', [2]));
      holdNetwork();

      final loading = store.load();
      await requested.future;
      expect(
        seen,
        ['{2}|false'],
        reason: 'one change, straight from the guest list to the disk copy',
      );

      answer([2, 3]);
      await loading;
      expect(store.ids, {2, 3});
      expect(seen.where((s) => s.contains('6')), isEmpty);
    });

    test('a sign-out run by a listener of the answer leaves nothing on disk',
        () async {
      // The write is started before listeners hear the answer: one that
      // signs out (prefs.clear()) must not be followed by this account's
      // entry landing on the wiped phone.
      store.client = MockClient((_) async => http.Response('[1,2]', 200));
      final prefs = await SharedPreferences.getInstance();
      void listener() {
        if (store.ids.isNotEmpty) unawaited(prefs.clear());
      }

      store.addListener(listener);
      addTearDown(() => store.removeListener(listener));

      await store.load();

      expect(await stored(), isNull);
    });
  });

  group('guest', () {
    setUp(() {
      store.client = MockClient((req) async {
        fail('a guest has no account to ask: ${req.url}');
      });
    });

    test('reads the device copy, with no request', () async {
      SharedPreferences.setMockInitialValues({
        'guest_saved_place_ids': ['4', '5'],
      });

      await store.load();

      expect(store.ids, {4, 5});
      expect(store.status, SavedSpotsStatus.loaded);
      expect(store.isGuest, isTrue);
    });

    test(
      'no saved IDs is a measured empty: the device copy is the truth',
      () async {
        SharedPreferences.setMockInitialValues({});

        await store.load();

        expect(store.ids, isEmpty);
        expect(store.status, SavedSpotsStatus.loaded);
        expect(store.isGuest, isTrue);
      },
    );

    test('a blank user_email is a guest', () async {
      SharedPreferences.setMockInitialValues({
        'user_email': '  ',
        'guest_saved_place_ids': ['8'],
      });

      await store.load();

      expect(store.ids, {8});
      expect(store.isGuest, isTrue);
    });
  });

  group('listeners', () {
    test('clear() empties, forgets the status and notifies', () async {
      store.client = MockClient((_) async => http.Response('[1]', 200));
      await store.load();
      var notified = 0;
      void listener() => notified++;
      store.addListener(listener);
      addTearDown(() => store.removeListener(listener));

      store.clear();

      expect(store.ids, isEmpty);
      expect(store.status, SavedSpotsStatus.unknown);
      expect(store.lastLoadFailed, isFalse);
      expect(store.isGuest, isFalse);
      expect(notified, 1);
    });

    test(
      'notified when the IDs change, not when a refresh brings the same',
      () async {
        var body = '[1,2]';
        store.client = MockClient((_) async => http.Response(body, 200));
        var notified = 0;
        void listener() => notified++;
        store.addListener(listener);
        addTearDown(() => store.removeListener(listener));

        await store.load();
        expect(notified, greaterThan(0));

        final before = notified;
        body = '[2,1]';
        await store.load();
        expect(
          notified,
          before,
          reason: 'the same IDs in another order are no change',
        );

        body = '[2]';
        await store.load();
        expect(notified, before + 1);
      },
    );

    test('ids cannot be changed from outside', () async {
      store.client = MockClient((_) async => http.Response('[1]', 200));
      await store.load();

      expect(() => store.ids.add(2), throwsUnsupportedError);
    });
  });
}
