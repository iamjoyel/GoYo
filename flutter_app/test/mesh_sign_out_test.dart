import 'dart:async';

import 'package:flutter_app/services/mesh_blocks.dart';
import 'package:flutter_app/services/mesh_crypto.dart';
import 'package:flutter_app/services/mesh_service.dart';
import 'package:flutter_app/services/nearby_contacts.dart';
import 'package:flutter_app/services/nearby_rules.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support/mesh_fakes.dart';

/// History whose thread list waits until [gate] completes, so a sign-out can
/// land while it is being read.
class _GatedHistory extends FakeMeshHistory {
  Completer<void>? gate;

  @override
  Future<List<Map<String, dynamic>>> meshThreads() async {
    final g = gate;
    final rows = await super.meshThreads();
    if (g != null) await g.future;
    return rows;
  }
}

/// A service over [history] whose contacts are already seeded or not, so
/// the first thread read is the refresh or the carry-over of old chats.
MeshService _gatedService(_GatedHistory history, {required bool seeded}) {
  final contacts = NearbyContacts.forTest(seeded ? 'seeded' : 'fresh');
  if (seeded) {
    SharedPreferences.setMockInitialValues(
        {'nearby_contacts_test_seeded_seeded': true});
  }
  return MeshService.forTest(
      io: FakeLinkIO(),
      keys: TestMeshKeys(9),
      history: history,
      contacts: contacts);
}

/// Signing out of GoYo signs Offline Connect out too: the radio stops, and
/// nothing of the account -- its conversations, the people it knows, its
/// identity -- is left in memory for whoever signs in next.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    MeshBlocks.instance.resetForTest();
  });

  test('sign-out stops the radio and forgets the account', () async {
    final a = Phone('A', 1), b = Phone('B', 2);
    await a.start();
    await b.start();
    // Before linking: the first contacts load brings Discoverable back as
    // Trusted, and that mode change would restart the radio and drop links.
    await a.svc.loadThreads();
    await connectAll([a, b]);
    await link(a, b, [a, b]);
    await a.svc.sendTo(b.node, 'private words');
    await settle([a, b]);
    await MeshBlocks.instance.block('someone', 'Someone');
    expect(a.textsWith(b), ['private words']);
    expect(a.svc.recentThreads.value, isNotEmpty);
    expect(a.svc.debugLinkIds, isNotEmpty);
    final stopsBefore = a.io.radioStops;

    await a.svc.signOut();

    expect(a.io.radioStops, stopsBefore + 1);
    expect(a.svc.enabled.value, isFalse);
    expect(a.svc.active.value, isFalse);
    expect(a.svc.debugLinkIds, isEmpty);
    expect(a.svc.debugConversation(b.node), isNull);
    expect(a.svc.recentThreads.value, isEmpty);
    expect(a.svc.nearby.value, isEmpty);
    expect(a.svc.phonesAround.value, 0);
    expect(a.contacts.connections.value, isEmpty);
    expect(a.contacts.mode.value, NearbyMode.invisible);
    expect(MeshBlocks.instance.isEmpty, isTrue);
    expect(a.keys.forgets, 1);
    expect(a.svc.debugNodeId, isEmpty);
  });

  test('sign-out goes quiet before the radio has finished stopping',
      () async {
    final a = Phone('A', 1), b = Phone('B', 2);
    await a.start();
    await b.start();
    await a.svc.loadThreads();
    await connectAll([a, b]);
    final gate = Completer<void>();
    a.io.stopGate = gate;

    final signingOut = a.svc.signOut();
    expect(a.svc.active.value, isFalse);
    // A phone writing to us meanwhile opens no link.
    b.io.pair('c:A', a.svc, 'p:B');
    a.io.pair('p:B', b.svc, 'c:A');
    await b.svc.debugLinkUp('A', name: 'A');
    await settle([a, b]);
    expect(a.svc.debugLinkIds, isEmpty);
    gate.complete();
    await signingOut;
  });

  for (final seeded in [true, false]) {
    test(
        'a thread list being read at sign-out is not put back '
        '(${seeded ? 'refresh' : 'carry-over'})', () async {
      final history = _GatedHistory();
      final svc = _gatedService(history, seeded: seeded);
      // Both ways and still waiting: a carry-over and a re-queue candidate.
      for (final (id, mine, pending) in [
        ('m1', true, true),
        ('m2', false, false),
      ]) {
        await history.saveMeshMessage(
            peerNode: 'n1',
            peerName: 'Peer',
            msgId: id,
            text: 'from the last account',
            mine: mine,
            at: '2026-11-09T10:00:00Z',
            pending: pending);
      }
      final gate = Completer<void>();
      history.gate = gate;

      final loading = svc.loadThreads();
      await Future<void>.delayed(Duration.zero);
      // The rows stay readable, so every read after this one would bring
      // them back if the service did not stop at the sign-out.
      final signingOut = svc.signOut();
      gate.complete();
      await loading;
      await signingOut;

      expect(svc.recentThreads.value, isEmpty);
      expect(svc.debugConversation('n1'), isNull);
      expect(svc.contacts.connections.value, isEmpty);
    });
  }

  group('the stores the service reads let go of the account', () {
    test('connections and mode, even with a load in flight', () async {
      final contacts = NearbyContacts.forTest('signout');
      await contacts.connect('n1', 'Ana');
      await contacts.setMode(NearbyMode.trusted);
      contacts.resetForTest(); // a restart: only what is on disk is left

      final loading = contacts.load();
      contacts.forgetAccount();
      await loading;
      expect(contacts.connections.value, isEmpty);
      expect(contacts.mode.value, NearbyMode.invisible);

      // The next account's load reads its own prefs, not memory.
      await (await SharedPreferences.getInstance()).clear();
      await contacts.load();
      expect(contacts.connections.value, isEmpty);
    });

    test('blocks, even with a load in flight', () async {
      await MeshBlocks.instance.block('n1', 'Ana');
      MeshBlocks.instance.resetForTest();

      final loading = MeshBlocks.instance.load();
      MeshBlocks.instance.forgetAccount();
      await loading;
      expect(MeshBlocks.instance.isBlocked('n1'), isFalse);
      expect(MeshBlocks.instance.blocked.value, isEmpty);

      await (await SharedPreferences.getInstance()).clear();
      await MeshBlocks.instance.load();
      expect(MeshBlocks.instance.isBlocked('n1'), isFalse);
    });

    test('the identity follows the stored seed, so a wiped one is new',
        () async {
      final before = await MeshCrypto.nodeId();
      final key = await MeshCrypto.publicKey();
      expect(await MeshCrypto.nodeId(), before, reason: 'stable while kept');
      // No forget(): anything that reads the identity between sign-out and
      // the wipe must not keep the old one cached past it.
      await (await SharedPreferences.getInstance()).clear();
      final after = await MeshCrypto.nodeId();
      expect(after, isNot(before));
      expect(await MeshCrypto.publicKey(), isNot(key));
      MeshCrypto.forget();
      expect(await MeshCrypto.nodeId(), after, reason: 'the seed is kept');
    });
  });
}
