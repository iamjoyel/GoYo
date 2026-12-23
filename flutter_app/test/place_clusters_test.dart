import 'dart:async';
import 'dart:io';
import 'dart:isolate';
import 'dart:math' as math;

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
        // From the reveal in, nothing is gathered.
        for (var level = kClusterReveal; level <= kClusterTop; level++) {
          expect(index.nodesAt(level), hasLength(n), reason: 'level $level');
          expect(index.nodesAt(level).every((node) => node.isSingle), isTrue);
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
        (10.0, 10),
        (10.99, 10),
        // From here in the places all stand alone, so it is one level.
        (11.0, 11),
        (17.5, 11),
        (18.0, 11),
        (25.0, 11),
        // A flight to a whole zoom can land a hair short of it.
        (10.9999999, 11),
        (8.9999999, 9),
      ];
      for (final (zoom, level) in cases) {
        expect(PlaceClusterIndex.levelFor(zoom), level, reason: '$zoom');
      }
      expect(PlaceClusterIndex.levelFor(double.nan), 4);
      // floor() throws on an infinity, and a camera can report one.
      expect(PlaceClusterIndex.levelFor(double.infinity), 11);
      expect(PlaceClusterIndex.levelFor(double.negativeInfinity), 4);
    });

    test('once revealed, places gather again only below 10.8', () {
      int level(double zoom) =>
          PlaceClusterIndex.levelFor(zoom, revealed: true);
      expect(level(11.4), 11);
      expect(level(10.9), 11);
      expect(level(10.8), 11);
      expect(level(10.79), 10);
      expect(level(9.5), 9);
      expect(level(double.nan), 4);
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

  group('viewport queries', () {
    final index = PlaceClusterIndex.build(ukPoints(10000));

    // What a query has to give: every node of the level inside the box,
    // edges included, in the level's own order.
    List<int> scan(int level, double s, double w, double n, double e) => [
      for (final node in index.nodesAt(level))
        if (node.lat >= s && node.lat <= n && node.lon >= w && node.lon <= e)
          node.key,
    ];

    List<int> keys(List<ClusterNode> nodes) => [for (final n in nodes) n.key];

    test('random boxes at random levels match a scan of the level', () {
      final rnd = math.Random(11);
      for (var i = 0; i < 50; i++) {
        final level =
            kClusterFloor + rnd.nextInt(kClusterTop - kClusterFloor + 1);
        // Centred on one of the level's own nodes, so no box is trivially
        // empty; from a street across to half the country, so a query
        // walks a few cells or more cells than the level has nodes.
        final nodes = index.nodesAt(level);
        final c = nodes[rnd.nextInt(nodes.length)];
        final half = 0.001 * math.pow(3000, rnd.nextDouble());
        final s = c.lat - half, n = c.lat + half;
        final w = c.lon - half * 1.6, e = c.lon + half * 1.6;
        expect(
          keys(index.query(level, south: s, west: w, north: n, east: e)),
          scan(level, s, w, n, e),
          reason: 'box $i at level $level',
        );
      }
    });

    test('a box drawn tight on a node still holds it', () {
      for (var level = kClusterFloor; level <= kClusterTop; level++) {
        final nodes = index.nodesAt(level);
        for (final node in [
          nodes.first,
          nodes[nodes.length ~/ 2],
          nodes.last,
        ]) {
          expect(
            index.query(
              level,
              south: node.lat,
              west: node.lon,
              north: node.lat,
              east: node.lon,
            ),
            [same(node)],
            reason: 'node ${node.key} at level $level',
          );
        }
      }
    });

    test('the whole UK, or the whole world, holds the whole level', () {
      for (var level = kClusterFloor; level <= kClusterTop; level++) {
        final all = keys(index.nodesAt(level));
        expect(
          keys(index.query(level, south: 49, west: -7, north: 59.5, east: 2.5)),
          all,
          reason: 'level $level',
        );
        expect(
          keys(
            index.query(level, south: -90, west: -180, north: 90, east: 180),
          ),
          all,
          reason: 'level $level',
        );
      }
    });

    test('a box with no places in it is empty', () {
      for (var level = kClusterFloor; level <= kClusterTop; level++) {
        // Mid-Atlantic.
        expect(
          index.query(level, south: 40, west: -40, north: 45, east: -30),
          isEmpty,
          reason: 'level $level',
        );
      }
    });

    test('levels clamp, and a box the map cannot have does not throw', () {
      List<int> at(int level) =>
          keys(index.query(level, south: 51, west: -1, north: 52, east: 0));
      expect(at(30), at(kClusterTop));
      expect(at(2), at(kClusterFloor));
      // NaN edges hold nothing; infinite ones hold everything.
      expect(
        index.query(10, south: double.nan, west: -1, north: 52, east: 0),
        isEmpty,
      );
      expect(
        keys(
          index.query(
            10,
            south: double.negativeInfinity,
            west: double.negativeInfinity,
            north: double.infinity,
            east: double.infinity,
          ),
        ),
        keys(index.nodesAt(10)),
      );
      // West past east would cross the antimeridian, which Explore's
      // contained camera never asks for.
      expect(index.query(10, south: 51, west: 0, north: 52, east: -1), isEmpty);
    });

    test('a place drawn at Mercator\'s edge is found by a box past it', () {
      // The node sits at the clamped 85.05, and a camera's north edge can
      // be anywhere above it: the walk must clamp the box as the build
      // clamped the node. Many places, so the walk runs and not a scan.
      final edge = PlaceClusterIndex.build([
        ...ukPoints(10000),
        const ClusterPoint(20001, 89, 10),
      ]);
      for (final north in [85.06, 89.0, 90.0]) {
        expect(
          keys(
            edge.query(
              kClusterTop,
              south: 85.051,
              west: 9.9999,
              north: north,
              east: 10.0001,
            ),
          ),
          [20001],
          reason: 'north $north',
        );
      }
    });
  });

  group('guarantees', () {
    // The radius level z was built with, in unit coordinates.
    double rAt(int z) => kClusterRadius / (256 * math.pow(2, z));

    for (final n in [1000, 5000, 10000]) {
      test('$n places: no two markers overlap at a level that gathers', () {
        final index = PlaceClusterIndex.build(ukPoints(n));
        for (var z = kClusterFloor; z < kClusterReveal; z++) {
          final nodes = index.nodesAt(z);
          final r = rAt(z);
          // In cells r wide, any two nodes within r of each other sit in
          // the 3 × 3 cells around one of them, so no pair is missed.
          (int, int) cellOf(ClusterNode node) =>
              ((node.x / r).floor(), (node.y / r).floor());
          final grid = <(int, int), List<ClusterNode>>{};
          for (final node in nodes) {
            (grid[cellOf(node)] ??= []).add(node);
          }
          final close = <String>[];
          for (final a in nodes) {
            final (cx, cy) = cellOf(a);
            for (var dx = -1; dx <= 1; dx++) {
              for (var dy = -1; dy <= 1; dy++) {
                for (final b in grid[(cx + dx, cy + dy)] ?? const []) {
                  if (identical(a, b)) continue;
                  final ex = b.x - a.x, ey = b.y - a.y;
                  if (ex * ex + ey * ey <= r * r) {
                    close.add('${a.key}~${b.key}');
                  }
                }
              }
            }
          }
          expect(close, isEmpty, reason: 'level $z');
        }
      });

      test('$n places: a cluster splits at its splitZoom, not before', () {
        final index = PlaceClusterIndex.build(ukPoints(n));
        // Which node holds each place, level by level.
        final holder = [
          for (var z = kClusterFloor; z <= kClusterReveal; z++)
            {
              for (final node in index.nodesAt(z))
                for (final id in node.ids) id: node,
            },
        ];
        final bad = <String>[];
        for (var z = kClusterFloor; z < kClusterReveal; z++) {
          for (final node in index.nodesAt(z)) {
            if (node.isSingle) continue;
            final split = node.splitZoom;
            // So a tap on any bubble can always reach its pins.
            if (split > kClusterReveal) bad.add('${node.key} never splits');
            if (split <= z) {
              bad.add('${node.key} at $z splits at $split');
              continue;
            }
            // Until the split it is the same marker; at it, two or more
            // nodes hold exactly its places, so a tap there shows them apart.
            final before = holder[split - 1 - kClusterFloor][node.minId];
            if (!identical(before, node)) {
              bad.add('${node.key} at $z has already split at ${split - 1}');
            }
            final parts = <ClusterNode>{
              for (final id in node.ids) holder[split - kClusterFloor][id]!,
            };
            final together = [for (final p in parts) ...p.ids]..sort();
            if (parts.length < 2 ||
                together.join(',') != ([...node.ids]..sort()).join(',')) {
              bad.add('${node.key} at $z is ${parts.length} at $split');
            }
          }
        }
        expect(bad, isEmpty);
      });
    }

    test('places at one spot, or a metre apart, are one bubble until the '
        'reveal, then each a marker of its own', () {
      final index = PlaceClusterIndex.build([
        for (var id = 1; id <= 100; id++) ClusterPoint(id, 52.0, -1.0),
        // 0.000009° of latitude is 1 m.
        const ClusterPoint(101, 52.000009, -1.0),
      ]);
      final ids = [for (var id = 1; id <= 101; id++) id];
      for (var z = kClusterFloor; z < kClusterReveal; z++) {
        final bubble = index.nodesAt(z).single;
        expect([...bubble.ids]..sort(), ids, reason: 'level $z');
        expect(bubble.splitZoom, kClusterReveal);
      }
      for (var z = kClusterReveal; z <= kClusterTop; z++) {
        final nodes = index.nodesAt(z);
        expect(nodes.every((n) => n.isSingle), isTrue, reason: 'level $z');
        expect([for (final n in nodes) n.key]..sort(), ids);
      }
    });

    test('places standing alone come north to south, so the nearer pin is '
        'drawn over the further one', () {
      final nodes = PlaceClusterIndex.build(
        ukPoints(1000),
      ).nodesAt(kClusterReveal);
      for (var i = 1; i < nodes.length; i++) {
        expect(nodes[i].lat, lessThanOrEqualTo(nodes[i - 1].lat));
      }
    });

    test('groupOf is the bubble a place came out of', () {
      final index = PlaceClusterIndex.build(ukPoints(1000));
      for (final node in index.nodesAt(kClusterReveal - 1)) {
        for (final id in node.ids) {
          expect(index.groupOf(id), same(node));
        }
      }
      expect(index.groupOf(5000), isNull);
    });

    test('latOf undoes the projection', () {
      for (final node in PlaceClusterIndex.build(
        ukPoints(200),
      ).nodesAt(kClusterReveal)) {
        expect(PlaceClusterIndex.latOf(node.y), closeTo(node.lat, 1e-9));
      }
    });

    test('the same places in any order give the same nodes', () {
      final points = ukPoints(5000);
      final shuffled = [...points]..shuffle(math.Random(3));
      final a = PlaceClusterIndex.build(points);
      final b = PlaceClusterIndex.build(shuffled);
      // Everything but the key, which only has to be unique.
      List<String> shape(PlaceClusterIndex index, int z) => [
        for (final n in index.nodesAt(z))
          '${([...n.ids]..sort()).join(',')} at ${n.lat},${n.lon} '
              'split ${n.splitZoom} '
              'in ${n.south},${n.west},${n.north},${n.east}',
      ]..sort();
      for (var z = kClusterFloor; z <= kClusterTop; z++) {
        expect(shape(b, z), shape(a, z), reason: 'level $z');
      }
    });
  });

  group('timings', () {
    test('a build, and phone-sized views, at 1k, 5k and 10k places', () {
      for (final n in [1000, 5000, 10000]) {
        final points = ukPoints(n);
        final build = Stopwatch()..start();
        final index = PlaceClusterIndex.build(points);
        final buildMs = build.elapsedMilliseconds;

        final rnd = math.Random(5);
        final micros = <double>[];
        var found = 0;
        for (var i = 0; i < 200; i++) {
          final level = 6 + rnd.nextInt(kClusterTop - 6 + 1);
          final c = points[rnd.nextInt(points.length)];
          final box = _phoneView(c.lat, c.lon, level);
          final q = Stopwatch()..start();
          found += index
              .query(
                level,
                south: box.south,
                west: box.west,
                north: box.north,
                east: box.east,
              )
              .length;
          q.stop();
          micros.add(q.elapsedTicks * 1e6 / q.frequency);
        }
        micros.sort();
        // Nearest rank.
        double pct(double p) => micros[(p * micros.length).ceil() - 1];
        // ignore: avoid_print
        print(
          'clusters $n: build $buildMs ms, '
          'query p50 ${pct(0.5).toStringAsFixed(1)} µs, '
          'p95 ${pct(0.95).toStringAsFixed(1)} µs',
        );
        // Every view is centred on a place, so a view that finds nothing
        // would mean the boxes are wrong, not that the queries are fast.
        expect(found, greaterThan(0));
        // Gross bounds only, so a slow CI machine doesn't flake: the
        // numbers themselves are read from the log.
        expect(buildMs, lessThan(3000));
        expect(pct(0.95), lessThan(20000));
      }
    });
  });

  group('builder', () {
    // Far longer than any of these builds takes, so a timeout means a result
    // that never came rather than a slow machine.
    const wait = Duration(seconds: 10);

    // Explore's lists for one set of filters: what passes them, and what
    // they hide.
    (List<ClusterPoint>, List<ClusterPoint>) Function() splitOf(
      List<ClusterPoint> match, [
      List<ClusterPoint> rest = const [],
    ]) =>
        () => (match, rest);

    List<int> keys(List<ClusterNode> nodes) => [for (final n in nodes) n.key];

    test('the same key does nothing; a new key rebuilds', () {
      var splits = 0;
      var readies = 0;
      final builder = ClusterBuilder(onReady: () => readies++);
      addTearDown(builder.dispose);
      (List<ClusterPoint>, List<ClusterPoint>) split() {
        splits++;
        return (ukPoints(100), const <ClusterPoint>[]);
      }

      // Explore's key is a record, equal when every field is.
      builder.update(('all', 4.0), split);
      final first = builder.current;
      expect(first, isNotNull);
      builder.update(('all', 4.0), split);
      expect(splits, 1);
      expect(builder.current, same(first));

      builder.update(('cafe', 4.0), split);
      expect(splits, 2);
      expect(builder.current, isNot(same(first)));
      expect(readies, 0);
    });

    test('the first update builds even when its key is null', () {
      var splits = 0;
      final builder = ClusterBuilder(onReady: () {});
      addTearDown(builder.dispose);
      (List<ClusterPoint>, List<ClusterPoint>) split() {
        splits++;
        return (ukPoints(10), const <ClusterPoint>[]);
      }

      builder.update(null, split);
      expect(builder.current, isNotNull);
      builder.update(null, split);
      expect(splits, 1);
    });

    test('up to offThreadAbove points build at once, with no onReady', () {
      var readies = 0;
      final builder = ClusterBuilder(onReady: () => readies++);
      addTearDown(builder.dispose);
      final points = ukPoints(2000);
      builder.update(1, splitOf(points.sublist(0, 1500), points.sublist(1500)));
      // Set before update returns, so the build() that called it draws it.
      final pair = builder.current!;
      expect(pair.match.placeCount, 1500);
      expect(pair.rest!.placeCount, 500);
      expect(readies, 0);
    });

    test('an empty rest list gives no rest index', () {
      final builder = ClusterBuilder(onReady: () {});
      addTearDown(builder.dispose);
      builder.update(1, splitOf(ukPoints(100)));
      expect(builder.current!.rest, isNull);
    });

    test('3,000 points build off this thread, then onReady fires', () async {
      final ready = Completer<void>();
      var readies = 0;
      final builder = ClusterBuilder(
        onReady: () {
          readies++;
          if (!ready.isCompleted) ready.complete();
        },
      );
      addTearDown(builder.dispose);
      builder.update('small', splitOf(ukPoints(100)));
      final small = builder.current;

      final points = ukPoints(3000);
      final match = points.sublist(0, 2000), rest = points.sublist(2000);
      builder.update('big', splitOf(match, rest));
      // Until the new pair lands the map keeps the clusters it has.
      expect(builder.current, same(small));

      await ready.future.timeout(wait);
      await builder.idle.timeout(wait);
      expect(readies, 1);
      final pair = builder.current!;
      expect(pair.rest!.placeCount, 1000);
      // What came back from the other isolate is the index a build here
      // gives, its query grids included.
      final here = PlaceClusterIndex.build(match);
      for (var z = kClusterFloor; z <= kClusterTop; z++) {
        final want = keys(here.nodesAt(z));
        expect(keys(pair.match.nodesAt(z)), want, reason: 'level $z');
        expect(
          keys(
            pair.match.query(z, south: 49, west: -7, north: 59.5, east: 2.5),
          ),
          want,
          reason: 'level $z',
        );
      }
    });

    test('an index crosses isolates, so big builds never fall back', () async {
      // The fallback would hide an index that can't be sent: every test
      // above would still pass, with each big build back on this thread.
      // The points go over, and the index comes back, as in a big build.
      final points = ukPoints(3000);
      final index = await Isolate.run(() => PlaceClusterIndex.build(points));
      expect(index.placeCount, 3000);
    });

    test('repeating the key of a build in flight starts nothing', () async {
      var splits = 0;
      var readies = 0;
      final builder = ClusterBuilder(onReady: () => readies++);
      addTearDown(builder.dispose);
      (List<ClusterPoint>, List<ClusterPoint>) split() {
        splits++;
        return (ukPoints(3000), const <ClusterPoint>[]);
      }

      builder.update(1, split);
      builder.update(1, split);
      expect(splits, 1);
      await builder.idle.timeout(wait);
      expect(readies, 1);
    });

    test('a result overtaken by a newer update is dropped', () async {
      var readies = 0;
      final builder = ClusterBuilder(onReady: () => readies++);
      addTearDown(builder.dispose);
      builder.update(1, splitOf(ukPoints(3000)));
      builder.update(2, splitOf(ukPoints(3500, seed: 9)));
      await builder.idle.timeout(wait);
      // Whichever isolate finished first, only the second build landed.
      expect(readies, 1);
      expect(builder.current!.match.placeCount, 3500);
    });

    test('a result overtaken by a small build is dropped too', () async {
      var readies = 0;
      final builder = ClusterBuilder(onReady: () => readies++);
      addTearDown(builder.dispose);
      builder.update(1, splitOf(ukPoints(3000)));
      builder.update(2, splitOf(ukPoints(100)));
      expect(builder.current!.match.placeCount, 100);
      await builder.idle.timeout(wait);
      // The big build comes back later and must not paint over the newer
      // small one.
      expect(readies, 0);
      expect(builder.current!.match.placeCount, 100);
    });

    test('a key asked for again after another builds again', () async {
      // The key compared is the last one asked for: going back to the
      // first filters after a small detour must not count as no change.
      var splits = 0;
      var readies = 0;
      final builder = ClusterBuilder(onReady: () => readies++);
      addTearDown(builder.dispose);
      (List<ClusterPoint>, List<ClusterPoint>) big() {
        splits++;
        return (ukPoints(3000), const <ClusterPoint>[]);
      }

      builder.update('a', big);
      builder.update('b', splitOf(ukPoints(100)));
      builder.update('a', big);
      expect(splits, 2);
      await builder.idle.timeout(wait);
      // The first big build was overtaken; the second is the one in.
      expect(readies, 1);
      expect(builder.current!.match.placeCount, 3000);
    });

    test('after dispose nothing lands, and update does nothing', () async {
      var readies = 0;
      var splits = 0;
      final builder = ClusterBuilder(onReady: () => readies++);
      builder.update(1, splitOf(ukPoints(3000)));
      builder.dispose();
      builder.update(2, () {
        splits++;
        return (ukPoints(10), const <ClusterPoint>[]);
      });
      expect(splits, 0);
      await builder.idle.timeout(wait);
      expect(readies, 0);
      expect(builder.current, isNull);
    });

    test('a list that cannot go to another isolate builds here', () async {
      // A Finalizer can't be sent between isolates, so neither can a point
      // holding one: the isolate's message fails, as it would for an
      // isolate that can't start.
      final points = [
        ...ukPoints(2999),
        _Unsendable(3000, 52.0, -1.0, Finalizer<Object>((_) {})),
      ];
      await expectLater(
        () => Isolate.run(() => points.length),
        throwsA(isA<ArgumentError>()),
      );

      final ready = Completer<void>();
      final builder = ClusterBuilder(onReady: ready.complete);
      addTearDown(builder.dispose);
      builder.update(1, splitOf(points));
      await ready.future.timeout(wait);
      expect(builder.current!.match.placeCount, 3000);
    });
  });
}

/// A place that can't cross to another isolate, for the builder's fallback.
class _Unsendable extends ClusterPoint {
  _Unsendable(super.id, super.lat, super.lon, this.hold);

  /// Something that can't be sent: a [Finalizer].
  final Object hold;
}

/// A 412 × 915 px phone view at [zoom], centred on ([lat], [lon]), as the
/// lat/lon box the map's camera would report: Web Mercator, 256 px tiles.
({double south, double west, double north, double east}) _phoneView(
  double lat,
  double lon,
  int zoom,
) {
  final world = 256 * math.pow(2, zoom);
  final x = lon / 360 + 0.5;
  final s = math.sin(lat * math.pi / 180);
  final y = 0.5 - math.log((1 + s) / (1 - s)) / (4 * math.pi);
  final halfW = 412 / 2 / world, halfH = 915 / 2 / world;
  double latAt(double y) =>
      (2 * math.atan(math.exp(math.pi * (1 - 2 * y))) - math.pi / 2) *
      180 /
      math.pi;
  return (
    south: latAt(y + halfH),
    west: (x - halfW - 0.5) * 360,
    north: latAt(y - halfH),
    east: (x + halfW - 0.5) * 360,
  );
}
