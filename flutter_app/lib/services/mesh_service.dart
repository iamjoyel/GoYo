import 'dart:async';
import 'dart:collection';
import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';

import 'package:battery_plus/battery_plus.dart';
import 'package:bluetooth_low_energy/bluetooth_low_energy.dart';
import 'package:cryptography/cryptography.dart' show SecretKey;
import 'package:flutter/foundation.dart';
import 'package:permission_handler/permission_handler.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'mesh_blocks.dart';
import 'mesh_crypto.dart';
import 'mesh_frames.dart';
import 'mesh_routes.dart';
import 'offline_store.dart';

/// How the mesh should behave at a given battery reading. Pure so the policy is
/// unit-testable. While charging we never throttle; off charge, a low battery
/// drops into a reduced-radio "saver" mode and a critical battery stops the
/// mesh entirely — Bluetooth scanning/advertising is a real drain, so an idle
/// mesh shouldn't flatten a traveller's phone.
enum MeshPower { normal, saver, off }

MeshPower meshPowerFor(int level, bool charging,
    {int saverAt = 30, int offAt = 15}) {
  if (charging) return MeshPower.normal;
  if (level <= offAt) return MeshPower.off;
  if (level <= saverAt) return MeshPower.saver;
  return MeshPower.normal;
}

/// The Bluetooth permissions [MeshService.enable] needs on [platform].
/// Scan, advertise and connect exist only on Android 12+: on iOS,
/// permission_handler has no strategy for them and answers
/// permanentlyDenied without asking, so Nearby Chat could never start on
/// an iPhone. iOS has one Bluetooth permission covering both radio roles,
/// and it is compiled in only because ios/Podfile sets
/// PERMISSION_BLUETOOTH=1.
List<Permission> meshPermissionsFor(TargetPlatform platform) =>
    platform == TargetPlatform.iOS
        ? const [Permission.bluetooth]
        : const [
            Permission.bluetoothScan,
            Permission.bluetoothAdvertise,
            Permission.bluetoothConnect,
          ];

/// The radio state [MeshService.enable] should act on. On iOS the central
/// manager reports `unknown` until CoreBluetooth answers, which can be after
/// the first tap; deciding on `unknown` told users with Bluetooth on to turn it
/// on. So an `unknown` waits briefly for the first real state. A timeout
/// re-reads instead of trusting the stale value, because the answer can land
/// between the first read and the subscription, and then no event follows.
Future<BluetoothLowEnergyState> settledBleState(
  BluetoothLowEnergyState Function() read,
  Stream<BluetoothLowEnergyState> changes, {
  Duration timeout = const Duration(seconds: 2),
}) async {
  final now = read();
  if (now != BluetoothLowEnergyState.unknown) return now;
  try {
    return await changes
        .firstWhere((s) => s != BluetoothLowEnergyState.unknown)
        .timeout(timeout);
  } on TimeoutException {
    return read();
  } on StateError {
    // The stream closed without ever reporting a real state.
    return read();
  }
}

/// What the mesh does about a Bluetooth state change.
enum RadioAction { none, suspend, resume }

/// Decide from both radio roles. The phone is a central (it scans and
/// connects) and a peripheral (it advertises and hosts the service) at once,
/// and either role going off breaks the mesh.
///
/// Resume needs the central on and the peripheral not definitely off. Android
/// reports its peripheral on only after the GATT server has reopened, and
/// hosting the service before that adds it to a closed server. An iPhone's
/// peripheral can still say `unknown` when the central is already on;
/// `unknown` neither blocks a resume nor tears a working mesh down.
RadioAction radioActionFor({
  required bool wanted,
  required bool running,
  required BluetoothLowEnergyState central,
  required BluetoothLowEnergyState peripheral,
}) {
  if (!wanted) return RadioAction.none;
  bool down(BluetoothLowEnergyState s) =>
      s == BluetoothLowEnergyState.poweredOff ||
      s == BluetoothLowEnergyState.unauthorized ||
      s == BluetoothLowEnergyState.unsupported;
  if (running) {
    return down(central) || down(peripheral)
        ? RadioAction.suspend
        : RadioAction.none;
  }
  return central == BluetoothLowEnergyState.poweredOn && !down(peripheral)
      ? RadioAction.resume
      : RadioAction.none;
}

/// Whether the peripheral role reports its links coming and going. On iOS the
/// plugin throws `UnsupportedError` the moment `connectionStateChanged` is
/// read, so there the notify-state stream is the only signal.
bool peripheralLinkEventsSupported(TargetPlatform platform) =>
    platform == TargetPlatform.android;

/// A GoYo device seen nearby over Bluetooth.
class NearbyPeer {
  final String id; // the peer's BLE UUID
  final String name;
  final int rssi;
  final DateTime seen;
  NearbyPeer(this.id, this.name, this.rssi, this.seen);

  String get proximity {
    if (rssi >= -60) return 'Very close';
    if (rssi >= -75) return 'Nearby';
    return 'In range';
  }
}

/// One message in an offline nearby chat.
class ChatMessage {
  final String text;
  final bool mine;
  final DateTime at;
  ChatMessage(this.text, this.mine, this.at);
}

