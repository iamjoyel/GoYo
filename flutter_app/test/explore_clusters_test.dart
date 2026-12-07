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

  Future<void> pumpExplore(WidgetTester tester) async {
    await tester.pumpWidget(
      MaterialApp(
        theme: buildGoYoTheme(
          dark: false,
          systemBars: SystemUiOverlayStyle.dark,
        ),
        // Not active: the 5-minute poll is ForegroundPoller's own business.
        home: const Scaffold(body: ExplorePage(active: false)),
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
  /// node's key for a bubble. Task 12's stack pin is keyed 'stack<key>'.
  int nodeKeyOf(Marker m) {
    final key = m.key;
    if (key is ValueKey<int>) return key.value;
    if (key is ValueKey<String> && key.value.startsWith('stack')) {
      return int.parse(key.value.substring('stack'.length));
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
