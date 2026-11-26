import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:flutter_app/services/guest_store.dart';
import 'package:flutter_app/services/saved_spots_store.dart';

/// Signing in carries a guest's saved spots and itineraries into the account.
/// The saved-spot upload never read the status code and cleared the device
/// list unconditionally afterwards, so every spot whose POST failed (offline
/// at sign-in, a 401 race, a 500) was lost for good -- and nothing told
/// SavedSpotsStore the account now held the rest. These tests pin that only
/// the spots and records the server took leave the device, that a sign-out
/// or switch mid-upload stops it, that a dead network costs one request and
/// not one per spot, that the store is reloaded after the uploads, and that
/// `_checkAuth` retries the leftovers while signed in.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  final store = SavedSpotsStore.instance;

  /// Every request either client sent, in order, as "VERB path".
  late List<String> log;

  /// The account's saved set on the fake server.
  late Set<int> serverIds;

  /// Answers a saved-place POST; the default takes every id.
  late Future<http.Response> Function(int id) onSave;

  /// Answers an itinerary POST, given the record's name; the default takes
  /// every one.
  late Future<http.Response> Function(String name) onItinerary;

  final historyRecord = {
    'id': -1,
    'name': 'Kochi weekend',
    'created_at': '2026-09-30 10:00',
    'completed_days': <int>[],
    'payload': {'days': 2},
    'plan': {'stops': []},
  };

  Future<SharedPreferences> prefs() => SharedPreferences.getInstance();

  setUp(() {
    store.resetForTest();
    log = [];
    serverIds = {9};
    onSave = (id) async {
      serverIds.add(id);
      return http.Response('{"status":"saved"}', 200);
    };
    onItinerary = (name) async => http.Response('{"id": 41}', 200);
    SharedPreferences.setMockInitialValues({
      'user_email': 'a@b.com',
      'session_token': 't',
      'guest_saved_place_ids': ['1', '2', '3'],
      'guest_itinerary_history': jsonEncode([historyRecord]),
    });
    GuestStore.client = MockClient((req) async {
      final path = req.url.path;
      log.add('${req.method} $path');
      final saved = RegExp(r'/saved-places/(\d+)$').firstMatch(path);
      if (saved != null) return onSave(int.parse(saved.group(1)!));
      if (path.endsWith('/itineraries')) {
        return onItinerary(jsonDecode(req.body)['name'] as String);
      }
      return http.Response('not found', 404);
    });
    store.client = MockClient((req) async {
      log.add('${req.method} ${req.url.path}');
      return http.Response(jsonEncode(serverIds.toList()), 200);
    });
  });

  tearDown(store.resetForTest);

  test('every spot taken: the device list empties, the email is encoded, '
      'and the store reloads after the uploads', () async {
    await GuestStore.migrateToAccount('a@b.com');

    expect(await GuestStore.savedPlaceIds(), isEmpty);
    final posts = log.where((l) => l.contains('/saved-places/')).toList();
    expect(posts, hasLength(3));
    for (final p in posts) {
      expect(
        p,
        contains('a%40b.com'),
        reason: 'a raw @ in the path is not what the store sends',
      );
    }

    final get = log.indexWhere((l) => l.startsWith('GET '));
    expect(get, isNot(-1), reason: 'the store must be told about the spots');
    expect(
      get,
      greaterThan(log.lastIndexWhere((l) => l.contains('/saved-places/'))),
      reason: 'a GET before the uploads cannot show the migrated spots',
    );
    expect(store.ids, {1, 2, 3, 9});
    expect(store.status, SavedSpotsStatus.loaded);
  });

  test('a refused spot stays on the device for the next sign-in', () async {
    onSave = (id) async {
      if (id == 2) return http.Response('boom', 500);
      serverIds.add(id);
      return http.Response('{"status":"saved"}', 200);
    };

    await GuestStore.migrateToAccount('a@b.com');

    expect(await GuestStore.savedPlaceIds(), {2});
    expect(store.ids, {1, 3, 9});
  });

  test('a spot the server says is gone leaves the device and is not '
      'retried', () async {
    // Deleted, rejected, or someone else's pending spot since the guest
    // saved it: the save route answers this 404, and always will.
    onSave = (id) async {
      if (id == 2) {
        return http.Response('{"detail":"Place not found"}', 404,
            headers: {'content-type': 'application/json'});
      }
      serverIds.add(id);
      return http.Response('{"status":"saved"}', 200);
    };

    await GuestStore.migrateToAccount('a@b.com');

    expect(await GuestStore.savedPlaceIds(), isEmpty);
    expect(store.ids, {1, 3, 9});

    log.clear();
    await GuestStore.migrateToAccount('a@b.com');
    expect(log.where((l) => l.contains('/saved-places/')), isEmpty,
        reason: 'the next launch must not post the gone spot again');
  });

  test('only gone spots: dropped, with no extra GET', () async {
    onSave = (id) async => http.Response('{"detail":"Place not found"}', 404);

    await GuestStore.migrateToAccount('a@b.com');

    expect(await GuestStore.savedPlaceIds(), isEmpty);
    expect(log.where((l) => l.startsWith('GET ')), isEmpty,
        reason: 'the account did not change, so there is nothing to reload');
  });

  test('a 404 that is not the API\'s answer keeps the spot', () async {
    // A proxy or a misrouted request says nothing about the spot; dropping
    // on it would lose every guest spot to one bad deploy.
    onSave = (id) async {
      if (id == 2) return http.Response('<html>Not Found</html>', 404);
      serverIds.add(id);
      return http.Response('{"status":"saved"}', 200);
    };

    await GuestStore.migrateToAccount('a@b.com');

    expect(await GuestStore.savedPlaceIds(), {2});
  });

  test('a spot whose upload throws stays on the device, and so does every '
      'spot after it', () async {
    onSave = (id) async {
      if (id == 2) throw http.ClientException('offline');
      serverIds.add(id);
      return http.Response('{"status":"saved"}', 200);
    };

    await GuestStore.migrateToAccount('a@b.com');

    expect(await GuestStore.savedPlaceIds(), {2, 3});
    expect(log.where((l) => l.contains('/saved-places/')), hasLength(2));
    expect(store.ids, {1, 9}, reason: 'the spot taken still reaches the store');
  });

  test('a switch of account mid-upload stops it and keeps what was not '
      'taken', () async {
    onSave = (id) async {
      serverIds.add(id);
      await (await prefs()).setString('user_email', 'other@b.com');
      return http.Response('{"status":"saved"}', 200);
    };

    await GuestStore.migrateToAccount('a@b.com');

    expect(
      log,
      hasLength(1),
      reason: 'nothing more goes out under a session that is not a@b.com',
    );
    expect(await GuestStore.savedPlaceIds(), {2, 3});
  });

  test('a sign-out mid-upload does not write the wiped guest spots '
      'back', () async {
    onSave = (id) async {
      serverIds.add(id);
      await (await prefs()).clear(); // what _logOut does
      return http.Response('{"status":"saved"}', 200);
    };

    await GuestStore.migrateToAccount('a@b.com');

    expect(log, hasLength(1));
    expect(await GuestStore.savedPlaceIds(), isEmpty);
  });

  test('no guest spots: no uploads and no extra GET', () async {
    await (await prefs()).remove('guest_saved_place_ids');

    await GuestStore.migrateToAccount('a@b.com');

    expect(log.where((l) => l.contains('/saved-places')), isEmpty);
  });

  test('history still migrates, to the encoded address', () async {
    await GuestStore.migrateToAccount('a@b.com');

    expect(log, contains('POST /api/app/users/a%40b.com/itineraries'));
    expect(await GuestStore.history(), isEmpty);
  });

  test('nothing left over: not one request', () async {
    final p = await prefs();
    await p.remove('guest_saved_place_ids');
    await p.remove('guest_itinerary_history');

    await GuestStore.migrateToAccount('a@b.com');

    expect(log, isEmpty);
  });

  group('a dead network', () {
    test('the first spot throwing stops everything: one request, and every '
        'spot and record kept', () async {
      onSave = (id) async => throw http.ClientException('offline');

      await GuestStore.migrateToAccount('a@b.com');

      expect(
        log,
        hasLength(1),
        reason: 'each further request would hold the sign-in spinner for '
            'another 10 s',
      );
      expect(await GuestStore.savedPlaceIds(), {1, 2, 3});
      expect(await GuestStore.history(), hasLength(1));
    });

    test('every spot refused while signed in: history still runs, and no '
        'store GET goes out', () async {
      onSave = (id) async => http.Response('boom', 500);

      await GuestStore.migrateToAccount('a@b.com');

      expect(await GuestStore.savedPlaceIds(), {1, 2, 3});
      expect(log, contains('POST /api/app/users/a%40b.com/itineraries'));
      expect(log.where((l) => l.startsWith('GET ')), isEmpty);
      expect(await GuestStore.history(), isEmpty);
    });

    test('a history record throwing stops the history and keeps it', () async {
      onItinerary = (name) async => throw http.ClientException('offline');

      await GuestStore.migrateToAccount('a@b.com');

      expect(await GuestStore.history(), hasLength(1));
    });
  });

  group('history', () {
    final older = {...historyRecord, 'id': -1, 'name': 'older'};
    final newer = {...historyRecord, 'id': -2, 'name': 'newer'};

    setUp(() async {
      final p = await prefs();
      await p.remove('guest_saved_place_ids');
      // Newest first, as addHistory stores them.
      await p.setString('guest_itinerary_history', jsonEncode([newer, older]));
    });

    test('a switch mid-upload stops it; only the taken record leaves the '
        'device', () async {
      onItinerary = (name) async {
        await (await prefs()).setString('user_email', 'other@b.com');
        return http.Response('{"id": 41}', 200);
      };

      await GuestStore.migrateToAccount('a@b.com');

      expect(log, ['POST /api/app/users/a%40b.com/itineraries']);
      expect(
        (await GuestStore.history()).map((r) => r['name']),
        ['newer'],
      );
    });

    test('a sign-out mid-upload does not write the wiped records '
        'back', () async {
      onItinerary = (name) async {
        final p = await prefs();
        // No session after the wipe: the server refuses what follows.
        if (p.getString('session_token') == null) {
          return http.Response('unauthorized', 401);
        }
        await p.clear(); // what _logOut does
        return http.Response('{"id": 41}', 200);
      };

      await GuestStore.migrateToAccount('a@b.com');

      expect(
        await GuestStore.history(),
        isEmpty,
        reason: 'the list read before the upload must not outlive the wipe',
      );
    });
  });

  test('a retry while signed in posts only the leftover', () async {
    onSave = (id) async {
      if (id == 2) return http.Response('boom', 500);
      serverIds.add(id);
      return http.Response('{"status":"saved"}', 200);
    };
    await GuestStore.migrateToAccount('a@b.com');
    expect(await GuestStore.savedPlaceIds(), {2});

    log.clear();
    onSave = (id) async {
      serverIds.add(id);
      return http.Response('{"status":"saved"}', 200);
    };
    await GuestStore.migrateToAccount('a@b.com');

    expect(log.where((l) => l.startsWith('POST ')), [
      'POST /api/app/users/a%40b.com/saved-places/2',
    ]);
    expect(await GuestStore.savedPlaceIds(), isEmpty);
    expect(store.ids, {1, 2, 3, 9});
  });

  group('wiring', () {
    /// `_checkAuth`, from its signature to its closing brace.
    String checkAuth() {
      final src = File(
        'lib/main.dart',
      ).readAsStringSync().replaceAll('\r\n', '\n');
      final from = src.indexOf('Future<void> _checkAuth(');
      expect(from, isNonNegative, reason: '_checkAuth not found');
      final to = src.indexOf('\n  }\n', from);
      expect(to, isNonNegative, reason: 'end of _checkAuth not found');
      return src.substring(from, to);
    }

    test('_checkAuth retries the leftovers while signed in, without waiting '
        'on them', () {
      final body = checkAuth();
      final signedIn = body.indexOf('if (_isAuthenticated) {');
      expect(signedIn, isNonNegative);
      final retry = RegExp(
        r'unawaited\(\s*GuestStore\.migrateToAccount\(',
      ).firstMatch(body);
      expect(
        retry,
        isNotNull,
        reason: 'kept guest saves are invisible while signed in and wiped '
            'by sign-out: without this the retry never happens',
      );
      expect(retry!.start, greaterThan(signedIn));
    });
  });
}
