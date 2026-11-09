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
import 'mesh_conversations.dart';
import 'mesh_crypto.dart';
import 'mesh_frames.dart';
import 'mesh_routes.dart';
import 'nearby_contacts.dart';
import 'nearby_rules.dart';
import 'nearby_safety.dart';
import 'offline_store.dart';

export 'mesh_conversations.dart';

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

/// What became of [MeshService.requestTo].
enum RequestSend { sent, empty, tooLong, tooSoon, notInRange, notAllowed }

/// A saved conversation (durable) — its latest message, for a recent-chats list.
class MeshThread {
  final String nodeId;
  final String name;
  final String lastText;
  final String lastAt;
  MeshThread(this.nodeId, this.name, this.lastText, this.lastAt);
}

/// One Bluetooth link to another phone. Plumbing only: nothing a traveller
/// sees is keyed by it, because its id rotates with the phone's private
/// address and differs between the two radio roles.
///
/// [id] is `c:<scan id>` for a link we opened (we are the central) and
/// `p:<central id>` for one opened to us (we are the peripheral). The prefix
/// keeps the two from ever colliding: on an iPhone a phone's id can be the same
/// in both roles, and a collision once made us treat an inbound handshake as
/// the answer to our own and never reply.
@visibleForTesting
class MeshLink {
  MeshLink(this.id, this.name, this.weInitiated, this.handle);

  final String id;
  String name;
  final bool weInitiated;
  Object handle; // Peripheral (we opened it) or Central (opened to us)
  GATTCharacteristic? remote; // the peer's message characteristic (we opened it)
  SecretKey? key;
  String? peerNodeId; // the person, once the handshake has named them
  int mtu = 23; // negotiated ATT MTU (drives fragment size)
  bool ready = false; // handshake finished → messages can flow
  final DateTime openedAt = DateTime.now();

  /// Completes with the peer's node id when the handshake lands, or null if
  /// the link goes first.
  final Completer<String?> handshake = Completer<String?>();

  /// Packets from this link are handled strictly in order. They used to be
  /// handled concurrently, so a message arriving right after a handshake could
  /// be checked before the key was set and silently dropped.
  Future<void> inbox = Future<void>.value();
}

/// Reassembly buffer for a fragmented packet arriving over a link.
class _Reasm {
  final int count;
  int received = 0;
  DateTime at = DateTime.now();
  final List<Uint8List?> parts;
  _Reasm(this.count) : parts = List<Uint8List?>.filled(count, null);
}

/// This phone's identity operations, behind a seam so tests can run several
/// phones in one process. The default is the persisted identity.
@visibleForTesting
class MeshKeys {
  const MeshKeys();
  Future<Uint8List> publicKey() => MeshCrypto.publicKey();
  Future<String> nodeId() => MeshCrypto.nodeId();
  Future<SecretKey> sessionKey(Uint8List peerPublicKey) =>
      MeshCrypto.sessionKey(peerPublicKey);
  Future<String> nodeIdFor(List<int> publicKey) =>
      MeshCrypto.nodeIdFor(publicKey);

  /// Drop the identity held in memory (sign-out).
  void forget() => MeshCrypto.forget();
}

/// What the radio tells the service.
@visibleForTesting
class MeshRadioEvents {
  const MeshRadioEvents({
    required this.discovered,
    required this.frame,
    required this.inbound,
    required this.adapter,
    required this.linkGone,
  });

  /// A GoYo phone advertising nearby.
  final void Function(String scanId, String name, int rssi, Object peripheral)
      discovered;

  /// A frame on a link we opened.
  final void Function(String linkId, Uint8List frame) frame;

  /// A frame written to us; it may be the first on a new link.
  final void Function(String linkId, Object central, Uint8List frame) inbound;

  /// Either radio role changed state.
  final void Function(
          BluetoothLowEnergyState central, BluetoothLowEnergyState peripheral)
      adapter;

  /// A link closed.
  final void Function(String linkId) linkGone;
}

/// The radio, behind a seam so the mesh logic can be tested with fake phones.
/// [_PluginLinkIO] is the real one.
@visibleForTesting
abstract class MeshLinkIO {
  /// Ask for the radio and return the central's settled state.
  Future<BluetoothLowEnergyState> prepare();
  BluetoothLowEnergyState get peripheralState;

  /// Subscribe [on] to radio events for as long as the mesh is enabled.
  List<StreamSubscription<dynamic>> listen(MeshRadioEvents on);

  /// Start scanning, and -- when [advertise] -- host the message service and
  /// advertise it. The advert never carries a name: a scanner learns only
  /// that a GoYo phone is here (see [NearbyMode]).
  Future<void> startRadio({required bool advertise});
  Future<void> stopRadio();
  Future<void> setScanning(bool on);

  /// Connect to the phone behind a link we opened; false if it could not.
  Future<bool> connect(MeshLink link);
  Future<void> disconnect(MeshLink link);

  /// Usable bytes in one write or notify on [link].
  Future<int> payloadFor(MeshLink link);

  /// Write one frame; false if it failed or timed out.
  Future<bool> writeFrame(MeshLink link, Uint8List frame);
}

/// The real radio, over the bluetooth_low_energy plugin.
class _PluginLinkIO implements MeshLinkIO {
  static final UUID _serviceUuid =
      UUID.fromString('8f2a5b10-9c3d-4e6f-b1a2-7c8d9e0f1a2b');
  static final UUID _charUuid =
      UUID.fromString('8f2a5b11-9c3d-4e6f-b1a2-7c8d9e0f1a2b');

  /// One frame's write budget. On iOS a notify waits for the central to be
  /// ready again, and a central that has gone never is: without a limit one
  /// dead link stalls every write queued behind it.
  static const Duration _writeTimeout = Duration(seconds: 6);

  // Created on first use, so building the singleton touches no platform code.
  late final CentralManager _central = CentralManager();
  late final PeripheralManager _peripheral = PeripheralManager();
  GATTCharacteristic? _localChar; // our hosted message characteristic

  @override
  Future<BluetoothLowEnergyState> prepare() async {
    // [MeshService.enable] has already asked for the permissions. On Android
    // the plugin asking again is only bookkeeping -- its state reads the
    // permissions directly -- and on a OnePlus on Android 12 the central's
    // answer never came back, so the switch spun for good. Android skips it;
    // elsewhere each ask gets a few seconds, and the adapter state decides.
    if (defaultTargetPlatform != TargetPlatform.android) {
      for (final authorize in [_central.authorize, _peripheral.authorize]) {
        try {
          await authorize().timeout(const Duration(seconds: 3));
        } catch (_) {}
      }
    }
    final state = await settledBleState(
        () => _central.state, _central.stateChanged.map((e) => e.state));
    // The peripheral manager is made on first use, and opens its GATT server
    // only as it reports its first real state. Touched for the first time by
    // the radio start, it had no server yet -- removeAllServices threw an
    // IllegalStateException and Nearby said "Couldn't start Bluetooth". The
    // authorize that Android now skips used to give it that time. Wait for it.
    await settledBleState(
        () => _peripheral.state, _peripheral.stateChanged.map((e) => e.state));
    return state;
  }

  @override
  BluetoothLowEnergyState get peripheralState => _peripheral.state;

  @override
  List<StreamSubscription<dynamic>> listen(MeshRadioEvents on) => [
        _central.discovered.listen((e) {
          // New phones advertise no name, so a nameless result is a GoYo
          // phone like any other; who it is comes from the handshake.
          on.discovered(e.peripheral.uuid.toString(),
              e.advertisement.name ?? '', e.rssi, e.peripheral);
        }),
        _central.characteristicNotified.listen((e) {
          if (e.characteristic.uuid != _charUuid) return;
          on.frame('c:${e.peripheral.uuid}', e.value);
        }),
        _peripheral.characteristicWriteRequested.listen((e) {
          if (e.characteristic.uuid != _charUuid) return;
          on.inbound('p:${e.central.uuid}', e.central, e.request.value);
          _peripheral.respondWriteRequest(e.request).catchError((_) {});
        }),
        _central.stateChanged
            .listen((e) => on.adapter(e.state, _peripheral.state)),
        _peripheral.stateChanged
            .listen((e) => on.adapter(_central.state, e.state)),
        _central.connectionStateChanged.listen((e) {
          if (e.state == ConnectionState.disconnected) {
            on.linkGone('c:${e.peripheral.uuid}');
          }
        }),
        // Every platform: a central that unsubscribes has gone. This is the
        // only peripheral-side signal on iOS.
        _peripheral.characteristicNotifyStateChanged.listen((e) {
          if (e.characteristic.uuid == _charUuid && !e.state) {
            on.linkGone('p:${e.central.uuid}');
          }
        }),
        if (peripheralLinkEventsSupported(defaultTargetPlatform))
          _peripheral.connectionStateChanged.listen((e) {
            if (e.state == ConnectionState.disconnected) {
              on.linkGone('p:${e.central.uuid}');
            }
          }),
      ];

