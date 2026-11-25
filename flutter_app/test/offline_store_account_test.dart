import 'package:flutter_app/services/offline_store.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support/mesh_fakes.dart';

/// One account's file, in memory: the rows outlive the store, as a file on
/// disk outlives the app.
class _File extends FakeMeshHistory implements MeshHistoryFile {
  bool closed = false;

  @override
  Future<void> deleteMeshThread(String peerNode) async =>
      rows.removeWhere((r) => r['peer_node'] == peerNode);

  @override
  Future<void> close() async => closed = true;
}

/// Offline Connect history belongs to the account that wrote it. Account B
/// on the same phone never reads account A's conversations, signed in after
/// a sign-out, after a session that ended, or after a restart.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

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

  /// Each address here is its own account, by the server's id
  /// (local_account_id_test covers an address that changes hands).
  const ids = {'a@example.com': 1, 'b@example.com': 2};

  Future<void> signIn(String email) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setInt('account_id', ids[email]!);
    await prefs.setString('user_email', email);
  }

  Future<void> signOut() async => (await SharedPreferences.getInstance()).clear();

  Future<void> say(OfflineStore s, String peer, String text,
          {bool pending = false}) =>
      s.saveMeshMessage(
          peerNode: peer,
          peerName: 'Peer $peer',
          msgId: text,
          text: text,
          mine: true,
          at: '2026-11-09T10:00:00Z',
          pending: pending);

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    disk = {};
    opened = [];
    deleted = [];
  });

  test("account B never sees account A's conversations", () async {
    final s = store();
    await signIn('a@example.com');
    await say(s, 'n1', 'hello from A', pending: true);
    expect(await s.meshThreads(), hasLength(1));

    await signOut();
    await signIn('b@example.com');
    expect(await s.meshThreads(), isEmpty);
    expect(await s.meshHistory('n1'), isEmpty);
    expect(await s.meshPendingNodes(), isEmpty);

    await say(s, 'n2', 'hello from B');
    await signOut();
    await signIn('a@example.com');
    expect([for (final t in await s.meshThreads()) t['last_text']],
        ['hello from A']);
  });

  test('a restart keeps them apart too', () async {
    await signIn('a@example.com');
    await say(store(), 'n1', 'hello from A');
    await signOut();
    await signIn('b@example.com');

    final restarted = store();
    expect(await restarted.meshThreads(), isEmpty);
    expect(await restarted.meshHistory('n1'), isEmpty);
  });

  test('signed out, there is no history to read or write', () async {
    final s = store();
    await say(s, 'n1', 'nobody');
    await s.markMeshMessageSent('n1', 'nobody');
    await s.deleteMeshThread('n1');
    expect(await s.meshThreads(), isEmpty);
    expect(await s.meshHistory('n1'), isEmpty);
    expect(await s.meshPendingNodes(), isEmpty);
    expect(opened, isEmpty);
  });

  test('a session that ended leaves the account file shut', () async {
    final s = store();
    await signIn('a@example.com');
    await say(s, 'n1', 'hello from A');
    final file = disk.values.single;
    // SessionGuard removes the session keys, not everything.
    (await SharedPreferences.getInstance()).remove('user_email');
    expect(await s.meshThreads(), isEmpty);
    expect(file.closed, isTrue);
  });

  test('switching account closes the previous file', () async {
    final s = store();
    await signIn('a@example.com');
    await say(s, 'n1', 'hello from A');
    final a = disk.values.single;
    await signIn('b@example.com');
    await s.meshThreads();
    expect(a.closed, isTrue);
  });

  test('one file per account, named without the email', () async {
    final a = OfflineStore.fileForAccount(1);
    final b = OfflineStore.fileForAccount(2);
    expect(a, isNot(b));
    expect(a, isNot(contains('example')));
    expect(a, isNot(OfflineStore.legacyFile));
    expect(OfflineStore.fileForAccount(0), isNull);
    expect(OfflineStore.fileForAccount(-1), isNull);
    expect(OfflineStore.fileForAccount(null), isNull);
  });

  test('the old shared file is deleted, never read', () async {
    final s = store();
    await s.dropLegacy();
    expect(deleted, [OfflineStore.legacyFile]);
    await signIn('a@example.com');
    await s.meshThreads();
    expect(opened, isNot(contains(OfflineStore.legacyFile)));
  });

  test("deleting the account deletes its history, and only its", () async {
    final s = store();
    await signIn('b@example.com');
    await say(s, 'n2', 'hello from B');
    await signIn('a@example.com');
    await say(s, 'n1', 'hello from A');
    final a = OfflineStore.fileForAccount(1);
    final file = disk[a]!;

    await s.deleteAccountHistory();
    // With the file named after its address, from before history was keyed
    // by account (local_account_id_test).
    expect(deleted.first, a);
    expect(deleted, hasLength(2));
    expect(file.closed, isTrue);
    expect(disk.keys, [OfflineStore.fileForAccount(2)]);

    // A message already on its way when the account went, saved while
    // prefs still name it: it must not bring the file back.
    await say(s, 'n1', 'late');
    expect(await s.meshThreads(), isEmpty);
    expect(disk.containsKey(a), isFalse);
  });
}
