import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_app/app_theme.dart';
import 'package:flutter_app/explore_page.dart';
import 'package:flutter_app/services/api_cache.dart';
import 'package:flutter_app/services/place_clusters.dart';
import 'package:flutter_app/services/saved_spots_store.dart';
import 'package:flutter_app/widgets/cluster_bubble.dart';
import 'package:flutter_map/flutter_map.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:latlong2/latlong.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'cluster_fixtures.dart';

/// Explore's map draws the cluster index: numbered bubbles where pins would
/// pile up, single pins where they stand apart. A thousand UK places used to
/// be a Marker each, culled to the screen and thinned by `topmostPins`, and
/// zoomed out they heaped on top of one another.
///
/// Every test reads the markers Explore hands the map and maps them back to
/// the nodes of an index built here from the same rows: a pin's key is its
/// place id, a bubble's its node's key. So "no spot missing, none doubled"
/// is checked against the engine itself, not a copy of its rules.
void main() {
  setUpAll(() => GoogleFonts.config.allowRuntimeFetching = false);

  final cache = ApiCache.instance;
  final store = SavedSpotsStore.instance;

  /// The rows `/api/app/places` answers with, set by each test.
  late List<Map<String, dynamic>> rows;

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    cache.resetForTest();
    cache.fetcher = (uri, {headers}) async => http.Response(
      uri.path == '/api/app/places' ? jsonEncode(rows) : '[]',
      200,
    );
    store.resetForTest();
    store.client = MockClient((_) async => http.Response('[]', 200));
  });

  tearDown(() {
    cache.resetForTest();
    store.resetForTest();
  });

  Future<void> settle(WidgetTester tester) async {
    for (var i = 0; i < 5; i++) {
      await tester.pump(const Duration(milliseconds: 50));
    }
  }

  /// [active] only where a test needs the map's eased moves, which jump off
  /// screen; such a test pumps an empty box at the end, so the poller goes.
  /// [calm] is the traveller asking for less motion.
  Future<void> pumpExplore(
    WidgetTester tester, {
    bool active = false,
    bool calm = false,
  }) async {
    await tester.pumpWidget(
      MaterialApp(
        theme: buildGoYoTheme(
          dark: false,
          systemBars: SystemUiOverlayStyle.dark,
        ),
        builder: calm
            ? (context, child) => MediaQuery(
                data: MediaQuery.of(context).copyWith(disableAnimations: true),
                child: child!,
              )
            : null,
        // Not active by default: the 5-minute poll is ForegroundPoller's
        // own business.
        home: Scaffold(body: ExplorePage(active: active)),
      ),
    );
    await settle(tester);
  }

  MapController controllerOf(WidgetTester tester) =>
      tester.widget<FlutterMap>(find.byType(FlutterMap)).mapController!;

  /// The spot markers Explore hands the map, before the map culls the ones
  /// off screen. The "you are here" layer only exists once located.
  List<Marker> markersOf(WidgetTester tester) =>
      tester.widgetList<MarkerLayer>(find.byType(MarkerLayer)).first.markers;

  final pins = find.byWidgetPredicate(
    (w) => w.runtimeType.toString() == '_MapPin',
  );

  /// The index node a marker stands for, by its key: a place id for a pin, a
  /// node's key for a bubble, 'stack<key>' for a stack's pin. A faded
  /// marker's key is the bright one's, marked ('faded', …), since both
  /// indexes number their groups from -1.
  int nodeKeyOf(Marker m) {
    final key = m.key;
    if (key is ValueKey) {
      var value = key.value;
      if (value case ('faded', final Object bright)) value = bright;
      if (value is int) return value;
      if (value is String && value.startsWith('stack')) {
        return int.parse(value.substring('stack'.length));
      }
    }
    fail('marker at ${m.point} has no node key: $key');
  }

  /// Checks the markers against [points]' own index at the camera's level:
  /// each is a node of that level (a bubble with that node's count), no
  /// place is in two of them, and every place inside the camera's visible
  /// bounds is in one. Returns how many places the view holds.
  int expectEachSpotOnce(WidgetTester tester, List<ClusterPoint> points) {
    final camera = controllerOf(tester).camera;
    final level = PlaceClusterIndex.levelFor(camera.zoom);
    final nodes = {
      for (final n in PlaceClusterIndex.build(points).nodesAt(level)) n.key: n,
    };
    final drawn = <int>{};
    for (final m in markersOf(tester)) {
      final key = nodeKeyOf(m);
      final node = nodes[key];
      expect(
        node,
        isNotNull,
        reason: 'marker $key is no node at level $level of the same rows',
      );
      final child = m.child;
      if (child is ClusterBubble) {
        expect(child.count, node!.count, reason: 'bubble $key');
      }
      for (final id in node!.ids) {
        expect(drawn.add(id), isTrue, reason: 'spot $id is drawn twice');
      }
    }
    final view = camera.visibleBounds;
    final inView = [
      for (final p in points)
        if (view.contains(LatLng(p.lat, p.lon))) p.id,
    ];
    expect(
      [
        for (final id in inView)
          if (!drawn.contains(id)) id,
      ],
      isEmpty,
      reason: 'spots in view with no marker at level $level',
    );
    return inView.length;
  }

  group('the Explore map draws clusters', () {
    testWidgets('the opening view gathers the UK into bubbles, each spot '
        'once', (tester) async {
      rows = ukPlacesJson(1000);
      final points = ukPoints(1000);
      await pumpExplore(tester);
      expect(controllerOf(tester).camera.zoom, 6);

      expect(
        find.byType(ClusterBubble),
        findsWidgets,
        reason: 'a thousand spots at zoom 6 are heaps, not pins',
      );
      expect(
        find.byType(ClusterBubble).evaluate().length + pins.evaluate().length,
        lessThanOrEqualTo(60),
      );
      expect(expectEachSpotOnce(tester, points), greaterThan(0));

      // A pan chooses the markers for a real view, a quarter screen past
      // its edges, rather than the whole level the map opens with.
      controllerOf(tester).move(const LatLng(53.6, -1.2), 6);
      await settle(tester);
      expect(find.byType(ClusterBubble), findsWidgets);
      expect(
        find.byType(ClusterBubble).evaluate().length + pins.evaluate().length,
        lessThanOrEqualTo(60),
      );
      expect(expectEachSpotOnce(tester, points), greaterThan(0));
      expect(tester.takeException(), isNull);
    });

    testWidgets('at zoom 18 on a busy street every spot in view is drawn '
        'once, as a pin or in a stack', (tester) async {
      // The fixture's towns are kilometres wide, so a street-level view of
      // one holds a spot or two. Fourteen more within a couple of hundred
      // metres of spot 1, two of them on one point, make it busy.
      final rnd = math.Random(11);
      final base = ukPoints(1000);
      final centre = base.first;
      final extra = [
        for (var id = 1001; id <= 1012; id++)
          ClusterPoint(
            id,
            centre.lat + (rnd.nextDouble() - 0.5) * 0.0014,
            centre.lon + (rnd.nextDouble() - 0.5) * 0.0032,
          ),
        ClusterPoint(1013, centre.lat + 0.0003, centre.lon + 0.0001),
        ClusterPoint(1014, centre.lat + 0.0003, centre.lon + 0.0001),
      ];
      final points = [...base, ...extra];
      rows = [
        ...ukPlacesJson(1000),
        for (final p in extra)
          {
            'id': p.id,
            'latitude': p.lat,
            'longitude': p.lon,
            'place_name': 'Spot ${p.id}',
            'rating': 4.0,
            'num_ratings': 1,
            'categories': [],
          },
      ];
      await pumpExplore(tester);

      controllerOf(tester).move(LatLng(centre.lat, centre.lon), 18);
      await settle(tester);

      expect(controllerOf(tester).camera.zoom, 18);
      expect(expectEachSpotOnce(tester, points), greaterThanOrEqualTo(10));
      expect(pins, findsWidgets);
      expect(tester.takeException(), isNull);
    });
  });

  group('a cluster tap flies in', () {
    /// Explore's fit padding: room for the search bar above and the places
    /// sheet below.
    const padding = EdgeInsets.fromLTRB(60, 160, 60, 320);

    /// A phone's map, with Explore's zoom range.
    MapCamera cameraAt(LatLng centre, double zoom, {double rotation = 0}) =>
        MapCamera(
          crs: const Epsg3857(),
          center: centre,
          zoom: zoom,
          rotation: rotation,
          nonRotatedSize: const Size(412, 915),
          minZoom: kClusterFloor.toDouble(),
          maxZoom: kClusterTop.toDouble(),
        );
    final opening = cameraAt(const LatLng(54.5, -2.0), 6);

    /// The one node [index] has at the floor: every place in it.
    ClusterNode wholeOf(PlaceClusterIndex index) {
      final floor = index.nodesAt(kClusterFloor);
      expect(floor, hasLength(1), reason: 'the places are one cluster');
      return floor.single;
    }

    // Two clumps of three about 2 km apart: one bubble below zoom 12, and
    // at the zoom that frames both on a phone (about 13.7) they already
    // stand apart.
    final twoClumps = [
      for (var i = 0; i < 3; i++) ...[
        ClusterPoint(1 + i, 51.5 + i * 0.0002, -0.13 + i * 0.0003),
        ClusterPoint(4 + i, 51.5 + i * 0.0002, -0.10 + i * 0.0003),
      ],
    ];

    test('a compact cluster is framed, past the zoom where it splits', () {
      final node = wholeOf(PlaceClusterIndex.build(twoClumps));
      expect(node.isStack, isFalse);
      final target = clusterFlightTarget(node, opening, padding);

      expect(
        target.zoom,
        greaterThan(node.splitZoom),
        reason: 'the fit frames them, and that is past the split',
      );
      expect(target.zoom, lessThanOrEqualTo(kClusterTop));
      final view = cameraAt(target.centre, target.zoom);
      for (final p in twoClumps) {
        final at = view.latLngToScreenOffset(LatLng(p.lat, p.lon));
        expect(
          at.dx,
          inInclusiveRange(padding.left - 1e-3, 412 - padding.right + 1e-3),
          reason: 'spot ${p.id} across',
        );
        expect(
          at.dy,
          inInclusiveRange(padding.top - 1e-3, 915 - padding.bottom + 1e-3),
          reason: 'spot ${p.id} down',
        );
      }
    });

    test('a cluster wider than the view where it splits flies to that zoom, '
        'centred on its spots', () {
      // In a row 0.105° apart: within 80 px of the middle one at zoom 10,
      // apart at 11, and 306 px end to end there, more than a phone's
      // 292 px between the side paddings.
      final node = wholeOf(
        PlaceClusterIndex.build([
          for (var i = 0; i < 3; i++)
            ClusterPoint(1 + i, 52.0, -1.105 + i * 0.105),
        ]),
      );
      expect(node.splitZoom, 11);
      final target = clusterFlightTarget(node, opening, padding);

      expect(target.zoom, node.splitZoom);
      // Centred in the band the padding leaves, where the spots can be
      // seen, not on the whole screen with the sheet over its lower half:
      // the middle of their bounds, on the flat map, lands in its middle.
      final view = cameraAt(target.centre, target.zoom);
      final sw = view.latLngToScreenOffset(LatLng(node.south, node.west));
      final ne = view.latLngToScreenOffset(LatLng(node.north, node.east));
      final mid = (sw + ne) / 2;
      expect(mid.dx, closeTo((412 + padding.left - padding.right) / 2, 0.5));
      expect(mid.dy, closeTo((915 + padding.top - padding.bottom) / 2, 0.5));
    });

    test('a cluster whose spots almost share a point flies no further than '
        'the map goes', () {
      // Identical points always stack, so a tenth of a micro-degree apart,
      // with a stack radius too small to take them, makes a cluster that
      // splits only at the top.
      final node = wholeOf(
        PlaceClusterIndex.build([
          const ClusterPoint(1, 51.5, -0.12),
          const ClusterPoint(2, 51.5, -0.12 + 1e-7),
        ], stackRadius: 0.001),
      );
      expect(node.isStack, isFalse);
      expect(node.splitZoom, kClusterTop);
      final target = clusterFlightTarget(node, opening, padding);

      expect(target.zoom.isFinite, isTrue);
      expect(target.zoom, lessThanOrEqualTo(kClusterTop));
      expect(target.zoom, greaterThanOrEqualTo(node.splitZoom));
      expect(target.centre.latitude.isFinite, isTrue);
      expect(target.centre.longitude.isFinite, isTrue);
    });

    test('a camera the fit cannot use flies to the bubble itself, at the '
        'zoom where it splits', () {
      final node = wholeOf(PlaceClusterIndex.build(twoClumps));
      for (final (camera, pad) in [
        (cameraAt(const LatLng(54.5, -2.0), 6, rotation: double.nan), padding),
        (opening, const EdgeInsets.fromLTRB(double.nan, 160, 60, 320)),
      ]) {
        final target = clusterFlightTarget(node, camera, pad);
        expect(target.zoom, node.splitZoom);
        expect(target.centre.latitude, node.lat);
        expect(target.centre.longitude, node.lon);
      }
    });

    /// The node behind each marker key at the camera's level.
    Map<int, ClusterNode> nodesAt(
      WidgetTester tester,
      PlaceClusterIndex index,
    ) => {
      for (final n in index.nodesAt(
        PlaceClusterIndex.levelFor(controllerOf(tester).camera.zoom),
      ))
        n.key: n,
    };

    /// The biggest bubble a finger can reach (the search bar and the places
    /// sheet cover parts of the map), and its node.
    ({ClusterBubble bubble, ClusterNode node}) biggestBubble(
      WidgetTester tester,
      PlaceClusterIndex index,
    ) {
      final nodes = nodesAt(tester, index);
      final reachable = {
        for (final e in find.byType(ClusterBubble).hitTestable().evaluate())
          e.widget,
      };
      ({ClusterBubble bubble, ClusterNode node})? best;
      for (final m in markersOf(tester)) {
        final child = m.child;
        if (child is! ClusterBubble || !reachable.contains(child)) continue;
        final node = nodes[nodeKeyOf(m)]!;
        if (node.isStack) continue;
        if (best == null || node.count > best.node.count) {
          best = (bubble: child, node: node);
        }
      }
      expect(best, isNotNull, reason: 'no bubble a finger can reach');
      return best!;
    }

    void expectCameraAt(
      WidgetTester tester,
      ({LatLng centre, double zoom}) want,
    ) {
      final camera = controllerOf(tester).camera;
      expect(camera.zoom, closeTo(want.zoom, 1e-6));
      expect(camera.center.latitude, closeTo(want.centre.latitude, 1e-6));
      expect(camera.center.longitude, closeTo(want.centre.longitude, 1e-6));
    }

    testWidgets('a tap flies in until the bubble comes apart', (tester) async {
      rows = ukPlacesJson(1000);
      final points = ukPoints(1000);
      final index = PlaceClusterIndex.build(points);
      // A phone's screen, 412 × 915. On the test's 800 × 600 the padding
      // leaves a strip 120 px tall, and every fit falls short of the split.
      tester.view.physicalSize = const Size(1236, 2745);
      tester.view.devicePixelRatio = 3;
      addTearDown(tester.view.reset);
      await pumpExplore(tester, active: true);
      expect(controllerOf(tester).camera.zoom, 6);
      final (:bubble, :node) = biggestBubble(tester, index);
      final want = clusterFlightTarget(
        node,
        controllerOf(tester).camera,
        padding,
      );

      expect(
        want.zoom,
        greaterThan(node.splitZoom),
        reason: 'on a phone the fit frames the biggest bubble past its split',
      );

      await tester.tap(find.byWidget(bubble));
      for (var t = 0; t < 600; t += 16) {
        await tester.pump(const Duration(milliseconds: 16));
      }

      final zoom = controllerOf(tester).camera.zoom;
      expect(zoom, greaterThanOrEqualTo(node.splitZoom));
      expect(zoom, lessThanOrEqualTo(kClusterTop));
      expectCameraAt(tester, want);
      final now = nodesAt(tester, index);
      final holding = [
        for (final m in markersOf(tester))
          if (now[nodeKeyOf(m)]!.ids.any(node.ids.contains)) m,
      ];
      expect(
        holding.length,
        greaterThanOrEqualTo(2),
        reason: 'its ${node.count} spots are still one marker',
      );
      expectEachSpotOnce(tester, points);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
    });

    testWidgets('with less motion asked for, the tap lands at once', (
      tester,
    ) async {
      rows = ukPlacesJson(1000);
      final index = PlaceClusterIndex.build(ukPoints(1000));
      await pumpExplore(tester, active: true, calm: true);
      final (:bubble, :node) = biggestBubble(tester, index);
      final want = clusterFlightTarget(
        node,
        controllerOf(tester).camera,
        padding,
      );

      await tester.tap(find.byWidget(bubble));
      await tester.pump();

      expectCameraAt(tester, want);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
    });

    testWidgets('a finger on the map stops the flight where it is', (
      tester,
    ) async {
      rows = ukPlacesJson(1000);
      final index = PlaceClusterIndex.build(ukPoints(1000));
      await pumpExplore(tester, active: true);
      final (:bubble, :node) = biggestBubble(tester, index);
      final want = clusterFlightTarget(
        node,
        controllerOf(tester).camera,
        padding,
      );
      // Where the bubble was: map, clear of the sheet and the search bar.
      final spot = tester.getCenter(find.byWidget(bubble));

      await tester.tap(find.byWidget(bubble));
      for (var i = 0; i < 5; i++) {
        await tester.pump(const Duration(milliseconds: 16));
      }
      final before = controllerOf(tester).camera;
      await tester.pump(const Duration(milliseconds: 16));
      final landed = controllerOf(tester).camera;
      expect(landed.zoom, greaterThan(before.zoom), reason: 'under way');
      expect(landed.zoom, lessThan(want.zoom - 0.1), reason: 'not there yet');

      final finger = await tester.startGesture(spot);
      // Past the end of the flight, and short of the 500 ms the map would
      // take for a long press.
      for (var t = 0; t < 400; t += 16) {
        await tester.pump(const Duration(milliseconds: 16));
      }

      // Give or take the one frame a finger can land in.
      final after = controllerOf(tester).camera;
      expect(
        (after.zoom - landed.zoom).abs(),
        lessThanOrEqualTo((landed.zoom - before.zoom).abs() + 1e-9),
      );
      expect(
        (after.center.latitude - landed.center.latitude).abs(),
        lessThanOrEqualTo(
          (landed.center.latitude - before.center.latitude).abs() + 1e-9,
        ),
      );
      expect(
        (after.center.longitude - landed.center.longitude).abs(),
        lessThanOrEqualTo(
          (landed.center.longitude - before.center.longitude).abs() + 1e-9,
        ),
      );
      await finger.cancel();
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
    });
  });

  group('spots on one point are a stack', () {
    // Lerwick, a degree and a half north of the fixture's box, so nothing
    // else is near the stack at any zoom these tests use.
    const here = LatLng(60.1530, -1.1493);
    // Named out of id order, so the list's order can only be the names'.
    const names = {5001: 'Stack C', 5002: 'Stack A', 5003: 'Stack B'};
    final stacked = [
      for (final id in names.keys)
        ClusterPoint(id, here.latitude, here.longitude),
    ];
    final points = [...ukPoints(1000), ...stacked];

    setUp(() {
      rows = [
        ...ukPlacesJson(1000),
        for (final p in stacked)
          {
            'id': p.id,
            'latitude': p.lat,
            'longitude': p.lon,
            'place_name': names[p.id],
            'rating': 4.0,
            'num_ratings': 1,
            'categories': [],
          },
      ];
    });

    /// The stack's node at [level], from an index of the same rows.
    ClusterNode stackAt(int level) => PlaceClusterIndex.build(
      points,
    ).nodesAt(level).singleWhere((n) => n.ids.contains(5001));

    /// Explore on a phone's screen, at [zoom] on the stack. On the test's
    /// 800 × 600 the places sheet covers the middle of the map, where the
    /// stack is drawn.
    Future<void> openAt(WidgetTester tester, double zoom) async {
      tester.view.physicalSize = const Size(1236, 2745);
      tester.view.devicePixelRatio = 3;
      addTearDown(tester.view.reset);
      await pumpExplore(tester);
      controllerOf(tester).move(here, zoom);
      await settle(tester);
      expect(controllerOf(tester).camera.zoom, zoom);
    }

    Finder stackPin() =>
        find.byKey(ValueKey('stack${stackAt(kClusterTop).key}'));

    /// [name] in the open list: the popover's card, found by its header.
    /// The places sheet under the map may name the same spots.
    Finder listed(String name) => find.descendant(
      of: find.ancestor(
        of: find.text('3 spots here'),
        matching: find.byType(SingleChildScrollView),
      ),
      matching: find.text(name),
    );

    Future<void> pumpFor(WidgetTester tester, int ms) async {
      for (var t = 0; t < ms; t += 16) {
        await tester.pump(const Duration(milliseconds: 16));
      }
    }

    testWidgets('at full zoom they are one pin with a count, each spot once', (
      tester,
    ) async {
      await openAt(tester, 18);
      expect(stackAt(kClusterTop).isStack, isTrue);

      expect(stackPin(), findsOneWidget);
      expect(
        find.descendant(of: stackPin(), matching: find.text('3')),
        findsOneWidget,
      );
      expect(find.descendant(of: stackPin(), matching: pins), findsOneWidget);
      expect(pins, findsOneWidget, reason: 'not a pin per spot');
      final keys = [for (final m in markersOf(tester)) m.key];
      for (final id in names.keys) {
        expect(keys, isNot(contains(ValueKey(id))), reason: 'spot $id');
      }
      expect(expectEachSpotOnce(tester, points), 3);
      expect(tester.takeException(), isNull);
    });

    testWidgets('a tap lists its spots by name, and each opens its sheet', (
      tester,
    ) async {
      await openAt(tester, 18);

      await tester.tap(stackPin());
      await pumpFor(tester, 400);

      final ys = [
        for (final name in ['Stack A', 'Stack B', 'Stack C'])
          tester.getCenter(listed(name)).dy,
      ];
      expect(ys[0], lessThan(ys[1]), reason: 'listed by name');
      expect(ys[1], lessThan(ys[2]), reason: 'listed by name');

      await tester.tap(listed('Stack B'));
      await pumpFor(tester, 800);

      expect(find.text('3 spots here'), findsNothing, reason: 'list closed');
      expect(
        find.descendant(
          of: find.byType(BottomSheet),
          matching: find.text('Stack B'),
        ),
        findsWidgets,
      );
      expect(tester.takeException(), isNull);
    });

    testWidgets('further out they are a bubble whose tap lists them with no '
        'flight', (tester) async {
      await openAt(tester, 12);
      final node = stackAt(12);
      expect(node.isStack, isTrue);
      final bubble =
          markersOf(tester)
                  .singleWhere((m) => m.key == ValueKey(node.key))
                  .child
              as ClusterBubble;
      expect(bubble.count, 3);
      expect(find.byType(ClusterBubble), findsOneWidget);
      final before = controllerOf(tester).camera;

      await tester.tap(find.byWidget(bubble));
      await pumpFor(tester, 600);

      final after = controllerOf(tester).camera;
      expect(after.zoom, before.zoom, reason: 'a stack never comes apart');
      expect(after.center, before.center);
      for (final name in names.values) {
        expect(listed(name), findsOneWidget);
      }
      expect(tester.takeException(), isNull);
    });

    testWidgets('a screen reader hears one button for the stack, and can '
        'open its list', (tester) async {
      final handle = tester.ensureSemantics();
      await openAt(tester, 18);

      expect(
        tester.getSemantics(stackPin()),
        isSemantics(label: '3 spots here', isButton: true, hasTapAction: true),
      );

      tester.semantics.tap(find.semantics.byLabel('3 spots here'));
      await pumpFor(tester, 400);

      for (final name in names.values) {
        expect(listed(name), findsOneWidget);
      }
      expect(tester.takeException(), isNull);
      handle.dispose();
    });

    /// The stack's one pin, read through its public fields.
    dynamic stackHead(WidgetTester tester) =>
        tester.widget(find.descendant(of: stackPin(), matching: pins));

    /// Marks 5003 (Stack B, not the smallest id) as waiting for review.
    void pendingB() => rows = [
      for (final r in rows)
        r['id'] == 5003 ? {...r, 'status': 'pending'} : r,
    ];

    testWidgets('the pin is a spot waiting for review before the others', (
      tester,
    ) async {
      pendingB();
      await openAt(tester, 18);

      expect(stackHead(tester).pending, isTrue);
      expect(stackHead(tester).saved, isFalse);
      expect(tester.takeException(), isNull);
    });

    testWidgets('a saved spot is the pin, even over one waiting for review', (
      tester,
    ) async {
      pendingB();
      SharedPreferences.setMockInitialValues({'user_email': 'ada@example.com'});
      store.client = MockClient(
        (req) async => http.Response(
          req.method == 'GET' ? jsonEncode([5002]) : '{}',
          200,
        ),
      );
      await openAt(tester, 18);

      expect(stackHead(tester).saved, isTrue);
      expect(stackHead(tester).pending, isFalse);
      expect(tester.takeException(), isNull);
    });
  });

  group('source', () {
    String source() => File(
      'lib/explore_page.dart',
    ).readAsStringSync().replaceAll('\r\n', '\n');

    /// From [marker] to the end of that method (its closing brace at
    /// class-member depth).
    String method(String marker) {
      final s = source();
      final start = s.indexOf(marker);
      expect(start, isNonNegative, reason: '$marker not found');
      return s.substring(start, s.indexOf('\n  }\n', start));
    }

    /// Each line of the source holding [needle], numbered, so a failure
    /// names the line instead of printing the whole file.
    List<String> linesWith(String needle) {
      final lines = source().split('\n');
      return [
        for (var i = 0; i < lines.length; i++)
          if (lines[i].contains(needle)) '${i + 1}: ${lines[i].trim()}',
      ];
    }

    test('a camera move picks a cluster level, and rebuilds no page', () {
      final body = method('void _onCameraChanged(');
      expect(body, contains('PlaceClusterIndex.levelFor('));
      expect(
        body,
        isNot(contains('setState')),
        reason: 'it runs on every frame of a pan',
      );
    });

    test('the pins are no longer culled and thinned one by one', () {
      expect(
        linesWith('topmostPins('),
        isEmpty,
        reason: 'the index keeps markers apart; the globe still thins',
      );
      expect(linesWith('get _visiblePlaces'), isEmpty);
    });
  });
}