/// A broadcast that floods the mesh (Phase 2): reaches everyone nearby, relayed
/// hop-by-hop beyond direct Bluetooth range.
class BroadcastMsg {
  final String id;
  final String from;
  /// Sender's node id. Needed to block or report a broadcaster — the display
  /// name alone is self-chosen and not unique. Null for broadcasts from an
  /// older build that predates the field.
  final String? fromNode;
  final String text;
  final DateTime at;
  final bool mine;
  BroadcastMsg(this.id, this.from, this.fromNode, this.text, this.at, this.mine);
}

/// Anything the chat screen can talk to — a direct BLE link (MeshChat) or a
/// routed, multi-hop conversation with a person by node id (RoutedChat).
abstract class ChatTarget {
  String get name;
  bool get encrypted;
  bool get routed;
  ValueNotifier<List<ChatMessage>> get messages;
  void send(String text);
}

/// A person known on the mesh (learned from a flooded identity announce). They
/// may be a direct neighbour or several hops away.
class MeshPerson {
  final String nodeId;
  final String name;
  final bool direct; // a directly-adjacent BLE peer (vs multi-hop only)
  MeshPerson(this.nodeId, this.name, this.direct);
}

/// A saved conversation (durable) — its latest message, for a recent-chats list.
class MeshThread {
  final String nodeId;
  final String name;
  final String lastText;
  final String lastAt;
  MeshThread(this.nodeId, this.name, this.lastText, this.lastAt);
}

/// A routed (multi-hop) conversation addressed to a person's node id. Messages
/// are end-to-end encrypted to that person and flooded across the mesh, so they
/// work even when the person isn't in direct Bluetooth range.
class RoutedChat implements ChatTarget {
  final String nodeId;
  @override
  String name;
  @override
  final ValueNotifier<List<ChatMessage>> messages = ValueNotifier(const []);
  RoutedChat(this.nodeId, this.name);
  @override
  bool get encrypted => true;
  @override
  bool get routed => true;
  @override
  void send(String text) => MeshService.instance.sendRouted(nodeId, text);
  void add(ChatMessage m) => messages.value = [...messages.value, m];
}

/// A live 1:1 offline chat over a single Bluetooth link. Either we connected to
/// them (we're the BLE "central") or they connected to us (we're the
/// "peripheral") — each side plays one role for the link, so no cross-role
/// identity matching is needed.
class MeshChat implements ChatTarget {
  final String id;
  @override
  String name;
  final bool weInitiated; // true: we're central; false: we're peripheral
  Object peerHandle; // Peripheral (central role) or Central (peripheral role)
  GATTCharacteristic? remoteChar; // the peer's message char (central role)
  SecretKey? key;
  String? peerNodeId; // the peer's stable identity (from the handshake key)
  int mtu = 23; // negotiated ATT MTU for this link (drives fragment size)
  bool ready = false; // handshake finished → messages can flow
  @override
  final ValueNotifier<List<ChatMessage>> messages = ValueNotifier(const []);
  final List<String> outbox = []; // texts queued until the handshake completes
  MeshChat(this.id, this.name, this.weInitiated, this.peerHandle);

  @override
  bool get encrypted => true;
  @override
  bool get routed => false;
  @override
  void send(String text) => MeshService.instance.sendMessage(this, text);
  void add(ChatMessage m) => messages.value = [...messages.value, m];
}

/// Reassembly buffer for a fragmented packet arriving over a link.
class _Reasm {
  final int count;
  int received = 0;
  DateTime at = DateTime.now();
  final List<Uint8List?> parts;
  _Reasm(this.count) : parts = List<Uint8List?>.filled(count, null);
}

/// Phase 1b of the offline BLE mesh: discover nearby GoYo phones (Phase 1a) AND
/// exchange **end-to-end encrypted** text with them over a direct Bluetooth
/// link — no internet. Multi-hop relay is Phase 2. Packets larger than a link's
/// MTU are fragmented on send and reassembled on receive.
///
/// NOTE: peer-to-peer BLE can only be validated with two physical devices.
class MeshService {
  MeshService._();
  static final MeshService instance = MeshService._();

  static final UUID _serviceUuid =
      UUID.fromString('8f2a5b10-9c3d-4e6f-b1a2-7c8d9e0f1a2b');
  static final UUID _charUuid =
      UUID.fromString('8f2a5b11-9c3d-4e6f-b1a2-7c8d9e0f1a2b');

  static const int _pktHandshake = 0;
  static const int _pktMessage = 1;
  static const int _pktBroadcast = 2; // Phase 2: flooded, multi-hop
  static const int _pktAddressed = 3; // routed 1:1, E2E to a node id, flooded
  static const int _pktAnnounce = 4; // identity announce (builds the directory)
  static const int _broadcastTtl = 5; // max hops a flooded packet travels
  static const int _maxLinks = 4; // relay links to hold at once (BLE limit)

  final CentralManager _central = CentralManager();
  final PeripheralManager _peripheral = PeripheralManager();

  final ValueNotifier<bool> enabled = ValueNotifier(false);
  final ValueNotifier<String> status = ValueNotifier('Off');
  final ValueNotifier<List<NearbyPeer>> peers = ValueNotifier(const []);
  final ValueNotifier<List<MeshChat>> chats = ValueNotifier(const []);

  /// The flooded broadcast feed (Phase 2), newest last.
  final ValueNotifier<List<BroadcastMsg>> broadcasts = ValueNotifier(const []);