  @override
  Future<void> startRadio({required bool advertise}) async {
    if (!advertise) {
      // Invisible: no service to connect to and nothing on the air, only a
      // passive scan for how many GoYo phones are around.
      await _central.startDiscovery(serviceUUIDs: [_serviceUuid]);
      return;
    }
    // A fresh characteristic every time: after Bluetooth restarts, Android
    // opens a new, empty GATT server and iOS has dropped the service, so the
    // old one belongs to nothing.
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
    // No name in the advert, ever. On Android a name here makes the plugin
    // call BluetoothAdapter.setName -- builds +44/+45 renamed people's phones
    // to their Nearby nickname, and the new name outlived the app.
    await _peripheral.startAdvertising(
      Advertisement(serviceUUIDs: [_serviceUuid]),
    );
    await _central.startDiscovery(serviceUUIDs: [_serviceUuid]);
  }

  @override
  Future<void> stopRadio() async {
    try {
      await _central.stopDiscovery();
    } catch (_) {}
    try {
      await _peripheral.stopAdvertising();
      await _peripheral.removeAllServices();
    } catch (_) {}
    _localChar = null;
  }

  @override
  Future<void> setScanning(bool on) async {
    try {
      if (on) {
        await _central.startDiscovery(serviceUUIDs: [_serviceUuid]);
      } else {
        await _central.stopDiscovery();
      }
    } catch (_) {}
  }

  @override
  Future<bool> connect(MeshLink link) async {
    final peripheral = link.handle as Peripheral;
    try {
      await _central.connect(peripheral);
      final services = await _central.discoverGATT(peripheral);
      final svc = services.firstWhere((s) => s.uuid == _serviceUuid);
      link.remote = svc.characteristics.firstWhere((c) => c.uuid == _charUuid);
      try {
        link.mtu = await _central.requestMTU(peripheral, mtu: 512);
      } catch (_) {}
      await _central.setCharacteristicNotifyState(peripheral, link.remote!,
          state: true);
      return true;
    } catch (_) {
      await disconnect(link);
      return false;
    }
  }

  @override
  Future<void> disconnect(MeshLink link) async {
    try {
      if (link.weInitiated) {
        await _central.disconnect(link.handle as Peripheral);
      } else {
        await _peripheral.disconnect(link.handle as Central);
      }
    } catch (_) {/* already gone, or not supported on this platform */}
  }

  @override
  Future<int> payloadFor(MeshLink link) async {
    if (link.weInitiated) {
      return (link.mtu - 3).clamp(20, 512); // minus the 3-byte ATT header
    }
    try {
      final n = await _peripheral.getMaximumNotifyLength(link.handle as Central);
      return n.clamp(20, 512);
    } catch (_) {
      return 20;
    }
  }

  @override
  Future<bool> writeFrame(MeshLink link, Uint8List frame) async {
    try {
      if (link.weInitiated) {
        final ch = link.remote;
        if (ch == null) return false;
        await _central
            .writeCharacteristic(
              link.handle as Peripheral,
              ch,
              value: frame,
              type: GATTCharacteristicWriteType.withResponse,
            )
            .timeout(_writeTimeout);
      } else {
        final ch = _localChar;
        if (ch == null) return false;
        await _peripheral
            .notifyCharacteristic(link.handle as Central, ch, value: frame)
            .timeout(_writeTimeout);
      }
      return true;
    } catch (_) {
      return false;
    }
  }
}

/// Offline Nearby: discover nearby GoYo phones and talk to them over
/// Bluetooth with no internet — **end-to-end encrypted** 1:1 messages, direct
/// or relayed hop by hop, and broadcasts that flood the mesh. Packets larger
/// than a link's MTU are fragmented on send and reassembled on receive.
///
/// People and conversations are keyed by node id (see
/// `mesh_conversations.dart`); links are internal.
///
/// NOTE: peer-to-peer BLE can only be validated with two physical devices; the
/// logic is covered by `test/mesh_service_harness_test.dart` over fake links.
class MeshService {
  MeshService._(this._io, this._keys, this._history, this.contacts);
  static final MeshService instance = MeshService._(_PluginLinkIO(),
      const MeshKeys(), OfflineStore.instance, NearbyContacts.instance);

  /// A service with no singleton state, for tests that run several phones.
  @visibleForTesting
  factory MeshService.forTest({
    required MeshLinkIO io,
    required MeshKeys keys,
    required MeshHistory history,
    required NearbyContacts contacts,
  }) =>
      MeshService._(io, keys, history, contacts);

  final MeshLinkIO _io;
  final MeshKeys _keys;
  final MeshHistory _history;

  /// Who is a connection, who is waiting, and how visible this phone is.
  final NearbyContacts contacts;

  NearbyMode get _mode => contacts.mode.value;

  static const int _pktHandshake = 0;
  static const int _pktMessage = 1;
  // Type 2 was the open broadcast, flooded to every phone: gone. One from an
  // older build is neither shown nor relayed (see _handlePacket).
  static const int _pktAddressed = 3; // routed 1:1, E2E to a node id, flooded
  static const int _pktAnnounce = 4; // identity announce (builds the directory)
  /// Requests and accepts, sealed with the link key. Builds +44/+45 ignore a
  /// type they do not know, so this breaks nothing for them.
  static const int _pktControl = 5;
  static const int _broadcastTtl = 5; // max hops a flooded packet travels
  static const int _maxLinks = 4; // relay links to hold at once (BLE limit)

  @visibleForTesting
  static const int debugAnnounceType = _pktAnnounce;
  @visibleForTesting
  static const int debugAddressedType = _pktAddressed;

  /// The traveller has switched Nearby on.
  final ValueNotifier<bool> enabled = ValueNotifier(false);

  /// The radio is actually running. False while Nearby is on but Bluetooth is
  /// off, so the page never says "On" for a phone nobody can see.
  final ValueNotifier<bool> active = ValueNotifier(false);
  final ValueNotifier<String> status = ValueNotifier('Off');

  /// Who can be reached right now, one row per person ([nearbyNow]).
  final ValueNotifier<List<NearbyPerson>> nearby = ValueNotifier(const []);

  /// GoYo phones heard on the air, identified or not -- the only thing an
  /// Invisible phone learns, since it never links to anyone.
  final ValueNotifier<int> phonesAround = ValueNotifier(0);

  /// Durable past conversations (from on-device history), newest first.
  final ValueNotifier<List<MeshThread>> recentThreads = ValueNotifier(const []);

  /// True while the mesh is throttled to save a low battery (reduced-radio).
  final ValueNotifier<bool> powerSaver = ValueNotifier(false);

  /// A rolling diagnostics log so a field test with real devices is
  /// observable. Shown only in debug builds, and never holds message text.
  final ValueNotifier<List<String>> log = ValueNotifier(const []);

  // Battery-aware power saving.
  late final Battery _battery = Battery();
  StreamSubscription? _batterySub;
  Timer? _batteryTimer;
  Timer? _scanTimer; // duty-cycles discovery in saver mode
  bool _saver = false;
  bool _scanOn = true;
  int _announceCount = 0;

  String _myNodeId = '';
  Uint8List? _myPub;
  final Map<String, HeardPerson> _heard = {}; // nodeId → last announce/handshake
  final Map<String, Uint8List> _pubKeys = {}; // nodeId → verified public key
  final Map<String, MeshConversation> _conversations = {}; // nodeId → thread
  final RouteTable _routes = RouteTable(); // destNodeId → next-hop link
  int _announceSeq = 0; // our persisted, ever-climbing announce sequence
  Timer? _announceTimer;

  String _myName = 'GoYo traveller';
  final Map<String, NearbyPeer> _peers = {}; // scan id → advertising phone

