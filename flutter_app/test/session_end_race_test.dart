import 'dart:async';
import 'dart:convert';

import 'package:flutter_app/services/account_caches.dart';
import 'package:flutter_app/services/account_identity.dart';
import 'package:flutter_app/services/app_sync.dart';
import 'package:flutter_app/services/avatar_cache.dart';
import 'package:flutter_app/services/guest_store.dart';
import 'package:flutter_app/services/offline_store.dart';
import 'package:flutter_app/services/passkey_store.dart';
import 'package:flutter_app/services/people_cache.dart';
import 'package:flutter_app/services/profile_cache.dart';
import 'package:flutter_app/services/saved_spots_store.dart';
import 'package:flutter_app/services/session_guard.dart';
import 'package:flutter_app/services/session_token_store.dart';
import 'package:flutter_app/services/settings_service.dart';
import 'package:flutter_cache_manager/flutter_cache_manager.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support/mesh_fakes.dart';

/// One phone, two accounts, and replies that land late.
///
/// An address can pass from one account to another: account A is deleted
/// (or renamed) and account B is given A's old address. Everything below
/// signs B in at A's address, so nothing that compares only the address can
/// tell them apart. A request A sent before the switch may still answer
/// afterwards -- a 401, a profile, a saved-spot upload, a login event -- and
/// none of it may touch B: not B's session, prefs, Nearby history or queues.

/// A token shaped like the server's; the phone never checks the signature.
String jwt({required String sub, int? uid, required DateTime exp}) {
  String b64(Map<String, Object> m) =>
      base64Url.encode(utf8.encode(jsonEncode(m))).replaceAll('=', '');
  return '${b64({'alg': 'HS256', 'typ': 'JWT'})}.'
      '${b64({
        'sub': sub,
        'tv': 0,
        'exp': exp.millisecondsSinceEpoch ~/ 1000,
        'uid': ?uid,
      })}'
      '.c2ln';
}

class _File extends FakeMeshHistory implements MeshHistoryFile {
  @override
  Future<void> deleteMeshThread(String peerNode) async =>
      rows.removeWhere((r) => r['peer_node'] == peerNode);

  @override
  Future<void> close() async {}
}

class _NoDisk extends Fake implements ImageCacheManager {
  @override
  Future<void> emptyCache() async {}
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const shared = 'shared@example.com';
  const a = 1, b = 2;
  final t0 = DateTime.utc(2026, 11, 26, 12);
  // Live by the phone's clock, so a refusal is checked with the server.
  final tokenA = jwt(sub: shared, uid: a, exp: t0.add(const Duration(days: 20)));
  final tokenB = jwt(sub: shared, uid: b, exp: t0.add(const Duration(days: 29)));

  Future<SharedPreferences> prefs() => SharedPreferences.getInstance();

  late Map<String, _File> disk;
  late List<String> deletedFiles;
  late List<String> onDisk;
  late OfflineStore nearby;
  late Future<void> Function() avatarDisk;

  Future<void> say(String peer, String text) => nearby.saveMeshMessage(
      peerNode: peer,
      peerName: 'Peer $peer',
      msgId: text,
      text: text,
      mine: true,
      at: '2026-11-26T10:00:00Z');

  /// A sign-in the way login_page.dart stores one: the ended session
  /// settled first, then the account, the address, and the token last.
  Future<void> signIn(int id, String token, {String email = shared}) async {
    await SessionGuard.settleEndedSession(id);
    final p = await prefs();
    await AccountIdentity.record(p, id);
    await p.setString('user_email', email);
    await p.setString('user_name', 'user$id');
    await SessionTokenStore.instance.write(token);
  }

  /// Sign-out as main.dart's _logOut leaves the phone: no token, no prefs,
  /// and the per-account caches let go of (AccountCaches).
  Future<void> signOut() async {
    ProgressSync.instance.clear();
    await SessionTokenStore.instance.clear();
    AccountCaches.clearBeforeWipe();
    await (await prefs()).clear();
    AccountCaches.clearAfterWipe();
  }

