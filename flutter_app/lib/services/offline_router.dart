import 'dart:math' as math;

import 'package:latlong2/latlong.dart';

/// On-device offline routing: A* shortest-path over a downloaded road graph.
/// Pure logic — no Bluetooth, no sqflite, no Flutter — so pathfinding, snapping
/// and geometry stitching can all be unit-tested on a hand-built graph. When no
/// graph covers a trip the caller simply falls back to a straight line, so this
/// only ever improves an offline route, never blocks one.
///
/// All internal distances are computed from the edge geometry (haversine), so
/// the numbers are self-consistent regardless of what `lengthM` the backend set.
class RoadNode {
  final int id;
  final double lat, lon;
  const RoadNode(this.id, this.lat, this.lon);
  LatLng get point => LatLng(lat, lon);
}

/// A routable road segment. [poly] is the shape from [from] to [to] (endpoints
/// included). A two-way edge is traversable in reverse (poly reversed).
class RoadEdge {
  final int from, to;
  final double lengthM; // metadata (display/size); routing uses the geometry
  final bool oneway; // true → only from→to
  final List<LatLng> poly;
  const RoadEdge(this.from, this.to, this.lengthM, this.oneway, this.poly);
}

/// A computed route: the stitched polyline plus distance and an ETA.
class RouteResult {
  final List<LatLng> geometry;
  final double distanceM;
  final int seconds;
  const RouteResult(this.geometry, this.distanceM, this.seconds);
  double get km => distanceM / 1000.0;
  int get minutes => (seconds / 60).round();
}

/// The projection of a query point onto the nearest edge.
class EdgeSnap {
  final RoadEdge edge;
  final LatLng point; // the projected point on the edge
  final int segIndex; // projection lies on poly[segIndex]..poly[segIndex+1]
  final double distToPoint; // metres from the query point to the projection
  final double dfs; // metres along the poly from edge.from to the projection
  EdgeSnap(this.edge, this.point, this.segIndex, this.distToPoint, this.dfs);

  /// Geometry from the projected point back to [edge.from].
  List<LatLng> geomToFrom() {
    final r = <LatLng>[point];
    for (var k = segIndex; k >= 0; k--) {
      r.add(edge.poly[k]);
    }
    return r;
  }

  /// Geometry from the projected point forward to [edge.to].
  List<LatLng> geomToTo() {
    final r = <LatLng>[point];
    for (var k = segIndex + 1; k < edge.poly.length; k++) {
      r.add(edge.poly[k]);
    }
    return r;
  }
}

/// One directed step in the search graph, carrying the geometry it draws.
class _Arc {
  final int to;
  final double cost;
  final List<LatLng> geom; // from the source node to `to`, endpoints included
  const _Arc(this.to, this.cost, this.geom);
}

const int _srcId = -2; // virtual node: the (snapped) origin
const int _goalId = -1; // virtual node: the (snapped) destination

class OfflineRouter {
  final List<RoadNode> nodes;
  final List<RoadEdge> edges;
  final double speedKmh;

  final Map<int, LatLng> _pt = {};
  final Map<int, List<_Arc>> _adj = {};

  OfflineRouter(this.nodes, this.edges, {this.speedKmh = 40}) {
    for (final n in nodes) {
      _pt[n.id] = n.point;
    }
    for (final e in edges) {
      final len = _polyLen(e.poly);
      _adj.putIfAbsent(e.from, () => []).add(_Arc(e.to, len, e.poly));
      if (!e.oneway) {
        _adj
            .putIfAbsent(e.to, () => [])
            .add(_Arc(e.from, len, e.poly.reversed.toList()));
      }
    }
  }

  bool get isEmpty => edges.isEmpty;

  /// Snap [p] to the nearest point on the nearest edge, or null if no edges.
  EdgeSnap? snap(LatLng p) {
    EdgeSnap? best;
    for (final e in edges) {
      var acc = 0.0; // distance along the poly to the current segment start
      for (var i = 0; i + 1 < e.poly.length; i++) {
        final a = e.poly[i], b = e.poly[i + 1];
        final proj = _projectOnSegment(p, a, b);
        final d = _distM(p, proj);
        if (best == null || d < best.distToPoint) {
          best = EdgeSnap(e, proj, i, d, acc + _distM(a, proj));
        }
        acc += _distM(a, b);
      }
    }
    return best;
  }