  /// Scan ids whose handshake named a blocked phone, and when. Not linked to
  /// again for [_shunFor]: every link this phone opens starts with its own
  /// handshake, so relinking would keep telling a blocked person it is here.
  final Map<String, DateTime> _shunned = {};
  static const Duration _shunFor = Duration(minutes: 10);

  /// Requests on their way out, so a double tap sends one.
  final Set<String> _requesting = {};

  /// The mode the radio was last started in. A mode chosen while it was
  /// starting is caught up straight after (see [_catchUpMode]).
  NearbyMode? _radioMode;

  /// Bumped whenever the radio is torn down, so a start that a suspend or a
  /// switch-off overtook does not mark it running.
  int _radioEpoch = 0;

  /// Bumped by [signOut], so a start or history read the last account began
  /// cannot put its people back.
  int _accountEpoch = 0;
  final Map<String, Object> _discovered = {}; // scan id → Peripheral
  final Map<String, MeshLink> _links = {}; // live links (also used for relay)
  bool _resuming = false;
  BluetoothLowEnergyState _centralState = BluetoothLowEnergyState.unknown;
  BluetoothLowEnergyState _peripheralState = BluetoothLowEnergyState.unknown;
  Timer? _suspendTimer;
  String? _nearbySignature; // what "Nearby now" last published

  /// How long a radio role must stay off before the mesh suspends.
  @visibleForTesting
  Duration suspendDebounce = const Duration(milliseconds: 1500);

  // Relay dedup: remember recently-seen broadcast ids (bounded LRU).
  final Set<String> _seen = {};
  final Queue<String> _seenOrder = Queue<String>();
  final Random _rng = Random.secure();

  // Fragmentation: outgoing frame sequence + inbound reassembly buffers.
  int _txSeq = 0;
  final Map<String, _Reasm> _reasm = {};

  // Sending what is pending: one pass at a time, and one more if asked mid-pass.
  Future<void>? _flushing;
  bool _flushAgain = false;

  final List<StreamSubscription> _subs = [];
  Timer? _pruneTimer;
  Timer? _meshTimer;

  late final MeshRadioEvents _events = MeshRadioEvents(
    discovered: _onDiscovered,
    frame: _onLinkFrame,
    inbound: _onInbound,
    adapter: _onAdapter,
    linkGone: _dropLink,
  );

  // ── Lifecycle ──────────────────────────────────────────────────────────────
  Future<bool> enable(String displayName) async {
    final account = _accountEpoch;
    _myName = displayName.trim().isEmpty ? 'GoYo traveller' : displayName.trim();

    // Always request Bluetooth permission when enabling.
    final results = await meshPermissionsFor(defaultTargetPlatform).request();
    if (!results.values.every((s) => s.isGranted)) {
      status.value = results.values.any((s) => s.isPermanentlyDenied)
          ? 'Bluetooth blocked — enable it in Settings'
          : 'Bluetooth permission is needed';
      return false;
    }

    final radio = await _io.prepare();
    if (radio != BluetoothLowEnergyState.poweredOn) {
      status.value = 'Turn on Bluetooth to continue';
      return false;
    }

    // Load the block list BEFORE the radio starts, so the very first packet
    // that arrives is already filtered -- and the connections and mode, which
    // decide what the radio does at all.
    await MeshBlocks.instance.load();
    await contacts.load();
    await contacts.seedOnce(_talkedBothWays);
    // Identity too: our own announce echoing back has to be recognised as
    // ours, and a broadcast sent at once has to carry our node id.
    await _loadIdentity();
    // Signed out while it got ready: that account's start, not the next's.
    if (account != _accountEpoch) {
      _forgetAccount();
      return false;
    }

    try {
      _subs.addAll(_io.listen(_events));
      // Once, however many times Nearby is switched on.
      contacts.mode.removeListener(_onModeChanged);
      contacts.mode.addListener(_onModeChanged);
      enabled.value = true;
      // Held while starting: an iPhone's peripheral reports poweredOn shortly
      // after authorize, and that event must not start the radio a second
      // time underneath this one.
      _resuming = true;
      try {
        await _startRadio();
      } finally {
        _resuming = false;
      }
      // Signed out while the radio started. [signOut]'s stop may have gone
      // out before the start landed, so stop it again now it has.
      if (account != _accountEpoch) {
        try {
          await _io.stopRadio();
        } catch (_) {}
        _forgetAccount();
        return false;
      }
      _catchUpMode();
      _pruneTimer =
          Timer.periodic(const Duration(seconds: 5), (_) => _prune());
      // Hold relay links to nearby peers so broadcasts can multi-hop.
      _meshTimer =
          Timer.periodic(const Duration(seconds: 8), (_) => _ensureLinks());
      // Identity + directory: re-announce so others can keep addressing us.
      _announceTimer =
          Timer.periodic(const Duration(seconds: 15), (_) => _tickAnnounce());

      // Battery-aware power saving: react to charging changes + poll the level.
      _batterySub = _battery.onBatteryStateChanged.listen((_) => _evalPower());
      _batteryTimer =
          Timer.periodic(const Duration(seconds: 60), (_) => _evalPower());
      unawaited(_evalPower(initial: true));
      return true;
    } catch (_) {
      await disable();
      status.value = "Couldn't start Bluetooth";
      return false;
    }
  }

  Future<void> _loadIdentity() async {
    _myNodeId = await _keys.nodeId();
    _myPub = await _keys.publicKey();
    final prefs = await SharedPreferences.getInstance();
    _announceSeq = prefs.getInt('mesh_announce_seq') ?? 0;
  }

  /// Host, advertise, scan and announce — on enable, and again after Bluetooth
  /// comes back.
  Future<void> _startRadio() async {
    // An hour of Discoverable that ran out while the radio was off ends here,
    // before anything goes out with the nickname.
    await contacts.tickDiscoverable(DateTime.now());
    final mode = _mode;
    final epoch = _radioEpoch;
    await _io.startRadio(advertise: mode.advertises);
    // Bluetooth went off, or Nearby was switched off, while it started.
    if (epoch != _radioEpoch || !enabled.value) return;
    _radioMode = mode;
    active.value = true;
    status.value = _statusLine();
    if (_saver) _applyScanMode();
    _log('ON (${_mode.name}) · node $_myNodeId');
    unawaited(_announce());
    _publishNearby();
    unawaited(_flushPending());
  }

  /// What the switch's status line says while the radio runs.
  String _statusLine() {
    if (_saver) return 'Battery saver on — reduced range to save power';
    return switch (_radioMode ?? _mode) {
      NearbyMode.invisible => 'On · Invisible — nobody can find you',
      NearbyMode.trusted => 'On · Visible to your connections only',
      NearbyMode.discoverable => 'On · Discoverable to everyone nearby',
    };
  }

  /// The mode changed while on: every link was made under the old one (with
  /// or without the nickname), so drop them all and start the radio afresh.
  ///
  /// A change while the radio is already starting is not lost: the start
  /// finishes, then [_catchUpMode] runs this again for the mode now chosen.
  Future<void> _onModeChanged() async {
    if (!enabled.value || !active.value || _resuming) return;
    _resuming = true;
    try {
      for (final link in _links.values.toList()) {
        unawaited(_io.disconnect(link));
      }
      _links.clear();
      _routes.clear();
      _heard.clear();
      _reasm.clear();
      try {
        await _io.stopRadio();
      } catch (_) {}
      if (enabled.value && active.value) await _startRadio();
    } catch (_) {
      // Stopped and not restarted: say so rather than claim a mode.
      active.value = false;
      status.value = "Couldn't restart Bluetooth — switch Offline Connect off and on";
    } finally {
      _resuming = false;
    }
    _catchUpMode();
  }

  /// The radio runs in a mode the traveller has since left (they changed it
  /// while it was starting): start it again in the one now chosen.
  void _catchUpMode() {
    if (enabled.value && active.value && !_resuming && _radioMode != _mode) {
      unawaited(_onModeChanged());
    }
  }

  /// Bluetooth went off (or was taken away) while Nearby was on. Every link,
  /// route and sighting is now false, so drop them all and say so; the
  /// conversations, the broadcast feed and the switch stay as they are.
  void _suspend({required bool unauthorized}) {
    _radioEpoch++;
    active.value = false;
    _scanTimer?.cancel();
    _scanTimer = null;
    for (final link in _links.values.toList()) {
      unawaited(_io.disconnect(link)); // frees Android's GATT slots if it can
    }
    _links.clear();
    _routes.clear();
    _peers.clear();
    _discovered.clear();
    _shunned.clear();
    _heard.clear();
    _reasm.clear();
    status.value = unauthorized
        ? 'Bluetooth blocked — enable it in Settings'
        : 'Bluetooth is off — Offline Connect will resume when you turn it on';
    _log('radio suspended');
    _publishNearby();
  }

