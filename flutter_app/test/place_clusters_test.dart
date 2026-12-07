import 'dart:io';

import 'package:flutter_app/services/place_clusters.dart';
import 'package:flutter_app/widgets/globe_config.dart';
import 'package:flutter_test/flutter_test.dart';

import 'cluster_fixtures.dart';

/// The Explore map's cluster index: every place in exactly one node at every
/// level, points the map can't draw left out, and levels that match the
/// zooms the map can reach.
void main() {
  group('every place in exactly one node', () {
    for (final n in [1000, 5000, 10000]) {
      test('$n places, at every level from the floor to the top', () {
        final points = ukPoints(n);
        final index = PlaceClusterIndex.build(points);
        expect(index.skipped, 0);
        expect(index.placeCount, n);

        final want = [for (final p in points) p.id]..sort();
        for (var level = kClusterFloor; level <= kClusterTop; level++) {
          final nodes = index.nodesAt(level);
          final got = [for (final node in nodes) ...node.ids]..sort();
          // A mismatch here is a place missing or drawn twice at this zoom.
          expect(got, want, reason: 'level $level');
          expect(
            [
              for (final node in nodes)
                if (node.count != node.ids.length) node.key,
            ],
            isEmpty,
            reason: 'level $level',
          );
          // Going down a level only ever merges, so it never adds a marker.
          if (level < kClusterTop) {
            expect(
              nodes.length,
              lessThanOrEqualTo(index.nodesAt(level + 1).length),
              reason: 'level $level',
            );
          }
        }
        // At the floor a whole country of places has gathered into bubbles.
        expect(
          index.nodesAt(kClusterFloor).length,
          lessThan(index.nodesAt(kClusterTop).length),
        );
      });
    }
  });

  group('points the map cannot draw', () {
    test(
      'non-finite, out-of-range and (0, 0) points are left out and counted',
      () {
        final index = PlaceClusterIndex.build(const [
          ClusterPoint(1, double.nan, -1),
          ClusterPoint(2, 52, double.nan),
          ClusterPoint(3, double.infinity, -1),
          ClusterPoint(4, double.negativeInfinity, -1),
          ClusterPoint(5, 52, double.infinity),
          ClusterPoint(6, 90.5, -1),
          ClusterPoint(7, -91, -1),
          ClusterPoint(8, 52, 180.5),
          ClusterPoint(9, 52, -181),
          ClusterPoint(10, 0, 0),
          ClusterPoint(11, 52, -1.5),
          // Only the exact (0, 0) fallback is refused, not the equator.
          ClusterPoint(12, 0, 10),
        ]);
        expect(index.skipped, 10);
        expect(index.placeCount, 2);
        for (var level = kClusterFloor; level <= kClusterTop; level++) {
          final ids = [for (final n in index.nodesAt(level)) ...n.ids]..sort();
          expect(ids, [11, 12], reason: 'level $level');
        }
      },
    );

    test('a repeated id keeps its first point, and the repeat is counted', () {
      final index = PlaceClusterIndex.build(const [
        ClusterPoint(7, 52, -1),
        ClusterPoint(7, 55, -3),
        ClusterPoint(8, 53, -2),
      ]);
      expect(index.skipped, 1);
      expect(index.placeCount, 2);
      final seven = index
          .nodesAt(kClusterTop)
          .singleWhere((n) => n.ids.contains(7));
      expect(seven.lat, 52);
      expect(seven.lon, -1);
      final atFloor = [for (final n in index.nodesAt(kClusterFloor)) ...n.ids];
      expect(atFloor.where((id) => id == 7), hasLength(1));
    });

    test('a valid place past Mercator\'s edge is kept, drawn at the edge', () {
      final index = PlaceClusterIndex.build(const [
        ClusterPoint(1, 89, 10),
        ClusterPoint(2, -90, -20),
      ]);
      expect(index.skipped, 0);
      final top = index.nodesAt(kClusterTop);
      final north = top.singleWhere((n) => n.key == 1);
      expect(north.lat, lessThanOrEqualTo(85.0512));
      expect(north.lat, greaterThan(85.05));
      expect(north.y.isFinite, isTrue);
      final south = top.singleWhere((n) => n.key == 2);
      expect(south.lat, greaterThanOrEqualTo(-85.0512));
      expect(south.y.isFinite, isTrue);
    });
  });

  group('levels', () {
    test('levelFor floors the zoom into the levels the map has', () {
      const cases = [
        (3.2, 4),
        (4.0, 4),
        (6.99, 6),
        (17.5, 17),
        (18.0, 18),
        (25.0, 18),
      ];
      for (final (zoom, level) in cases) {
        expect(PlaceClusterIndex.levelFor(zoom), level, reason: '$zoom');
      }
      expect(PlaceClusterIndex.levelFor(double.nan), 4);
      // floor() throws on an infinity, and a camera can report one.
      expect(PlaceClusterIndex.levelFor(double.infinity), 18);
      expect(PlaceClusterIndex.levelFor(double.negativeInfinity), 4);
    });

    test('nodesAt clamps a level outside the index to its nearest end', () {
      final index = PlaceClusterIndex.build(ukPoints(200));
      expect(index.nodesAt(2), same(index.nodesAt(kClusterFloor)));
      expect(index.nodesAt(30), same(index.nodesAt(kClusterTop)));
    });

    test('the floor and the top are Explore\'s own zoom limits', () {
      // A copy rather than an import keeps the engine free of widget code;
      // this keeps the copy honest.
      expect(kClusterFloor.toDouble(), GlobeConfig.floorZoom);
      final s = File(
        'lib/explore_page.dart',
      ).readAsStringSync().replaceAll('\r\n', '\n');
      expect(s, contains('maxZoom: ${kClusterTop.toDouble()}'));
      expect(s, contains('minZoom: GlobeConfig.floorZoom'));
    });
  });
}
