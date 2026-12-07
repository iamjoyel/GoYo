/// Explore's place clusters: every place, gathered per zoom level, so the map
/// shows one numbered bubble where a heap of pins would pile up.
///
/// It is Mapbox's supercluster method. Places are projected to Web Mercator,
/// the projection the map itself draws in. At the top level (18, the map's
/// max) places whose pins would overlap gather into one stack. Each level
/// below gathers the nodes of the level above that lie within
/// [kClusterRadius] of a seed. Seeds are taken densest first, ties by the
/// smallest place id, so a city's cluster sits on the city, and the same
/// places in any order give the same clusters.
///
/// A node is drawn at its seed, not at the average of its places. Seeds at
/// one level are more than the radius apart by construction, so no two
/// markers on screen overlap at any zoom. An average would drift towards a
/// neighbour and lose that.
///
/// It is our own code rather than a package. `flutter_map_supercluster`
/// needs flutter_map ^5 and the app is on 8.3.0. The `supercluster` package
/// would bring rbush, kdbush and freezed_annotation, all new to the app. The
/// globe draws the map's floor-level nodes, so it needs the index itself,
/// outside any map layer. And the tests pin exact guarantees (no place
/// missing or doubled, no overlap), which are ours to keep only in code we
/// own.
///
/// Pure Dart: no Flutter, no map package, no network. Places arrive as
/// (id, lat, lon) only, so every case is a fast unit test.
library;

import 'dart:math' as math;

/// The lowest level: Explore's `minZoom`, which is `GlobeConfig.floorZoom`
/// (lib/widgets/globe_config.dart). A documented copy rather than an import,
/// so the engine needs no widget code; place_clusters_test keeps them in
/// step. At the floor the map and the globe read the same level.
const int kClusterFloor = 4;

/// The highest level: Explore's `maxZoom`. Here places only stack.
const int kClusterTop = 18;

/// px: below the top, a node this close to a seed joins it. Leaflet's
/// default. At 80 px a 52 px bubble directly above a pin's point still
/// clears the pin's 38 px head.
const double kClusterRadius = 80.0;

/// px: at the top, places this close stack into one pin, so two 46 px pin
/// boxes never overlap. About 16 m in the UK.
const double kClusterStackRadius = 46.0;

/// Web Mercator's edge, as the map's own projection clamps it: past this a
/// latitude has no y.
const double _maxLat = 85.0511287798;

/// Grid cells per row in a cell key: 2^22, more than the finest level is
/// cells wide (about 1.46 million at 46 px and zoom 18), so a key names one
/// cell. Two cells sharing a key would only add candidates, since distance
/// still decides who is a neighbour.
const int _rowCells = 4194304;

/// A place as the index takes it: its id and where it is.
class ClusterPoint {
  const ClusterPoint(this.id, this.lat, this.lon);
  final int id;
  final double lat, lon;
}

/// One marker at one level: a single place, a stack, or a cluster.
///
/// A node that takes in nothing on the way down a level is the same object
/// at the level below, so identity says "this marker did not change".
class ClusterNode {
  ClusterNode._({
    required this.key,
    required this.lat,
    required this.lon,
    required this.x,
    required this.y,
    required this.ids,
    required this.minId,
    required this.south,
    required this.west,
    required this.north,
    required this.east,
    required this.splitZoom,
  });

  /// A single place's id; for a group a negative number, unique in its
  /// index, so the two can never collide as marker keys.
  final int key;

  /// Its seed's point. Latitude is clamped to Mercator's ±85.0511287798, so
  /// a valid far-north place is drawn at the map's edge rather than lost.
  final double lat, lon;

  /// Web Mercator in 0..1, as `Epsg3857` at zoom 0 divided by 256.
  final double x, y;

  /// Its places' ids: the seed's first, then the places it took in.
  final List<int> ids;

  /// The smallest of [ids]: the tie-break that makes seed order total.
  final int minId;

  /// The bounds of its places, which a tap flies to.
  final double south, west, north, east;

  /// The first level at which its places show as two or more nodes. A single
  /// or a stack never splits on the map: [kClusterTop] + 1.
  final int splitZoom;

  int get count => ids.length;
  bool get isSingle => ids.length == 1;
  bool get isStack => ids.length > 1 && splitZoom > kClusterTop;
}

/// Every level's nodes, from [kClusterFloor] to [kClusterTop], built once
/// for a list of places.
class PlaceClusterIndex {
  PlaceClusterIndex._(this._levels, this.skipped, this.placeCount);

