import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'nearby_rules.dart';

/// Who this phone knows on Offline Nearby, and how visible it chooses to be.
///
/// Everything here lives on the phone, because Nearby works with no internet:
/// the accepted connections, the requests waiting either way, the people
/// declined (and when), and the purely personal hide and mute lists. Blocks
/// stay in [MeshBlocks]; this store never decides a block.
///
/// A person is their node id (see [MeshConversation]), never a Bluetooth id
/// and never a nickname, which anyone can copy.
class NearbyContacts {
  NearbyContacts._(this._key, this._modeKey);
  static final NearbyContacts instance =
      NearbyContacts._('nearby_contacts_v1', 'nearby_mode');

  /// A separate store, for tests that run several phones in one process.
  @visibleForTesting
  factory NearbyContacts.forTest(String name) =>
      NearbyContacts._('nearby_contacts_test_$name', 'nearby_mode_test_$name');

  final String _key;
  final String _modeKey;

  /// Invisible until the traveller says otherwise.
  final ValueNotifier<NearbyMode> mode = ValueNotifier(NearbyMode.invisible);

  /// When Discoverable was switched on; it falls back to Trusted after
  /// [discoverableFor].
  DateTime? discoverableSince;

  final ValueNotifier<Map<String, NearbyConnection>> connections =
      ValueNotifier(const {});
  final ValueNotifier<List<NearbyRequest>> incoming = ValueNotifier(const []);
  final ValueNotifier<Map<String, SentRequest>> outgoing =
      ValueNotifier(const {});
  final ValueNotifier<Set<String>> hidden = ValueNotifier(const {});
  final ValueNotifier<Set<String>> muted = ValueNotifier(const {});

  /// node id → when we declined them. A decline holds for [declineHolds].
  final Map<String, DateTime> _declined = {};

  /// Accepts not yet delivered: the accept signal goes when a link to that
  /// person next exists.
  final Set<String> _acceptsToSend = {};

  /// When requests arrived lately, for the per-window limit. Memory only: a
  /// restart forgetting it costs at most one window's worth.
  final List<DateTime> _recentArrivals = [];

  bool _loaded = false;

  bool isConnection(String? node) =>
      node != null && connections.value.containsKey(node);
  bool isHidden(String node) => hidden.value.contains(node);
  bool isMuted(String node) => muted.value.contains(node);
  NearbyRequest? requestFrom(String node) {
    for (final r in incoming.value) {
      if (r.nodeId == node) return r;
    }
    return null;
  }

  Set<String> get acceptsToSend => {..._acceptsToSend};

  Future<void> load() async {
    if (_loaded) return;
    try {
      final prefs = await SharedPreferences.getInstance();
      final m = prefs.getString(_modeKey);
      // Discoverable is never brought back by a restart: it is a choice for
      // the next hour, not a setting. It comes back as Trusted.
      mode.value = switch (m) {
        'trusted' || 'discoverable' => NearbyMode.trusted,
        _ => NearbyMode.invisible,
      };
      final raw = prefs.getString(_key);
      if (raw != null) _decode(jsonDecode(raw) as Map<String, dynamic>);
    } catch (_) {/* unreadable: start empty, Invisible */}
    _loaded = true;
    expireOld(DateTime.now());
  }

  void _decode(Map<String, dynamic> j) {
    connections.value = {
      for (final e in (j['connections'] as Map<String, dynamic>? ?? {}).entries)
        e.key: NearbyConnection.fromJson(e.key, e.value as Map<String, dynamic>),
    };
    incoming.value = [
      for (final r in (j['incoming'] as List? ?? const []))
        NearbyRequest.fromJson(r as Map<String, dynamic>),
    ];
    outgoing.value = {
      for (final e in (j['outgoing'] as Map<String, dynamic>? ?? {}).entries)
        e.key: SentRequest.fromJson(e.key, e.value as Map<String, dynamic>),
    };
    hidden.value = {...(j['hidden'] as List? ?? const []).cast<String>()};
    muted.value = {...(j['muted'] as List? ?? const []).cast<String>()};
    _declined
      ..clear()
      ..addAll({
        for (final e in (j['declined'] as Map<String, dynamic>? ?? {}).entries)
          e.key: DateTime.tryParse(e.value as String) ?? DateTime.now(),
      });
    _acceptsToSend
      ..clear()
      ..addAll((j['accepts_to_send'] as List? ?? const []).cast<String>());
  }

