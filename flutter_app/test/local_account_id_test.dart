import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:flutter_app/services/account_identity.dart';
import 'package:flutter_app/services/auth_service.dart';
import 'package:flutter_app/services/avatar_cache.dart';
import 'package:flutter_app/services/offline_store.dart';
import 'package:flutter_app/services/passkey_store.dart';
import 'package:flutter_app/services/people_cache.dart';
import 'package:flutter_app/services/session_guard.dart';
import 'package:flutter_app/services/session_token_store.dart';
import 'package:flutter_cache_manager/flutter_cache_manager.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support/mesh_fakes.dart';

/// Local data belongs to the account the server signed in (`users.id`), not
/// to its address.
///
/// The address used to be the key: the Nearby history file was named after a
/// hash of it, and after a session that ended on its own the same address
/// signing in again kept every trip, queue and cache on the phone. An address
/// can change hands -- an account renamed or deleted elsewhere, another
/// account given its old address -- and the next one to sign in with it on
/// the same phone opened the previous traveller's conversations.

/// A token shaped like the server's; the phone never checks the signature.
/// [uid] is left out for a token minted before tokens named their account.
String jwt({String sub = 'ada@example.com', int? uid, DateTime? exp}) {
  String b64(Map<String, Object> m) =>
      base64Url.encode(utf8.encode(jsonEncode(m))).replaceAll('=', '');
  final ends = exp ?? DateTime.utc(2100);
  return '${b64({'alg': 'HS256', 'typ': 'JWT'})}.'
      '${b64({
        'sub': sub,
        'tv': 0,
        'exp': ends.millisecondsSinceEpoch ~/ 1000,
        'uid': ?uid,
      })}'
      '.c2ln';
}

/// The name the history file had while it was keyed by the address: the
/// first 32 hex digits of the SHA-256 of the lower-cased address. Spelt out
/// here rather than read from the app, so the test still knows the old
/// files once the app has forgotten how they were named.
String legacyNearbyFile(String email) =>
    'goyo_nearby_${sha256.convert(utf8.encode(email.trim().toLowerCase())).toString().substring(0, 32)}.db';

class _File extends FakeMeshHistory implements MeshHistoryFile {
  bool closed = false;

  @override
  Future<void> deleteMeshThread(String peerNode) async =>
      rows.removeWhere((r) => r['peer_node'] == peerNode);

  @override
  Future<void> close() async => closed = true;
}

class _NoDisk extends Fake implements ImageCacheManager {
  @override
  Future<void> emptyCache() async {}
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const shared = 'shared@example.com';

  Future<SharedPreferences> prefs() => SharedPreferences.getInstance();

  /// Signed in as [id] at [email], the way a sign-in leaves prefs.
  Future<void> signIn(String email, int? id) async {
    final p = await prefs();
    await p.setString('user_email', email);
    if (id == null) {
      await p.remove(AccountIdentity.prefsKey);
    } else {
      await p.setInt(AccountIdentity.prefsKey, id);
    }
  }

  /// What an automatic session end removes: the session, nothing else.
  Future<void> sessionEnds() async {
    final p = await prefs();
    await p.remove('user_email');
    await p.remove(AccountIdentity.prefsKey);
  }