  /// People known on the mesh (adjacent or multi-hop) and routed chats.
  final ValueNotifier<List<MeshPerson>> people = ValueNotifier(const []);
  final ValueNotifier<List<RoutedChat>> routedChats = ValueNotifier(const []);

  /// Durable past conversations (from on-device history), newest first.
  final ValueNotifier<List<MeshThread>> recentThreads = ValueNotifier(const []);

  /// True while the mesh is throttled to save a low battery (reduced-radio).
  final ValueNotifier<bool> powerSaver = ValueNotifier(false);

  /// A rolling diagnostics log so a field test with real devices is observable.
  final ValueNotifier<List<String>> log = ValueNotifier(const []);

  // Battery-aware power saving.
  final Battery _battery = Battery();
  StreamSubscription? _batterySub;
  Timer? _batteryTimer;
  Timer? _scanTimer; // duty-cycles discovery in saver mode
  bool _saver = false;
  bool _scanOn = true;
  int _announceCount = 0;

  String _myNodeId = '';
  final Map<String, MeshPerson> _directory = {}; // nodeId → person
  final Map<String, Uint8List> _pubKeys = {}; // nodeId → identity public key
  final Map<String, RoutedChat> _routed = {}; // nodeId → routed chat
  final RouteTable _routes = RouteTable(); // destNodeId → next-hop link
  int _announceSeq = 0; // our persisted, ever-climbing announce sequence
  Timer? _announceTimer;

  String _myName = 'GoYo traveller';
  GATTCharacteristic? _localChar; // our hosted message characteristic
  final Map<String, NearbyPeer> _peers = {};
  final Map<String, Peripheral> _discovered = {}; // peer uuid → Peripheral
  final Map<String, MeshChat> _chats = {}; // active links (also used for relay)

  // Relay dedup: remember recently-seen broadcast ids (bounded LRU).
  final Set<String> _seen = {};
  final Queue<String> _seenOrder = Queue<String>();
  final Random _rng = Random.secure();

  // Fragmentation: outgoing frame sequence + inbound reassembly buffers.
  int _txSeq = 0;
  final Map<String, _Reasm> _reasm = {};

  final List<StreamSubscription> _subs = [];
  Timer? _pruneTimer;
  Timer? _meshTimer;

  // ── Lifecycle ──────────────────────────────────────────────────────────────
  Future<bool> enable(String displayName) async {
    _myName = displayName.trim().isEmpty ? 'GoYo traveller' : displayName.trim();

    // Always request Bluetooth permission when enabling.
    final results = await meshPermissionsFor(defaultTargetPlatform).request();
    if (!results.values.every((s) => s.isGranted)) {
      status.value = results.values.any((s) => s.isPermanentlyDenied)
          ? 'Bluetooth blocked — enable it in Settings'
          : 'Bluetooth permission is needed';
      return false;
    }

    try {
      await _central.authorize();
      await _peripheral.authorize();
    } catch (_) {}
    final radio = await settledBleState(
        () => _central.state, _central.stateChanged.map((e) => e.state));
    if (radio != BluetoothLowEnergyState.poweredOn) {
      status.value = 'Turn on Bluetooth to continue';
      return false;
    }

    // Load the block list BEFORE the radio starts, so the very first packet
    // that arrives is already filtered.
    await MeshBlocks.instance.load();

    try {
      // Host a message service others can connect to and write to us on.
      _localChar = GATTCharacteristic.mutable(
        uuid: _charUuid,
        properties: [
          GATTCharacteristicProperty.write,
          GATTCharacteristicProperty.writeWithoutResponse,
          GATTCharacteristicProperty.notify,
        ],
        permissions: [
          GATTCharacteristicPermission.read,
          GATTCharacteristicPermission.write,
        ],
        descriptors: [],
      );
      await _peripheral.removeAllServices();
      await _peripheral.addService(GATTService(
        uuid: _serviceUuid,
        isPrimary: true,
        includedServices: [],
        characteristics: [_localChar!],
      ));

      _subs.add(_central.discovered.listen(_onDiscovered));
      _subs.add(_central.characteristicNotified.listen(_onNotified));
      _subs.add(_peripheral.characteristicWriteRequested.listen(_onWritten));

      await _peripheral.startAdvertising(
        Advertisement(name: _myName, serviceUUIDs: [_serviceUuid]),
      );
      await _central.startDiscovery(serviceUUIDs: [_serviceUuid]);
      _pruneTimer =
          Timer.periodic(const Duration(seconds: 5), (_) => _prune());
      // Hold relay links to nearby peers so broadcasts can multi-hop.
      _meshTimer =
          Timer.periodic(const Duration(seconds: 8), (_) => _ensureLinks());

      // Identity + directory: announce ourselves so others can address us.
      _myNodeId = await MeshCrypto.nodeId();
      _pubKeys[_myNodeId] = await MeshCrypto.publicKey();
      _directory[_myNodeId] = MeshPerson(_myNodeId, _myName, true);
      final prefs = await SharedPreferences.getInstance();
      _announceSeq = prefs.getInt('mesh_announce_seq') ?? 0;
      _announceTimer =
          Timer.periodic(const Duration(seconds: 15), (_) => _tickAnnounce());
      unawaited(_announce());

      enabled.value = true;
      status.value = 'On — visible to nearby GoYo travellers';
      _log('ON as "$_myName" · node $_myNodeId');

      // Battery-aware power saving: react to charging changes + poll the level.
      _batterySub = _battery.onBatteryStateChanged.listen((_) => _evalPower());
      _batteryTimer =
          Timer.periodic(const Duration(seconds: 60), (_) => _evalPower());
      unawaited(_evalPower(initial: true));
      return true;
    } catch (_) {
      status.value = "Couldn't start Bluetooth";
      await disable();
      return false;
    }
  }