  Future<void> _persist() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(
          _key,
          jsonEncode({
            'connections': {
              for (final c in connections.value.values) c.nodeId: c.toJson(),
            },
            'incoming': [for (final r in incoming.value) r.toJson()],
            'outgoing': {
              for (final s in outgoing.value.values) s.nodeId: s.toJson(),
            },
            'hidden': hidden.value.toList(),
            'muted': muted.value.toList(),
            'declined': {
              for (final e in _declined.entries)
                e.key: e.value.toIso8601String(),
            },
            'accepts_to_send': _acceptsToSend.toList(),
          }));
    } catch (_) {/* best effort; memory still applies this run */}
  }

  // ── Mode ───────────────────────────────────────────────────────────────────
  Future<void> setMode(NearbyMode m, {DateTime? now}) async {
    discoverableSince =
        m == NearbyMode.discoverable ? (now ?? DateTime.now()) : null;
    mode.value = m;
    try {
      (await SharedPreferences.getInstance()).setString(_modeKey, m.name);
    } catch (_) {}
  }

  /// Fall back from Discoverable once its hour is up. True if it changed.
  Future<bool> tickDiscoverable(DateTime now) async {
    final since = discoverableSince;
    if (mode.value != NearbyMode.discoverable || since == null) return false;
    if (discoverableLeft(since, now) > Duration.zero) return false;
    await setMode(NearbyMode.trusted, now: now);
    return true;
  }

  // ── Requests ───────────────────────────────────────────────────────────────
  /// File a request from [node], subject to every limit in [admitRequest].
  Future<RequestDecision> addRequest({
    required String node,
    required String name,
    required String text,
    required String id,
    required DateTime now,
  }) async {
    final declinedAt = _declined[node];
    final d = admitRequest(
      text: text,
      alreadyPending: requestFrom(node) != null,
      declinedAt: declinedAt,
      pendingCount: incoming.value.length,
      recentArrivals: _recentArrivals,
      now: now,
    );
    if (d != RequestDecision.admit) return d;
    if (declinedAt != null) _declined.remove(node); // the hold has passed
    _recentArrivals
      ..add(now)
      ..removeWhere((t) => now.difference(t) > requestWindow);
    incoming.value = [
      ...incoming.value,
      NearbyRequest(node, name, text.trim(), now, id),
    ];
    await _persist();
    return d;
  }

  /// Accept [node]'s request: they become a connection, and the accept
  /// signal is queued until a link to them exists. Returns the request.
  Future<NearbyRequest?> accept(String node, {DateTime? now}) async {
    final r = requestFrom(node);
    if (r == null) return null;
    incoming.value = incoming.value.where((x) => x.nodeId != node).toList();
    connections.value = {
      ...connections.value,
      node: NearbyConnection(node, r.name, now ?? DateTime.now()),
    };
    _acceptsToSend.add(node);
    await _persist();
    return r;
  }

  /// Decline silently: the request goes, and that person cannot send another
  /// for [declineHolds]. Nothing tells them.
  Future<void> decline(String node, {DateTime? now}) async {
    incoming.value = incoming.value.where((x) => x.nodeId != node).toList();
    _declined[node] = now ?? DateTime.now();
    await _persist();
  }

  /// The accept signal reached them.
  Future<void> acceptSent(String node) async {
    if (_acceptsToSend.remove(node)) await _persist();
  }

  /// Whether this phone may send a request to [node] now.
  bool canRequest(String node, DateTime now) {
    if (isConnection(node)) return false;
    final mine = outgoing.value[node];
    if (mine != null && !mine.isExpired(now)) return false;
    final lastHour = outgoing.value.values
        .where((s) => now.difference(s.at) < const Duration(hours: 1))
        .length;
    return canSendRequest(
        lastToThem: mine?.at, sentLastHour: lastHour, now: now);
  }

  Future<void> markRequested(String node, String name, String text,
      {DateTime? now}) async {
    outgoing.value = {
      ...outgoing.value,
      node: SentRequest(node, name, text, now ?? DateTime.now()),
    };
    await _persist();
  }

  /// Their accept arrived. Counts only for a request this phone sent and
  /// that has not expired -- an "accept" nobody asked for makes nobody a
  /// connection. Returns the request it answered.
  Future<SentRequest?> onAccepted(String node, String name,
      {DateTime? now}) async {
    final at = now ?? DateTime.now();
    final mine = outgoing.value[node];
    if (mine == null || mine.isExpired(at)) return null;
    outgoing.value = {...outgoing.value}..remove(node);
    connections.value = {
      ...connections.value,
      node: NearbyConnection(node, name.isEmpty ? mine.name : name, at),
    };
    await _persist();
    return mine;
  }

  /// Drop requests either way that have lapsed. An incoming one simply goes;
  /// a sent one stays, marked expired, until replaced -- so it says "Expired"
  /// rather than vanishing, and is never resent by itself.
  void expireOld(DateTime now) {
    final keep = incoming.value.where((r) => !isExpired(r.at, now)).toList();
    if (keep.length != incoming.value.length) {
      incoming.value = keep;
      _persist();
    }
  }

  /// Make [node] a connection directly -- tests, and (later) a Connect match
  /// both sides already accepted online.
  Future<void> connect(String node, String name, {DateTime? now}) async {
    connections.value = {
      ...connections.value,
      node: NearbyConnection(node, name, now ?? DateTime.now()),
    };
    await _persist();
  }

  /// A new name for a known person (a rename on their side).
  Future<void> rename(String node, String name) async {
    final c = connections.value[node];
    if (c == null || name.isEmpty || c.name == name) return;
    connections.value = {
      ...connections.value,
      node: NearbyConnection(node, name, c.since),
    };
    await _persist();
  }

  /// Blocking removes their pending requests both ways. The connection itself
  /// is kept, so an unblock restores it.
  Future<void> forgetRequests(String node) async {
    incoming.value = incoming.value.where((x) => x.nodeId != node).toList();
    outgoing.value = {...outgoing.value}..remove(node);
    await _persist();
  }

  // ── Personal lists ─────────────────────────────────────────────────────────
  Future<void> setHidden(String node, bool on) async {
    hidden.value = on ? {...hidden.value, node} : ({...hidden.value}..remove(node));
    await _persist();
  }

  Future<void> setMuted(String node, bool on) async {
    muted.value = on ? {...muted.value, node} : ({...muted.value}..remove(node));
    await _persist();
  }

  @visibleForTesting
  void resetForTest() {
    mode.value = NearbyMode.invisible;
    discoverableSince = null;
    connections.value = const {};
    incoming.value = const [];
    outgoing.value = const {};
    hidden.value = const {};
    muted.value = const {};
    _declined.clear();
    _acceptsToSend.clear();
    _recentArrivals.clear();
    _loaded = false;
  }
}

