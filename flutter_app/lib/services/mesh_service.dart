import 'dart:async';
import 'dart:collection';
import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';

import 'package:bluetooth_low_energy/bluetooth_low_energy.dart';
import 'package:cryptography/cryptography.dart' show SecretKey;
import 'package:flutter/foundation.dart';
import 'package:permission_handler/permission_handler.dart';

import 'mesh_crypto.dart';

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
  final String text;
  final DateTime at;
  final bool mine;
  BroadcastMsg(this.id, this.from, this.text, this.at, this.mine);
}

/// A live 1:1 offline chat over a single Bluetooth link. Either we connected to
/// them (we're the BLE "central") or they connected to us (we're the
/// "peripheral") — each side plays one role for the link, so no cross-role
/// identity matching is needed.
class MeshChat {
  final String id;
  String name;
  final bool weInitiated; // true: we're central; false: we're peripheral
  Object peerHandle; // Peripheral (central role) or Central (peripheral role)
  GATTCharacteristic? remoteChar; // the peer's message char (central role)
  SecretKey? key;
  bool ready = false; // handshake finished → messages can flow
  final ValueNotifier<List<ChatMessage>> messages = ValueNotifier(const []);
  final List<String> outbox = []; // texts queued until the handshake completes
  MeshChat(this.id, this.name, this.weInitiated, this.peerHandle);

  void add(ChatMessage m) => messages.value = [...messages.value, m];
}