  Future<void> disable() async {
    try {
      await _central.stopDiscovery();
    } catch (_) {}
    try {
      await _peripheral.stopAdvertising();
      await _peripheral.removeAllServices();
    } catch (_) {}
    for (final s in _subs) {
      await s.cancel();
    }
    _subs.clear();
    _pruneTimer?.cancel();
    _pruneTimer = null;
    _meshTimer?.cancel();
    _meshTimer = null;
    _announceTimer?.cancel();
    _announceTimer = null;
    await _batterySub?.cancel();
    _batterySub = null;
    _batteryTimer?.cancel();
    _batteryTimer = null;
    _scanTimer?.cancel();
    _scanTimer = null;
    _saver = false;
    _scanOn = true;
    _announceCount = 0;
    powerSaver.value = false;
    _peers.clear();
    _discovered.clear();
    _chats.clear();
    _seen.clear();
    _seenOrder.clear();
    _reasm.clear();
    _directory.clear();
    _pubKeys.clear();
    _routed.clear();
    _routes.clear();
    _myNodeId = '';
    peers.value = const [];
    chats.value = const [];
    broadcasts.value = const [];
    people.value = const [];
    routedChats.value = const [];
    _localChar = null;
    enabled.value = false;
    status.value = 'Off';
  }

  Future<void> openSettings() => openAppSettings();

  // ── Battery-aware power saving ───────────────────────────────────────────────
  /// Re-evaluate the power mode from the current battery reading. [initial] is
  /// set on the first check right after enabling, so we don't yank the mesh off
  /// the instant a user turns it on at low battery — we drop to saver and let
  /// the periodic check enforce shutdown if it stays critical.
  Future<void> _evalPower({bool initial = false}) async {
    if (!enabled.value) return;
    int level;
    bool charging;
    try {
      level = await _battery.batteryLevel;
      final s = await _battery.batteryState;
      charging = s == BatteryState.charging || s == BatteryState.full;
    } catch (_) {
      return; // can't read the battery — leave the mode unchanged
    }
    final mode = meshPowerFor(level, charging);
    if (mode == MeshPower.off) {
      if (initial) {
        if (!_saver) _applyPowerMode(true, level, charging);
        return;
      }
      _log('battery $level% — turning off to save power');
      await disable();
      status.value = 'Turned off to save battery ($level%)';
      return;
    }
    final saver = mode == MeshPower.saver;
    if (saver != _saver) _applyPowerMode(saver, level, charging);
  }

  void _applyPowerMode(bool saver, int level, bool charging) {
    _saver = saver;
    powerSaver.value = saver;
    _log('power ${saver ? "saver" : "normal"} · $level%'
        '${charging ? " charging" : ""}');
    status.value = saver
        ? 'Battery saver on ($level%) — reduced range to save power'
        : 'On — visible to nearby GoYo travellers';
    _applyScanMode();
  }

  /// Continuous discovery normally; a ~50% on/off duty cycle in saver mode to
  /// cut the radio time that scanning costs.
  void _applyScanMode() {
    _scanTimer?.cancel();
    _scanTimer = null;
    if (!enabled.value) return;
    if (_saver) {
      _scanTimer = Timer.periodic(const Duration(seconds: 10), (_) async {
        if (!enabled.value || !_saver) return;
        _scanOn = !_scanOn;
        try {
          if (_scanOn) {
            await _central.startDiscovery(serviceUUIDs: [_serviceUuid]);
          } else {
            await _central.stopDiscovery();
          }
        } catch (_) {}
      });
    } else {
      _scanOn = true;
      _central.startDiscovery(serviceUUIDs: [_serviceUuid]).catchError((_) {});
    }
  }

  /// The 15s announce tick — announces every ~45s in saver mode.
  void _tickAnnounce() {
    _announceCount++;
    if (_saver && _announceCount % 3 != 0) return;
    unawaited(_announce());
  }

  // ── Discovery ───────────────────────────────────────────────────────────────
  void _onDiscovered(DiscoveredEventArgs e) {
    final name = e.advertisement.name;
    if (name == null || name.isEmpty) return;
    final id = e.peripheral.uuid.toString();
    _peers[id] = NearbyPeer(id, name, e.rssi, DateTime.now());
    _discovered[id] = e.peripheral;
    _publishPeers();
  }

  void _prune() {
    final cutoff = DateTime.now().subtract(const Duration(seconds: 15));
    final before = _peers.length;
    _peers.removeWhere((_, p) => p.seen.isBefore(cutoff));
    if (_peers.length != before) _publishPeers();
    // Drop half-assembled packets whose fragments stopped arriving.
    final rcut = DateTime.now().subtract(const Duration(seconds: 12));
    _reasm.removeWhere((_, r) => r.at.isBefore(rcut));
    // Age out routes we haven't re-heard (announces re-flood every 15s).
    _routes.expire(DateTime.now(), const Duration(seconds: 60));
  }

