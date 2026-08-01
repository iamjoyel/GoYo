import 'dart:async';

import 'package:bluetooth_low_energy/bluetooth_low_energy.dart';
import 'package:flutter/foundation.dart';
import 'package:permission_handler/permission_handler.dart';

/// A GoYo device seen nearby over Bluetooth (Phase 1a: presence only — no
/// messaging yet; that's Phase 1b).
class NearbyPeer {
  final String id; // the peer's BLE UUID
  final String name;
  final int rssi; // signal strength; higher (closer to 0) = nearer
  final DateTime seen;
  NearbyPeer(this.id, this.name, this.rssi, this.seen);

  /// A rough closeness label from RSSI.
  String get proximity {
    if (rssi >= -60) return 'Very close';
    if (rssi >= -75) return 'Nearby';
    return 'In range';
  }
}

/// Phase 1a of the offline BLE "mesh": on enable it **requests Bluetooth
/// permission**, then advertises this phone and scans for other GoYo phones in
/// range — with no internet. Messaging (GATT exchange), end-to-end encryption
/// and multi-hop relay are the next phases; this proves the radio + discovery.
class MeshService {
  MeshService._();
  static final MeshService instance = MeshService._();

  /// A fixed GoYo service UUID so we only surface other GoYo users, not every
  /// Bluetooth device around.
  static final UUID _serviceUuid =
      UUID.fromString('8f2a5b10-9c3d-4e6f-b1a2-7c8d9e0f1a2b');

  final CentralManager _central = CentralManager();
  final PeripheralManager _peripheral = PeripheralManager();

  /// Whether offline nearby mode is currently running.
  final ValueNotifier<bool> enabled = ValueNotifier(false);

  /// Human-readable status for the UI.
  final ValueNotifier<String> status = ValueNotifier('Off');

  /// The nearby GoYo devices, closest first.
  final ValueNotifier<List<NearbyPeer>> peers = ValueNotifier(const []);

  StreamSubscription<DiscoveredEventArgs>? _discoverSub;
  final Map<String, NearbyPeer> _peers = {};
  Timer? _pruneTimer;

  /// Turn the mode on. Always asks for Bluetooth permission first (per design).
  /// Returns true once advertising + scanning are running.
  Future<bool> enable(String displayName) async {
    final name = displayName.trim().isEmpty ? 'GoYo traveller' : displayName.trim();

    // 1) Always request Bluetooth permission when the user enables this.
    final results = await [
      Permission.bluetoothScan,
      Permission.bluetoothAdvertise,
      Permission.bluetoothConnect,
    ].request();
    final granted = results.values.every((s) => s.isGranted);
    if (!granted) {
      final permanentlyDenied =
          results.values.any((s) => s.isPermanentlyDenied);
      status.value = permanentlyDenied
          ? 'Bluetooth blocked — enable it in Settings'
          : 'Bluetooth permission is needed';
      return false;
    }

    // 2) Authorise the BLE managers and check the radio is on.
    try {
      await _central.authorize();
      await _peripheral.authorize();
    } catch (_) {}
    if (_central.state != BluetoothLowEnergyState.poweredOn) {
      status.value = 'Turn on Bluetooth to continue';
      return false;
    }

    // 3) Advertise this phone + scan for GoYo peers.
    try {
      await _peripheral.startAdvertising(
        Advertisement(name: name, serviceUUIDs: [_serviceUuid]),
      );
      await _discoverSub?.cancel();
      _discoverSub = _central.discovered.listen(_onDiscovered);
      await _central.startDiscovery(serviceUUIDs: [_serviceUuid]);
      _pruneTimer?.cancel();
      _pruneTimer =
          Timer.periodic(const Duration(seconds: 5), (_) => _prune());
      enabled.value = true;
      status.value = 'On — visible to nearby GoYo travellers';
      return true;
    } catch (_) {
      status.value = "Couldn't start Bluetooth";
      await disable();
      return false;
    }
  }

  /// Turn the mode off and stop the radio.
  Future<void> disable() async {
    try {
      await _central.stopDiscovery();
    } catch (_) {}
    try {
      await _peripheral.stopAdvertising();
    } catch (_) {}
    await _discoverSub?.cancel();
    _discoverSub = null;
    _pruneTimer?.cancel();
    _pruneTimer = null;
    _peers.clear();
    peers.value = const [];
    enabled.value = false;
    status.value = 'Off';
  }

  /// Open the OS app settings (used when Bluetooth permission was blocked).
  Future<void> openSettings() => openAppSettings();

  void _onDiscovered(DiscoveredEventArgs e) {
    final name = e.advertisement.name;
    if (name == null || name.isEmpty) return;
    final id = e.peripheral.uuid.toString();
    _peers[id] = NearbyPeer(id, name, e.rssi, DateTime.now());
    _publish();
  }

  // Drop peers we haven't heard from recently (they walked out of range).
  void _prune() {
    final cutoff = DateTime.now().subtract(const Duration(seconds: 15));
    final before = _peers.length;
    _peers.removeWhere((_, p) => p.seen.isBefore(cutoff));
    if (_peers.length != before) _publish();
  }

  void _publish() {
    final list = _peers.values.toList()
      ..sort((a, b) => b.rssi.compareTo(a.rssi));
    peers.value = list;
  }
}