  void _onAdapter(
      BluetoothLowEnergyState central, BluetoothLowEnergyState peripheral) {
    _centralState = central;
    _peripheralState = peripheral;
    switch (radioActionFor(
        wanted: enabled.value,
        running: active.value,
        central: central,
        peripheral: peripheral)) {
      case RadioAction.suspend:
        // Confirmed after a moment rather than at once: a radio role can
        // report off for an instant while it reopens (Android's peripheral
        // around its GATT server), and tearing the mesh down for that would
        // flash "Bluetooth is off" and drop every link. A real power-off is
        // still off when the timer fires; writes fail meanwhile anyway.
        _suspendTimer ??= Timer(suspendDebounce, () {
          _suspendTimer = null;
          if (radioActionFor(
                  wanted: enabled.value,
                  running: active.value,
                  central: _centralState,
                  peripheral: _peripheralState) !=
              RadioAction.suspend) {
            return;
          }
          _suspend(
              unauthorized:
                  _centralState == BluetoothLowEnergyState.unauthorized ||
                      _peripheralState == BluetoothLowEnergyState.unauthorized);
        });
      case RadioAction.resume:
        _suspendTimer?.cancel();
        _suspendTimer = null;
        unawaited(_resume());
      case RadioAction.none:
        _suspendTimer?.cancel();
        _suspendTimer = null;
    }
  }

  Future<void> _resume() async {
    if (_resuming) return;
    _resuming = true;
    try {
      await _startRadio();
    } catch (_) {
      status.value = "Couldn't restart Bluetooth — switch Offline Connect off and on";
    } finally {
      _resuming = false;
    }
    _catchUpMode();
  }

  /// Switch Nearby off. The radio, links and sightings go; the conversations
  /// (so an open chat keeps working), the broadcast feed, the seen-packet ids
  /// and the verified keys stay for the rest of the app session. Wiping them
  /// used to empty the feed and leave open chat screens talking to nothing.
  Future<void> disable() async {
    enabled.value = false; // first, so a late adapter event cannot resume
    _radioEpoch++;
    contacts.mode.removeListener(_onModeChanged);
    for (final link in _links.values.toList()) {
      unawaited(_io.disconnect(link));
    }
    // Before the stop is awaited: while it runs, a phone writing to us
    // opened a new link (that needs [active]) and the timers kept linking and
    // announcing. At sign-out that re-read the identity the account was
    // leaving, ahead of the wipe.
    active.value = false;
    _pruneTimer?.cancel();
    _pruneTimer = null;
    _meshTimer?.cancel();
    _meshTimer = null;
    _announceTimer?.cancel();
    _announceTimer = null;
    _batteryTimer?.cancel();
    _batteryTimer = null;
    _scanTimer?.cancel();
    _scanTimer = null;
    _suspendTimer?.cancel();
    _suspendTimer = null;
    try {
      await _io.stopRadio();
    } catch (_) {}
    for (final s in _subs) {
      await s.cancel();
    }
    _subs.clear();
    await _batterySub?.cancel();
    _batterySub = null;
    _saver = false;
    _scanOn = true;
    _announceCount = 0;
    powerSaver.value = false;
    _peers.clear();
    _discovered.clear();
    _links.clear();
    _reasm.clear();
    _heard.clear();
    _routes.clear();
    log.value = const [];
    status.value = 'Off';
    _publishNearby();
  }

  /// The account is signing out, its session ended, or it was deleted: switch
  /// Offline Connect off and let go of everything it holds for the account.
  ///
  /// Sign-out used to leave all of it running. The radio kept advertising,
  /// the conversations stayed in memory, and so did the identity, so the next
  /// account to sign in without a restart handshook as the last one, among
  /// the last one's connections and blocks.
  ///
  /// Everything held in memory goes before the first await. The callers wipe
  /// prefs straight after calling this, and nothing of this account may be
  /// written into the next one's. History on disk needs nothing here:
  /// `OfflineStore` follows the signed-in account by itself.
  Future<void> signOut() async {
    _accountEpoch++;
    // Off, links told to go, and the radio stop on its way. Up to its first
    // await, this runs now.
    final stopping = disable();
    _links.clear();
    _routes.clear();
    _heard.clear();
    _peers.clear();
    _discovered.clear();
    _reasm.clear();
    _shunned.clear();
    _requesting.clear();
    _conversations.clear();
    _pubKeys.clear();
    _seen.clear();
    _seenOrder.clear();
    _forgetAccount();
    _myName = 'GoYo traveller';
    recentThreads.value = const [];
    _publishNearby();
    await stopping;
  }

  /// What a start loads for the account -- the identity, connections and
  /// blocks -- so the next start reads them again. Also where a start that a
  /// sign-out overtook ends: it loaded them after [signOut] had let go, and
  /// after a session the server ended prefs still hold that account's.
  void _forgetAccount() {
    _keys.forget();
    _myNodeId = '';
    _myPub = null;
    _announceSeq = 0;
    contacts.forgetAccount();
    MeshBlocks.instance.forgetAccount();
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
    // While Bluetooth is off the status says so; the battery has no say.
    if (active.value) {
      status.value = saver
          ? 'Battery saver on ($level%) — reduced range to save power'
          : _statusLine();
    }
    _applyScanMode();
  }

  /// Continuous discovery normally; a ~50% on/off duty cycle in saver mode to
  /// cut the radio time that scanning costs.
  void _applyScanMode() {
    _scanTimer?.cancel();
    _scanTimer = null;
    if (!active.value) return;
    if (_saver) {
      _scanTimer = Timer.periodic(const Duration(seconds: 10), (_) async {
        if (!active.value || !_saver) return;
        _scanOn = !_scanOn;
        await _io.setScanning(_scanOn);
      });
    } else {
      _scanOn = true;
      unawaited(_io.setScanning(true));
    }
  }

  /// The 15s announce tick — announces every ~45s in saver mode.
  void _tickAnnounce() {
    _announceCount++;
    if (_saver && _announceCount % 3 != 0) return;
    unawaited(_announce());
  }

  // ── Discovery and presence ───────────────────────────────────────────────────
  void _onDiscovered(String scanId, String name, int rssi, Object peripheral) {
    if (!active.value) return;
    _peers[scanId] = NearbyPeer(scanId, name, rssi, DateTime.now());
    _discovered[scanId] = peripheral;
    _publishNearby();
  }

  void _prune() {
    final now = DateTime.now();
    final cutoff = now.subtract(const Duration(seconds: 15));
    _peers.removeWhere((_, p) => p.seen.isBefore(cutoff));
    _discovered.removeWhere((id, _) => !_peers.containsKey(id));
    // A link that has not finished its handshake in 15s never will: an
    // outbound link to a phone that restarted its Bluetooth sits there
    // "connecting" otherwise, holding one of the few link slots.
    for (final link in _links.values.toList()) {
      if (!link.ready && link.openedAt.isBefore(cutoff)) {
        _dropLink(link.id, disconnect: true);
      }
    }
    // Drop half-assembled packets whose fragments stopped arriving.
    final rcut = now.subtract(const Duration(seconds: 12));
    _reasm.removeWhere((_, r) => r.at.isBefore(rcut));
    // Age out routes we haven't re-heard (announces re-flood every 15s).
    _routes.expire(now, const Duration(seconds: 60));
    // Discoverable is an hour, not a setting; requests lapse after 72 hours.
    contacts.tickDiscoverable(now);
    contacts.expireOld(now);
    _heard.removeWhere(
        (_, h) => h.at.isBefore(now.subtract(const Duration(minutes: 5))));
    _publishNearby();
  }

