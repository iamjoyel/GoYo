import 'dart:async';
import 'dart:typed_data';

import 'package:bluetooth_low_energy/bluetooth_low_energy.dart';
import 'package:cryptography/cryptography.dart';
import 'package:flutter_app/services/mesh_crypto.dart';
import 'package:flutter_app/services/mesh_service.dart';
import 'package:flutter_app/services/nearby_contacts.dart';
import 'package:flutter_app/services/nearby_rules.dart';
import 'package:flutter_app/services/offline_store.dart';

/// Fake phones for the Nearby harness: real crypto, real framing, real packet
/// handling, with the radio replaced by in-memory links.

/// An identity from a fixed seed, through the production derivation.
class TestMeshKeys extends MeshKeys {
  TestMeshKeys(int seedByte) : _seed = List<int>.filled(32, seedByte);

  final List<int> _seed;
  SimpleKeyPair? _pair;

  Future<SimpleKeyPair> get _keyPair async =>
      _pair ??= await MeshCrypto.keyPairFromSeed(_seed);

  @override
  Future<Uint8List> publicKey() async =>
      Uint8List.fromList((await (await _keyPair).extractPublicKey()).bytes);

  @override
  Future<String> nodeId() async => MeshCrypto.nodeIdFor(await publicKey());

  @override
  Future<SecretKey> sessionKey(Uint8List peerPublicKey) async =>
      MeshCrypto.sessionKeyWith(await _keyPair, peerPublicKey);

  /// How often the service let go of the identity (a sign-out).
  int forgets = 0;

  @override
  void forget() => forgets++;
}

/// [OfflineStore]'s rules in memory: unique per (peer_node, msg_id).
class FakeMeshHistory implements MeshHistory {
  final List<Map<String, dynamic>> rows = [];
  int _id = 0;

  @override
  Future<void> saveMeshMessage({
    required String peerNode,
    required String peerName,
    required String msgId,
    required String text,
    required bool mine,
    required String at,
    bool pending = false,
  }) async {
    if (rows.any((r) => r['peer_node'] == peerNode && r['msg_id'] == msgId)) {
      return; // insert-or-ignore
    }
    rows.add({
      'id': ++_id,
      'peer_node': peerNode,
      'peer_name': peerName,
      'text': text,
      'mine': mine ? 1 : 0,
      'at': at,
      'msg_id': msgId,
      'pending': pending ? 1 : 0,
    });
  }

  @override
  Future<void> markMeshMessageSent(String peerNode, String msgId) async {
    for (final r in rows) {
      if (r['peer_node'] == peerNode && r['msg_id'] == msgId) r['pending'] = 0;
    }
  }

  @override
  Future<List<Map<String, dynamic>>> meshHistory(String peerNode) async => [
        for (final r in rows)
          if (r['peer_node'] == peerNode) Map<String, dynamic>.of(r),
      ];

  @override
  Future<List<Map<String, dynamic>>> meshThreads() async {
    final latest = <String, Map<String, dynamic>>{};
    for (final r in rows) {
      latest[r['peer_node'] as String] = r;
    }
    final list = latest.values.toList()
      ..sort((a, b) => (b['id'] as int).compareTo(a['id'] as int));
    return [
      for (final r in list)
        {
          'peer_node': r['peer_node'],
          'peer_name': r['peer_name'],
          'last_text': r['text'],
          'last_at': r['at'],
          'mine': r['mine'],
        },
    ];
  }

  @override
  Future<List<String>> meshPendingNodes() async => {
        for (final r in rows)
          if (r['pending'] == 1) r['peer_node'] as String,
      }.toList();
}

/// In-memory links. Each link id on this phone is paired with a link id on
/// another phone; a frame written here arrives there a microtask later.
class FakeLinkIO implements MeshLinkIO {
  final Map<String, (MeshService, String)> _pairs = {};

  /// Links whose writes fail, as a gone phone's do.
  final Set<String> broken = {};

  /// Frames written, for "was it relayed" checks.
  int frames = 0;
  int radioStarts = 0;