  /// Account deletion as login_security_page.dart does it.
  Future<void> deleteAccount() async {
    await nearby.deleteAccountHistory();
    await PasskeyStore.instance.clear();
    await signOut();
  }

  /// A signs out and B signs in at A's address, in the middle of something.
  Future<void> switchToB() async {
    await signOut();
    await signIn(b, tokenB);
    final p = await prefs();
    await p.setString('offline_visit_queue', '[{"place_id":22}]');
    await say('nb', 'from B');
  }

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    FlutterSecureStorage.setMockInitialValues({});
    SessionTokenStore.instance.resetForTest();
    SavedSpotsStore.instance.resetForTest();
    ProgressSync.instance.clear();
    avatarDisk = AvatarCache.instance.emptyDisk;
    AvatarCache.instance.emptyDisk = () async {};
    PeopleCache.override = _NoDisk();
    disk = {};
    deletedFiles = [];
    onDisk = [];
    nearby = OfflineStore.forTest(
      open: (name) async => disk.putIfAbsent(name, _File.new),
      delete: (name) async {
        deletedFiles.add(name);
        disk.remove(name);
        onDisk.remove(name);
      },
      list: () async => List.of(onDisk),
    );
  });

  tearDown(() {
    AvatarCache.instance.emptyDisk = avatarDisk;
    PeopleCache.override = null;
  });

  group("A's late 401 after B signed in at the same address", () {
    final guard = SessionGuard.instance;
    late Future<http.Response> Function(http.Request) server;
    late List<String> ended;
    late int bumps;
    void bumped() => bumps++;

    setUp(() async {
      guard.resetForTest();
      guard.now = () => t0;
      ended = [];
      bumps = 0;
      server = (_) async => http.Response('{"detail":"x"}', 401);
      guard.client = MockClient((req) => server(req));
      guard.reportEnded = (reason, trigger, ageDays) => ended.add(reason);
      guard.reportRenewed = (_) {};
      await signIn(a, tokenA);
      await say('na', 'from A');
      AuthSync.instance.addListener(bumped);
    });

    tearDown(() {
      AuthSync.instance.removeListener(bumped);
      guard.resetForTest();
    });

    Future<void> expectBIntact() async {
      final p = await prefs();
      expect(p.getString('user_email'), shared);
      expect(AccountIdentity.stored(p), b, reason: "B's account id went");
      expect(await SessionTokenStore.instance.read(), tokenB,
          reason: "B's token went");
      expect(p.getString('user_name'), 'user$b');
      expect(p.containsKey(SessionGuard.endedEmailKey), isFalse,
          reason: 'B was marked signed out');
      expect(p.containsKey(SessionGuard.endedAccountKey), isFalse);
      expect(p.getString('offline_visit_queue'), '[{"place_id":22}]');
      expect((await nearby.meshThreads()).map((r) => r['last_text']),
          ['from B']);
      expect(bumps, 0, reason: 'the shell was told the account changed');
    }

    test('the 401 lands after B signed in: ignored', () async {
      await switchToB();
      bumps = 0;

      guard.reportUnauthorized(tokenA);
      await guard.pending;

      await expectBIntact();
      expect(ended, isEmpty);
    });

    test('B signs in while the 401 is being checked with the server',
        () async {
      server = (_) async {
        await switchToB();
        bumps = 0;
        return http.Response('{"detail":"x"}', 401);
      };

      guard.reportUnauthorized(tokenA);
      await guard.pending;

      await expectBIntact();
      expect(ended, isEmpty);
    });

    test('B signs in while a renewal of A is out, and it is refused',
        () async {
      server = (_) async {
        await switchToB();
        bumps = 0;
        return http.Response('{"detail":"x"}', 401);
      };

      await guard.renewIfDue(trigger: 'resume');

      await expectBIntact();
      expect(ended, isEmpty);
    });

    test("B signs in while A's end is letting go: B keeps its session",
        () async {
      guard.start(onSessionEnded: (_) async {
        await switchToB();
        bumps = 0;
      });

      guard.reportUnauthorized(tokenA);
      await guard.pending;

      final p = await prefs();
      expect(p.getString('user_email'), shared);
      expect(AccountIdentity.stored(p), b);
      expect(await SessionTokenStore.instance.read(), tokenB);
      expect(p.containsKey(SessionGuard.endedEmailKey), isFalse);
      expect(p.getString('offline_visit_queue'), '[{"place_id":22}]');
    });

    test("A's own refusal still ends A's session", () async {
      guard.reportUnauthorized(tokenA);
      await guard.pending;

      final p = await prefs();
      expect(p.containsKey('user_email'), isFalse);
      expect(await SessionTokenStore.instance.read(), '');
      expect(p.get(SessionGuard.endedAccountKey), a);
      expect(ended, ['server']);
    });
  });

  group("A's late replies after B signed in at the same address", () {
    setUp(() => signIn(a, tokenA));

    test("ProfileCache: B's refresh is its own, and A's reply is not B's",
        () async {
      final cache = ProfileCache.instance;
      final original = cache.client;
      final originalProgress = ProgressSync.instance.client;
      addTearDown(() {
        cache.client = original;
        ProgressSync.instance.client = originalProgress;
      });
      final gateA = Completer<void>();
      var profiles = 0;
      cache.client = MockClient((req) async {
        final mine = ++profiles == 1 ? 'a' : 'b';
        if (mine == 'a') await gateA.future;
        return http.Response(
            jsonEncode({'profile_image_url': '/uploads/$mine.jpg'}), 200);
      });
      ProgressSync.instance.client =
          MockClient((_) async => http.Response('{}', 500));

      final first = cache.refresh(shared);
      await Future<void>.delayed(Duration.zero);
      await switchToB();
      final second = cache.refresh(shared);
      gateA.complete();
      final results = await Future.wait([first, second]);

      expect(profiles, 2, reason: "B's refresh joined A's request");
      expect(results[1].avatarPath, '/uploads/b.jpg');
    });

    test('SavedSpotsStore: a load A sent never lands on B (already held)',
        () async {
      final store = SavedSpotsStore.instance;
      final gateA = Completer<void>();
      var loads = 0;
      store.client = MockClient((req) async {
        if (++loads == 1) {
          await gateA.future;
          return http.Response(jsonEncode([1, 2]), 200);
        }
        return http.Response(jsonEncode([9]), 200);
      });

      final first = store.load();
      await Future<void>.delayed(Duration.zero);
      await switchToB();
      final second = store.load();
      gateA.complete();
      await Future.wait([first, second]);

      expect(store.ids, {9});
      expect((await prefs()).getString('saved_spots_v1'),
          isNot(contains('1,2')));
    });

    test("GuestStore: A's guest migration stops at the switch", () async {
      final p = await prefs();
      await p.setStringList('guest_saved_place_ids', ['1', '2', '3']);
      final posted = <String>[];
      final original = GuestStore.client;
      final originalStore = SavedSpotsStore.instance.client;
      addTearDown(() {
        GuestStore.client = original;
        SavedSpotsStore.instance.client = originalStore;
      });
      SavedSpotsStore.instance.client =
          MockClient((_) async => http.Response('[]', 200));
      GuestStore.client = MockClient((req) async {
        posted.add(req.url.path.split('/').last);
        if (posted.length == 1) await switchToB();
        return http.Response('{"status":"saved"}', 200);
      });

      await GuestStore.migrateToAccount(shared);

      expect(posted, ['1'],
          reason: "the device's guest spots went into B's account");
    });

    test("SettingsService: B's login event is its own, and A's leaves no stamp",
        () async {
      final settings = SettingsService.instance;
      final original = settings.client;
      addTearDown(() => settings.client = original);
      final gateA = Completer<void>();
      final arrivedA = Completer<void>();
      var events = 0;
      settings.client = MockClient((req) async {
        if (++events == 1) {
          arrivedA.complete();
          await gateA.future;
        }
        return http.Response('{"status":"recorded"}', 200);
      });

      final first = settings.recordLoginEvent();
      await arrivedA.future.timeout(const Duration(seconds: 5));
      await switchToB();
      final second = settings.recordLoginEvent();
      await Future<void>.delayed(const Duration(milliseconds: 50));
      expect(events, 2, reason: "B's sign-in event joined A's");
      await (await prefs()).remove('login_event_at');
      gateA.complete();
      await first;

      expect((await prefs()).getInt('login_event_at'), isNull,
          reason: "A's event stamped B's launches quiet");
      await second;
    });
  });

  group('accounts on one phone', () {
    final guard = SessionGuard.instance;

    setUp(() {
      guard.resetForTest();
      guard.now = () => t0;
      guard.reportEnded = (_, _, _) {};
      guard.reportRenewed = (_) {};
    });
    tearDown(() => guard.resetForTest());

    Future<void> trip(String name) async => (await prefs())
        .setString('local_saved_itineraries', '[{"id":-1,"name":"$name"}]');

    Future<String?> trips() async =>
        (await prefs()).getString('local_saved_itineraries');

    Future<List<Object?>> threads() async =>
        (await nearby.meshThreads()).map((r) => r['last_text']).toList();

    test('a renamed account keeps its data under its new address', () async {
      await signIn(a, tokenA, email: 'old@example.com');
      await say('n1', 'before the rename');
      await trip('Skye');

      // The session ends on its own (the rename bumped the token version),
      // and the same account signs back in at its new address.
      await guard.endNow(trigger: 'home');
      await signIn(a, jwt(sub: 'new@example.com', uid: a, exp: t0.add(
          const Duration(days: 30))), email: 'new@example.com');

      expect(await threads(), ['before the rename']);
      expect(await trips(), contains('Skye'));
    });

    test('a deleted account leaves nothing for the next holder of its address',
        () async {
      await signIn(a, tokenA);
      await say('n1', 'from A');
      await trip('Skye');
      await PasskeyStore.instance.save(email: shared, name: 'A', token: tokenA);

      await deleteAccount();
      await signIn(b, tokenB);

      expect(await threads(), isEmpty);
      expect(disk.containsKey(OfflineStore.fileForAccount(a)), isFalse);
      expect(await trips(), isNull);
      expect(await PasskeyStore.instance.read(), isNull);
      expect(await SessionTokenStore.instance.read(), tokenB);
    });

    test('two accounts alternating each find only their own', () async {
      for (final round in [1, 2]) {
        await signIn(a, tokenA);
        expect(await threads(), round == 1 ? isEmpty : ['A1']);
        if (round == 1) await say('n1', 'A1');
        await trip('A$round');
        await guard.endNow(trigger: 'home');

        await signIn(b, tokenB);
        expect(await threads(), round == 1 ? isEmpty : ['B1'],
            reason: "B opened A's history");
        expect(await trips(), isNull, reason: "B was handed A's trips");
        if (round == 1) await say('n2', 'B1');
        await guard.endNow(trigger: 'home');
      }
    });
  });

  group('history files named by an address', () {
    test('are deleted at launch, unread; account files are kept', () async {
      final legacy = [
        'goyo_nearby_0123456789abcdef0123456789abcdef.db',
        'goyo_nearby_fedcba9876543210fedcba9876543210.db',
      ];
      onDisk = [
        OfflineStore.legacyFile,
        ...legacy,
        'goyo_nearby_account_7.db',
        'goyo_nearby_notes.db',
        'something_else.db',
      ];

      await nearby.dropLegacy();

      expect(deletedFiles.toSet(), {OfflineStore.legacyFile, ...legacy});
      expect(disk, isEmpty, reason: 'a legacy file was opened');
      expect(onDisk, ['goyo_nearby_account_7.db', 'goyo_nearby_notes.db',
          'something_else.db']);
    });

    test('a listing that fails still drops the shared file', () async {
      final store = OfflineStore.forTest(
        open: (name) async => _File(),
        delete: (name) async => deletedFiles.add(name),
        list: () async => throw StateError('no documents directory'),
      );
      await store.dropLegacy();
      expect(deletedFiles, [OfflineStore.legacyFile]);
    });
  });
}