  /// Recompute "Nearby now" and every conversation's reach.
  void _publishNearby() {
    phonesAround.value = _peers.length;
    final all = nearbyNow(
      links: [
        for (final l in _links.values)
          LinkSnapshot(l.id, l.peerNodeId, l.name, l.ready),
      ],
      heard: _heard,
      scanned: _peers.values,
      myNode: _myNodeId,
      isBlocked: MeshBlocks.instance.isBlocked,
      now: DateTime.now(),
    );
    // Who may be listed: connections always (by the name they accepted
    // under, since a Trusted phone sends none), and strangers only while
    // this phone is Discoverable and they told us a name -- an unnamed phone
    // is someone keeping to their connections. A phone not yet identified is
    // nobody to show.
    final list = <NearbyPerson>[
      for (final p in all)
        if (p.nodeId != null &&
            (contacts.isConnection(p.nodeId) ||
                (_mode == NearbyMode.discoverable && p.name.trim().isNotEmpty)))
          NearbyPerson(
            nodeId: p.nodeId,
            // A connection by the name accepted under: a heard name is the
            // sender's claim, and anyone can claim to be someone's key.
            name: contacts.isConnection(p.nodeId)
                ? contacts.connections.value[p.nodeId]!.name
                : p.name,
            reach: p.reach,
            rssi: p.rssi,
          ),
    ];
    // Advertisements arrive several times a second; republish only when what
    // a row shows changes, not on every signal-strength wobble.
    final signature = [
      for (final p in list)
        '${p.nodeId ?? 's:${p.scanId}'}|${p.name}|${p.reach.name}|${p.proximity}',
    ].join('\n');
    if (signature != _nearbySignature) {
      _nearbySignature = signature;
      nearby.value = list;
    }
    final reach = {
      for (final p in list)
        if (p.nodeId != null) p.nodeId!: p.reach,
    };
    for (final c in _conversations.values) {
      c.reach.value = reach[c.nodeId] ?? MeshReach.away;
    }
  }

  MeshReach _reachOf(String nodeId) {
    for (final p in nearby.value) {
      if (p.nodeId == nodeId) return p.reach;
    }
    return MeshReach.away;
  }

  // ── Links (we are the central / initiator) ───────────────────────────────────
  /// Ensure a live encrypted link to a scanned phone (connect + discover +
  /// handshake). Used both to open a conversation and to hold background relay
  /// links for broadcasts.
  Future<MeshLink?> _ensureLink(String scanId) async {
    if (!_mode.links) return null; // Invisible: never make itself known
    final shunnedAt = _shunned[scanId];
    if (shunnedAt != null) {
      if (DateTime.now().difference(shunnedAt) < _shunFor) return null;
      _shunned.remove(scanId);
    }
    final id = 'c:$scanId';
    final existing = _links[id];
    if (existing != null) return existing;
    final peripheral = _discovered[scanId];
    if (peripheral == null || !active.value) return null;
    final link =
        MeshLink(id, _peers[scanId]?.name ?? 'Nearby traveller', true, peripheral);
    _links[id] = link;
    if (!await _io.connect(link)) {
      _dropLink(id); // linking failed — let it retry later
      return null;
    }
    // Dropped while connecting (Bluetooth went off, or the prune gave up).
    // The connection did open, so close it rather than leave it holding one
    // of the few GATT slots with nothing tracking it.
    if (!identical(_links[id], link)) {
      unawaited(_io.disconnect(link));
      return null;
    }
    if (!await _sendPacket(link, await _handshakeBytes())) return null;
    return link;
  }

  /// Keep relay links open to nearby peers so broadcasts can multi-hop. Paused
  /// in battery-saver mode — holding several BLE connections is a real drain.
  Future<void> _ensureLinks() async {
    if (!active.value || _saver || !_mode.links) return;
    for (final scanId in _peers.keys.toList()) {
      if (_links.length >= _maxLinks) break;
      if (_links.containsKey('c:$scanId')) continue;
      await _ensureLink(scanId);
    }
  }

  /// Forget a link: it closed, a write to it failed, or it never finished its
  /// handshake. Routes through it fall back to flooding.
  void _dropLink(String id, {bool disconnect = false}) {
    final link = _links.remove(id);
    if (link == null) return;
    _routes.dropLink(id);
    _reasm.removeWhere((key, _) => key.startsWith('$id:'));
    if (!link.handshake.isCompleted) link.handshake.complete(null);
    if (disconnect) unawaited(_io.disconnect(link));
    _log('link $id closed');
    _publishNearby();
  }

  /// A ready link straight to [nodeId], preferring one we opened (its writes
  /// are acknowledged).
  MeshLink? _directLink(String nodeId) {
    MeshLink? found;
    for (final l in _links.values) {
      if (!l.ready || l.key == null || l.peerNodeId != nodeId) continue;
      if (l.weInitiated) return l;
      found ??= l;
    }
    return found;
  }

  // ── Conversations ────────────────────────────────────────────────────────────
  /// The one conversation with [nodeId], created (and its history loaded) on
  /// first use.
  MeshConversation conversationFor(String nodeId, {String? nameHint}) {
    final known = _conversations[nodeId];
    if (known != null) return known;
    final c = MeshConversation(
        nodeId,
        _heard[nodeId]?.name ??
            nameHint ??
            _threadName(nodeId) ??
            'Traveller');
    _conversations[nodeId] = c;
    c.reach.value = _reachOf(nodeId);
    c.loading = _loadHistory(c);
    return c;
  }

  /// Open the conversation behind a "Nearby now" row. A phone that has not
  /// identified itself yet is linked first and named by its handshake; null
  /// if it could not be reached.
  Future<MeshConversation?> openNearby(NearbyPerson person) async {
    final node = person.nodeId;
    if (node != null) return conversationFor(node, nameHint: person.name);
    final scanId = person.scanId;
    if (scanId == null) return null;
    final link = await _ensureLink(scanId);
    if (link == null) return null;
    final named = link.peerNodeId ??
        await link.handshake.future
            .timeout(const Duration(seconds: 10), onTimeout: () => null);
    if (named == null) return null;
    return conversationFor(named, nameHint: link.name);
  }

  /// Send [text] to a connection. It is saved straight away as pending, then
  /// goes over a direct link if there is one, else routed through other
  /// phones, else it waits until one of those appears. False, and nothing
  /// saved, for anyone who has not accepted -- a stranger gets a request
  /// ([requestTo]), never a message.
  Future<bool> sendTo(String nodeId, String text) async {
    final t = cleanText(text);
    if (t.isEmpty || nodeId.isEmpty || !contacts.isConnection(nodeId)) {
      return false;
    }
    final c = conversationFor(nodeId);
    await c.loading;
    final m = ChatMessage(_newId(), t, true, DateTime.now(), pending: true);
    c.add(m);
    await _save(c, m);
    await _deliver(c, m);
    return true;
  }

  /// Send one message to every connection in direct range right now. Each
  /// gets an ordinary, encrypted 1:1 message in their own conversation;
  /// nobody else hears it. Returns how many it went to.
  Future<int> broadcastToConnections(String text) async {
    final t = cleanText(text);
    if (t.isEmpty || !active.value) return 0;
    var sent = 0;
    for (final node in contacts.connections.value.keys.toList()) {
      if (MeshBlocks.instance.isBlocked(node) || _directLink(node) == null) {
        continue;
      }
      if (await sendTo(node, t)) sent++;
    }
    return sent;
  }

  /// Ask [nodeId] to connect, with a short intro. Only over a direct link,
  /// only to someone this phone may ask (see [NearbyContacts.canRequest]).
  Future<RequestSend> requestTo(String nodeId, String name, String text) async {
    final t = cleanText(text);
    if (t.isEmpty) return RequestSend.empty;
    if (t.runes.length > requestMaxChars) return RequestSend.tooLong;
    if (MeshBlocks.instance.isBlocked(nodeId)) return RequestSend.notAllowed;
    if (_requesting.contains(nodeId) ||
        !contacts.canRequest(nodeId, DateTime.now())) {
      return RequestSend.tooSoon;
    }
    final link = _directLink(nodeId);
    if (link == null) return RequestSend.notInRange;
    _requesting.add(nodeId);
    try {
      // The accept has to name this id, so it answers this request only.
      final id = _newId();
      final ok = await _sendSealed(
          link, _pktControl, jsonEncode({'k': 'req', 'id': id, 'text': t}));
      if (!ok) return RequestSend.notInRange;
      await contacts.markRequested(nodeId, name, t, id: id);
    } finally {
      _requesting.remove(nodeId);
    }
    _log('request → $nodeId'); // never the text
    _publishNearby();
    return RequestSend.sent;
  }