  /// Shortest road route from [origin] to [dest], or null if unreachable.
  RouteResult? route(LatLng origin, LatLng dest) {
    final so = snap(origin);
    final sd = snap(dest);
    if (so == null || sd == null) return null;
    final destPt = sd.point;

    final soLen = _polyLen(so.edge.poly);
    final sdLen = _polyLen(sd.edge.poly);

    // Virtual source arcs: from the origin projection to each end of its edge.
    final srcArcs = <_Arc>[
      _Arc(so.edge.from, so.dfs, so.geomToFrom()),
      _Arc(so.edge.to, soLen - so.dfs, so.geomToTo()),
    ];
    // Same edge? Allow a direct along-edge arc so two points on one street don't
    // detour around the block (respecting oneway direction).
    if (identical(so.edge, sd.edge) || _sameEdge(so.edge, sd.edge)) {
      final direct = _sameEdgeArc(so, sd);
      if (direct != null) srcArcs.add(direct);
    }

    // Goal arcs: from each end of the dest edge into the destination projection.
    final goalFrom = _Arc(_goalId, sd.dfs, _reversed(sd.geomToFrom()));
    final goalTo = _Arc(_goalId, sdLen - sd.dfs, _reversed(sd.geomToTo()));

    List<_Arc> arcsOf(int n) {
      if (n == _srcId) return srcArcs;
      final base = _adj[n] ?? const <_Arc>[];
      if (n == sd.edge.from && n == sd.edge.to) return [...base, goalFrom, goalTo];
      if (n == sd.edge.from) return [...base, goalFrom];
      if (n == sd.edge.to) return [...base, goalTo];
      return base;
    }

    LatLng ptOf(int n) => n == _goalId
        ? destPt
        : n == _srcId
            ? so.point
            : _pt[n] ?? so.point;

    // A* with a lazy-deletion heap. Heuristic = straight-line to the dest.
    final g = <int, double>{_srcId: 0};
    final cameArc = <int, _Arc>{};
    final cameFrom = <int, int>{};
    final settled = <int>{};
    final open = _MinHeap()..push(_srcId, _distM(so.point, destPt));

    while (!open.isEmpty) {
      final cur = open.pop();
      if (settled.contains(cur)) continue;
      settled.add(cur);
      if (cur == _goalId) break;
      final gc = g[cur]!;
      for (final arc in arcsOf(cur)) {
        if (settled.contains(arc.to)) continue;
        final ng = gc + arc.cost;
        if (ng < (g[arc.to] ?? double.infinity)) {
          g[arc.to] = ng;
          cameArc[arc.to] = arc;
          cameFrom[arc.to] = cur;
          open.push(arc.to, ng + _distM(ptOf(arc.to), destPt));
        }
      }
    }

    if (!settled.contains(_goalId)) return null;

    // Rebuild the path's arcs (source → goal) and stitch their geometry.
    final chain = <_Arc>[];
    var n = _goalId;
    while (n != _srcId) {
      final arc = cameArc[n];
      if (arc == null) return null;
      chain.add(arc);
      n = cameFrom[n]!;
    }
    final geom = <LatLng>[origin];
    for (final arc in chain.reversed) {
      geom.addAll(arc.geom);
    }
    geom.add(dest);

    final clean = _dedupe(geom);
    final dist = g[_goalId]!;
    final secs = (dist / (speedKmh * 1000 / 3600)).round();
    return RouteResult(clean, dist, secs);
  }

  // ── helpers ──────────────────────────────────────────────────────────────
  bool _sameEdge(RoadEdge a, RoadEdge b) =>
      a.from == b.from && a.to == b.to && a.poly.length == b.poly.length;