  void _publishPeers() {
    final list = _peers.values.toList()
      ..sort((a, b) => b.rssi.compareTo(a.rssi));
    peers.value = list;
  }

  // ── Links (we are the central / initiator) ───────────────────────────────────
  /// Ensure a live encrypted link to a peer (connect + discover + handshake).
  /// Used both to open a chat and to hold background relay links for broadcasts.
  Future<MeshChat?> _ensureLink(NearbyPeer peer) async {
    final existing = _chats[peer.id];
    if (existing != null) return existing;
    final peripheral = _discovered[peer.id];
    if (peripheral == null) return null;
    final chat = MeshChat(peer.id, peer.name, true, peripheral);
    _chats[peer.id] = chat;
    _publishChats();
    try {
      await _central.connect(peripheral);
      final services = await _central.discoverGATT(peripheral);
      final svc = services.firstWhere((s) => s.uuid == _serviceUuid);
      final ch = svc.characteristics.firstWhere((c) => c.uuid == _charUuid);
      chat.remoteChar = ch;
      try {
        chat.mtu = await _central.requestMTU(peripheral, mtu: 512);
      } catch (_) {}
      await _central.setCharacteristicNotifyState(peripheral, ch, state: true);
      await _sendPacket(chat, await _handshakeBytes()); // start the handshake
    } catch (_) {
      _chats.remove(peer.id); // linking failed — let it retry later
      _routes.dropLink(peer.id); // routes via this link fall back to flooding
      _publishChats();
      return null;
    }
    return chat;
  }

  /// Open (or reuse) a 1:1 chat with a nearby peer.
  Future<MeshChat?> startChat(NearbyPeer peer) async {
    final chat = await _ensureLink(peer);
    if (chat == null) status.value = 'Could not connect to ${peer.name}';
    return chat;
  }

  /// Keep relay links open to nearby peers so broadcasts can multi-hop. Paused
  /// in battery-saver mode — holding several BLE connections is a real drain.
  Future<void> _ensureLinks() async {
    if (!enabled.value || _saver) return;
    for (final peer in _peers.values.toList()) {
      if (_chats.length >= _maxLinks) break;
      if (_chats.containsKey(peer.id)) continue;
      await _ensureLink(peer);
    }
  }

  // ── Broadcast, routing + relay (Phase 2 mesh) ────────────────────────────────
  /// Send a message that floods the whole nearby mesh, hop by hop.
  Future<void> broadcast(String text) async {
    final t = text.trim();
    if (t.isEmpty) return;
    final id = _newId();
    _markSeen(id);
    _addBroadcast(BroadcastMsg(id, _myName, _myNodeId, t, DateTime.now(), true));
    _log('broadcast "$t"');
    await _floodPacket(_pktBroadcast, {
      'id': id,
      'ttl': _broadcastTtl,
      'from': _myName,
      'node': _myNodeId, // so recipients can block or report the sender
      'text': t,
    });
  }

  /// Open (or reuse) a routed, multi-hop chat with a person by node id.
  RoutedChat startRoutedChat(String nodeId) {
    final existing = _routed[nodeId];
    if (existing != null) return existing;
    final chat = RoutedChat(nodeId, _directory[nodeId]?.name ?? 'Traveller');
    _routed[nodeId] = chat;
    _publishRouted();
    unawaited(_hydrate(chat, nodeId)); // pull past history for this person
    return chat;
  }

  /// Send an end-to-end encrypted message to a person, routed across the mesh
  /// (works beyond direct range as long as a relay path exists).
  Future<void> sendRouted(String nodeId, String text) async {
    final t = text.trim();
    if (t.isEmpty) return;
    final chat = _routed[nodeId] ?? startRoutedChat(nodeId);
    final mine = ChatMessage(t, true, DateTime.now());
    chat.add(mine);
    unawaited(_persist(nodeId, chat.name, mine));
    final pub = _pubKeys[nodeId];
    if (pub == null) {
      _log('no key for $nodeId yet — waiting on their announce');
      return;
    }
    final key = await MeshCrypto.sessionKey(pub);
    final blob = await MeshCrypto.seal(key, t);
    final id = _newId();
    _markSeen(id);
    _log('routed → $nodeId');
    await _forwardAddressed({
      'id': id,
      'ttl': _broadcastTtl,
      'from': _myNodeId,
      'to': nodeId,
      'blob': base64Encode(blob),
    });
  }

  /// Announce our identity so the mesh learns how to address + encrypt to us —
  /// and, via the link it arrives on, how to *route* to us. Carries a
  /// monotonic sequence so peers can tell a fresh route from a stale one.
  Future<void> _announce() async {
    if (!enabled.value) return;
    await _floodPacket(_pktAnnounce, {
      'id': _newId(),
      'ttl': _broadcastTtl,
      'node': _myNodeId,
      'name': _myName,
      'seq': await _nextAnnounceSeq(),
      'pub': base64Encode(_pubKeys[_myNodeId] ?? await MeshCrypto.publicKey()),
    });
  }