  /// Accept [nodeId]'s request: they become a connection, their intro opens
  /// the conversation, and the accept goes to them now or when next in range.
  Future<MeshConversation?> acceptRequest(String nodeId) async {
    final r = await contacts.accept(nodeId);
    if (r == null) return null;
    final c = conversationFor(nodeId, nameHint: r.name);
    await c.loading;
    final m = ChatMessage(r.id.isEmpty ? _newId() : r.id, r.text, false, r.at);
    if (c.add(m)) await _save(c, m);
    // The accept first, then anything already typed to them.
    await _flushPending();
    _publishNearby();
    return c;
  }

  /// Decline silently; see [NearbyContacts.decline].
  Future<void> declineRequest(String nodeId) => contacts.decline(nodeId);

  /// Deliver queued accepts to whoever is linked now.
  Future<void> _sendAccepts() async {
    for (final e in contacts.acceptsToSend.entries) {
      if (MeshBlocks.instance.isBlocked(e.key)) continue;
      final link = _directLink(e.key);
      if (link == null) continue;
      if (await _sendSealed(
          link, _pktControl, jsonEncode({'k': 'acc', 'id': e.value}))) {
        await contacts.acceptSent(e.key);
      }
    }
  }

  /// Hand [m] to the mesh. True if it left this phone.
  Future<bool> _deliver(MeshConversation c, ChatMessage m) async {
    // Not before our accept has reached them: until it lands, their phone
    // takes anything from us for a stranger's message.
    if (!active.value ||
        !_mode.links ||
        MeshBlocks.instance.isBlocked(c.nodeId) ||
        !contacts.isConnection(c.nodeId) ||
        contacts.owesAccept(c.nodeId)) {
      return false;
    }
    final direct = _directLink(c.nodeId);
    if (direct != null && await _sendSealed(direct, _pktMessage, m.text)) {
      await _markSent(c, m.id);
      return true;
    }
    // No direct link, or its write just failed (and dropped it): route it —
    // but only to someone heard on the mesh lately. Flooding to whoever is
    // linked would count as "sent" for a person who has walked off, and the
    // message would die at its last hop with nothing left to say it never
    // arrived. It stays pending and goes when they are heard again.
    final pub = _pubKeys[c.nodeId];
    if (pub == null || _reachOf(c.nodeId) != MeshReach.relayed) return false;
    final key = await _keys.sessionKey(pub);
    final blob = await MeshCrypto.seal(key, m.text);
    _markSeen(m.id);
    final reached = await _forwardAddressed({
      'id': m.id,
      'ttl': _broadcastTtl,
      'from': _myNodeId,
      'to': c.nodeId,
      'blob': base64Encode(blob),
    });
    if (reached == 0) return false;
    _log('routed → ${c.nodeId}');
    await _markSent(c, m.id);
    return true;
  }

  Future<void> _markSent(MeshConversation c, String id) async {
    if (!c.markSent(id)) return;
    try {
      await _history.markMeshMessageSent(c.nodeId, id);
    } catch (_) {/* the next load re-queues it; a second send is deduped */}
  }

  /// Try every pending message again, oldest first per person. Runs after a
  /// handshake, after learning someone's key, and after Bluetooth comes back.
  Future<void> _flushPending() {
    if (_flushing != null) {
      _flushAgain = true;
      return _flushing!;
    }
    return _flushing = _runFlush().whenComplete(() => _flushing = null);
  }

  Future<void> _runFlush() async {
    do {
      _flushAgain = false;
      if (!active.value) return;
      await _sendAccepts();
      for (final c in _conversations.values.toList()) {
        await c.loading;
        for (final m in c.pending) {
          // Stop at the first that cannot go, so they arrive in order.
          if (!await _deliver(c, m)) break;
        }
      }
    } while (_flushAgain);
  }

  /// A message from [nodeId] arrived, by whichever route. The one gate every
  /// message passes: a connection's is delivered; a stranger's becomes a
  /// request (a phone on an older build sends its first words as a plain
  /// message); everything else is dropped without a trace.
  Future<void> _receive(String nodeId, String nameHint, ChatMessage m) async {
    final text = cleanText(m.text);
    if (text.isEmpty) return;
    switch (inboundFor(
        mode: _mode,
        isConnection: contacts.isConnection(nodeId),
        isBlocked: MeshBlocks.instance.isBlocked(nodeId))) {
      case InboundVerdict.drop:
        return;
      case InboundVerdict.request:
        await contacts.addRequest(
            node: nodeId, name: nameHint, text: text, id: m.id,
            now: DateTime.now());
        return;
      case InboundVerdict.deliver:
        final c = conversationFor(nodeId, nameHint: nameHint);
        await c.loading;
        final clean = ChatMessage(m.id, text, m.mine, m.at, pending: m.pending);
        if (!c.add(clean)) return; // already have it
        await _save(c, clean);
    }
  }

  /// A request or an accept, over a link.
  Future<void> _onControl(MeshLink link, Map<String, dynamic> j) async {
    final node = link.peerNodeId;
    if (node == null || MeshBlocks.instance.isBlocked(node)) return;
    final kind = j['k'];
    if (kind == 'req') {
      final id = j['id'] as String? ?? _newId();
      final text = cleanText(j['text'] as String? ?? '');
      if (contacts.isConnection(node)) {
        // Already connected (they lost their list in a reinstall): their
        // words are a message, and the accept tells their phone again.
        await _receive(node, link.name, ChatMessage(id, text, false, DateTime.now()));
        await _sendSealed(
            link, _pktControl, jsonEncode({'k': 'acc', 'id': id}));
        return;
      }
      if (inboundFor(
              mode: _mode, isConnection: false, isBlocked: false) !=
          InboundVerdict.request) {
        return;
      }
      await contacts.addRequest(
          node: node,
          name: link.name.isEmpty ? 'Traveller' : link.name,
          text: text,
          id: id,
          now: DateTime.now());
    } else if (kind == 'acc') {
      final sent = await contacts.onAccepted(node, link.name,
          requestId: j['id'] as String? ?? '');
      if (sent == null) return; // an accept nobody asked for
      final c = conversationFor(node, nameHint: sent.name);
      await c.loading;
      final m = ChatMessage(_newId(), sent.text, true, sent.at);
      if (c.add(m)) await _save(c, m);
      _publishNearby();
      unawaited(_flushPending());
    }
  }

