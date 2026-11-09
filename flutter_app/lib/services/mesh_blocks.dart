import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// The block list for Offline Nearby (the BLE mesh).
///
/// Connect blocks live on the server, but the mesh has no server in the loop —
/// packets travel phone-to-phone and may never touch the internet at all. So a
/// mesh block has to be enforced entirely on-device, and it has to work with
/// the radio on and the network off. That is what this is: a small persistent
/// set of blocked node ids, loaded before the radio starts and consulted on
/// every inbound packet.
///
/// Blocking hides someone from YOU: they vanish from the people list, their
/// broadcasts stop appearing, their 1:1 messages are dropped unread, and any
/// open chat with them closes. It deliberately does NOT stop this device
/// relaying their traffic onward — a block is a personal boundary, and refusing
/// to relay would quietly degrade the mesh for every third party in range.
///
/// Node ids are stable across restarts (`MeshCrypto` persists the identity
/// seed), so a block survives the blocked person going out of range and coming
/// back — and survives an app restart on either side.
class MeshBlocks {
  MeshBlocks._();
  static final MeshBlocks instance = MeshBlocks._();

  static const _prefsKey = 'mesh_blocked_nodes';

  /// nodeId → the display name they had when blocked (for the unblock list).
  final Map<String, String> _blocked = {};
  bool _loaded = false;

  /// Blocked people, newest first, for the "Blocked" screen.
  final ValueNotifier<List<MeshBlockedPerson>> blocked = ValueNotifier(const []);

  /// Load from disk. Called before the radio starts so the first packet to
  /// arrive is already filtered.
  Future<void> load() async {
    if (_loaded) return;
    final generation = _generation;
    try {
      final prefs = await SharedPreferences.getInstance();
      // Signed out while waiting: the next load reads the next account's.
      if (generation != _generation) return;
      final raw = prefs.getString(_prefsKey);
      if (raw != null) {
        final decoded = jsonDecode(raw) as Map<String, dynamic>;
        _blocked
          ..clear()
          ..addAll(decoded.map((k, v) => MapEntry(k, v.toString())));
      }
    } catch (_) {/* unreadable prefs — start with an empty list */}
    _loaded = true;
    _publish();
  }

  /// Synchronous so it can sit in the hot packet path without awaiting.
  /// Safe before [load] completes: it simply reports "not blocked", and the
  /// radio is not started until the list is loaded.
  bool isBlocked(String? nodeId) =>
      nodeId != null && nodeId.isNotEmpty && _blocked.containsKey(nodeId);

  bool get isEmpty => _blocked.isEmpty;
  int get count => _blocked.length;

  Future<void> block(String nodeId, String name) async {
    if (nodeId.isEmpty) return;
    _blocked[nodeId] = name.trim().isEmpty ? 'Traveller' : name.trim();
    await _persist();
    _publish();
  }

  Future<void> unblock(String nodeId) async {
    if (_blocked.remove(nodeId) == null) return;
    await _persist();
    _publish();
  }

  Future<void> _persist() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(_prefsKey, jsonEncode(_blocked));
    } catch (_) {/* best effort; the in-memory list still applies this run */}
  }

  /// Sign-out: forget the account's blocks held in memory, so the next
  /// [load] reads the next account's prefs instead of keeping these (and
  /// writing them into its prefs on the next block).
  void forgetAccount() {
    _generation++;
    resetForTest();
  }

  /// Bumped by [forgetAccount], so a load in flight stops short.
  int _generation = 0;

  /// Drop the in-memory state so the next [load] genuinely re-reads disk —
  /// the only way to exercise the "block survives a restart" guarantee without
  /// a second process.
  @visibleForTesting
  void resetForTest() {
    _blocked.clear();
    _loaded = false;
    _publish();
  }

  void _publish() {
    blocked.value = _blocked.entries
        .map((e) => MeshBlockedPerson(e.key, e.value))
        .toList()
        .reversed
        .toList();
  }
}

class MeshBlockedPerson {
  final String nodeId;
  final String name;
  const MeshBlockedPerson(this.nodeId, this.name);
}
