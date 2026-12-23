/// Explore's place clusters: every place, gathered per zoom level, so the map
/// shows one numbered bubble where a heap of pins would pile up.
///
/// From zoom 12 in ([kClusterReveal]), past the view of a whole city, nothing
/// is gathered: every place is its own marker at its true point, however
/// close its neighbours stand (the owner's choice, 2026-12-23). Those levels
/// were clusters too, down to a stack of pins at 18, which left a busy
/// street partly in bubbles however far in a traveller went.
///
/// Below that it is Mapbox's supercluster method. Places are projected to
/// Web Mercator, the projection the map itself draws in. Each level gathers
/// the nodes of the level above that lie within [kClusterRadius] of a seed.
/// Seeds are taken densest first, ties by the smallest place id, so a city's
/// cluster sits on the city, and the same places in any order give the same
/// clusters.
///
/// A node is drawn at its seed, not at the average of its places. Seeds at
/// one level are more than the radius apart by construction, so no two
/// markers overlap at any zoom that gathers. An average would drift towards
/// a neighbour and lose that.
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

import 'dart:async';
import 'dart:isolate';
import 'dart:math' as math;

/// The lowest level: Explore's `minZoom`, which is `GlobeConfig.floorZoom`
/// (lib/widgets/globe_config.dart). A documented copy rather than an import,
/// so the engine needs no widget code; place_clusters_test keeps them in
/// step. At the floor the map and the globe read the same level.
const int kClusterFloor = 4;

/// Explore's `maxZoom`, as far in as the map goes.
const int kClusterTop = 18;

/// From this zoom in every place is its own marker: about 9 km across a
/// phone, the inner part of a city. It is the index's highest level, and one
/// level all the way to [kClusterTop], since nothing changes after it.
const int kClusterReveal = 12;

/// Once the places stand alone they gather again only below this, so a pinch
/// that hovers at [kClusterReveal] doesn't flip the map back and forth.
const double kClusterRegroupBelow = 11.8;

/// A camera flown to a whole zoom can land a hair short of it, and floor()
/// would then draw the level below.
const double _zoomSlack = 1e-6;

/// px: a node this close to a seed joins it. Leaflet's default. At 80 px a
/// 52 px bubble directly above a pin's point still clears the pin's 38 px
/// head.
const double kClusterRadius = 80.0;

/// Web Mercator's edge, as the map's own projection clamps it: past this a
/// latitude has no y.
const double _maxLat = 85.0511287798;

/// Grid cells per row in a cell key: 2^22, more than the finest level is
/// cells wide (about 13,000 at 80 px and zoom 12), so a key names one cell. Two cells sharing a key would only add candidates, since distance
/// still decides who is a neighbour.
const int _rowCells = 4194304;

/// One level's grid: its cell size in unit coordinates, and each cell's
/// node indices.
typedef _Grid = ({double r, Map<int, List<int>> cells});

/// A place as the index takes it: its id and where it is.
class ClusterPoint {
  const ClusterPoint(this.id, this.lat, this.lon);
  final int id;
  final double lat, lon;
}

/// One marker at one level: a single place or a cluster.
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

  /// The first level at which its places show as two or more nodes, never
  /// past [kClusterReveal]. A single never splits: [kClusterTop] + 1.
  final int splitZoom;

  int get count => ids.length;
  bool get isSingle => ids.length == 1;
}

/// Every level's nodes, from [kClusterFloor] to [kClusterReveal], built once
/// for a list of places.
class PlaceClusterIndex {
  PlaceClusterIndex._(this._levels, this._grids, this.skipped, this.placeCount);