  group('Nearby history', () {
    late Map<String, _File> disk;
    late List<String> opened;
    late List<String> deleted;

    OfflineStore store() => OfflineStore.forTest(
          open: (name) async {
            opened.add(name);
            return disk.putIfAbsent(name, _File.new)..closed = false;
          },
          delete: (name) async {
            deleted.add(name);
            disk.remove(name);
          },
        );

    Future<void> say(OfflineStore s, String peer, String text) =>
        s.saveMeshMessage(
            peerNode: peer,
            peerName: 'Peer $peer',
            msgId: text,
            text: text,
            mine: true,
            at: '2026-11-25T10:00:00Z',
            pending: true);

    setUp(() {
      SharedPreferences.setMockInitialValues({});
      disk = {};
      opened = [];
      deleted = [];
    });

    test("account A's history is not visible to account B at the same address",
        () async {
      final s = store();
      await signIn(shared, 1);
      await say(s, 'n1', 'hello from A');
      expect(await s.meshThreads(), hasLength(1));

      // A is renamed or deleted elsewhere; B is given A's old address and
      // signs in on the same phone.
      await sessionEnds();
      await signIn(shared, 2);
      expect(await s.meshThreads(), isEmpty);
      expect(await s.meshHistory('n1'), isEmpty);
      expect(await s.meshPendingNodes(), isEmpty);

      // After a restart too.
      final restarted = store();
      expect(await restarted.meshThreads(), isEmpty);
      expect(await restarted.meshHistory('n1'), isEmpty);
    });

    test('the same account coming back finds its history, even renamed',
        () async {
      final s = store();
      await signIn(shared, 1);
      await say(s, 'n1', 'hello from A');
      await sessionEnds();

      await signIn('renamed@example.com', 1);
      expect([for (final t in await s.meshThreads()) t['last_text']],
          ['hello from A']);
    });

    test('a file keyed by the address is never opened', () async {
      // History from the build that named files by address: nothing in it
      // says which account wrote it, so it is nobody's to open.
      final legacy = legacyNearbyFile(shared);
      disk[legacy] = _File();
      await disk[legacy]!.saveMeshMessage(
          peerNode: 'n1',
          peerName: 'Peer n1',
          msgId: 'm',
          text: "a previous holder's message",
          mine: true,
          at: '2026-11-01T10:00:00Z');

      final s = store();
      await signIn(shared, 2);
      expect(await s.meshThreads(), isEmpty);
      expect(await s.meshHistory('n1'), isEmpty);
      await say(s, 'n2', 'hello from B');
      expect(opened, isNot(contains(legacy)));
      expect(disk[legacy]!.rows, hasLength(1),
          reason: 'left where it was, not written to or deleted');
      expect(deleted, isEmpty);
    });

    test('an account the server has not named opens nothing', () async {
      // Signed in with no account id and no session token that names one.
      final s = store();
      await signIn(shared, null);
      await say(s, 'n1', 'nobody');
      expect(await s.meshThreads(), isEmpty);
      expect(opened, isEmpty);
    });

    test("an upgraded install takes the account from its session token",
        () async {
      // Signed in before account ids were recorded: the keystore token the
      // server minted names the account.
      await signIn(shared, null);
      await SessionTokenStore.instance.write(jwt(sub: shared, uid: 7));
      SessionTokenStore.instance.resetForTest();

      final s = store();
      await say(s, 'n1', 'hello');
      expect(opened, [OfflineStore.fileForAccount(7)]);
      expect(AccountIdentity.stored(await prefs()), 7);
    });

    test('one file per account id, apart from the legacy names', () {
      final a = OfflineStore.fileForAccount(1);
      expect(a, isNot(OfflineStore.fileForAccount(2)));
      expect(a, isNot(OfflineStore.legacyFile));
      expect(a, isNot(legacyNearbyFile(shared)));
      expect(a!.startsWith('goyo_nearby_'), isTrue);
      expect(OfflineStore.fileForAccount(null), isNull);
    });

    test("deleting the account deletes its history and its address's old file",
        () async {
      final s = store();
      await signIn('other@example.com', 2);
      await say(s, 'n2', 'hello from B');
      await signIn(shared, 1);
      await say(s, 'n1', 'hello from A');
      disk[legacyNearbyFile(shared)] = _File();

      await s.deleteAccountHistory();
      expect(deleted.toSet(),
          {OfflineStore.fileForAccount(1), legacyNearbyFile(shared)});
      expect(disk.keys, [OfflineStore.fileForAccount(2)]);
      expect(opened, isNot(contains(legacyNearbyFile(shared))));
    });
  });

