import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'nearby_rules.dart';
import 'nearby_safety.dart';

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

  /// Accepts not yet delivered, node id → the id of the request accepted:
  /// the accept goes when a link to that person next exists, and names the
  /// request it answers so it cannot be taken for any other.
  final Map<String, String> _acceptsToSend = {};

  /// When this phone sent requests lately, for the per-hour cap. Kept apart
  /// from [outgoing] because an accepted request leaves that list.
  final List<DateTime> _sentTimes = [];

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

  Map<String, String> get acceptsToSend => {..._acceptsToSend};

  /// Whether this phone owes [node] an accept it has not delivered. Messages
  /// to them wait behind it: until it lands, their phone would treat them as
  /// a stranger's.
  bool owesAccept(String node) => _acceptsToSend.containsKey(node);

  Future<void> load() async {
    if (_loaded) return;
    final generation = _generation;
    try {
      final prefs = await SharedPreferences.getInstance();
      // Signed out while waiting: what prefs hold now is not for whoever
      // is next, and the next load reads it afresh.
      if (generation != _generation) return;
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

  /// Read the saved lists. Each row is read on its own and a bad one is
  /// skipped, and nothing is assigned until every list is read: a half-read
  /// store would otherwise be saved over the good one, losing the declines
  /// that keep someone from asking again.
  void _decode(Map<String, dynamic> j) {
    Map<String, dynamic> obj(Object? v) =>
        v is Map<String, dynamic> ? v : const {};
    List<Object?> list(Object? v) => v is List ? v : const [];
    T? row<T>(T Function() read) {
      try {
        return read();
      } catch (_) {
        return null;
      }
    }

    final conns = <String, NearbyConnection>{};
    for (final e in obj(j['connections']).entries) {
      final c = row(() => NearbyConnection.fromJson(
          e.key, e.value as Map<String, dynamic>));
      if (c != null) conns[e.key] = c;
    }
    final inc = <NearbyRequest>[
      for (final r in list(j['incoming']))
        ?row(() => NearbyRequest.fromJson(r as Map<String, dynamic>)),
    ];
    final out = <String, SentRequest>{};
    for (final e in obj(j['outgoing']).entries) {
      final r =
          row(() => SentRequest.fromJson(e.key, e.value as Map<String, dynamic>));
      if (r != null) out[e.key] = r;
    }
    final declined = <String, DateTime>{};
    for (final e in obj(j['declined']).entries) {
      final at = e.value is String ? DateTime.tryParse(e.value as String) : null;
      declined[e.key] = at ?? DateTime.now();
    }
    final accepts = <String, String>{
      for (final e in obj(j['accepts_to_send']).entries)
        if (e.value is String) e.key: e.value as String,
    };
    Set<String> strings(Object? v) => {...list(v).whereType<String>()};

    connections.value = conns;
    incoming.value = inc;
    outgoing.value = out;
    hidden.value = strings(j['hidden']);
    muted.value = strings(j['muted']);
    _declined
      ..clear()
      ..addAll(declined);
    _acceptsToSend
      ..clear()
      ..addAll(accepts);
    _sentTimes
      ..clear()
      ..addAll(out.values.map((r) => r.at));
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
            'accepts_to_send': _acceptsToSend,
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
    // Longer than an intro (a first message from an older build): kept, cut
    // to an intro's length, rather than lost while their phone says sent.
    final runes = text.trim().runes;
    if (runes.length > requestMaxChars) {
      text = '${String.fromCharCodes(runes.take(requestMaxChars - 1))}…';
    }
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
      NearbyRequest(node, cleanName(name), text.trim(), now, id),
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
    _acceptsToSend[node] = r.id;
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
    if (_acceptsToSend.remove(node) != null) await _persist();
  }

  /// Whether this phone may send a request to [node] now.
  bool canRequest(String node, DateTime now) {
    if (isConnection(node)) return false;
    final mine = outgoing.value[node];
    if (mine != null && !mine.isExpired(now)) return false;
    _sentTimes.removeWhere((t) => now.difference(t) >= const Duration(hours: 1));
    final lastHour = _sentTimes.length;
    return canSendRequest(
        lastToThem: mine?.at, sentLastHour: lastHour, now: now);
  }

  Future<void> markRequested(String node, String name, String text,
      {required String id, DateTime? now}) async {
    final at = now ?? DateTime.now();
    _sentTimes.add(at);
    outgoing.value = {
      ...outgoing.value,
      node: SentRequest(node, cleanName(name), text, at, id),
    };
    await _persist();
  }

  /// Their accept arrived. Counts only when it names the request this phone
  /// sent them -- an "accept" nobody asked for makes nobody a connection. It
  /// counts even after the request expired here: they accepted within its
  /// life and have treated us as a connection since, and the request was this
  /// phone's consent. Not after [declineHolds], when it has gone stale.
  /// Returns the request it answered.
  Future<SentRequest?> onAccepted(String node, String name,
      {required String requestId, DateTime? now}) async {
    final at = now ?? DateTime.now();
    final mine = outgoing.value[node];
    if (mine == null ||
        requestId.isEmpty ||
        mine.id != requestId ||
        at.difference(mine.at) > declineHolds) {
      return null;
    }
    outgoing.value = {...outgoing.value}..remove(node);
    connections.value = {
      ...connections.value,
      node: NearbyConnection(
          node, name.trim().isEmpty ? mine.name : cleanName(name), at),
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

  /// Carry over, once, the people this phone was already talking with both
  /// ways before requests existed ([talkedBothWays]), so an update does not
  /// turn every existing chat into a stranger's. Someone who only ever wrote
  /// to this phone, or was only written to, still needs a request.
  Future<void> seedOnce(
      Future<List<(String, String)>> Function() talkedBothWays) async {
    final flag = '${_key}_seeded';
    final generation = _generation;
    try {
      final prefs = await SharedPreferences.getInstance();
      if (prefs.getBool(flag) ?? false) return;
      await load();
      final next = {...connections.value};
      final now = DateTime.now();
      for (final (node, name) in await talkedBothWays()) {
        if (next.containsKey(node)) continue;
        final shown = cleanName(name);
        next[node] =
            NearbyConnection(node, shown.isEmpty ? 'Traveller' : shown, now);
      }
      // Signed out meanwhile: these are the last account's people.
      if (generation != _generation) return;
      if (next.length != connections.value.length) {
        connections.value = next;
        await _persist();
      }
      await prefs.setBool(flag, true);
    } catch (_) {/* history unreadable: try again next time */}
  }

  /// A new name for a known person (a rename on their side).
  Future<void> rename(String node, String name) async {
    name = cleanName(name);
    final c = connections.value[node];
    if (c == null || name.isEmpty || c.name == name) return;
    connections.value = {
      ...connections.value,
      node: NearbyConnection(node, name, c.since),
    };
    await _persist();
  }

  /// Blocking removes their pending requests both ways, and any accept still
  /// owed to them. The connection itself is kept, so an unblock restores it.
  Future<void> forgetRequests(String node) async {
    incoming.value = incoming.value.where((x) => x.nodeId != node).toList();
    outgoing.value = {...outgoing.value}..remove(node);
    _acceptsToSend.remove(node);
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

  /// Sign-out: forget the account's connections, requests and mode held in
  /// memory, so the next [load] reads the next account's prefs. They used to
  /// stay loaded, so the next account saw them, and its first save wrote
  /// them into its own prefs.
  void forgetAccount() {
    _generation++;
    resetForTest();
  }

  /// Bumped by [forgetAccount], so a load or seed in flight stops short.
  int _generation = 0;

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
    _sentTimes.clear();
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

  /// Sent with the request; their accept must name it.
  final String id;
  const SentRequest(this.nodeId, this.name, this.text, this.at, this.id);

  bool isExpired(DateTime now) => nearbyRequestExpired(at, now);

  Map<String, dynamic> toJson() =>
      {'name': name, 'text': text, 'at': at.toIso8601String(), 'id': id};
  factory SentRequest.fromJson(String node, Map<String, dynamic> j) =>
      SentRequest(
          node,
          j['name'] as String? ?? 'Traveller',
          j['text'] as String? ?? '',
          DateTime.tryParse(j['at'] as String? ?? '') ?? DateTime.now(),
          j['id'] as String? ?? '');
}

/// [isExpired] under a name that does not clash with [SentRequest.isExpired].
bool nearbyRequestExpired(DateTime at, DateTime now) => isExpired(at, now);
