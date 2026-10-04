import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:flutter_app/services/guest_store.dart';
import 'package:flutter_app/services/load_state.dart';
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

  // Saving used to fill the bookmark first and, on a non-200 or a throw, do
  // nothing: the icon then showed a state the server never took. And the
  // standalone place sheet dropped a guest's save outright. The store's
  // changes are optimistic, rolled back on refusal, and say how it went.
  group('changes', () {
    late List<String> sent;
    late List<Completer<http.Response>> replies;

    /// A network that holds every request until the test answers it.
    void holdEach() {
      sent = [];
      replies = [];
      store.client = MockClient((req) {
        sent.add('${req.method} ${req.url}');
        final reply = Completer<http.Response>();
        replies.add(reply);
        return reply.future;
      });
    }

    /// The server's answer to the load is [ids]; every later request waits.
    Future<void> loadedThenHeld(List<int> ids) async {
      store.client = MockClient(
        (_) async => http.Response(jsonEncode(ids), 200),
      );
      await store.load();
      holdEach();
    }

    http.Response ok() => http.Response('{"status":"ok"}', 200);

    /// Lets every queued microtask run, so a request is on the wire.
    Future<void> settle() => Future<void>.delayed(Duration.zero);

    test('save: on screen before the reply, POSTs for the encoded email, '
        'then persists and answers ok', () async {
      await loadedThenHeld([1]);

      final saving = store.save(5);
      await settle();
      expect(
        store.ids,
        {1, 5},
        reason: 'the bookmark fills before the server answers',
      );
      expect(sent, hasLength(1));
      expect(sent.single, startsWith('POST '));
      expect(sent.single, endsWith('/api/app/users/a%40b.com/saved-places/5'));

      replies.single.complete(ok());
      final outcome = await saving;

      expect(outcome.ok, isTrue);
      expect(store.ids, {1, 5});
      expect((await stored())!['ids'], [1, 5]);
    });

    test('unsave: gone at once, DELETEs, then persists', () async {
      await loadedThenHeld([1, 2]);

      final unsaving = store.unsave(1);
      await settle();
      expect(store.ids, {2});
      expect(sent.single, startsWith('DELETE '));
      expect(sent.single, endsWith('/api/app/users/a%40b.com/saved-places/1'));

      replies.single.complete(ok());
      expect((await unsaving).ok, isTrue);
      expect((await stored())!['ids'], [2]);
    });

    test('clearAll: empty at once, DELETEs /clear, then persists', () async {
      await loadedThenHeld([1, 2]);

      final clearing = store.clearAll();
      await settle();
      expect(store.ids, isEmpty);
      expect(sent.single, startsWith('DELETE '));
      expect(
        sent.single,
        endsWith('/api/app/users/a%40b.com/saved-places/clear'),
      );

      replies.single.complete(ok());
      expect((await clearing).ok, isTrue);
      expect((await stored())!['ids'], isEmpty);
      expect(store.status, SavedSpotsStatus.loaded);
    });

    test('saving a saved spot or unsaving an absent one sends nothing',
        () async {
      await loadedThenHeld([1]);

      expect((await store.save(1)).ok, isTrue);
      expect((await store.unsave(9)).ok, isTrue);

      expect(sent, isEmpty);
      expect(store.ids, {1});
    });

    test('clearAll on a measured empty set sends nothing', () async {
      await loadedThenHeld([]);

      expect((await store.clearAll()).ok, isTrue);

      expect(sent, isEmpty);
    });

    test('unsave on an unmeasured set still asks: absent from nothing is '
        'not absent from the server', () async {
      holdEach();

      final unsaving = store.unsave(3);
      await settle();

      expect(sent, hasLength(1));
      expect(sent.single, startsWith('DELETE '));
      expect(sent.single, endsWith('/saved-places/3'));
      replies.single.complete(ok());
      expect((await unsaving).ok, isTrue);
    });

    final refusals = <String, (Future<http.Response> Function(), LoadFailure)>{
      'a 500': (() async => http.Response('boom', 500), LoadFailure.server),
      'a 401': (() async => http.Response('no', 401), LoadFailure.unauthorized),
      'a thrown SocketException': (
        () async => throw const SocketException('Failed host lookup'),
        LoadFailure.offline,
      ),
    };

    for (final refusal in refusals.entries) {
      final (reply, failure) = refusal.value;

      test('${refusal.key} on save: rolled back, notified twice, failed as '
          '${failure.name}', () async {
        await loadedThenHeld([1]);
        store.client = MockClient((_) => reply());
        var notified = 0;
        void listener() => notified++;
        store.addListener(listener);
        addTearDown(() => store.removeListener(listener));

        final outcome = await store.save(5);

        expect(store.ids, {1}, reason: 'the bookmark must not lie');
        expect(notified, 2, reason: 'once to fill it, once to take it back');
        expect(outcome.ok, isFalse);
        expect(outcome.failure, failure);
        expect((await stored())!['ids'], [1]);
      });

      test('${refusal.key} on unsave: the spot comes back', () async {
        await loadedThenHeld([1, 2]);
        store.client = MockClient((_) => reply());

        final outcome = await store.unsave(1);

        expect(store.ids, {1, 2});
        expect(outcome.failure, failure);
        expect((await stored())!['ids'], [1, 2]);
      });

      test('${refusal.key} on clearAll: the previous set comes back',
          () async {
        await loadedThenHeld([1, 2]);
        store.client = MockClient((_) => reply());
        var notified = 0;
        void listener() => notified++;
        store.addListener(listener);
        addTearDown(() => store.removeListener(listener));

        final outcome = await store.clearAll();

        expect(store.ids, {1, 2});
        expect(notified, 2);
        expect(outcome.failure, failure);
        expect((await stored())!['ids'], [1, 2]);
      });
    }

    group('replies out of order', () {
      test('save then unsave: the save\'s refusal arriving after the unsave '
          'answered leaves it unsaved', () async {
        await loadedThenHeld([1]);

        final saving = store.save(5);
        await settle();
        final unsaving = store.unsave(5);
        await settle();
        expect(store.ids, {1});
        expect(sent, hasLength(2));

        replies[1].complete(ok());
        expect((await unsaving).ok, isTrue);
        replies[0].complete(http.Response('boom', 500));
        expect((await saving).ok, isFalse);

        expect(
          store.ids,
          {1},
          reason: 'rolling the save back must not touch the newer unsave',
        );
        expect((await stored())!['ids'], [1]);
      });

      test('save then unsave: the save\'s refusal while the unsave is still '
          'out, then the unsave accepted: unsaved', () async {
        await loadedThenHeld([1]);

        final saving = store.save(5);
        await settle();
        final unsaving = store.unsave(5);
        await settle();

        replies[0].complete(http.Response('boom', 500));
        await saving;
        expect(store.ids, {1});
        replies[1].complete(ok());
        await unsaving;

        expect(store.ids, {1});
        expect((await stored())!['ids'], [1]);
      });

      test('save then unsave, both accepted, replies reversed: unsaved',
          () async {
        await loadedThenHeld([1]);

        final saving = store.save(5);
        await settle();
        final unsaving = store.unsave(5);
        await settle();

        replies[1].complete(ok());
        await unsaving;
        replies[0].complete(ok());
        await saving;

        expect(
          store.ids,
          {1},
          reason: 'the late reply to the older save must not re-save it',
        );
        expect((await stored())!['ids'], [1]);
      });

      test('save accepted, then the unsave refused: the save stands',
          () async {
        await loadedThenHeld([1]);

        final saving = store.save(5);
        await settle();
        final unsaving = store.unsave(5);
        await settle();

        replies[0].complete(ok());
        await saving;
        replies[1].complete(http.Response('boom', 500));
        expect((await unsaving).ok, isFalse);

        expect(store.ids, {1, 5});
        expect((await stored())!['ids'], [1, 5]);
      });

      test('clearAll then a save, the clear refused: the previous set plus '
          'the save', () async {
        // The rule: changes replay in the order they were made; a refused
        // one drops out and the rest stand.
        await loadedThenHeld([1, 2]);

        final clearing = store.clearAll();
        await settle();
        final saving = store.save(9);
        await settle();
        expect(store.ids, {9});

        replies[0].complete(http.Response('boom', 500));
        await clearing;
        expect(store.ids, {1, 2, 9});

        replies[1].complete(ok());
        await saving;
        expect(store.ids, {1, 2, 9});
        expect((await stored())!['ids'], [1, 2, 9]);
      });

      test('clearAll then a save, the save refused: the clear stands',
          () async {
        await loadedThenHeld([1, 2]);

        final clearing = store.clearAll();
        await settle();
        final saving = store.save(9);
        await settle();

        replies[1].complete(http.Response('boom', 500));
        await saving;
        replies[0].complete(ok());
        await clearing;

        expect(store.ids, isEmpty);
        expect((await stored())!['ids'], isEmpty);
      });
    });

    group('a load that left before the change', () {
      test('its reply landing after the save was accepted keeps the spot',
          () async {
        // The GET went out before the save, so its answer cannot know of it.
        holdEach();

        final loading = store.load();
        await settle();
        final saving = store.save(5);
        await settle();
        expect(sent, hasLength(2));

        replies[1].complete(ok());
        expect((await saving).ok, isTrue);
        replies[0].complete(http.Response('[1]', 200));
        await loading;

        expect(store.ids, {1, 5});
        expect(store.status, SavedSpotsStatus.loaded);
        expect((await stored())!['ids'], [1, 5]);
      });

      test('its reply landing while the save is out keeps the spot; the '
          'save\'s refusal then takes it back', () async {
        holdEach();

        final loading = store.load();
        await settle();
        final saving = store.save(5);
        await settle();

        replies[0].complete(http.Response('[1]', 200));
        await loading;
        expect(store.ids, {1, 5});

        replies[1].complete(http.Response('boom', 500));
        await saving;
        expect(store.ids, {1});
        expect((await stored())!['ids'], [1]);
      });

      test('its reply landing after an accepted unsave does not bring the '
          'spot back', () async {
        await loadedThenHeld([1, 2]);

        final loading = store.load();
        await settle();
        final unsaving = store.unsave(1);
        await settle();

        replies[1].complete(ok());
        await unsaving;
        replies[0].complete(http.Response('[1,2,3]', 200));
        await loading;

        expect(
          store.ids,
          {2, 3},
          reason: 'the unsave stands; the spot saved elsewhere arrives',
        );
        expect((await stored())!['ids'], [2, 3]);
      });

      test('its reply landing after an accepted clearAll is not trusted',
          () async {
        await loadedThenHeld([1, 2]);

        final loading = store.load();
        await settle();
        final clearing = store.clearAll();
        await settle();

        replies[1].complete(ok());
        await clearing;
        replies[0].complete(http.Response('[1,2,3]', 200));
        await loading;

        expect(store.ids, isEmpty);
        expect((await stored())!['ids'], isEmpty);
      });

      test('a refused clear does not outdate the reply: the first load, an '
          'accepted save, a refused clearAll', () async {
        // Stamped at the tap, the refused clear threw the whole reply away
        // and {5} -- a fragment on top of nothing -- went to disk as loaded.
        holdEach();

        final loading = store.load();
        await settle();
        final saving = store.save(5);
        await settle();
        replies[1].complete(ok());
        await saving;
        final clearing = store.clearAll();
        await settle();
        replies[2].complete(http.Response('boom', 500));
        await clearing;
        replies[0].complete(http.Response('[1,2,3,5]', 200));
        await loading;

        expect(store.ids, {1, 2, 3, 5});
        expect(store.status, SavedSpotsStatus.loaded);
        expect(store.lastLoadFailed, isFalse);
        expect((await stored())!['ids'], [1, 2, 3, 5]);
      });

      test('a clear still out when the reply lands, then refused: the reply '
          'is what comes back, not the disk copy', () async {
        SharedPreferences.setMockInitialValues({
          'user_email': 'a@b.com',
          'saved_spots_v1': diskEntry('a@b.com', [1, 2]),
        });
        holdEach();

        final loading = store.load();
        await settle();
        final clearing = store.clearAll();
        await settle();
        replies[0].complete(http.Response('[1,2,3]', 200));
        await loading;
        expect(store.ids, isEmpty, reason: 'the clear is still on screen');
        replies[1].complete(http.Response('boom', 500));
        await clearing;

        expect(store.ids, {1, 2, 3});
        expect((await stored())!['ids'], [1, 2, 3]);
      });

      test('a refused save does not hide the reply\'s own answer for that '
          'spot', () async {
        await loadedThenHeld([1]);

        final loading = store.load(force: true);
        await settle();
        final saving = store.save(5);
        await settle();
        replies[1].complete(http.Response('boom', 500));
        await saving;
        // Saved elsewhere (the website) before the GET was read.
        replies[0].complete(http.Response('[1,5]', 200));
        await loading;

        expect(store.ids, {1, 5});
        expect(store.lastLoadFailed, isFalse);
        expect((await stored())!['ids'], [1, 5]);
      });
    });

    test('a load sent while a save is out, answered from before the save '
        'landed, keeps the accepted save', () async {
      // The Saved page opens while the POST is out: the GET leaves after the
      // tap but may be read before the server commits the save.
      await loadedThenHeld([1]);

      final saving = store.save(5);
      await settle();
      final loading = store.load();
      await settle();
      expect(sent, hasLength(2));
      replies[0].complete(ok());
      await saving;
      replies[1].complete(http.Response('[1]', 200));
      await loading;

      expect(store.ids, {1, 5});
      expect((await stored())!['ids'], [1, 5]);
    });

    group('the account changes before the reply', () {
      test('a reply dropped after sign-out leaves nothing queued for the '
          'same account signing back in', () async {
        // Sign-out wiped prefs but the store was not cleared: the refused
        // save stayed queued, replayed {5} forever, and every later accepted
        // change waited behind it, never folding in or reaching disk.
        await loadedThenHeld([1]);

        final saving = store.save(5);
        await settle();
        final prefs = await SharedPreferences.getInstance();
        await prefs.clear();
        replies.single.complete(http.Response('boom', 500));
        await saving;

        await prefs.setString('user_email', 'a@b.com');
        store.client = MockClient((_) async => http.Response('[1]', 200));
        await store.load();
        expect(store.ids, {1});

        store.client = MockClient((_) async => ok());
        await store.save(7);
        await store.save(8);
        expect(store.ids, {1, 7, 8});
        expect((await stored())!['ids'], [1, 7, 8]);
      });

      test('an accepted save after sign-out is not persisted', () async {
        await loadedThenHeld([1]);

        final saving = store.save(5);
        await settle();
        // _logOut wipes prefs, and may clear the store, while it is out.
        await (await SharedPreferences.getInstance()).clear();
        store.clear();
        replies.single.complete(ok());
        await saving;

        expect(store.ids, isEmpty);
        expect(await stored(), isNull);
      });

      test('an accepted save after prefs alone were wiped is not persisted',
          () async {
        await loadedThenHeld([1]);

        final saving = store.save(5);
        await settle();
        await (await SharedPreferences.getInstance()).clear();
        replies.single.complete(ok());
        await saving;

        expect(await stored(), isNull);
      });

      test('a refused unsave after a switch is not rolled back into the next '
          'account', () async {
        await loadedThenHeld([1]);

        final unsaving = store.unsave(1);
        await settle();
        final prefs = await SharedPreferences.getInstance();
        await prefs.setString('user_email', 'c@d.com');
        store.client = MockClient((req) async {
          sent.add('${req.method} ${req.url}');
          return http.Response('[9]', 200);
        });
        await store.load();
        expect(store.ids, {9});

        replies.single.complete(http.Response('boom', 500));
        await unsaving;

        expect(store.ids, {9}, reason: 'a@b.com\'s spot on c@d.com\'s screen');
        expect((await stored())!['email'], 'c@d.com');
        expect((await stored())!['ids'], [9]);
      });
    });

    group('guest', () {
      setUp(() {
        SharedPreferences.setMockInitialValues({
          'guest_saved_place_ids': ['1'],
        });
        urls = [];
        store.client = MockClient((req) async {
          urls.add(req.url.toString());
          return http.Response('[]', 200);
        });
      });

      test('save, unsave and clearAll stay on the device, with no request',
          () async {
        await store.load();
        var notified = 0;
        void listener() => notified++;
        store.addListener(listener);
        addTearDown(() => store.removeListener(listener));

        expect((await store.save(5)).ok, isTrue);
        expect(store.ids, {1, 5});
        expect(await GuestStore.savedPlaceIds(), {1, 5});

        expect((await store.unsave(1)).ok, isTrue);
        expect(store.ids, {5});
        expect(await GuestStore.savedPlaceIds(), {5});

        expect((await store.clearAll()).ok, isTrue);
        expect(store.ids, isEmpty);
        expect(await GuestStore.savedPlaceIds(), isEmpty);

        expect(notified, 3);
        expect(urls, isEmpty, reason: 'a guest has no account to ask');
        expect(store.isGuest, isTrue);
      });

      test('a save before any load keeps the device list and adds to it',
          () async {
        // The standalone place sheet used to drop a guest's save outright.
        expect((await store.save(5)).ok, isTrue);

        expect(store.ids, {1, 5});
        expect(store.status, SavedSpotsStatus.loaded);
        expect(await GuestStore.savedPlaceIds(), {1, 5});
        expect(urls, isEmpty);
      });

      test('two quick saves both land on the device', () async {
        await store.load();

        await Future.wait([store.save(5), store.save(6)]);

        expect(await GuestStore.savedPlaceIds(), {1, 5, 6});
      });

      test('two saves in one turn before any load: both on screen and on the '
          'device', () async {
        // Each read the device list to start from; the second read, taken
        // before the first tap was written, painted over it.
        await Future.wait([store.save(5), store.save(6)]);

        expect(store.ids, {1, 5, 6});
        expect(await GuestStore.savedPlaceIds(), {1, 5, 6});
      });

      test('a load and a save in one turn: the save stays on screen',
          () async {
        await store.load();

        await Future.wait([store.load(), store.save(5)]);

        expect(store.ids, {1, 5});
        expect(await GuestStore.savedPlaceIds(), {1, 5});
      });

      test('a load right after a save still shows it', () async {
        await store.load();

        final saving = store.save(5);
        await store.load();
        await saving;

        expect(store.ids, {1, 5});
      });
    });
  });
  group('fresh enough (code review)', () {
    test('a load under maxAge after an answer sends nothing; force still asks',
        () async {
      store.client = MockClient((req) async {
        urls.add(req.url.toString());
        return http.Response('[1,2]', 200);
      });

      await store.load(maxAge: SavedSpotsStore.fresh);
      expect(urls, hasLength(1));

      await store.load(maxAge: SavedSpotsStore.fresh);
      expect(urls, hasLength(1),
          reason: 'Profile, Saved and the map opening within seconds of '
              'each other each sent their own GET');

      await store.load();
      expect(urls, hasLength(2), reason: 'the default still always asks');

      await store.load(force: true, maxAge: SavedSpotsStore.fresh);
      expect(urls, hasLength(3), reason: 'force is for after a server change');
    });

    test('a failed answer is not fresh: the next open asks again', () async {
      var status = 500;
      store.client = MockClient((req) async {
        urls.add(req.url.toString());
        return http.Response('[1]', status);
      });

      await store.load(maxAge: SavedSpotsStore.fresh);
      status = 200;
      await store.load(maxAge: SavedSpotsStore.fresh);

      expect(urls, hasLength(2));
      expect(store.ids, {1});
    });

    test("another account is never fresh from this one's answer", () async {
      store.client = MockClient((req) async {
        urls.add(req.url.toString());
        return http.Response('[1]', 200);
      });
      await store.load(maxAge: SavedSpotsStore.fresh);

      SharedPreferences.setMockInitialValues({'user_email': 'c@d.com'});
      await store.load(maxAge: SavedSpotsStore.fresh);

      expect(urls, hasLength(2));
      expect(urls.last, contains('c%40d.com'));
    });

    test('clear() forgets the answer, so the next account asks', () async {
      store.client = MockClient((req) async {
        urls.add(req.url.toString());
        return http.Response('[1]', 200);
      });
      await store.load(maxAge: SavedSpotsStore.fresh);
      store.clear();
      await store.load(maxAge: SavedSpotsStore.fresh);

      expect(urls, hasLength(2));
    });
  });

  group('confirmedIds (code review)', () {
    test('a pending unsave keeps the spot confirmed; refused, it stays; '
        'accepted, it goes and listeners hear it', () async {
      store.client = MockClient((_) async => http.Response('[1,2]', 200));
      await store.load();

      final gate = Completer<http.Response>();
      store.client = MockClient((_) => gate.future);
      var notified = 0;
      void listener() => notified++;
      store.addListener(listener);
      addTearDown(() => store.removeListener(listener));

      final unsaving = store.unsave(2);
      await Future<void>.delayed(Duration.zero);
      expect(store.ids, {1});
      expect(store.confirmedIds, {1, 2},
          reason: 'not yet answered: a page must not drop its state for 2');

      final before = notified;
      gate.complete(http.Response('{}', 200));
      expect((await unsaving).ok, isTrue);
      expect(store.confirmedIds, {1});
      expect(notified, greaterThan(before),
          reason: 'ids did not move as the change folded in, but what the '
              'server holds did, and a pruning page has to hear it');
    });

    test('a refused clearAll leaves every spot confirmed', () async {
      store.client = MockClient((_) async => http.Response('[1,2]', 200));
      await store.load();
      store.client = MockClient((_) async => http.Response('boom', 500));

      expect((await store.clearAll()).ok, isFalse);
      expect(store.confirmedIds, {1, 2});
      expect(store.ids, {1, 2});
    });
  });
}
