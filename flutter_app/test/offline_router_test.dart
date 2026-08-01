import 'package:flutter_app/services/offline_router.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:latlong2/latlong.dart';

/// A unit square of four nodes (~1.1 km/side near the equator) plus a diagonal:
///
///   4 ── e34 ── 3
///   │         ╱ │
///  e41   e13    e23
///   │   ╱       │
///   1 ── e12 ── 2
List<RoadEdge> _square({bool diagonalOneway = false, bool withDiagonal = true}) {
  const n1 = LatLng(0.000, 0.000);
  const n2 = LatLng(0.000, 0.010);
  const n3 = LatLng(0.010, 0.010);
  const n4 = LatLng(0.010, 0.000);
  final edges = <RoadEdge>[
    RoadEdge(1, 2, 0, false, [n1, n2]),
    RoadEdge(2, 3, 0, false, [n2, n3]),
    RoadEdge(3, 4, 0, false, [n3, n4]),
    RoadEdge(4, 1, 0, false, [n4, n1]),
  ];
  if (withDiagonal) {
    edges.add(diagonalOneway
        ? const RoadEdge(3, 1, 0, true, [n3, n1]) // one-way 3→1 only
        : const RoadEdge(1, 3, 0, false, [n1, n3]));
  }
  return edges;
}

const _nodes = [
  RoadNode(1, 0.000, 0.000),
  RoadNode(2, 0.000, 0.010),
  RoadNode(3, 0.010, 0.010),
  RoadNode(4, 0.010, 0.000),
];

void main() {
  test('takes the diagonal shortcut when it exists', () {
    final r = OfflineRouter(_nodes, _square());
    final res = r.route(const LatLng(0, 0), const LatLng(0.010, 0.010));
    expect(res, isNotNull);
    // Diagonal ≈1574 m; going around two sides ≈2226 m.
    expect(res!.distanceM, greaterThan(1500));
    expect(res.distanceM, lessThan(1700));
    expect(res.geometry.first.latitude, closeTo(0, 1e-4));
    expect(res.geometry.last.longitude, closeTo(0.010, 1e-4));
  });

  test('a one-way diagonal forces the detour around the square', () {
    final r = OfflineRouter(_nodes, _square(diagonalOneway: true));
    final res = r.route(const LatLng(0, 0), const LatLng(0.010, 0.010));
    expect(res, isNotNull);
    // Can't use 3→1 backward, so it must travel two full sides.
    expect(res!.distanceM, greaterThan(2000));
    expect(res.distanceM, lessThan(2400));
  });

  test('returns null when the destination is on a disconnected component', () {
    final edges = _square(withDiagonal: false)
      ..add(const RoadEdge(5, 6, 0, false,
          [LatLng(1.000, 1.000), LatLng(1.000, 1.010)]));
    final nodes = [
      ..._nodes,
      const RoadNode(5, 1.000, 1.000),
      const RoadNode(6, 1.000, 1.010),
    ];
    final r = OfflineRouter(nodes, edges);
    final res = r.route(const LatLng(0, 0), const LatLng(1.000, 1.005));
    expect(res, isNull);
  });

  test('snaps a point to the nearest edge and projects onto it', () {
    final r = OfflineRouter(_nodes, _square());
    final s = r.snap(const LatLng(0.001, 0.005)); // just north of the bottom edge
    expect(s, isNotNull);
    expect(s!.edge.from, 1);
    expect(s.edge.to, 2);
    expect(s.point.latitude, closeTo(0.0, 1e-4)); // projected down onto e12
    expect(s.point.longitude, closeTo(0.005, 1e-4));
    expect(s.distToPoint, closeTo(111, 40)); // ~0.001° ≈ 111 m away
  });

  test('two points on the same street route directly, no detour', () {
    final edge = const RoadEdge(1, 2, 0, false,
        [LatLng(0.0, 0.0), LatLng(0.0, 0.010)]);
    final r = OfflineRouter(
      const [RoadNode(1, 0.0, 0.0), RoadNode(2, 0.0, 0.010)],
      [edge],
    );
    final res = r.route(const LatLng(0.0001, 0.002), const LatLng(0.0001, 0.008));
    expect(res, isNotNull);
    // 0.006° along the street ≈ 668 m — a direct slice, not a lap of the block.
    expect(res!.distanceM, closeTo(668, 40));
    expect(res.geometry.first.longitude, closeTo(0.002, 1e-3));
    expect(res.geometry.last.longitude, closeTo(0.008, 1e-3));
  });

  test('an empty graph yields no route', () {
    final r = OfflineRouter(const [], const []);
    expect(r.isEmpty, isTrue);
    expect(r.route(const LatLng(0, 0), const LatLng(1, 1)), isNull);
  });
}
