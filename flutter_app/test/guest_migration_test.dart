import 'dart:convert';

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
/// the spots the server took leave the device, that a sign-out or switch
/// mid-upload stops it, and that the store is reloaded after the uploads.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  final store = SavedSpotsStore.instance;

  /// Every request either client sent, in order, as "VERB path".
  late List<String> log;

  /// The account's saved set on the fake server.
  late Set<int> serverIds;

  /// Answers a saved-place POST; the default takes every id.
  late Future<http.Response> Function(int id) onSave;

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
        return http.Response('{"id": 41}', 200);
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

  test('a spot whose upload throws stays on the device', () async {
    onSave = (id) async {
      if (id == 2) throw http.ClientException('offline');
      serverIds.add(id);
      return http.Response('{"status":"saved"}', 200);
    };

    await GuestStore.migrateToAccount('a@b.com');

    expect(await GuestStore.savedPlaceIds(), {2});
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
}