  // ── Broadcast, routing + relay (Phase 2 mesh) ────────────────────────────────
  /// Announce our identity so the mesh learns how to address + encrypt to us —
  /// and, via the link it arrives on, how to *route* to us. Carries a
  /// monotonic sequence so peers can tell a fresh route from a stale one.
  Future<void> _announce() async {
    // Only a Discoverable phone tells the mesh it is here. A Trusted one is
    // found by its connections through their own links, and an Invisible one
    // by nobody.
    if (!active.value || _myNodeId.isEmpty || !_mode.sharesName) return;
    await _floodPacket(_pktAnnounce, {
      'id': _newId(),
      'ttl': _broadcastTtl,
      'node': _myNodeId,
      'name': _myName,
      'seq': await _nextAnnounceSeq(),
      'pub': base64Encode(_myPub ?? await _keys.publicKey()),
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
  /// is sealed with that link's session key. Returns how many links took it.
  Future<int> _floodPacket(int type, Map<String, dynamic> json,
      {String? exclude}) async {
    final payload = jsonEncode(json);
    var reached = 0;
    for (final link in _links.values.toList()) {
      if (link.id == exclude) continue;
      if (await _sendSealed(link, type, payload)) reached++;
    }
    return reached;
  }

  /// Seal one already-encoded payload for a single link and send it.
  Future<bool> _sendSealed(MeshLink link, int type, String payload) async {
    if (!link.ready || link.key == null) return false;
    final sealed = await MeshCrypto.seal(link.key!, payload);
    final pkt = Uint8List(1 + sealed.length)
      ..[0] = type
      ..setRange(1, 1 + sealed.length, sealed);
    return _sendPacket(link, pkt);
  }

  /// Route an addressed packet toward its target: unicast on the next-hop link
  /// from the routing table if we have a live one, else fall back to flooding.
  /// Delivery never depends on the route being right — a wrong/missing route
  /// just floods, exactly like before directed routing existed.
  Future<int> _forwardAddressed(Map<String, dynamic> j,
      {String? exclude}) async {
    final dest = j['to'] as String;
    final via = _routes.nextHop(dest);
    if (via != null && via != exclude) {
      final link = _links[via];
      if (link != null &&
          await _sendSealed(link, _pktAddressed, jsonEncode(j))) {
        _log('unicast → $dest via $via');
        return 1;
      }
    }
    _log('no route → flooding $dest');
    return _floodPacket(_pktAddressed, j, exclude: exclude);
  }

  String _newId() => List.generate(
      8, (_) => _rng.nextInt(256).toRadixString(16).padLeft(2, '0')).join();

  void _markSeen(String id) {
    _seen.add(id);
    _seenOrder.add(id);
    if (_seenOrder.length > 300) _seen.remove(_seenOrder.removeFirst());
  }

  // ── Blocking + reporting ─────────────────────────────────────────────────────
  /// Block a person on the mesh: they leave every list, their traffic stops
  /// being shown, and any open conversation with them is closed. Enforced
  /// entirely on-device, so it works with no internet — see [MeshBlocks].
  ///
  /// Their direct links go too, and the scan id behind one this phone opened
  /// is not linked to again for a while: a link open to them would keep
  /// telling them this phone is here. (Packets routed through other phones
  /// still pass; relaying goes entirely in the next protocol.)
  Future<void> blockPerson(String nodeId, String name) async {
    if (nodeId.isEmpty) return;
    await MeshBlocks.instance.block(nodeId, name);
    await contacts.forgetRequests(nodeId);
    for (final l in _links.values.where((l) => l.peerNodeId == nodeId).toList()) {
      if (l.weInitiated) _shunned[l.id.substring(2)] = DateTime.now();
      _dropLink(l.id, disconnect: l.weInitiated);
    }
    _heard.remove(nodeId);
    _conversations.remove(nodeId);
    _log('blocked $nodeId');
    _publishNearby();
    await _refreshThreads();
  }

  /// Undo a block. Their next announce or handshake lists them again.
  Future<void> unblockPerson(String nodeId) async {
    await MeshBlocks.instance.unblock(nodeId);
    _log('unblocked $nodeId');
    _publishNearby();
    await _refreshThreads();
  }

  // ── Durable history ──────────────────────────────────────────────────────────
  /// Load saved conversations (call on open, even before enabling Bluetooth),
  /// and bring back any message a previous session left waiting to send.
  Future<void> loadThreads() async {
    final account = _accountEpoch;
    await contacts.seedOnce(_talkedBothWays);
    if (account != _accountEpoch) return;
    await _refreshThreads();
    try {
      final pending = await _history.meshPendingNodes();
      if (account != _accountEpoch) return;
      for (final node in pending) {
        conversationFor(node);
      }
    } catch (_) {/* nothing re-queued; each conversation still loads it */}
  }

  /// Everyone this phone has messages both to and from, with the name on
  /// their thread: people who were already talking before requests existed.
  Future<List<(String, String)>> _talkedBothWays() async {
    final out = <(String, String)>[];
    for (final r in await _history.meshThreads()) {
      final node = r['peer_node'] as String?;
      if (node == null) continue;
      final rows = await _history.meshHistory(node);
      final mine = rows.any((m) => (m['mine'] as int? ?? 0) == 1);
      final theirs = rows.any((m) => (m['mine'] as int? ?? 0) != 1);
      if (mine && theirs) {
        out.add((node, (r['peer_name'] as String?) ?? 'Traveller'));
      }
    }
    return out;
  }

  Future<void> _refreshThreads() async {
    final account = _accountEpoch;
    final List<Map<String, dynamic>> rows;
    try {
      rows = await _history.meshThreads();
    } catch (_) {
      return;
    }
    // Read for the account that signed out meanwhile.
    if (account != _accountEpoch) return;
    recentThreads.value = [
      for (final r in rows)
        if (!MeshBlocks.instance.isBlocked(r['peer_node'] as String?))
          MeshThread(
            r['peer_node'] as String,
            // The name they go by now, if we know it, over the one on their
            // last saved message.
            _conversations[r['peer_node']]?.name.value ??
                _heard[r['peer_node']]?.name ??
                (r['peer_name'] as String?) ??
                'Traveller',
            (r['last_text'] as String?) ?? '',
            (r['last_at'] as String?) ?? '',
          ),
    ];
  }

  String? _threadName(String nodeId) {
    for (final t in recentThreads.value) {
      if (t.nodeId == nodeId) return t.name;
    }
    return null;
  }

  Future<void> _loadHistory(MeshConversation c) async {
    try {
      final rows = await _history.meshHistory(c.nodeId);
      c.mergeHistory([
        for (final r in rows)
          ChatMessage(
            (r['msg_id'] as String?) ?? 'legacy-${r['id']}',
            (r['text'] as String?) ?? '',
            (r['mine'] as int? ?? 0) == 1,
            DateTime.tryParse(r['at'] as String? ?? '') ??
                DateTime.fromMillisecondsSinceEpoch(0),
            pending: (r['pending'] as int? ?? 0) == 1,
          ),
      ]);
    } catch (_) {/* no history is still a conversation */}
    if (c.pending.isNotEmpty) scheduleMicrotask(() => _flushPending());
  }

  Future<void> _save(MeshConversation c, ChatMessage m) async {
    try {
      await _history.saveMeshMessage(
        peerNode: c.nodeId,
        peerName: c.name.value,
        msgId: m.id,
        text: m.text,
        mine: m.mine,
        at: m.at.toIso8601String(),
        pending: m.pending,
      );
    } catch (_) {/* still shown; it just won't survive a restart */}
    unawaited(_refreshThreads());
  }

  void _log(String line) {
    final ts = DateTime.now().toIso8601String().substring(11, 19);
    final list = [...log.value, '$ts  $line'];
    if (list.length > 200) list.removeRange(0, list.length - 200);
    log.value = list;
  }

  // ── Sending packets ──────────────────────────────────────────────────────────
  Future<Uint8List> _handshakeBytes() async {
    final pub = _myPub ?? await _keys.publicKey();
    // The nickname only while Discoverable; otherwise an empty name, which
    // tells the other phone this is someone keeping to their connections.
    final nameBytes = utf8.encode(_mode.sharesName ? _myName : '');
    final b = BytesBuilder()
      ..addByte(_pktHandshake)
      ..addByte(nameBytes.length)
      ..add(nameBytes)
      ..add(pub);
    return b.toBytes();
  }

  /// Send a packet on a link, fragmenting it to fit the link's MTU. A failed
  /// write means the link is gone: it is dropped, and false lets the caller
  /// try another way.
  Future<bool> _sendPacket(MeshLink link, Uint8List bytes) async {
    if (!identical(_links[link.id], link)) return false;
    final available = await _io.payloadFor(link);
    final fragData = (available - MeshFrames.headerLen).clamp(16, 500);
    for (final frame in MeshFrames.split(bytes, fragData, _nextSeq())) {
      if (!await _io.writeFrame(link, frame)) {
        _dropLink(link.id, disconnect: true);
        return false;
      }
    }
    return true;
  }

  int _nextSeq() => _txSeq = (_txSeq + 1) & 0xFFFF;

  // ── Receiving ────────────────────────────────────────────────────────────────
  // As central: the peer notified us on a link we opened.
  void _onLinkFrame(String linkId, Uint8List frame) {
    final link = _links[linkId];
    if (link != null) _onFrame(link, frame);
  }

  // As peripheral: a central wrote to us (maybe a new link).
  void _onInbound(String linkId, Object central, Uint8List frame) {
    if (!active.value) return;
    final link = _links[linkId] ??=
        MeshLink(linkId, 'Nearby traveller', false, central);
    link.handle = central;
    _onFrame(link, frame);
  }

  /// Reassemble fragments, then queue the complete packet on its link.
  void _onFrame(MeshLink link, Uint8List frame) {
    if (frame.length < MeshFrames.headerLen) return;
    final seq = MeshFrames.seqOf(frame);
    final idx = MeshFrames.indexOf(frame);
    final count = MeshFrames.countOf(frame);
    final data = MeshFrames.dataOf(frame);
    if (count <= 1) {
      _queuePacket(link, data);
      return;
    }
    final key = '${link.id}:$seq';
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
      _queuePacket(link, b.toBytes());
    }
  }

  void _queuePacket(MeshLink link, Uint8List data) {
    link.inbox = link.inbox.then((_) async {
      if (!identical(_links[link.id], link)) return; // dropped meanwhile
      try {
        await _handlePacket(link, data);
      } catch (_) {/* malformed or undecryptable — ignore */}
    });
  }

  Future<void> _handlePacket(MeshLink link, Uint8List data) async {
    if (data.isEmpty) return;
    final type = data[0];
    final payload = Uint8List.sublistView(data, 1);
    if (type != _pktHandshake && !link.ready) {
      // A link opened to us that never handshook: the other phone thinks it
      // is still on an older connection (our app restarted, or a late
      // disconnect event dropped the live record). Without its key nothing
      // on it can be read, and it will never send its handshake again, so
      // close it; it reconnects and handshakes afresh.
      if (!link.weInitiated) _dropLink(link.id, disconnect: true);
      return;
    }
    if (type == _pktHandshake) {
      await _onHandshake(link, payload);
    } else if (type == _pktMessage) {
      final node = link.peerNodeId;
      // Blocked: drop it unread and unsaved. They get no error, so a block is
      // not detectable from the other side.
      if (link.key == null || node == null) return;
      if (MeshBlocks.instance.isBlocked(node)) return;
      final text = await MeshCrypto.open(link.key!, payload);
      // A direct message carries no id on the wire, so it gets a local one.
      await _receive(
          node, link.name, ChatMessage(_newId(), text, false, DateTime.now()));
    } else if (type == _pktControl && link.key != null) {
      final j = jsonDecode(await MeshCrypto.open(link.key!, payload));
      if (j is Map<String, dynamic>) await _onControl(link, j);
    } else if ((type == _pktAddressed || type == _pktAnnounce) &&
        link.key != null) {
      // A flooded broadcast (type 2, from an older build) is neither shown
      // nor relayed: open broadcast to strangers is gone.
      // Flooded packet: open the link seal, then dedup / deliver / relay.
      final j = jsonDecode(await MeshCrypto.open(link.key!, payload))
          as Map<String, dynamic>;
      await _handleFlood(type, j, link.id);
    }
  }

  /// [nameLen][name][pubkey]. The handshake names the person behind the link,
  /// so it also teaches us their key (routed messages need it) and puts them
  /// in "Nearby now" at once rather than at their next announce.
  Future<void> _onHandshake(MeshLink link, Uint8List payload) async {
    final nameLen = payload[0];
    final name =
        cleanName(utf8.decode(payload.sublist(1, 1 + nameLen), allowMalformed: true));
    final pub = Uint8List.fromList(payload.sublist(1 + nameLen));
    final node = await _keys.nodeIdFor(pub);
    if (MeshBlocks.instance.isBlocked(node) || !_mode.links) {
      // Unanswered: a blocked phone, or this phone being Invisible, gets
      // neither our key nor our name -- and a blocked phone we linked to is
      // not linked to again for a while.
      if (link.weInitiated && MeshBlocks.instance.isBlocked(node)) {
        _shunned[link.id.substring(2)] = DateTime.now();
      }
      _dropLink(link.id, disconnect: link.weInitiated);
      return;
    }
    // A connection is shown under the name it was accepted under, never the
    // one in this handshake. The handshake is unauthenticated and their public
    // key is not secret, so anyone could present it with a name of their own
    // -- and a rename saved from it would follow the real person for good.
    final known = contacts.connections.value[node]?.name;
    final shown = known ?? name;
    link.name = shown;
    link.key = await _keys.sessionKey(pub);
    link.peerNodeId = node;
    link.ready = true;
    _pubKeys[node] = pub;
    _heard[node] = HeardPerson(shown, DateTime.now(), 0);
    if (shown.isNotEmpty) _conversations[node]?.name.value = shown;
    // They opened this link: answer so they can derive the key too. A link we
    // opened already carried ours, and answering on it would ping-pong.
    if (!link.weInitiated) await _sendPacket(link, await _handshakeBytes());
    if (!link.handshake.isCompleted) link.handshake.complete(node);
    _publishNearby();
    unawaited(_flushPending());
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

    if (type == _pktAnnounce) {
      final node = j['node'] as String;
      final pub = base64Decode(j['pub'] as String);
      // An announce teaches routes and keys, so it has to be who it says it
      // is: a node id is the hash of its key. A forged one is dropped and not
      // relayed, or anyone could take over someone else's messages.
      if (await _keys.nodeIdFor(pub) != node) return;
      if (node != _myNodeId) {
        final hops = _broadcastTtl - ttl; // 0 = heard undecremented = adjacent
        // Learn the route even for a blocked node — this device still relays
        // their traffic on behalf of everyone else, and that needs a next hop.
        final seq = j['seq'] as int? ?? 0;
        if (_routes.observe(node, seq, hops, fromLinkId, DateTime.now())) {
          _log('route: $node via $fromLinkId (${hops}h)');
        }
        // But a blocked node is never listed, so they cannot appear in
        // "Nearby now" or be opened as a chat.
        if (!blocks.isBlocked(node)) {
          final learned = !_pubKeys.containsKey(node);
          final name = cleanName(j['name'] as String? ?? '');
          _pubKeys[node] = pub;
          _heard[node] = HeardPerson(name, DateTime.now(), hops);
          _conversations[node]?.name.value = name;
          _publishNearby();
          // A new key, or someone with messages waiting who is back in reach.
          if (learned || (_conversations[node]?.pending.isNotEmpty ?? false)) {
            unawaited(_flushPending());
          }
        }
      }
    } else if (type == _pktAddressed) {
      if (j['to'] as String == _myNodeId) {
        relay = false; // it's for us — deliver, don't forward further
        final from = j['from'] as String;
        final pub = _pubKeys[from];
        if (pub != null && !blocks.isBlocked(from)) {
          try {
            final key = await _keys.sessionKey(pub);
            final text =
                await MeshCrypto.open(key, base64Decode(j['blob'] as String));
            await _receive(from, _heard[from]?.name ?? 'Traveller',
                ChatMessage(id, text, false, DateTime.now()));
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

  // ── Test hooks ───────────────────────────────────────────────────────────────
  // Drive the service without a radio. Each one enters through the same
  // method a radio event would.

  /// Switch on as [name] with no permissions, radio, timers or battery.
  @visibleForTesting
  Future<void> debugStart(String name) async {
    _myName = name;
    await MeshBlocks.instance.load();
    await _loadIdentity();
    enabled.value = true;
    active.value = true;
    _radioMode = _mode;
    contacts.mode.removeListener(_onModeChanged);
    contacts.mode.addListener(_onModeChanged);
    status.value = 'On — visible to nearby GoYo travellers';
  }

  /// A phone advertising as [name] was scanned, and we link to it.
  @visibleForTesting
  Future<MeshLink?> debugLinkUp(String scanId, {String name = 'Nearby traveller'}) {
    _onDiscovered(scanId, name, -60, scanId);
    return _ensureLink(scanId);
  }

  /// A frame arrives on [linkId] (`p:` ids open a link, as a write to us does).
  @visibleForTesting
  void debugFrameIn(String linkId, Uint8List frame) => linkId.startsWith('p:')
      ? _onInbound(linkId, linkId, frame)
      : _onLinkFrame(linkId, frame);

  @visibleForTesting
  void debugLinkDown(String linkId) => _dropLink(linkId);

  @visibleForTesting
  void debugAdapter(
          BluetoothLowEnergyState central, BluetoothLowEnergyState peripheral) =>
      _onAdapter(central, peripheral);

  @visibleForTesting
  Future<void> debugAnnounce() => _announce();

  /// Hand a raw announce to the flood handler, as if it arrived on [linkId].
  @visibleForTesting
  Future<void> debugFlood(int type, Map<String, dynamic> j, String linkId) =>
      _handleFlood(type, j, linkId);

  /// Let every queued packet and pending send finish.
  @visibleForTesting
  Future<void> debugIdle() async {
    await Future.wait([for (final l in _links.values.toList()) l.inbox]);
    await (_flushing ?? Future<void>.value());
  }

  @visibleForTesting
  MeshConversation? debugConversation(String nodeId) => _conversations[nodeId];

  /// Send a raw control packet (a request or accept) over a direct link --
  /// for testing what an unsolicited one does.
  @visibleForTesting
  Future<bool> debugControl(String nodeId, Map<String, dynamic> j) async {
    final link = _directLink(nodeId);
    return link != null && await _sendSealed(link, _pktControl, jsonEncode(j));
  }

  @visibleForTesting
  Iterable<String> get debugLinkIds => _links.keys;

  @visibleForTesting
  String get debugNodeId => _myNodeId;
}