  /// Next announce sequence — PERSISTED so it keeps climbing across restarts.
  /// Our node id is stable, so a fresh post-restart announce must not look
  /// older than what peers already hold, or routes to us would go dark.
  Future<int> _nextAnnounceSeq() async {
    _announceSeq++;
    final prefs = await SharedPreferences.getInstance();
    await prefs.setInt('mesh_announce_seq', _announceSeq);
    return _announceSeq;
  }

  /// Forward a flooded packet over every ready link except its source. Each hop
  /// is sealed with that link's session key.
  Future<void> _floodPacket(int type, Map<String, dynamic> json,
      {String? exclude}) async {
    final payload = jsonEncode(json);
    for (final chat in _chats.values.toList()) {
      if (chat.id == exclude) continue;
      await _sendSealed(chat, type, payload);
    }
  }

  /// Seal one already-encoded payload for a single link and send it.
  Future<void> _sendSealed(MeshChat chat, int type, String payload) async {
    if (!chat.ready || chat.key == null) return;
    final sealed = await MeshCrypto.seal(chat.key!, payload);
    final pkt = Uint8List(1 + sealed.length)
      ..[0] = type
      ..setRange(1, 1 + sealed.length, sealed);
    await _sendPacket(chat, pkt);
  }

  /// Route an addressed packet toward its target: unicast on the next-hop link
  /// from the routing table if we have a live one, else fall back to flooding.
  /// Delivery never depends on the route being right — a wrong/missing route
  /// just floods, exactly like before directed routing existed.
  Future<void> _forwardAddressed(Map<String, dynamic> j,
      {String? exclude}) async {
    final dest = j['to'] as String;
    final via = _routes.nextHop(dest);
    if (via != null && via != exclude) {
      final chat = _chats[via];
      if (chat != null && chat.ready && chat.key != null) {
        await _sendSealed(chat, _pktAddressed, jsonEncode(j));
        _log('unicast → $dest via $via');
        return;
      }
    }
    _log('no route → flooding $dest');
    await _floodPacket(_pktAddressed, j, exclude: exclude);
  }

  String _newId() => List.generate(
      8, (_) => _rng.nextInt(256).toRadixString(16).padLeft(2, '0')).join();

  void _markSeen(String id) {
    _seen.add(id);
    _seenOrder.add(id);
    if (_seenOrder.length > 300) _seen.remove(_seenOrder.removeFirst());
  }

  void _addBroadcast(BroadcastMsg m) {
    final list = [...broadcasts.value, m];
    if (list.length > 200) list.removeRange(0, list.length - 200);
    broadcasts.value = list;
  }

  void _publishPeople() {
    final list = _directory.values
        .where((p) =>
            p.nodeId != _myNodeId && !MeshBlocks.instance.isBlocked(p.nodeId))
        .toList()
      ..sort((a, b) => a.name.compareTo(b.name));
    people.value = list;
  }

  void _publishRouted() => routedChats.value = _routed.values
      .where((c) => !MeshBlocks.instance.isBlocked(c.nodeId))
      .toList();

  // ── Blocking + reporting ─────────────────────────────────────────────────────
  /// Block a person on the mesh: they leave every list, their traffic stops
  /// being shown, and any open conversation with them is closed. Enforced
  /// entirely on-device, so it works with no internet — see [MeshBlocks].
  Future<void> blockPerson(String nodeId, String name) async {
    if (nodeId.isEmpty) return;
    await MeshBlocks.instance.block(nodeId, name);
    // Drop them from anything already on screen.
    _directory.remove(nodeId);
    _routed.remove(nodeId);
    broadcasts.value =
        broadcasts.value.where((b) => b.fromNode != nodeId).toList();
    for (final entry in _chats.entries.toList()) {
      if (entry.value.peerNodeId == nodeId) _chats.remove(entry.key);
    }
    _log('blocked $nodeId');
    _publishPeople();
    _publishRouted();
    _publishChats();
    await _refreshThreads();
  }

  /// Undo a block. Their next announce puts them back in the directory.
  Future<void> unblockPerson(String nodeId) async {
    await MeshBlocks.instance.unblock(nodeId);
    _log('unblocked $nodeId');
    _publishPeople();
    _publishRouted();
    _publishChats();
    await _refreshThreads();
  }

  // ── Durable history ──────────────────────────────────────────────────────────
  /// Load saved conversations (call on open, even before enabling Bluetooth).
  Future<void> loadThreads() => _refreshThreads();

  Future<void> _refreshThreads() async {
    final rows = await OfflineStore.instance.meshThreads();
    recentThreads.value = rows
        .where((r) =>
            !MeshBlocks.instance.isBlocked(r['peer_node'] as String?))
        .map((r) => MeshThread(
              r['peer_node'] as String,
              (r['peer_name'] as String?) ?? 'Traveller',
              (r['last_text'] as String?) ?? '',
              (r['last_at'] as String?) ?? '',
            ))
        .toList();
  }

  Future<void> _persist(String? node, String name, ChatMessage m) async {
    if (node == null || node.isEmpty) return;
    await OfflineStore.instance.saveMeshMessage(
        peerNode: node,
        peerName: name,
        msgId: _newId(),
        text: m.text,
        mine: m.mine,
        at: m.at.toIso8601String());
    unawaited(_refreshThreads());
  }