  group('after a session that ended on its own', () {
    late Future<void> Function() avatarDisk;
    setUp(() {
      SharedPreferences.setMockInitialValues({});
      FlutterSecureStorage.setMockInitialValues({});
      avatarDisk = AvatarCache.instance.emptyDisk;
      AvatarCache.instance.emptyDisk = () async {};
      PeopleCache.override = _NoDisk();
    });
    tearDown(() {
      AvatarCache.instance.emptyDisk = avatarDisk;
      PeopleCache.override = null;
    });

    /// What a session end leaves: the note of whose it was, and the data.
    void ended({required int? id, String email = shared}) =>
        SharedPreferences.setMockInitialValues({
          SessionGuard.endedEmailKey: email,
          SessionGuard.endedAccountKey: ?id,
          'local_saved_itineraries': '[{"id":-1}]',
          'offline_visit_queue': '[{"place_id":7}]',
          'mesh_report_queue': '[{"node":"n1"}]',
        });

    Future<void> expectWiped() async {
      final p = await prefs();
      expect(p.getKeys().where((k) => !k.startsWith('goyo_passkey')), isEmpty,
          reason: "one account's trips and queues must not reach another");
    }

    Future<void> expectKept() async {
      final p = await prefs();
      expect(p.getString('local_saved_itineraries'), '[{"id":-1}]');
      expect(p.getString('offline_visit_queue'), '[{"place_id":7}]');
      expect(p.getString('mesh_report_queue'), '[{"node":"n1"}]');
      expect(p.containsKey(SessionGuard.endedEmailKey), isFalse);
      expect(p.containsKey(SessionGuard.endedAccountKey), isFalse);
    }

    test('the same account id returning keeps its data', () async {
      ended(id: 1);
      await SessionGuard.settleEndedSession(1);
      await expectKept();
    });

    test('the same account id keeps it under a new address too', () async {
      ended(id: 1, email: 'old@example.com');
      await SessionGuard.settleEndedSession(1);
      await expectKept();
    });

    test('a different account id at the same address does not', () async {
      ended(id: 1);
      await SessionGuard.settleEndedSession(2);
      await expectWiped();
    });

    test('an ended session with no account on record keeps nothing', () async {
      // Ended before this build recorded whose it was: nobody can say it is
      // the returning account's.
      ended(id: null);
      await SessionGuard.settleEndedSession(1);
      await expectWiped();
    });

    test('a returning account the server did not name keeps nothing',
        () async {
      ended(id: 1);
      await SessionGuard.settleEndedSession(null);
      await expectWiped();
    });
  });

  group('SessionGuard', () {
    final guard = SessionGuard.instance;
    final t0 = DateTime.utc(2026, 11, 25, 12);
    late List<http.Request> sent;
    late List<String> endedFor;
    late String fresh;

    setUp(() {
      guard.resetForTest();
      guard.now = () => t0;
      sent = [];
      endedFor = [];
      fresh = jwt(sub: shared, uid: 4, exp: t0.add(const Duration(days: 30)));
      guard.client = MockClient((req) async {
        sent.add(req);
        return http.Response(jsonEncode({'token': fresh}), 200);
      });
      guard.reportEnded = (reason, trigger, ageDays) => endedFor.add(reason);
      guard.reportRenewed = (_) {};
      SharedPreferences.setMockInitialValues({});
      FlutterSecureStorage.setMockInitialValues({});
    });
    tearDown(() => guard.resetForTest());

    Future<void> signedIn(String token, int? id) async {
      await signIn(shared, id);
      await SessionTokenStore.instance.write(token);
    }

    test('an ended session records whose it was, by account id', () async {
      guard.client = MockClient((req) async {
        sent.add(req);
        return http.Response('{"detail":"Please sign in again"}', 401);
      });
      await signedIn(
          jwt(sub: shared, uid: 1, exp: t0.add(const Duration(days: 5))), 1);

      await guard.renewIfDue(trigger: 'launch');

      final p = await prefs();
      expect(endedFor, ['server']);
      expect(p.getInt(SessionGuard.endedAccountKey), 1);
      expect(p.containsKey(AccountIdentity.prefsKey), isFalse,
          reason: 'the account goes with the session');
    });

    test("a stored token for another account id is that account's, not ours",
        () async {
      await signedIn(
          jwt(sub: shared, uid: 2, exp: t0.add(const Duration(days: 25))), 1);
      await guard.renewIfDue(trigger: 'launch');
      expect(endedFor, ['mismatch']);
    });

    test('a token that does not name its account is renewed at once',
        () async {
      // Minted before tokens carried `uid`: its renewal does, and that is
      // how an upgraded install learns its account id.
      await signedIn(
          jwt(sub: shared, exp: t0.add(const Duration(days: 25))), null);
      await guard.renewIfDue(trigger: 'launch');
      expect(sent, hasLength(1));
      expect(await SessionTokenStore.instance.read(), fresh);
      expect(AccountIdentity.stored(await prefs()), 4);
    });

    test("another account's passkey at the same address keeps its token",
        () async {
      final old =
          jwt(sub: shared, uid: 4, exp: t0.add(const Duration(days: 20)));
      final theirs = jwt(sub: shared, uid: 9);
      await signedIn(old, 4);
      await PasskeyStore.instance
          .save(email: shared, name: 'Someone', token: theirs);

      await guard.renewIfDue(trigger: 'launch');

      expect(await SessionTokenStore.instance.read(), fresh);
      expect((await PasskeyStore.instance.read())!.token, theirs);
    });
  });