  /// Builds every level for [points].
  ///
  /// A point is kept only if the map can draw it, by the same rule as
  /// `_validCoords` in place_model.dart: finite, |lat| ≤ 90, |lon| ≤ 180,
  /// and not the (0, 0) an unreadable row falls back to. A repeated id keeps
  /// its first drawable point, so a doubled row can't make a doubled marker.
  /// [skipped] counts both kinds.
  ///
  /// [radius] is in screen px, as [kClusterRadius] is.
  static PlaceClusterIndex build(
    Iterable<ClusterPoint> points, {
    double radius = kClusterRadius,
  }) {
    // A radius that isn't a positive number would put every node in a cell
    // at infinity; the default is the only sensible fallback.
    if (!(radius > 0 && radius.isFinite)) radius = kClusterRadius;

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
    // North to south, so where pins overlap the nearer one's head covers the
    // further one's, and every tail stays in sight. Ids break ties, so the
    // input's order never decides which pin is on top.
    nodes.sort((a, b) {
      final byY = a.y.compareTo(b.y);
      return byY != 0 ? byY : a.minId.compareTo(b.minId);
    });

    var nextKey = -1;
    final levels = List<List<ClusterNode>>.filled(
      kClusterReveal - kClusterFloor + 1,
      const [],
    );
    final grids = List<_Grid>.filled(kClusterReveal - kClusterFloor + 1, (
      r: 1.0,
      cells: const {},
    ));
    for (var z = kClusterReveal; z >= kClusterFloor; z--) {
      final r = radius / (256 * math.pow(2, z));
      if (z < kClusterReveal) nodes = _gather(nodes, r, z, () => nextKey--);
      levels[z - kClusterFloor] = List.unmodifiable(nodes);
      // In cells of the radius the level was built with, a phone's view
      // covers about the same handful of cells at every zoom.
      grids[z - kClusterFloor] = (r: r, cells: _gridOf(nodes, r));
    }
    return PlaceClusterIndex._(levels, grids, skipped, placeCount);
  }

  final List<List<ClusterNode>> _levels;

  /// Each level's own nodes in a grid, for [query].
  final List<_Grid> _grids;

  /// Points left out: not drawable, or an id already taken.
  final int skipped;

  /// Places in the index: every level's counts add up to this.
  final int placeCount;

  /// The level a camera at [zoom] shows: whole zooms, clamped to the index,
  /// so everything from [kClusterReveal] in is one level. A NaN zoom shows
  /// the floor rather than throwing, as `floor()` would on it or on an
  /// infinity.
  ///
  /// [revealed] says every place is already standing alone, and then they
  /// stay so down to [kClusterRegroupBelow].
  static int levelFor(double zoom, {bool revealed = false}) {
    if (zoom.isNaN || zoom < kClusterFloor) return kClusterFloor;
    if (zoom >= (revealed ? kClusterRegroupBelow : kClusterReveal) - _zoomSlack) {
      return kClusterReveal;
    }
    return (zoom + _zoomSlack).floor();
  }

  /// The nodes at [level], clamped to [kClusterFloor]..[kClusterReveal]. The
  /// list can't be changed, and is the same list on every call.
  List<ClusterNode> nodesAt(int level) =>
      _levels[level.clamp(kClusterFloor, kClusterReveal) - kClusterFloor];

  /// The node that holds [id] one level below [kClusterReveal]: the bubble a
  /// place comes out of as the map reveals it, or its own single. Null when
  /// the index doesn't hold [id].
  ClusterNode? groupOf(int id) => _groups[id];

  /// Worked out the first time a map opens its bubbles, not in every build.
  late final Map<int, ClusterNode> _groups = {
    for (final node in nodesAt(kClusterReveal - 1))
      for (final id in node.ids) id: node,
  };