  Future<void> _hydrate(ChatTarget target, String node) async {
    final rows = await OfflineStore.instance.meshHistory(node);
    if (rows.isEmpty) return;
    final history = rows
        .map((r) => ChatMessage(
              r['text'] as String,
              (r['mine'] as int) == 1,
              DateTime.tryParse(r['at'] as String? ?? '') ?? DateTime.now(),
            ))
        .toList();
    // Prepend stored history before anything already shown this session.
    target.messages.value = [...history, ...target.messages.value];
  }

  void _log(String line) {
    final ts = DateTime.now().toIso8601String().substring(11, 19);
    final list = [...log.value, '$ts  $line'];
    if (list.length > 200) list.removeRange(0, list.length - 200);
    log.value = list;
  }

  // ── Sending a message ────────────────────────────────────────────────────────
  Future<void> sendMessage(MeshChat chat, String text) async {
    final t = text.trim();
    if (t.isEmpty) return;
    final m = ChatMessage(t, true, DateTime.now());
    chat.add(m);
    unawaited(_persist(chat.peerNodeId, chat.name, m));
    if (!chat.ready || chat.key == null) {
      chat.outbox.add(t); // send once the handshake finishes
      return;
    }
    await _sendMessagePacket(chat, t);
  }

  Future<void> _sendMessagePacket(MeshChat chat, String text) async {
    final sealed = await MeshCrypto.seal(chat.key!, text);
    final pkt = Uint8List(1 + sealed.length)
      ..[0] = _pktMessage
      ..setRange(1, 1 + sealed.length, sealed);
    await _sendPacket(chat, pkt);
  }

  Future<Uint8List> _handshakeBytes() async {
    final pub = await MeshCrypto.publicKey();
    final nameBytes = utf8.encode(_myName);
    final b = BytesBuilder()
      ..addByte(_pktHandshake)
      ..addByte(nameBytes.length)
      ..add(nameBytes)
      ..add(pub);
    return b.toBytes();
  }

  /// Send a packet on the chat's link, fragmenting it to fit the link's MTU.
  Future<void> _sendPacket(MeshChat chat, Uint8List bytes) async {
    final available = await _linkPayload(chat);
    final fragData = (available - MeshFrames.headerLen).clamp(16, 500);
    for (final frame in MeshFrames.split(bytes, fragData, _nextSeq())) {
      await _writeFrame(chat, frame);
    }
  }

  int _nextSeq() => _txSeq = (_txSeq + 1) & 0xFFFF;

  /// Usable bytes we can put in one BLE write/notify on this link.
  Future<int> _linkPayload(MeshChat chat) async {
    if (chat.weInitiated) {
      return (chat.mtu - 3).clamp(20, 512); // minus the 3-byte ATT header
    }
    try {
      final n =
          await _peripheral.getMaximumNotifyLength(chat.peerHandle as Central);
      return n.clamp(20, 512);
    } catch (_) {
      return 20;
    }
  }

  /// Write one raw frame over the link, using the right BLE role.
  Future<void> _writeFrame(MeshChat chat, Uint8List frame) async {
    try {
      if (chat.weInitiated) {
        final ch = chat.remoteChar;
        if (ch == null) return;
        await _central.writeCharacteristic(
          chat.peerHandle as Peripheral,
          ch,
          value: frame,
          type: GATTCharacteristicWriteType.withResponse,
        );
      } else {
        final ch = _localChar;
        if (ch == null) return;
        await _peripheral.notifyCharacteristic(
          chat.peerHandle as Central,
          ch,
          value: frame,
        );
      }
    } catch (_) {}
  }

  /// Reassemble fragments, then hand the complete packet to _handlePacket.
  void _onFrame(MeshChat chat, Uint8List frame) {
    if (frame.length < MeshFrames.headerLen) return;
    final seq = MeshFrames.seqOf(frame);
    final idx = MeshFrames.indexOf(frame);
    final count = MeshFrames.countOf(frame);
    final data = MeshFrames.dataOf(frame);
    if (count <= 1) {
      _handlePacket(chat, data);
      return;
    }
    final key = '${chat.id}:$seq';
    final r = _reasm.putIfAbsent(key, () => _Reasm(count));
    if (idx < r.parts.length && r.parts[idx] == null) {
      r.parts[idx] = data;
      r.received++;
      r.at = DateTime.now();
    }
    if (r.received >= r.count) {
      _reasm.remove(key);
      final b = BytesBuilder();
      for (final p in r.parts) {
        if (p == null) return; // missing fragment — drop the whole packet
        b.add(p);
      }
      _handlePacket(chat, b.toBytes());
    }
  }

  // ── Receiving ────────────────────────────────────────────────────────────────
  // As central: the peer notified us.
  void _onNotified(GATTCharacteristicNotifiedEventArgs e) {
    if (e.characteristic.uuid != _charUuid) return;
    final id = e.peripheral.uuid.toString();
    final chat = _chats[id];
    if (chat != null) _onFrame(chat, e.value);
  }

