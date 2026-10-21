import 'package:flutter/foundation.dart';

/// The people-and-conversations half of Offline Nearby, kept free of any
/// Bluetooth so the rules can be unit-tested.
///
/// A person is their **node id**: the short hash of the X25519 identity each
/// phone persists (`MeshCrypto`). It survives app restarts, Bluetooth restarts
/// and the private-address rotation that changes a phone's Bluetooth id every
/// few minutes. The page once keyed its sections by those Bluetooth ids, so
/// one traveller showed up in up to four places and their messages split
/// across several chat screens. Everything a person sees is keyed by node id
/// now; link ids stay inside the service.

/// One message in an offline nearby conversation.
///
/// [id] is the routed packet's own id when it came over the mesh, and a local
/// random id otherwise (a direct message carries none on the wire). It is what
/// stops a message being shown or saved twice.
class ChatMessage {
  final String id;
  final String text;
  final bool mine;
  final DateTime at;

  /// Ours and not yet handed to the mesh: no link to them, no route and no
  /// key yet. It goes as soon as one appears.
  final bool pending;

  const ChatMessage(this.id, this.text, this.mine, this.at,
      {this.pending = false});

  ChatMessage get asSent => pending ? ChatMessage(id, text, mine, at) : this;
}

/// How a person can be reached right now.
enum MeshReach { direct, relayed, away }

/// [current] plus whatever in [incoming] it does not already hold, ordered by
/// time. Equal times keep the order they were first seen in: Dart's sort is
/// not stable, and two messages stamped in the same millisecond must not swap.
List<ChatMessage> mergeMessages(
    List<ChatMessage> current, Iterable<ChatMessage> incoming) {
  final ids = {for (final m in current) m.id};
  final all = [...current];
  for (final m in incoming) {
    if (ids.add(m.id)) all.add(m);
  }
  final indexed = [for (var i = 0; i < all.length; i++) (i, all[i])];
  indexed.sort((a, b) {
    final byTime = a.$2.at.compareTo(b.$2.at);
    return byTime != 0 ? byTime : a.$1.compareTo(b.$1);
  });
  return [for (final e in indexed) e.$2];
}

/// Everything said with one person, whichever way it travelled: over a direct
/// link in either direction, or routed through other phones.
class MeshConversation {
  MeshConversation(this.nodeId, String name) : name = ValueNotifier(name);

  final String nodeId;

  /// Their latest nickname. A rename keeps the same conversation.
  final ValueNotifier<String> name;

  final ValueNotifier<List<ChatMessage>> messages = ValueNotifier(const []);
  final ValueNotifier<MeshReach> reach = ValueNotifier(MeshReach.away);

  /// The one load of saved history, started by the service when the
  /// conversation is first needed. Anything that adds a message waits on it,
  /// so a message never lands before the history it follows.
  Future<void>? loading;

  bool has(String id) => messages.value.any((m) => m.id == id);

  /// Append [m] unless its id is already here.
  bool add(ChatMessage m) {
    if (has(m.id)) return false;
    messages.value = [...messages.value, m];
    return true;
  }

  /// The message [id] has left this phone. False if it was not pending.
  bool markSent(String id) {
    final list = messages.value;
    final i = list.indexWhere((m) => m.id == id && m.pending);
    if (i < 0) return false;
    messages.value = [...list]..[i] = list[i].asSent;
    return true;
  }

  void mergeHistory(Iterable<ChatMessage> rows) =>
      messages.value = mergeMessages(messages.value, rows);

  /// Our messages still waiting for a way to them, oldest first.
  List<ChatMessage> get pending =>
      messages.value.where((m) => m.mine && m.pending).toList();
}

/// A GoYo phone seen in a Bluetooth scan. [id] is its Bluetooth id, which
/// rotates; it never identifies the person.
class NearbyPeer {
  final String id;
  final String name;
  final int rssi;
  final DateTime seen;
  NearbyPeer(this.id, this.name, this.rssi, this.seen);

  String get proximity => proximityFor(rssi);

  static String proximityFor(int rssi) {
    if (rssi >= -60) return 'Very close';
    if (rssi >= -75) return 'Nearby';
    return 'In range';
  }
}