  /// The nodes at [level] whose points lie inside the box, edges included:
  /// the markers one view of the map needs. [level] is clamped as [nodesAt]
  /// clamps it.
  ///
  /// They come in the level's own order, the order [nodesAt] gives, so the
  /// same view always lays its markers out in the same order. The list is
  /// new on every call.
  ///
  /// The box never crosses the antimeridian: Explore's camera is contained,
  /// so a view's west edge is never east of its east edge. A box with west
  /// past east, or with a NaN edge, holds nothing.
  ///
  /// A query walks only the grid cells the box covers. When it covers more
  /// cells than the level has nodes (a country seen at street level), a
  /// scan of the level is cheaper and is what runs, so a query never costs
  /// much more than a scan.
  List<ClusterNode> query(
    int level, {
    required double south,
    required double west,
    required double north,
    required double east,
  }) {
    final at = level.clamp(kClusterFloor, kClusterReveal) - kClusterFloor;
    final nodes = _levels[at];
    // Written so a NaN edge fails it too.
    if (!(south <= north && west <= east)) return [];
    bool inside(ClusterNode n) =>
        n.lat >= south && n.lat <= north && n.lon >= west && n.lon <= east;

    // Edges are clamped to the world before they are projected, so an
    // infinite edge walks to the world's edge instead of throwing in
    // floor(). North is the smaller y. One cell of margin all round: a
    // node's y goes through sin and log, and a rounding there must not put
    // a node on the box's very edge into a cell the walk skips. The lat/lon
    // test, not the cell, decides.
    final r = _grids[at].r;
    final x0 = _cell(_x(west.clamp(-180.0, 180.0)), r) - 1;
    final x1 = _cell(_x(east.clamp(-180.0, 180.0)), r) + 1;
    final y0 = _cell(_y(north.clamp(-_maxLat, _maxLat)), r) - 1;
    final y1 = _cell(_y(south.clamp(-_maxLat, _maxLat)), r) + 1;
    if ((x1 - x0 + 1) * (y1 - y0 + 1) > nodes.length) {
      return [
        for (final n in nodes)
          if (inside(n)) n,
      ];
    }

    // The walk covers no more rows than the level has nodes, far fewer than
    // a key's 2^22, so no two walked cells share a key and no node is found
    // twice.
    final cells = _grids[at].cells;
    final hits = <int>[];
    for (var cx = x0; cx <= x1; cx++) {
      for (var cy = y0; cy <= y1; cy++) {
        final cell = cells[cx * _rowCells + cy];
        if (cell == null) continue;
        for (final i in cell) {
          if (inside(nodes[i])) hits.add(i);
        }
      }
    }
    hits.sort();
    return [for (final i in hits) nodes[i]];
  }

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

  /// The latitude at Web Mercator [y], as [ClusterNode.y] has it: the way
  /// back for a marker gliding between two nodes.
  static double latOf(double y) {
    final n = math.pi * (1 - 2 * y);
    return math.atan((math.exp(n) - math.exp(-n)) / 2) * 180 / math.pi;
  }

  static int _cell(double v, double r) => (v / r).floor();

  /// [nodes] by grid cell, [r] wide: each cell's node indices, in list
  /// order.
  static Map<int, List<int>> _gridOf(List<ClusterNode> nodes, double r) {
    final grid = <int, List<int>>{};
    for (var i = 0; i < nodes.length; i++) {
      final n = nodes[i];
      (grid[_cell(n.x, r) * _rowCells + _cell(n.y, r)] ??= []).add(i);
    }
    return grid;
  }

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
    final grid = _gridOf(nodes, r);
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

/// Explore's two indexes for one set of filters. [match] holds the places
/// that pass the filters, drawn bright; [rest] the places a filter hides,
/// drawn faded underneath, so a filter dims the map rather than emptying
/// it. With nothing hidden there is no [rest] to draw.
class ClusterPair {
  const ClusterPair(this.match, this.rest);
  final PlaceClusterIndex match;
  final PlaceClusterIndex? rest;
}

/// Keeps Explore's [ClusterPair] in step with its lists without costing a
/// frame.
///
/// Explore calls [update] from `build()`, with a key made of everything
/// that changes the lists: the place list itself, the search, and the
/// category, rating and cost filters. Most builds change none of them, so
/// an unchanged key costs one `==` and nothing more.
///
/// A 10k-place build takes some 35 ms in the test VM (the timings test
/// prints it), and a phone is slower: too long for one frame. So a
/// big list builds on another isolate while the map keeps showing the
/// clusters it has, and [onReady] says when the new ones are in.
class ClusterBuilder {
  ClusterBuilder({required this.onReady, this.offThreadAbove = 2000});

