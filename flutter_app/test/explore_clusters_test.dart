import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/semantics.dart';
import 'package:flutter/services.dart';
import 'package:flutter_app/app_theme.dart';
import 'package:flutter_app/explore_page.dart';
import 'package:flutter_app/services/api_cache.dart';
import 'package:flutter_app/services/place_clusters.dart';
import 'package:flutter_app/services/saved_spots_store.dart';
import 'package:flutter_app/widgets/cluster_bubble.dart';
import 'package:flutter_app/widgets/pin_picture.dart';
import 'package:flutter_app/widgets/soft.dart';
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
/// zoomed out they heaped on top of one another. From zoom 11 in every spot
/// is a pin of its own again, but none is thinned out.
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

  /// The filter chips `/api/app/categories` answers with: none, unless a
  /// test serves some.
  var categories = <Map<String, dynamic>>[];

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    categories = [];
    cache.resetForTest();
    cache.fetcher = (uri, {headers}) async => http.Response(
      switch (uri.path) {
        '/api/app/places' => jsonEncode(rows),
        '/api/app/categories' => jsonEncode(categories),
        _ => '[]',
      },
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

  /// The cluster pair Explore draws, through its test getter.
  ClusterPair? clustersOf(WidgetTester tester) =>
      (tester.state(find.byType(ExplorePage)) as dynamic).clustersForTest
          as ClusterPair?;

  /// One of Explore's spot layers: 'spot-groups' up to the reveal, and past
  /// it 'spot-pins', over 'spot-pins-faded' for those a filter hides. Both
  /// kinds are there only while one turns into the other.
  Finder layerOf(String key) => find.descendant(
    of: find.byKey(ValueKey(key)),
    matching: find.byType(MarkerLayer),
  );
  List<Marker>? layerMarkers(WidgetTester tester, String key) => tester
      .widgetList<MarkerLayer>(layerOf(key))
      .firstOrNull
      ?.markers;

  /// The markers of the layer that fades every pin in it.
  var fadedPins = Set<Marker>.identity();

  /// The spot markers Explore hands the map, before the map culls the ones
  /// off screen: the very list, where one layer holds them all.
  List<Marker> markersOf(WidgetTester tester) {
    final faded = layerMarkers(tester, 'spot-pins-faded') ?? const [];
    fadedPins = Set.identity()..addAll(faded);
    final lists = [
      for (final key in ['spot-groups', 'spot-pins-faded', 'spot-pins'])
        ?layerMarkers(tester, key),
    ];
    return lists.length == 1 ? lists.single : [for (final l in lists) ...l];
  }

  final pins = find.byType(PinPicture);

  /// The bubble [m] draws, inside what shrinks or fades it away, or null for
  /// a spot's pin.
  ClusterBubble? bubbleOf(Marker m) => switch (m.child) {
    ScaleTransition(:final ClusterBubble child) => child,
    FadeTransition(:final ClusterBubble child) => child,
    GestureDetector(child: PinPicture()) => null,
    final other => fail('a marker of neither kind: $other'),
  };

  /// The index node a marker stands for, by its key: a place id for a pin, a
  /// node's key for a bubble. A faded bubble's key is the bright one's,
  /// marked ('faded', …), since both indexes number their groups from -1.
  int nodeKeyOf(Marker m) {
    final key = m.key;
    if (key is ValueKey) {
      var value = key.value;
      if (value case ('faded', final Object bright)) value = bright;
      if (value is int) return value;
    }
    fail('marker at ${m.point} has no node key: $key');
  }

  /// Whether [m], from the last [markersOf], stands for spots a filter
  /// hides. A bubble's key says so, marked ('faded', …). A spot's pin is
  /// keyed by the spot either way: it is drawn dimmed, or past the reveal
  /// lies in the faded layer.
  bool isFaded(Marker m) {
    if (fadedPins.contains(m)) return true;
    if (m.key case ValueKey(value: ('faded', _))) return true;
    final child = m.child;
    return child is GestureDetector && (child.child as dynamic).dimmed == true;
  }

  /// Checks the markers against [points]' own index at the camera's level:
  /// each is a node of that level (a bubble with that node's count), no
  /// place is in two of them, and every place inside the camera's visible
  /// bounds is in one. Returns how many places the view holds.
  ///
  /// [faded] are the places a filter hides, which have an index of their
  /// own: the faded markers are read against it and the bright ones against
  /// [points]. So a bright marker holds only places that match, a faded one
  /// only places that don't, and between them every place in view is drawn
  /// once.
  int expectEachSpotOnce(
    WidgetTester tester,
    List<ClusterPoint> points, {
    List<ClusterPoint> faded = const [],
  }) {
    final camera = controllerOf(tester).camera;
    final level = PlaceClusterIndex.levelFor(
      camera.zoom,
      revealed: layerOf('spot-pins').evaluate().isNotEmpty,
    );
    Map<int, ClusterNode> nodesOf(List<ClusterPoint> of) => {
      for (final n in PlaceClusterIndex.build(of).nodesAt(level)) n.key: n,
    };
    final bright = nodesOf(points), dim = nodesOf(faded);
    final drawn = <int>{};
    for (final m in markersOf(tester)) {
      final key = nodeKeyOf(m);
      final isDim = isFaded(m);
      final node = (isDim ? dim : bright)[key];
      expect(
        node,
        isNotNull,
        reason:
            '${isDim ? 'faded ' : ''}marker $key is no node at level $level '
            'of the same rows',
      );
      final bubble = bubbleOf(m);
      expect(bubble?.count ?? 1, node!.count, reason: 'marker $key');
      if (bubble != null) {
        expect(bubble.dimmed, isDim, reason: 'bubble $key');
      }
      for (final id in node.ids) {
        expect(drawn.add(id), isTrue, reason: 'spot $id is drawn twice');
      }
    }
    final view = camera.visibleBounds;
    final inView = [
      for (final p in [...points, ...faded])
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

  /// Checks that the faded markers all come before the bright ones, so the
  /// map draws the spots that match over the spots a filter hides.
  void expectFadedFirst(WidgetTester tester) {
    final faded = [for (final m in markersOf(tester)) isFaded(m)];
    expect(
      faded.skipWhile((f) => f),
      everyElement(isFalse),
      reason: 'a faded marker drawn over a bright one',
    );
  }

  /// The Castle category, as `/api/app/categories` and a place's row give
  /// it.
  const castle = {'id': 1, 'name': 'Castle', 'icon_name': 'castle'};

  /// Serves the Castle chip, and makes a castle of each row whose id
  /// [isCastle] picks.
  void serveCastles(bool Function(int id) isCastle) {
    categories = [castle];
    rows = [
      for (final r in rows)
        isCastle(r['id'] as int) ? {...r, 'categories': [castle]} : r,
    ];
  }

  /// The Castle chip above the map. A tap picks it; a second tap clears the
  /// filter back to all.
  final castleChip = find.byWidgetPredicate(
    (w) => w is SoftChip && w.semanticLabel == 'Filter: Castle',
  );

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
        'once, as a pin of its own', (tester) async {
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
      expect(pins, findsAtLeastNWidgets(10));
      expect(find.byType(ClusterBubble), findsNothing);
      expect(tester.takeException(), isNull);
    });

    testWidgets('a spot at the side of a phone is drawn even when its '
        'bubble stands well past the edge', (tester) async {
      // A pixel at level 10, in degrees of longitude.
      const px = 360 / (256 * 1024);
      // Spots 1 and 2 make the denser node, so at level 10 it gathers spot
      // 3, 78 px to its west, into one bubble drawn at spot 1.
      const points = [
        ClusterPoint(1, 54.0, -2.0),
        ClusterPoint(2, 54.0, -2.0 + 3 * px),
        ClusterPoint(3, 54.0, -2.0 - 78 * px),
      ];
      rows = [
        for (final p in points)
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
      final bubble = PlaceClusterIndex.build(points).nodesAt(10).single;
      expect(bubble.count, 3);
      expect(bubble.lon, -2.0);

      tester.view.physicalSize = const Size(1236, 2745);
      tester.view.devicePixelRatio = 3;
      addTearDown(tester.view.reset);
      await pumpExplore(tester);

      // Zoom 10.95 is still level 10, where those 78 px are about 150 on
      // screen. Spot 3 20 px inside the right edge leaves the bubble's
      // point more than a quarter screen past it.
      final map = controllerOf(tester);
      map.move(LatLng(points[2].lat, points[2].lon), 10.95);
      await settle(tester);
      final width = map.camera.nonRotatedSize.width;
      map.move(
        map.camera.unprojectAtZoom(
          map.camera.projectAtZoom(map.camera.center) -
              Offset(width / 2 - 20, 0),
        ),
        10.95,
      );
      await settle(tester);
      final seedX =
          map.camera.latLngToScreenOffset(LatLng(bubble.lat, bubble.lon)).dx;
      expect(seedX, greaterThan(width * 1.25));

      expect(expectEachSpotOnce(tester, points), 1);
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

    // Two clumps of three about 2 km apart: one bubble below zoom 11, and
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
      final node = wholeOf(
        PlaceClusterIndex.build([
          const ClusterPoint(1, 51.5, -0.12),
          const ClusterPoint(2, 51.5, -0.12 + 1e-7),
        ]),
      );
      expect(node.splitZoom, kClusterReveal);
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

    test('a tap on a pile goes in at least a whole zoom, even where the pins '
        'only just touch or the view has no room to frame them', () {
      const px = 360 / (256 * 2048);
      final pins = PlaceClusterIndex.build([
        const ClusterPoint(1, 51.5, -0.12),
        const ClusterPoint(2, 51.5, -0.12 + 36 * px),
      ]).nodesAt(kClusterTop);
      final camera = cameraAt(const LatLng(51.5, -0.12), 11);
      expect(pileFlightTarget(pins, camera, padding).zoom, closeTo(12, 1e-9));
      final cramped = MapCamera(
        crs: const Epsg3857(),
        center: camera.center,
        zoom: 11,
        rotation: 0,
        nonRotatedSize: const Size(130, 490),
        minZoom: kClusterFloor.toDouble(),
        maxZoom: kClusterTop.toDouble(),
      );
      expect(pileFlightTarget(pins, cramped, padding).zoom, closeTo(12, 1e-9));
      // Half a zoom from the closest there is only half a zoom to go.
      final near = cameraAt(const LatLng(51.5, -0.12), 17.5);
      expect(pileFlightTarget(pins, near, padding).zoom, 18);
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
        final child = bubbleOf(m);
        if (child == null || !reachable.contains(child)) continue;
        final node = nodes[nodeKeyOf(m)]!;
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
        greaterThanOrEqualTo(node.splitZoom),
        reason: 'a tap always reaches the zoom where the bubble comes apart',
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

  group('from zoom 11 in every spot is a pin of its own', () {
    /// A phone's screen, 412 × 915. On the test's 800 × 600 the places sheet
    /// covers the middle of the map.
    void phone(WidgetTester tester) {
      tester.view.physicalSize = const Size(1236, 2745);
      tester.view.devicePixelRatio = 3;
      addTearDown(tester.view.reset);
    }

    Future<void> pumpFor(WidgetTester tester, int ms) async {
      for (var t = 0; t < ms; t += 16) {
        await tester.pump(const Duration(milliseconds: 16));
      }
    }

    Map<String, dynamic> row(ClusterPoint p, String name) => {
      'id': p.id,
      'latitude': p.lat,
      'longitude': p.lon,
      'place_name': name,
      'rating': 4.0,
      'num_ratings': 1,
      'categories': [],
    };

    // Lerwick, a degree and a half north of the fixture's box, so nothing
    // else is near these at any zoom the tests use.
    const here = LatLng(60.1530, -1.1493);

    // At 60° and zoom 11 a pixel is about 0.00069° of longitude.
    const px = 360 / (256 * 2048);

    /// Six spots a few px apart and one 100 px east of them all.
    final close = [
      for (var i = 0; i < 6; i++)
        ClusterPoint(5001 + i, here.latitude, here.longitude + i * 2 * px),
      ClusterPoint(5010, here.latitude, here.longitude + 100 * px),
    ];
    // Named out of id order, so a name can't be told from its id.
    const names = {
      5001: 'Spot C',
      5002: 'Spot A',
      5003: 'Spot B',
      5004: 'Spot F',
      5005: 'Spot E',
      5006: 'Spot D',
      5010: 'Alone',
    };
    final points = [...ukPoints(1000), ...close];

    setUp(() {
      rows = [
        ...ukPlacesJson(1000),
        for (final p in close) row(p, names[p.id]!),
      ];
    });

    Finder pinOf(int id) => find.descendant(
      of: layerOf('spot-pins'),
      matching: find.byKey(ValueKey(id)),
    );

    /// The middle of [id]'s pin head, 19 px down its marker.
    Offset headOf(WidgetTester tester, int id) =>
        tester.getTopLeft(pinOf(id)) + const Offset(23, 19);

    /// How near two of [ids]' pin points come on screen.
    double closestOf(WidgetTester tester, List<int> ids) {
      final at = [for (final id in ids) headOf(tester, id)];
      var closest = double.infinity;
      for (var i = 0; i < at.length; i++) {
        for (var j = 0; j < i; j++) {
          closest = math.min(closest, (at[i] - at[j]).distance);
        }
      }
      return closest;
    }

    /// The zoom that takes [from] px between two pins at 11 to a pin's
    /// whole width.
    double apartFrom(double from) => 11 + math.log(46 / from) / math.ln2;

    Finder sheetOf(String name) => find.descendant(
      of: find.byType(BottomSheet),
      matching: find.text(name),
    );

    Future<void> openAt(
      WidgetTester tester,
      double zoom, {
      bool active = false,
      bool calm = false,
    }) async {
      phone(tester);
      await pumpExplore(tester, active: active, calm: calm);
      controllerOf(tester).move(here, zoom);
      await settle(tester);
    }

    testWidgets('a busy city at 11 shows every spot in view, and no bubble, '
        'however close they stand', (tester) async {
      phone(tester);
      // Two hundred spots over a few kilometres: most pins touch another.
      final rnd = math.Random(4);
      final town = [
        for (var id = 6001; id <= 6200; id++)
          ClusterPoint(
            id,
            here.latitude + (rnd.nextDouble() - 0.5) * 0.06,
            here.longitude + (rnd.nextDouble() - 0.5) * 0.12,
          ),
      ];
      rows = [for (final p in town) row(p, 'Spot ${p.id}')];
      await pumpExplore(tester);

      for (final zoom in [11.0, 12.4, 16.0, 18.0]) {
        controllerOf(tester).move(here, zoom);
        await settle(tester);
        final inView = expectEachSpotOnce(tester, town);
        if (zoom < 14) expect(inView, greaterThan(0));
        if (zoom == 11) expect(inView, greaterThan(150));
        expect(find.byType(ClusterBubble), findsNothing, reason: '$zoom');
      }

      controllerOf(tester).move(here, 10);
      await settle(tester);
      expect(find.byType(ClusterBubble), findsWidgets);
      expect(expectEachSpotOnce(tester, town), greaterThan(150));
      expect(tester.takeException(), isNull);
    });

    testWidgets('a zoom that hovers at 11 does not flip the map', (
      tester,
    ) async {
      await openAt(tester, 10);
      bool bubbles() => find.byType(ClusterBubble).evaluate().isNotEmpty;
      Future<void> to(double zoom) async {
        controllerOf(tester).move(here, zoom);
        await settle(tester);
      }

      expect(bubbles(), isTrue);
      await to(10.9);
      expect(bubbles(), isTrue, reason: 'not there yet');
      await to(11);
      expect(bubbles(), isFalse);
      final chosen = markersOf(tester);
      await to(10.95);
      expect(bubbles(), isFalse, reason: 'it opened, and stays open');
      await to(11.3);
      expect(bubbles(), isFalse);
      await to(17);
      expect(
        identical(markersOf(tester), chosen),
        isTrue,
        reason: 'nearer in, the same pins just move with the map',
      );
      await to(10.7);
      expect(bubbles(), isTrue);
      expectEachSpotOnce(tester, points);
      expect(tester.takeException(), isNull);
    });

    testWidgets('a tap on pins that lie on each other flies in until they '
        'come apart, and then each opens', (tester) async {
      await openAt(tester, 11, active: true);
      await pumpFor(tester, 400);
      const six = [5001, 5002, 5003, 5004, 5005, 5006];
      expect(closestOf(tester, six), closeTo(2, 0.1));
      await tester.tapAt(headOf(tester, 5003));
      await pumpFor(tester, 80);
      final zoom = controllerOf(tester).camera.zoom;
      expect(zoom, inExclusiveRange(11, apartFrom(2)), reason: 'under way');
      await pumpFor(tester, 600);

      expect(find.byType(BottomSheet), findsNothing);
      expect(find.textContaining('spots here'), findsNothing, reason: 'no list');
      // No further in than it takes, so the streets around stay in view.
      expect(controllerOf(tester).camera.zoom, closeTo(apartFrom(2), 0.01));
      expect(closestOf(tester, six), closeTo(46, 0.5));
      for (final id in six) {
        final at = headOf(tester, id);
        expect(at.dx, inInclusiveRange(60, 412 - 60), reason: '$id across');
        expect(at.dy, inInclusiveRange(100, 915 - 320), reason: '$id down');
      }

      await tester.tapAt(headOf(tester, 5003));
      await pumpFor(tester, 800);
      expect(sheetOf('Spot B'), findsWidgets);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
    });

    testWidgets('pins the closest zoom cannot part open the one touched', (
      tester,
    ) async {
      // About 2 px apart at 18.
      final twins = [
        ClusterPoint(5031, here.latitude + 0.01, here.longitude),
        ClusterPoint(5032, here.latitude + 0.01, here.longitude + 1e-5),
      ];
      rows = [
        ...rows,
        row(twins[0], 'Twin one'),
        row(twins[1], 'Twin two'),
      ];
      phone(tester);
      await pumpExplore(tester);
      controllerOf(tester).move(LatLng(twins[0].lat, twins[0].lon), 16);
      await settle(tester);

      await tester.tapAt(headOf(tester, 5031));
      await settle(tester);
      expect(controllerOf(tester).camera.zoom, 18);
      expect(find.byType(BottomSheet), findsNothing);

      // A flight can land a hair short of it, and that is the closest too.
      controllerOf(tester).move(controllerOf(tester).camera.center, 18 - 1e-9);
      await settle(tester);
      final centre = controllerOf(tester).camera.center;
      final upper = layerMarkers(tester, 'spot-pins')!.last.key;
      await tester.tapAt(headOf(tester, 5031));
      await pumpFor(tester, 800);
      expect(controllerOf(tester).camera.zoom, 18 - 1e-9);
      expect(controllerOf(tester).camera.center, centre);
      expect(
        sheetOf(upper == const ValueKey(5031) ? 'Twin one' : 'Twin two'),
        findsWidgets,
      );
      expect(tester.takeException(), isNull);
    });

    testWidgets('a tap where one pin stands opens it at once', (tester) async {
      await openAt(tester, 11);
      await tester.tapAt(headOf(tester, 5010));
      await pumpFor(tester, 800);
      expect(find.textContaining('spots here'), findsNothing);
      expect(sheetOf('Alone'), findsWidgets);

      expect(tester.takeException(), isNull);
    });

    testWidgets('pins that have come apart open one by one', (tester) async {
      // At 16 the 2 px between neighbours are 64.
      await openAt(tester, 16);
      await tester.tapAt(headOf(tester, 5001));
      await pumpFor(tester, 800);
      expect(find.textContaining('spots here'), findsNothing);
      expect(sheetOf('Spot C'), findsWidgets);
      expect(tester.takeException(), isNull);
    });

    testWidgets('a spot of the traveller\'s own that awaits review is drawn '
        'over the others', (tester) async {
      rows = [
        for (final r in rows)
          r['id'] == 5002 ? {...r, 'status': 'pending'} : r,
      ];
      await openAt(tester, 11);
      expect(layerMarkers(tester, 'spot-pins')!.last.key, const ValueKey(5002));
      expect(tester.takeException(), isNull);
    });

    testWidgets('a saved spot is drawn over the others', (tester) async {
      SharedPreferences.setMockInitialValues({'user_email': 'ada@example.com'});
      store.client = MockClient(
        (req) async => http.Response(
          req.method == 'GET' ? jsonEncode([5002]) : '{}',
          200,
        ),
      );
      await openAt(tester, 11);
      expect(layerMarkers(tester, 'spot-pins')!.last.key, const ValueKey(5002));
      expect(tester.takeException(), isNull);
    });

    testWidgets('with a filter on, the spots it hides fade without a layer '
        'each, and a tap parts the ones that match', (tester) async {
      bool isCastle(int id) => id.isEven;
      serveCastles(isCastle);
      final match = [
        for (final p in points)
          if (isCastle(p.id)) p,
      ];
      final rest = [
        for (final p in points)
          if (!isCastle(p.id)) p,
      ];
      await openAt(tester, 11);
      await tester.tap(castleChip);
      await settle(tester);

      expect(expectEachSpotOnce(tester, match, faded: rest), 7);
      expectFadedFirst(tester);
      final layer = find.byKey(const ValueKey('spot-pins-faded'));
      expect(
        find.descendant(of: layer, matching: find.byType(Opacity)),
        findsNothing,
      );
      for (final pin in tester.widgetList<PinPicture>(
        find.descendant(of: layer, matching: pins),
      )) {
        expect(pin.dimmed, isTrue);
      }

      // 5002, 5004 and 5006 are the castles of the six.
      // They are 4 px apart. The spots between them, 2 px away, are hidden,
      // and would have taken the map a whole zoom further.
      await tester.tapAt(headOf(tester, 5004));
      await settle(tester);
      expect(controllerOf(tester).camera.zoom, closeTo(apartFrom(4), 0.01));
      expect(closestOf(tester, [5002, 5004, 5006]), closeTo(46, 0.5));
      expect(tester.takeException(), isNull);
    });

    testWidgets('a screen reader opens the very pin it is on', (tester) async {
      final handle = tester.ensureSemantics();
      await openAt(tester, 11);
      final node = tester.getSemantics(
        find.descendant(of: pinOf(5003), matching: pins),
      );
      node.owner!.performAction(node.id, SemanticsAction.tap);
      await pumpFor(tester, 800);
      expect(find.textContaining('spots here'), findsNothing);
      expect(sheetOf('Spot B'), findsWidgets);
      expect(tester.takeException(), isNull);
      handle.dispose();
    });

    group('the change is smooth', () {
      double xOf(WidgetTester tester, int id) =>
          layerMarkers(tester, 'spot-pins')!
              .singleWhere((m) => m.key == ValueKey(id))
              .point
              .longitude;
      double fadeOf(WidgetTester tester) => tester
          .widgetList<PinPicture>(
            find.descendant(of: layerOf('spot-pins'), matching: pins),
          )
          .first
          .fade!
          .value;

      /// The six and the one 100 px east at 11 are 50 px apart at 10: one
      /// bubble. The spot furthest from its point is the one that travels.
      final bubble = PlaceClusterIndex.build(points).groupOf(5010)!;
      final from = bubble.lon, own = here.longitude + 100 * px;

      testWidgets('pins glide out of their bubble as it fades, and back into '
          'it when the zoom turns round', (tester) async {
        expect(bubble.count, 7);
        expect(from, isNot(closeTo(own, 10 * px)));
        await openAt(tester, 10, active: true);
        final map = controllerOf(tester);

        map.move(here, 11);
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 48));
        final out = xOf(tester, 5010);
        expect(out, greaterThan(from));
        expect(out, lessThan(own));
        expect(fadeOf(tester), inExclusiveRange(0, 1));
        expect(find.byType(ClusterBubble), findsWidgets, reason: 'fading');

        // Turned round: no jump, then back the way it came.
        map.move(here, 10.5);
        await tester.pump();
        expect(xOf(tester, 5010), closeTo(out, 1e-9));
        await tester.pump(const Duration(milliseconds: 16));
        expect(xOf(tester, 5010), lessThan(out));
        await pumpFor(tester, 400);
        expect(layerOf('spot-pins'), findsNothing);
        expectEachSpotOnce(tester, points);

        map.move(here, 11);
        await pumpFor(tester, 400);
        expect(xOf(tester, 5010), closeTo(own, 1e-9));
        expect(fadeOf(tester), 1);
        expect(layerOf('spot-groups'), findsNothing);
        expectEachSpotOnce(tester, points);
        expect(tester.takeException(), isNull);
        await tester.pumpWidget(const SizedBox());
      });

      testWidgets('a lone spot a filter hides never shows darker than it '
          'will', (tester) async {
        // Its own pin at 10 as at 11: 200 px from the six, and no castle.
        final lone = ClusterPoint(
          5021,
          here.latitude,
          here.longitude - 200 * px,
        );
        rows = [...rows, row(lone, 'Lone')];
        serveCastles((id) => id.isEven);
        await openAt(tester, 10, active: true);
        await tester.tap(castleChip);
        await pumpFor(tester, 500);
        controllerOf(tester).move(here, 11);
        await tester.pump();

        double opacityOf(String layer) {
          final pin = find.descendant(
            of: find.descendant(
              of: layerOf(layer),
              matching: find.byKey(const ValueKey(5021)),
            ),
            matching: pins,
          );
          final around = find.ancestor(of: pin, matching: find.byType(Opacity));
          final look = tester.widget<PinPicture>(pin);
          expect(look.dimmed, isTrue);
          return tester
              .widgetList<Opacity>(around)
              .fold(
                kClusterDimmedOpacity * (look.fade?.value ?? 1),
                (all, o) => all * o.opacity,
              );
        }

        var both = 0;
        for (var i = 0; i < 18; i++) {
          await tester.pump(const Duration(milliseconds: 16));
          if (layerOf('spot-groups').evaluate().isEmpty) break;
          // Not built yet: the pins come over the first frames.
          final upper = find.descendant(
            of: layerOf('spot-pins-faded'),
            matching: find.byKey(const ValueKey(5021)),
          );
          if (i < 3 && upper.evaluate().isEmpty) continue;
          final under = opacityOf('spot-groups');
          final over = opacityOf('spot-pins-faded');
          expect(
            1 - (1 - under) * (1 - over),
            lessThanOrEqualTo(kClusterDimmedOpacity + 1e-9),
          );
          both++;
        }
        expect(both, greaterThan(5));
        expect(tester.takeException(), isNull);
        await tester.pumpWidget(const SizedBox());
      });

      testWidgets('with less motion asked for they fade where they stand', (
        tester,
      ) async {
        await openAt(tester, 10, active: true, calm: true);
        controllerOf(tester).move(here, 11);
        await tester.pump();
        await pumpFor(tester, 48);
        for (var i = 0; i < 20; i++) {
          expect(xOf(tester, 5010), closeTo(own, 1e-9));
          await tester.pump(const Duration(milliseconds: 16));
        }
        expect(fadeOf(tester), 1);
        expect(find.byType(ClusterBubble), findsNothing);
        expect(tester.takeException(), isNull);
        await tester.pumpWidget(const SizedBox());
      });
    });
  });

  group('a filter fades the spots it hides', () {
    // Every other spot a castle, so the two halves lie all through each
    // other's towns.
    bool isCastle(int id) => id.isEven;
    final points = ukPoints(1000);
    final match = [
      for (final p in points)
        if (isCastle(p.id)) p,
    ];
    final rest = [
      for (final p in points)
        if (!isCastle(p.id)) p,
    ];

    setUp(() {
      rows = ukPlacesJson(1000);
      serveCastles(isCastle);
    });

    /// Checks the map as a filter draws it: some markers faded and some
    /// bright, the faded ones first, the bright ones holding each castle in
    /// view once and the faded ones each other spot in view once.
    void expectCastlesOverTheRest(WidgetTester tester) {
      final markers = markersOf(tester);
      expect(markers.where(isFaded), isNotEmpty);
      expect(markers.where((m) => !isFaded(m)), isNotEmpty);
      expectFadedFirst(tester);
      expect(expectEachSpotOnce(tester, match, faded: rest), greaterThan(0));
    }

    testWidgets('a chip draws its spots bright over the rest, faded, each '
        'spot once', (tester) async {
      await pumpExplore(tester);
      expect(castleChip, findsOneWidget);
      expect(
        markersOf(tester).where(isFaded),
        isEmpty,
        reason: 'with no chip picked nothing is hidden',
      );
      expectEachSpotOnce(tester, points);

      await tester.tap(castleChip);
      await settle(tester);
      expectCastlesOverTheRest(tester);

      // A real view, a quarter screen past its edges, rather than the whole
      // level the map opens with.
      controllerOf(tester).move(const LatLng(53.6, -1.2), 7);
      await settle(tester);
      expectCastlesOverTheRest(tester);

      await tester.tap(castleChip);
      await settle(tester);
      expect(
        markersOf(tester).where(isFaded),
        isEmpty,
        reason: 'the chip cleared, nothing is hidden',
      );
      expectEachSpotOnce(tester, points);
      expect(tester.takeException(), isNull);
    });
  });

  group('a pan within a level builds nothing again', () {
    /// Waits, in real time, for clusters built on another isolate to land:
    /// past 2,000 spots Explore builds them off the UI thread, where fake
    /// time never reaches. Returns how long they took.
    Future<Duration> landed(WidgetTester tester) async {
      final clock = Stopwatch()..start();
      while (markersOf(tester).isEmpty) {
        expect(
          clock.elapsed,
          lessThan(const Duration(seconds: 30)),
          reason: 'the clusters never landed',
        );
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 20)),
        );
        await tester.pump();
      }
      return clock.elapsed;
    }

    /// Explore with ten thousand spots, the most the engine is timed at,
    /// once their clusters have landed. Returns how long they took.
    Future<Duration> openBig(WidgetTester tester) async {
      rows = ukPlacesJson(10000);
      await pumpExplore(tester);
      expect(
        markersOf(tester),
        isEmpty,
        reason: 'ten thousand spots build on another isolate, so nothing is '
            'drawn until they land',
      );
      return landed(tester);
    }

    /// Moves the map to a view of its own at zoom 6.2: the opening markers
    /// are the whole level, chosen before the map has said where it is.
    Future<void> lookAround(WidgetTester tester) async {
      controllerOf(tester).move(const LatLng(54.5, -2.0), 6.2);
      await settle(tester);
    }

    /// Moves the map [by] screen pixels at its zoom, as a drag would.
    Future<void> panBy(WidgetTester tester, Offset by) async {
      final map = controllerOf(tester);
      final camera = map.camera;
      map.move(
        camera.unprojectAtZoom(camera.projectAtZoom(camera.center) + by),
        camera.zoom,
      );
      await tester.pump();
    }

    testWidgets('a pan of a few pixels keeps the very markers it had', (
      tester,
    ) async {
      await openBig(tester);
      await lookAround(tester);
      final before = markersOf(tester);
      final from = controllerOf(tester).camera.center;

      for (var i = 0; i < 3; i++) {
        await panBy(tester, const Offset(10, 0));
      }

      expect(controllerOf(tester).camera.center, isNot(from));
      expect(
        identical(markersOf(tester), before),
        isTrue,
        reason: 'the same nodes just move with the map',
      );
      expect(tester.takeException(), isNull);
    });

    testWidgets('a zoom within a level keeps them too, and the next level '
        'chooses again', (tester) async {
      await openBig(tester);
      await lookAround(tester);
      final before = markersOf(tester);
      final centre = controllerOf(tester).camera.center;

      controllerOf(tester).move(centre, 6.8);
      await tester.pump();
      expect(
        identical(markersOf(tester), before),
        isTrue,
        reason: 'zoom 6.8 draws level 6, as 6.2 does',
      );

      controllerOf(tester).move(centre, 7.1);
      await tester.pump();
      expect(identical(markersOf(tester), before), isFalse);
      expectEachSpotOnce(tester, ukPoints(10000));
      expect(tester.takeException(), isNull);
    });

    testWidgets('saving a spot redraws its marker from the clusters it has', (
      tester,
    ) async {
      SharedPreferences.setMockInitialValues({'user_email': 'ada@example.com'});
      store.client = MockClient(
        (req) async =>
            http.Response(req.method == 'GET' ? '[]' : '{}', 200),
      );
      final took = await openBig(tester);
      final before = markersOf(tester);
      final pair = clustersOf(tester);
      expect(pair, isNotNull);

      await tester.tap(find.byTooltip('Save spot').first);
      await settle(tester);

      final after = markersOf(tester);
      expect(identical(after, before), isFalse);
      // The opening view draws the whole level, so the saved spot's node is
      // one of the markers, before the save and after it.
      final saved = store.ids.single;
      final node = PlaceClusterIndex.build(ukPoints(10000))
          .nodesAt(
            PlaceClusterIndex.levelFor(controllerOf(tester).camera.zoom),
          )
          .singleWhere((n) => n.ids.contains(saved));
      bool showsSaved(List<Marker> markers) {
        final m = markers.singleWhere((m) => nodeKeyOf(m) == node.key);
        final pin = m.child;
        return bubbleOf(m)?.saved ??
            ((pin as GestureDetector).child! as PinPicture).look.saved;
      }

      expect(showsSaved(before), isFalse);
      expect(showsSaved(after), isTrue);

      // A build asked for would be on another isolate, in its own time:
      // three times as long as the first took, and more, is room for it to
      // land. The pair is still the one the page opened with, so none was
      // asked for, and the markers are still the ones the save drew.
      await tester.runAsync(
        () => Future<void>.delayed(took * 3 + const Duration(seconds: 1)),
      );
      await settle(tester);
      expect(
        identical(clustersOf(tester), pair),
        isTrue,
        reason: 'a save changes no cluster, so none were built again',
      );
      expect(identical(markersOf(tester), after), isTrue);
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