/// What "Nearby now" needs to know about one Bluetooth link.
class LinkSnapshot {
  /// `c:<scan id>` for a link we opened, `p:<central id>` for one opened to us.
  final String id;

  /// Known once the link's handshake has named the person.
  final String? nodeId;
  final String name;
  final bool ready;
  const LinkSnapshot(this.id, this.nodeId, this.name, this.ready);

  /// The scan result this link was opened from, for links we opened.
  String? get scanId => id.startsWith('c:') ? id.substring(2) : null;
}

/// Someone heard on the mesh, from their identity announce.
class HeardPerson {
  final String name;
  final DateTime at;

  /// 0 when the announce came straight from them.
  final int hops;
  const HeardPerson(this.name, this.at, this.hops);
}

/// One row of "Nearby now".
class NearbyPerson {
  /// Null for a phone seen in a scan that has not identified itself yet.
  final String? nodeId;
  final String name;
  final MeshReach reach;
  final int? rssi;

  /// For an unidentified phone: the scan result to open a link to.
  final String? scanId;

  const NearbyPerson({
    required this.nodeId,
    required this.name,
    required this.reach,
    this.rssi,
    this.scanId,
  });

  String get proximity =>
      rssi == null ? 'Nearby' : NearbyPeer.proximityFor(rssi!);
}

/// Who can be reached right now, one row per person.
///
/// - Directly linked: every ready link whose handshake named a node, folded
///   by node id (a pair of phones holds a link in each direction).
/// - Relayed: heard through another phone (an announce more than one hop
///   away) within [heardFor]. An adjacent announce without a live link means
///   they have walked off, so it lists nothing.
/// - Unidentified: a scan result no link has named yet. Tapping it links and
///   learns who it is. Hidden when someone directly linked has the same name,
///   because that is almost always the same phone seen through the link it
///   opened to us, whose scan id we cannot map.
List<NearbyPerson> nearbyNow({
  required Iterable<LinkSnapshot> links,
  required Map<String, HeardPerson> heard,
  required Iterable<NearbyPeer> scanned,
  required String myNode,
  required bool Function(String nodeId) isBlocked,
  required DateTime now,
  Duration heardFor = const Duration(seconds: 100),
}) {
  bool listable(String node) => node != myNode && !isBlocked(node);
  final scans = {for (final s in scanned) s.id: s};

  final direct = <String, NearbyPerson>{};
  final mappedScans = <String>{};
  for (final l in links) {
    final node = l.nodeId;
    if (!l.ready || node == null || !listable(node)) continue;
    final scan = l.scanId == null ? null : scans[l.scanId];
    if (scan != null) mappedScans.add(scan.id);
    final known = direct[node];
    direct[node] = NearbyPerson(
      nodeId: node,
      name: l.name,
      reach: MeshReach.direct,
      rssi: scan?.rssi ?? known?.rssi,
    );
  }

  final directNames = {for (final p in direct.values) p.name.trim().toLowerCase()};
  final unidentified = <NearbyPerson>[];
  for (final s in scanned) {
    if (mappedScans.contains(s.id)) continue;
    // A link we opened that named someone we may not list (me, blocked).
    if (links.any((l) => l.scanId == s.id && l.nodeId != null)) continue;
    if (directNames.contains(s.name.trim().toLowerCase())) continue;
    unidentified.add(NearbyPerson(
      nodeId: null,
      name: s.name,
      reach: MeshReach.direct,
      rssi: s.rssi,
      scanId: s.id,
    ));
  }

  final cutoff = now.subtract(heardFor);
  final relayed = <NearbyPerson>[
    for (final e in heard.entries)
      if (e.value.hops > 0 &&
          !e.value.at.isBefore(cutoff) &&
          !direct.containsKey(e.key) &&
          listable(e.key))
        NearbyPerson(nodeId: e.key, name: e.value.name, reach: MeshReach.relayed),
  ];

  int byStrength(NearbyPerson a, NearbyPerson b) =>
      (b.rssi ?? -127).compareTo(a.rssi ?? -127);
  return [
    ...direct.values.toList()..sort(byStrength),
    ...unidentified..sort(byStrength),
    ...relayed..sort((a, b) => a.name.compareTo(b.name)),
  ];
}