  /// Called when a pair built on another isolate lands in [current], so the
  /// page can draw again. Never for a pair built during [update], which the
  /// `build()` that called it already draws, and never after [dispose].
  final void Function() onReady;

  /// The most points, match and rest together, that build during [update],
  /// in time for the frame that asked. Past it, the build goes to another
  /// isolate.
  final int offThreadAbove;

  /// The pair the map draws: the newest that has landed, or null before the
  /// first.
  ClusterPair? get current => _current;
  ClusterPair? _current;

  /// The key of the last update that built. It is the last one asked for,
  /// not the last one landed, so repeating the key of a build still in
  /// flight starts nothing. [_noKey] until the first, so a first key of
  /// null still builds.
  Object? _key = _noKey;
  static const Object _noKey = Object();

  /// Bumped by every build and by [dispose]. A result that comes back to a
  /// different number has been overtaken, and is dropped.
  int _generation = 0;
  bool _disposed = false;

  /// Builds running on other isolates, and what [idle] hands out while
  /// there are any.
  int _running = 0;
  Completer<void>? _idle;

  /// Completes once no build is running on another isolate: at once when
  /// none is. A dropped result is waited for too, so a test can see that it
  /// stayed dropped; a page that wants the clusters listens to [onReady]
  /// instead.
  Future<void> get idle => _idle?.future ?? Future<void>.value();

  /// Rebuilds only when [key] differs (==) from the last one; [split] runs
  /// only then, and gives the match and rest lists.
  void update(
    Object? key,
    (List<ClusterPoint>, List<ClusterPoint>) Function() split,
  ) {
    if (_disposed || key == _key) return;
    final (match, rest) = split();
    // Taken only once split has given the lists: one that throws leaves the
    // builder as it was, so the next update tries again.
    _key = key;
    final generation = ++_generation;
    if (match.length + rest.length <= offThreadAbove) {
      _current = _pairOf(match, rest);
      return;
    }
    unawaited(_buildOffThread(generation, match, rest));
  }

  /// Drops any build in flight and makes [update] do nothing from now on.
  /// An isolate already running still finishes; its result goes nowhere.
  void dispose() {
    _disposed = true;
    _generation++;
  }

  Future<void> _buildOffThread(
    int generation,
    List<ClusterPoint> match,
    List<ClusterPoint> rest,
  ) async {
    _running++;
    _idle ??= Completer<void>();
    try {
      ClusterPair pair;
      try {
        pair = await _offThread(match, rest);
      } catch (_) {
        // The isolate could not start, or the lists or the result could not
        // cross. The same build on this thread is correct, only slower, and
        // better than clusters stuck on the old filters.
        if (generation != _generation) return;
        try {
          pair = _pairOf(match, rest);
        } catch (_) {
          // build() leaves out what it can't draw rather than throwing, so
          // only running out of memory gets here. The map keeps the
          // clusters it has, and the next update builds again rather than
          // taking this key as done.
          if (generation == _generation) _key = _noKey;
          return;
        }
      }
      if (generation != _generation) return;
      _current = pair;
      onReady();
    } finally {
      if (--_running == 0) {
        final idle = _idle;
        _idle = null;
        idle?.complete();
      }
    }
  }

  /// A static, so the closure sent to the isolate holds the two lists and
  /// nothing else. One made in an instance method can carry `this`, and
  /// with it [onReady] and the page state behind it, which can't be sent.
  static Future<ClusterPair> _offThread(
    List<ClusterPoint> match,
    List<ClusterPoint> rest,
  ) => Isolate.run(() => _pairOf(match, rest), debugName: 'place clusters');

  static ClusterPair _pairOf(
    List<ClusterPoint> match,
    List<ClusterPoint> rest,
  ) => ClusterPair(
    PlaceClusterIndex.build(match),
    rest.isEmpty ? null : PlaceClusterIndex.build(rest),
  );
}