  void pair(String linkId, MeshService peer, String peerLinkId) =>
      _pairs[linkId] = (peer, peerLinkId);

  @override
  Future<BluetoothLowEnergyState> prepare() async =>
      BluetoothLowEnergyState.poweredOn;

  @override
  BluetoothLowEnergyState get peripheralState =>
      BluetoothLowEnergyState.poweredOn;

  @override
  List<StreamSubscription<dynamic>> listen(MeshRadioEvents on) => [];

  /// Whether the last start advertised (Invisible does not).
  bool? advertised;

  /// Holds a start open until completed, to change things while it runs.
  Completer<void>? startGate;

  @override
  Future<void> startRadio({required bool advertise}) async {
    radioStarts++;
    final gate = startGate;
    if (gate != null) await gate.future;
    advertised = advertise;
  }

  int radioStops = 0;

  /// Holds a stop open until completed, to see what happens while it runs.
  Completer<void>? stopGate;

  @override
  Future<void> stopRadio() async {
    radioStops++;
    final gate = stopGate;
    if (gate != null) await gate.future;
  }

  @override
  Future<void> setScanning(bool on) async {}

  @override
  Future<bool> connect(MeshLink link) async => _pairs.containsKey(link.id);

  @override
  Future<void> disconnect(MeshLink link) async {
    final p = _pairs[link.id];
    if (p != null) scheduleMicrotask(() => p.$1.debugLinkDown(p.$2));
  }

  @override
  Future<int> payloadFor(MeshLink link) async => 20; // 16-byte fragments

  @override
  Future<bool> writeFrame(MeshLink link, Uint8List frame) async {
    if (broken.contains(link.id)) return false;
    final p = _pairs[link.id];
    if (p == null) return false;
    frames++;
    final copy = Uint8List.fromList(frame);
    scheduleMicrotask(() => p.$1.debugFrameIn(p.$2, copy));
    return true;
  }
}

/// One fake phone.
class Phone {
  Phone(this.name, int seed)
      : io = FakeLinkIO(),
        keys = TestMeshKeys(seed),
        history = FakeMeshHistory() {
    contacts = NearbyContacts.forTest(name);
    svc = MeshService.forTest(
        io: io, keys: keys, history: history, contacts: contacts);
  }

  final String name;
  final FakeLinkIO io;
  final TestMeshKeys keys;
  final FakeMeshHistory history;
  late final MeshService svc;
  late final NearbyContacts contacts;

  /// Switch on. Discoverable unless told otherwise, so the transport tests
  /// see names; [connectAll] makes phones each other's connections.
  Future<void> start({NearbyMode mode = NearbyMode.discoverable}) async {
    await contacts.setMode(mode);
    await svc.debugStart(name);
  }
  String get node => svc.debugNodeId;

  List<String> textsWith(Phone other) => [
        for (final m in svc.debugConversation(other.node)?.messages.value ??
            const <ChatMessage>[])
          m.text,
      ];
}

/// [from] scans [to] and opens a link, which both sides then handshake over.
Future<void> link(Phone from, Phone to, List<Phone> everyone) async {
  from.io.pair('c:${to.name}', to.svc, 'p:${from.name}');
  to.io.pair('p:${from.name}', from.svc, 'c:${to.name}');
  await from.svc.debugLinkUp(to.name, name: to.name);
  await settle(everyone);
}

/// Let every frame, packet and pending send on every phone finish.
Future<void> settle(List<Phone> phones) async {
  for (var i = 0; i < 40; i++) {
    await Future<void>.delayed(Duration.zero);
    for (final p in phones) {
      await p.svc.debugIdle();
    }
  }
}

/// Make every phone in [phones] a connection of every other, as if each pair
/// had sent and accepted a request.
Future<void> connectAll(List<Phone> phones) async {
  for (final p in phones) {
    for (final q in phones) {
      if (!identical(p, q)) await p.contacts.connect(q.node, q.name);
    }
  }
}