/// Phase 1b of the offline BLE mesh: discover nearby GoYo phones (Phase 1a) AND
/// exchange **end-to-end encrypted** text with them over a direct Bluetooth
/// link — no internet. Multi-hop relay is Phase 2.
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
  static const int _broadcastTtl = 5; // max hops a broadcast travels
  static const int _maxLinks = 4; // relay links to hold at once (BLE limit)

  final CentralManager _central = CentralManager();
  final PeripheralManager _peripheral = PeripheralManager();

  final ValueNotifier<bool> enabled = ValueNotifier(false);
  final ValueNotifier<String> status = ValueNotifier('Off');
  final ValueNotifier<List<NearbyPeer>> peers = ValueNotifier(const []);
  final ValueNotifier<List<MeshChat>> chats = ValueNotifier(const []);

  /// The flooded broadcast feed (Phase 2), newest last.
  final ValueNotifier<List<BroadcastMsg>> broadcasts = ValueNotifier(const []);

  String _myName = 'GoYo traveller';
  GATTCharacteristic? _localChar; // our hosted message characteristic
  final Map<String, NearbyPeer> _peers = {};
  final Map<String, Peripheral> _discovered = {}; // peer uuid → Peripheral
  final Map<String, MeshChat> _chats = {}; // active links (also used for relay)

  // Relay dedup: remember recently-seen broadcast ids (bounded LRU).
  final Set<String> _seen = {};
  final Queue<String> _seenOrder = Queue<String>();
  final Random _rng = Random.secure();

  final List<StreamSubscription> _subs = [];
  Timer? _pruneTimer;
  Timer? _meshTimer;

  // ── Lifecycle ──────────────────────────────────────────────────────────────
  Future<bool> enable(String displayName) async {
    _myName = displayName.trim().isEmpty ? 'GoYo traveller' : displayName.trim();

    // Always request Bluetooth permission when enabling.
    final results = await [
      Permission.bluetoothScan,
      Permission.bluetoothAdvertise,
      Permission.bluetoothConnect,
    ].request();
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
    if (_central.state != BluetoothLowEnergyState.poweredOn) {
      status.value = 'Turn on Bluetooth to continue';
      return false;
    }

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
      enabled.value = true;
      status.value = 'On — visible to nearby GoYo travellers';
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
    _peers.clear();
    _discovered.clear();
    _chats.clear();
    _seen.clear();
    _seenOrder.clear();
    peers.value = const [];
    chats.value = const [];
    broadcasts.value = const [];
    _localChar = null;
    enabled.value = false;
    status.value = 'Off';
  }

  Future<void> openSettings() => openAppSettings();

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
        await _central.requestMTU(peripheral, mtu: 512);
      } catch (_) {}
      await _central.setCharacteristicNotifyState(peripheral, ch, state: true);
      await _sendPacket(chat, await _handshakeBytes()); // start the handshake
    } catch (_) {
      _chats.remove(peer.id); // linking failed — let it retry later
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

  /// Keep relay links open to nearby peers so broadcasts can multi-hop.
  Future<void> _ensureLinks() async {
    if (!enabled.value) return;
    for (final peer in _peers.values.toList()) {
      if (_chats.length >= _maxLinks) break;
      if (_chats.containsKey(peer.id)) continue;
      await _ensureLink(peer);
    }
  }

  // ── Broadcast + relay (Phase 2 mesh) ─────────────────────────────────────────
  /// Send a message that floods the whole nearby mesh, hop by hop.
  Future<void> broadcast(String text) async {
    final t = text.trim();
    if (t.isEmpty) return;
    final id = _newId();
    _markSeen(id);
    _addBroadcast(BroadcastMsg(id, _myName, t, DateTime.now(), true));
    await _flood(id, _broadcastTtl, _myName, t, exclude: null);
  }

  /// Forward a broadcast over every ready link except where it came from.
  Future<void> _flood(String id, int ttl, String from, String text,
      {String? exclude}) async {
    final payload =
        jsonEncode({'id': id, 'ttl': ttl, 'from': from, 'text': text});
    for (final chat in _chats.values.toList()) {
      if (!chat.ready || chat.key == null || chat.id == exclude) continue;
      final sealed = await MeshCrypto.seal(chat.key!, payload);
      final pkt = Uint8List(1 + sealed.length)
        ..[0] = _pktBroadcast
        ..setRange(1, 1 + sealed.length, sealed);
      await _sendPacket(chat, pkt);
    }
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

  // ── Sending a message ────────────────────────────────────────────────────────
  Future<void> sendMessage(MeshChat chat, String text) async {
    final t = text.trim();
    if (t.isEmpty) return;
    chat.add(ChatMessage(t, true, DateTime.now()));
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

  /// Send raw bytes on the chat's link, using the right BLE role.
  Future<void> _sendPacket(MeshChat chat, Uint8List bytes) async {
    try {
      if (chat.weInitiated) {
        final ch = chat.remoteChar;
        if (ch == null) return;
        await _central.writeCharacteristic(
          chat.peerHandle as Peripheral,
          ch,
          value: bytes,
          type: GATTCharacteristicWriteType.withResponse,
        );
      } else {
        final ch = _localChar;
        if (ch == null) return;
        await _peripheral.notifyCharacteristic(
          chat.peerHandle as Central,
          ch,
          value: bytes,
        );
      }
    } catch (_) {}
  }

  // ── Receiving ────────────────────────────────────────────────────────────────
  // As central: the peer notified us.
  void _onNotified(GATTCharacteristicNotifiedEventArgs e) {
    if (e.characteristic.uuid != _charUuid) return;
    final id = e.peripheral.uuid.toString();
    final chat = _chats[id];
    if (chat != null) _handlePacket(chat, e.value);
  }

  // As peripheral: a central wrote to us (maybe a new chat).
  void _onWritten(GATTCharacteristicWriteRequestedEventArgs e) {
    if (e.characteristic.uuid != _charUuid) return;
    final id = e.central.uuid.toString();
    var chat = _chats[id];
    chat ??= _chats[id] = MeshChat(id, 'Nearby traveller', false, e.central);
    _publishChats();
    _handlePacket(chat, e.request.value);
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
      chat.ready = true;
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
      try {
        final text = await MeshCrypto.open(chat.key!, payload);
        chat.add(ChatMessage(text, false, DateTime.now()));
      } catch (_) {/* undecryptable — ignore */}
    } else if (type == _pktBroadcast && chat.key != null) {
      // Flooded broadcast: dedup, show, then relay onward with TTL-1.
      try {
        final j = jsonDecode(await MeshCrypto.open(chat.key!, payload))
            as Map<String, dynamic>;
        final id = j['id'] as String;
        if (_seen.contains(id)) return; // already relayed — drop
        _markSeen(id);
        final from = j['from'] as String;
        final text = j['text'] as String;
        final ttl = j['ttl'] as int;
        _addBroadcast(BroadcastMsg(id, from, text, DateTime.now(), false));
        if (ttl > 1) {
          await _flood(id, ttl - 1, from, text, exclude: chat.id);
        }
      } catch (_) {/* undecryptable — ignore */}
    }
  }

  void _publishChats() => chats.value = _chats.values.toList();
}