  group('session token', () {
    setUp(() => SharedPreferences.setMockInitialValues({}));

    test("one for another account id is never handed out", () async {
      await signIn(shared, 1);
      await SessionTokenStore.instance.write(jwt(sub: shared, uid: 2));
      SessionTokenStore.instance.resetForTest(); // the next app start
      expect(await SessionTokenStore.instance.read(), '');
    });

    test('one for this account id is', () async {
      await signIn(shared, 1);
      final mine = jwt(sub: shared, uid: 1);
      await SessionTokenStore.instance.write(mine);
      SessionTokenStore.instance.resetForTest();
      expect(await SessionTokenStore.instance.read(), mine);
    });
  });

  group('passkey at sign-in', () {
    setUp(() {
      SharedPreferences.setMockInitialValues({});
      FlutterSecureStorage.setMockInitialValues({});
    });

    test("another account's passkey at the same address is not this one's",
        () async {
      await PasskeyStore.instance
          .save(email: shared, name: 'A', token: jwt(sub: shared, uid: 1));
      expect(await PasskeyStore.instance.belongsTo(shared, 2), isFalse);
      expect(await PasskeyStore.instance.belongsTo(shared, 1), isTrue);
      expect(await PasskeyStore.instance.belongsTo('b@example.com', 1),
          isFalse);
    });
  });

  group('sign-in answers', () {
    setUp(() => SharedPreferences.setMockInitialValues({}));

    test("a sign-in carries the account the server answered with", () {
      Map<String, dynamic> body(Object? id, String token) => {
            'status': 'ok',
            'session_token': token,
            'user': {'email': shared, 'user_name': 'u', 'id': ?id},
          };
      expect(
          AuthResult.fromResponse(body(5, jwt(sub: shared, uid: 5))).accountId,
          5);
      expect(AuthResult.fromResponse(body(5, jwt(sub: shared))).accountId, 5);
      expect(
          AuthResult.fromResponse(body(6, jwt(sub: shared, uid: 5))).accountId,
          isNull,
          reason: 'two answers that disagree are no answer');
      expect(AuthResult.fromResponse(body(null, jwt(sub: shared))).accountId,
          isNull);
    });

    test("a sign-in recorded as unknown is not adopted from its token later",
        () async {
      final p = await prefs();
      await AccountIdentity.record(p, null);
      await p.setString('user_email', shared);
      await SessionTokenStore.instance.write(jwt(sub: shared, uid: 6));
      expect(await AccountIdentity.current(), isNull);
      expect(AccountIdentity.stored(p), isNull);
    });
  });

  group('AccountIdentity', () {
    test("the token's claim and the server's answer must agree", () {
      final t = jwt(uid: 5);
      expect(AccountIdentity.resolve(t, 5), 5);
      expect(AccountIdentity.resolve(t, null), 5);
      expect(AccountIdentity.resolve(jwt(), 6), 6);
      expect(AccountIdentity.resolve(t, 6), isNull);
      expect(AccountIdentity.resolve(jwt(), null), isNull);
      expect(AccountIdentity.resolve('not a token', 'x'), isNull);
      expect(AccountIdentity.resolve(jwt(), 0), isNull);
      expect(AccountIdentity.resolve(jwt(), -3), isNull);
      expect(AccountIdentity.resolve(jwt(), 5.5), isNull);
    });
  });
}