class NearbyConnection {
  final String nodeId;
  final String name;
  final DateTime since;
  const NearbyConnection(this.nodeId, this.name, this.since);

  Map<String, dynamic> toJson() =>
      {'name': name, 'since': since.toIso8601String()};
  factory NearbyConnection.fromJson(String node, Map<String, dynamic> j) =>
      NearbyConnection(node, j['name'] as String? ?? 'Traveller',
          DateTime.tryParse(j['since'] as String? ?? '') ?? DateTime.now());
}

/// A request waiting for this phone's answer.
class NearbyRequest {
  final String nodeId;
  final String name;
  final String text;
  final DateTime at;
  final String id;
  const NearbyRequest(this.nodeId, this.name, this.text, this.at, this.id);

  Map<String, dynamic> toJson() => {
        'node': nodeId,
        'name': name,
        'text': text,
        'at': at.toIso8601String(),
        'id': id,
      };
  factory NearbyRequest.fromJson(Map<String, dynamic> j) => NearbyRequest(
        j['node'] as String,
        j['name'] as String? ?? 'Traveller',
        j['text'] as String? ?? '',
        DateTime.tryParse(j['at'] as String? ?? '') ?? DateTime.now(),
        j['id'] as String? ?? '',
      );
}

/// A request this phone sent, waiting for their answer.
class SentRequest {
  final String nodeId;
  final String name;
  final String text;
  final DateTime at;
  const SentRequest(this.nodeId, this.name, this.text, this.at);

  bool isExpired(DateTime now) => nearbyRequestExpired(at, now);

  Map<String, dynamic> toJson() =>
      {'name': name, 'text': text, 'at': at.toIso8601String()};
  factory SentRequest.fromJson(String node, Map<String, dynamic> j) =>
      SentRequest(node, j['name'] as String? ?? 'Traveller',
          j['text'] as String? ?? '',
          DateTime.tryParse(j['at'] as String? ?? '') ?? DateTime.now());
}

/// [isExpired] under a name that does not clash with [SentRequest.isExpired].
bool nearbyRequestExpired(DateTime at, DateTime now) => isExpired(at, now);
