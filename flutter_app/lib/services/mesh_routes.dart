/// Directed routing table for the BLE mesh. Built from the identity announces
/// that already flood the mesh: each announce tells us which link it arrived on
/// (the next hop back toward that person) and how far away they are (hop count),
/// tagged with the originator's monotonic sequence number so we can tell fresh
/// routes from stale ones (a DSDV-style sequenced distance-vector).
///
/// Pure logic — no Bluetooth — so the route-selection rules can be unit-tested.
/// A missing or expired route simply means the caller falls back to flooding,
/// so this can only optimise delivery, never break it.
class RouteTo {
  final String nextHop; // link id (MeshChat.id) to forward on
  final int hops; // distance to the destination
  final int seq; // originator's announce sequence we learned this from
  DateTime at; // last time we heard this route (for expiry)
  RouteTo(this.nextHop, this.hops, this.seq, this.at);
}

class RouteTable {
  final Map<String, RouteTo> _routes = {}; // destNodeId → best route

  int get length => _routes.length;

  /// Record an announce for [dest] heard [hops] away over [link], carrying the
  /// originator's [seq]. Returns true if it changed the chosen route (worth a
  /// diagnostics line). Rules: a higher seq always wins (fresher info); at equal
  /// seq a shorter path wins; re-hearing the current route just keeps it alive.
  bool observe(String dest, int seq, int hops, String link, DateTime now) {
    final known = _routes[dest];
    if (known == null || seq > known.seq || (seq == known.seq && hops < known.hops)) {
      _routes[dest] = RouteTo(link, hops, seq, now);
      return known == null || known.nextHop != link;
    }
    // Not better — but if it's the route we're already using, mark it alive.
    if (seq == known.seq && link == known.nextHop) known.at = now;
    return false;
  }

  /// The link to forward toward [dest], or null if we have no route.
  String? nextHop(String dest) => _routes[dest]?.nextHop;

  /// Hops to [dest], or -1 if unknown (handy for diagnostics/tests).
  int hopsTo(String dest) => _routes[dest]?.hops ?? -1;

  /// Forget routes not refreshed within [ttl]. Announces re-flood periodically,
  /// so a live route keeps getting renewed; a vanished one ages out.
  void expire(DateTime now, Duration ttl) {
    final cutoff = now.subtract(ttl);
    _routes.removeWhere((_, r) => r.at.isBefore(cutoff));
  }

  /// A link went down — drop every route that forwarded through it, so those
  /// destinations fall back to flooding until a fresh announce rebuilds them.
  void dropLink(String link) {
    _routes.removeWhere((_, r) => r.nextHop == link);
  }

  void clear() => _routes.clear();
}