  /// A direct arc along a single shared edge between two projections.
  _Arc? _sameEdgeArc(EdgeSnap so, EdgeSnap sd) {
    if (so.dfs <= sd.dfs) {
      // forward along from→to
      final g = <LatLng>[so.point];
      for (var k = so.segIndex + 1; k <= sd.segIndex; k++) {
        g.add(so.edge.poly[k]);
      }
      g.add(sd.point);
      return _Arc(_goalId, sd.dfs - so.dfs, g);
    }
    if (so.edge.oneway) return null; // can't travel backward on a one-way edge
    final g = <LatLng>[so.point];
    for (var k = so.segIndex; k > sd.segIndex; k--) {
      g.add(so.edge.poly[k]);
    }
    g.add(sd.point);
    return _Arc(_goalId, so.dfs - sd.dfs, g);
  }

  static double _polyLen(List<LatLng> poly) {
    var s = 0.0;
    for (var i = 0; i + 1 < poly.length; i++) {
      s += _distM(poly[i], poly[i + 1]);
    }
    return s;
  }

  static List<LatLng> _reversed(List<LatLng> a) => a.reversed.toList();

  static List<LatLng> _dedupe(List<LatLng> pts) {
    final out = <LatLng>[];
    for (final p in pts) {
      if (out.isEmpty || _distM(out.last, p) > 0.5) out.add(p);
    }
    return out;
  }

  /// Closest point on segment a→b to p, using a local equirectangular metre
  /// frame (accurate at the scale of a downloaded area).
  static LatLng _projectOnSegment(LatLng p, LatLng a, LatLng b) {
    final cosLat = math.cos(a.latitude * math.pi / 180);
    double mx(double lon) => lon * cosLat * 111320;
    double my(double lat) => lat * 111320;
    final ax = mx(a.longitude), ay = my(a.latitude);
    final bx = mx(b.longitude), by = my(b.latitude);
    final px = mx(p.longitude), py = my(p.latitude);
    final dx = bx - ax, dy = by - ay;
    final len2 = dx * dx + dy * dy;
    if (len2 == 0) return a;
    var t = ((px - ax) * dx + (py - ay) * dy) / len2;
    t = t.clamp(0.0, 1.0);
    return LatLng(
      a.latitude + (b.latitude - a.latitude) * t,
      a.longitude + (b.longitude - a.longitude) * t,
    );
  }

  static double _distM(LatLng a, LatLng b) {
    const r = 6371000.0;
    final dLat = (b.latitude - a.latitude) * math.pi / 180;
    final dLon = (b.longitude - a.longitude) * math.pi / 180;
    final la1 = a.latitude * math.pi / 180;
    final la2 = b.latitude * math.pi / 180;
    final h = math.sin(dLat / 2) * math.sin(dLat / 2) +
        math.cos(la1) * math.cos(la2) * math.sin(dLon / 2) * math.sin(dLon / 2);
    return 2 * r * math.asin(math.min(1.0, math.sqrt(h)));
  }
}

/// A tiny binary min-heap keyed by an f-score (avoids a package dependency).
class _MinHeap {
  final List<int> _node = [];
  final List<double> _f = [];

  bool get isEmpty => _node.isEmpty;

  void push(int node, double f) {
    _node.add(node);
    _f.add(f);
    var i = _node.length - 1;
    while (i > 0) {
      final parent = (i - 1) >> 1;
      if (_f[parent] <= _f[i]) break;
      _swap(i, parent);
      i = parent;
    }
  }

  int pop() {
    final top = _node[0];
    final lastNode = _node.removeLast();
    final lastF = _f.removeLast();
    if (_node.isNotEmpty) {
      _node[0] = lastNode;
      _f[0] = lastF;
      var i = 0;
      final len = _node.length;
      while (true) {
        final l = 2 * i + 1, r = 2 * i + 2;
        var s = i;
        if (l < len && _f[l] < _f[s]) s = l;
        if (r < len && _f[r] < _f[s]) s = r;
        if (s == i) break;
        _swap(i, s);
        i = s;
      }
    }
    return top;
  }

  void _swap(int a, int b) {
    final tn = _node[a];
    _node[a] = _node[b];
    _node[b] = tn;
    final tf = _f[a];
    _f[a] = _f[b];
    _f[b] = tf;
  }
}