  // As peripheral: a central wrote to us (maybe a new chat).
  void _onWritten(GATTCharacteristicWriteRequestedEventArgs e) {
    if (e.characteristic.uuid != _charUuid) return;
    final id = e.central.uuid.toString();
    var chat = _chats[id];
    chat ??= _chats[id] = MeshChat(id, 'Nearby traveller', false, e.central);
    _publishChats();
    _onFrame(chat, e.request.value);
    // Acknowledge the write.
    _peripheral.respondWriteRequest(e.request).catchError((_) {});
  }

  Future<void> _handlePacket(MeshChat chat, Uint8List data) async {
    if (data.isEmpty) return;
    final type = data[0];
    final payload = Uint8List.sublistView(data, 1);
    if (type == _pktHandshake) {
      // [nameLen][name][pubkey]
      final nameLen = payload[0];
      final name = utf8.decode(payload.sublist(1, 1 + nameLen));
      final pub = payload.sublist(1 + nameLen);
      chat.name = name;
      chat.key = await MeshCrypto.sessionKey(Uint8List.fromList(pub));
      chat.peerNodeId = await MeshCrypto.nodeIdFor(pub);
      chat.ready = true;
      await _hydrate(chat, chat.peerNodeId!); // pull past history for this person
      // If they initiated, reply with our handshake so they can derive the key.
      if (!chat.weInitiated) {
        await _sendPacket(chat, await _handshakeBytes());
      }
      // Flush anything queued before the handshake completed.
      final pending = List<String>.from(chat.outbox);
      chat.outbox.clear();
      for (final t in pending) {
        await _sendMessagePacket(chat, t);
      }
      _publishChats();
    } else if (type == _pktMessage && chat.key != null) {
      // Blocked: drop it unread and unsaved. They get no error, so a block is
      // not detectable from the other side.
      if (MeshBlocks.instance.isBlocked(chat.peerNodeId)) return;
      try {
        final text = await MeshCrypto.open(chat.key!, payload);
        final m = ChatMessage(text, false, DateTime.now());
        chat.add(m);
        unawaited(_persist(chat.peerNodeId, chat.name, m));
      } catch (_) {/* undecryptable — ignore */}
    } else if ((type == _pktBroadcast ||
            type == _pktAddressed ||
            type == _pktAnnounce) &&
        chat.key != null) {
      // Flooded packet: open the link seal, then dedup / deliver / relay.
      try {
        final j = jsonDecode(await MeshCrypto.open(chat.key!, payload))
            as Map<String, dynamic>;
        await _handleFlood(type, j, chat.id);
      } catch (_) {/* undecryptable — ignore */}
    }
  }

  Future<void> _handleFlood(
      int type, Map<String, dynamic> j, String fromLinkId) async {
    final id = j['id'] as String;
    if (_seen.contains(id)) return; // already seen — drop (dedup)
    _markSeen(id);
    final ttl = j['ttl'] as int;
    var relay = ttl > 1;

    // A block hides someone from US, but this device keeps relaying their
    // packets (the `relay` branch at the end): refusing to forward would
    // degrade the mesh for every third party in range, who have not blocked
    // anyone. So the checks below suppress display, never forwarding.
    final blocks = MeshBlocks.instance;

    if (type == _pktBroadcast) {
      final senderNode = j['node'] as String?;
      if (!blocks.isBlocked(senderNode)) {
        _addBroadcast(BroadcastMsg(id, j['from'] as String, senderNode,
            j['text'] as String, DateTime.now(), false));
      }
    } else if (type == _pktAnnounce) {
      final node = j['node'] as String;
      if (node != _myNodeId) {
        final hops = _broadcastTtl - ttl; // 0 = heard undecremented = adjacent
        // Learn the route even for a blocked node — this device still relays
        // their traffic on behalf of everyone else, and that needs a next hop.
        final seq = j['seq'] as int? ?? 0;
        if (_routes.observe(node, seq, hops, fromLinkId, DateTime.now())) {
          _log('route: $node via $fromLinkId (${hops}h)');
        }
        // But a blocked node never enters the directory, so they cannot appear
        // in the people list or be opened as a chat.
        if (!blocks.isBlocked(node)) {
          _pubKeys[node] = base64Decode(j['pub'] as String);
          _directory[node] = MeshPerson(node, j['name'] as String, hops == 0);
          _publishPeople();
        }
      }
    } else if (type == _pktAddressed) {
      if (j['to'] as String == _myNodeId) {
        relay = false; // it's for us — deliver, don't forward further
        final from = j['from'] as String;
        final pub = _pubKeys[from];
        if (pub != null && !blocks.isBlocked(from)) {
          try {
            final key = await MeshCrypto.sessionKey(pub);
            final text =
                await MeshCrypto.open(key, base64Decode(j['blob'] as String));
            final rc = startRoutedChat(from);
            final m = ChatMessage(text, false, DateTime.now());
            rc.add(m);
            unawaited(_persist(from, rc.name, m));
            _log('routed msg from $from');
          } catch (_) {/* can't decrypt — not really for us */}
        }
      }
    }

    if (relay) {
      final fwd = {...j, 'ttl': ttl - 1};
      if (type == _pktAddressed) {
        await _forwardAddressed(fwd, exclude: fromLinkId);
      } else {
        await _floodPacket(type, fwd, exclude: fromLinkId);
      }
    }
  }

  void _publishChats() => chats.value = _chats.values
      .where((c) => !MeshBlocks.instance.isBlocked(c.peerNodeId))
      .toList();
}