  /// Builds every level for [points].
  ///
  /// A point is kept only if the map can draw it, by the same rule as
  /// `_validCoords` in place_model.dart: finite, |lat| ≤ 90, |lon| ≤ 180,
  /// and not the (0, 0) an unreadable row falls back to. A repeated id keeps
  /// its first drawable point, so a doubled row can't make a doubled marker.
  /// [skipped] counts both kinds.
  ///
  /// [radius] and [stackRadius] are in screen px, as the constants are.
  static PlaceClusterIndex build(
    Iterable<ClusterPoint> points, {
    double radius = kClusterRadius,
    double stackRadius = kClusterStackRadius,
  }) {
    // A radius that isn't a positive number would put every node in a cell
    // at infinity; the defaults are the only sensible fallback.
    if (!(radius > 0 && radius.isFinite)) radius = kClusterRadius;
    if (!(stackRadius > 0 && stackRadius.isFinite)) {
      stackRadius = kClusterStackRadius;
    }

    final seen = <int>{};
    var skipped = 0;
    var nodes = <ClusterNode>[];
    for (final p in points) {
      if (!_drawable(p.lat, p.lon) || !seen.add(p.id)) {
        skipped++;
        continue;
      }
      final lat = p.lat.clamp(-_maxLat, _maxLat).toDouble();
      nodes.add(
        ClusterNode._(
          key: p.id,
          lat: lat,
          lon: p.lon,
          x: _x(p.lon),
          y: _y(lat),
          ids: List.unmodifiable([p.id]),
          minId: p.id,
          south: lat,
          west: p.lon,
          north: lat,
          east: p.lon,
          splitZoom: kClusterTop + 1,
        ),
      );
    }
    final placeCount = nodes.length;

    var nextKey = -1;
    final levels = List<List<ClusterNode>>.filled(
      kClusterTop - kClusterFloor + 1,
      const [],
    );
    for (var z = kClusterTop; z >= kClusterFloor; z--) {
      final px = z == kClusterTop ? stackRadius : radius;
      final r = px / (256 * math.pow(2, z));
      nodes = _gather(nodes, r, z, () => nextKey--);
      levels[z - kClusterFloor] = List.unmodifiable(nodes);
    }
    return PlaceClusterIndex._(levels, skipped, placeCount);
  }

  final List<List<ClusterNode>> _levels;

  /// Points left out: not drawable, or an id already taken.
  final int skipped;

  /// Places in the index: every level's counts add up to this.
  final int placeCount;

  /// The level a camera at [zoom] shows: whole zooms, clamped to the index.
  /// A NaN zoom shows the floor rather than throwing, as `floor()` would on
  /// it or on an infinity.
  static int levelFor(double zoom) {
    if (zoom.isNaN || zoom < kClusterFloor) return kClusterFloor;
    if (zoom >= kClusterTop) return kClusterTop;
    return zoom.floor();
  }

  /// The nodes at [level], clamped to [kClusterFloor]..[kClusterTop]. The
  /// list can't be changed, and is the same list on every call.
  List<ClusterNode> nodesAt(int level) =>
      _levels[level.clamp(kClusterFloor, kClusterTop) - kClusterFloor];

  static bool _drawable(double lat, double lon) =>
      lat.isFinite &&
      lon.isFinite &&
      lat.abs() <= 90 &&
      lon.abs() <= 180 &&
      !(lat == 0 && lon == 0);

  static double _x(double lon) => lon / 360 + 0.5;

  static double _y(double lat) {
    final s = math.sin(lat * math.pi / 180);
    return 0.5 - math.log((1 + s) / (1 - s)) / (4 * math.pi);
  }

  static int _cell(double v, double r) => (v / r).floor();

  /// One level down: [nodes] gathered within [r] (unit coordinates) of
  /// their seeds, the result being level [z].
  static List<ClusterNode> _gather(
    List<ClusterNode> nodes,
    double r,
    int z,
    int Function() newKey,
  ) {
    // A hash grid of cells r wide: anything within r of a node lies in the
    // 3 × 3 cells around it, so finding neighbours never scans the level.
    final grid = <int, List<int>>{};
    for (var i = 0; i < nodes.length; i++) {
      final n = nodes[i];
      (grid[_cell(n.x, r) * _rowCells + _cell(n.y, r)] ??= []).add(i);
    }
    final r2 = r * r;
    final near = List<List<int>>.generate(nodes.length, (i) {
      final n = nodes[i];
      final cx = _cell(n.x, r), cy = _cell(n.y, r);
      List<int>? found;
      for (var dx = -1; dx <= 1; dx++) {
        for (var dy = -1; dy <= 1; dy++) {
          final cell = grid[(cx + dx) * _rowCells + cy + dy];
          if (cell == null) continue;
          for (final j in cell) {
            if (j == i) continue;
            final ex = nodes[j].x - n.x, ey = nodes[j].y - n.y;
            if (ex * ex + ey * ey <= r2) (found ??= []).add(j);
          }
        }
      }
      return found ?? const [];
    });

    // Densest first, so a cluster sits on the busiest spot of its group.
    // minId is unique at a level, so the order is total: input order never
    // decides anything.
    final order = List<int>.generate(nodes.length, (i) => i)
      ..sort((a, b) {
        final byCount = near[b].length.compareTo(near[a].length);
        return byCount != 0
            ? byCount
            : nodes[a].minId.compareTo(nodes[b].minId);
      });

    final used = List<bool>.filled(nodes.length, false);
    final out = <ClusterNode>[];
    for (final i in order) {
      if (used[i]) continue;
      used[i] = true;
      final seed = nodes[i];
      final members = [
        for (final j in near[i])
          if (!used[j]) nodes[j],
      ];
      if (members.isEmpty) {
        out.add(seed);
        continue;
      }
      for (final j in near[i]) {
        used[j] = true;
      }
      // Members in id order too, so a node's ids never depend on the input.
      members.sort((a, b) => a.minId.compareTo(b.minId));
      var south = seed.south, west = seed.west;
      var north = seed.north, east = seed.east;
      var minId = seed.minId;
      for (final m in members) {
        south = math.min(south, m.south);
        west = math.min(west, m.west);
        north = math.max(north, m.north);
        east = math.max(east, m.east);
        minId = math.min(minId, m.minId);
      }
      out.add(
        ClusterNode._(
          key: newKey(),
          lat: seed.lat,
          lon: seed.lon,
          x: seed.x,
          y: seed.y,
          ids: List.unmodifiable([
            ...seed.ids,
            for (final m in members) ...m.ids,
          ]),
          minId: minId,
          south: south,
          west: west,
          north: north,
          east: east,
          splitZoom: z + 1,
        ),
      );
    }
    return out;
  }
}
