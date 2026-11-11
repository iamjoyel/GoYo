import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_app/app_theme.dart';
import 'package:flutter_app/models/place_model.dart';
import 'package:flutter_app/models/trailhead.dart';
import 'package:flutter_app/services/location_access.dart';
import 'package:flutter_app/services/map_chooser.dart';
import 'package:flutter_app/services/maps_launcher.dart';
import 'package:flutter_app/trailhead_map_page.dart';
import 'package:flutter_map/flutter_map.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:latlong2/latlong.dart';
import 'package:map_launcher/map_launcher.dart';

/// The full-screen route map behind "View Routes": the route line, where
/// the walk starts, the spot, and the traveller once (and only once) their
/// position is known. No tiles and no platform in these tests.
void main() {
  setUpAll(() => GoogleFonts.config.allowRuntimeFetching = false);

  // Under trees at the trailhead the first fix can time out; the walk is
  // where the dot matters, so only a refusal stops the page following.
  test('keeps following after a slow first fix, not after a refusal', () {
    for (final d in [LocationDenial.noFix, LocationDenial.accuracyOff,
        LocationDenial.approximateOnly]) {
      expect(followPositionAfter(LocationResult.failure(d)), isTrue, reason: '$d');
    }
    for (final d in [LocationDenial.servicesOff, LocationDenial.denied,
        LocationDenial.deniedForever, LocationDenial.unknown]) {
      expect(followPositionAfter(LocationResult.failure(d)), isFalse, reason: '$d');
    }
  });

  final place = PlaceModel(id: 7, latitude: 55.9445, longitude: -3.1619, placeName: 'Salisbury Crags');

  const twoRoutes = Trailhead(
    id: 1,
    name: 'Holyrood Park Main Entrance',
    lat: 55.95,
    lon: -3.17,
    isRecommended: true,
    routes: [
      HikingRoute(
        id: 11,
        name: 'Radical Road',
        isPrimary: true,
        distanceM: 1120,
        durationMin: 18,
        path: [LatLng(55.95, -3.17), LatLng(55.947, -3.166), LatLng(55.9445, -3.1619)],
      ),
      HikingRoute(
        id: 12,
        name: 'Long way round',
        isPrimary: false,
        distanceM: 2400,
        durationMin: 41,
        path: [LatLng(55.95, -3.17), LatLng(55.953, -3.16), LatLng(55.9445, -3.1619)],
      ),
    ],
  );
  const noRoute = Trailhead(
    id: 2,
    name: 'Dunsapie Loch',
    lat: 55.948,
    lon: -3.155,
    isRecommended: false,
    routes: [],
  );

  Future<void> pump(
    WidgetTester tester,
    Trailhead th, {
    Stream<LatLng>? positions,
    Future<bool> Function(Uri)? openMaps,
    MapDiscovery? discoverMaps,
  }) async {
    tester.view.physicalSize = const Size(1080, 2340);
    tester.view.devicePixelRatio = 2.625;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(MaterialApp(
      theme: buildGoYoTheme(dark: false, systemBars: SystemUiOverlayStyle.dark),
      home: TrailheadMapPage(
        place: place,
        trailhead: th,
        positionStream: positions ?? const Stream.empty(),
        tileLayer: const SizedBox.shrink(),
        openMaps: openMaps,
        // No maps app unless a test says otherwise: the browser fallback.
        discoverMaps: discoverMaps ?? (_, _) async => [],
      ),
    ));
    await tester.pumpAndSettle();
  }

  testWidgets('shows the routes as chips, and picking one changes the distance line', (tester) async {
    await pump(tester, twoRoutes);
    expect(find.text('Holyrood Park Main Entrance'), findsOneWidget);
    expect(find.text('Radical Road'), findsOneWidget);
    expect(find.text('Long way round'), findsOneWidget);
    expect(find.text('1.1 km to spot · 18 min walk'), findsOneWidget);

    await tester.tap(find.text('Long way round'));
    await tester.pumpAndSettle();
    expect(find.text('2.4 km to spot · 41 min walk'), findsOneWidget);
    final line = tester.widget<PolylineLayer>(find.byType(PolylineLayer)).polylines.single;
    expect(line.points[1], const LatLng(55.953, -3.16));
    expect(line.pattern, const StrokePattern.solid());
  });

  testWidgets('one route needs no chips', (tester) async {
    await pump(tester, const Trailhead(
      id: 3, name: 'One way', lat: 55.95, lon: -3.17, isRecommended: true,
      routes: [HikingRoute(id: 1, name: 'Only route', isPrimary: true, distanceM: 900,
          path: [LatLng(55.95, -3.17), LatLng(55.9445, -3.1619)])],
    ));
    expect(find.text('Only route'), findsNothing);
    expect(find.text('900 m to spot'), findsOneWidget);
  });

  testWidgets('no "You" until a position arrives, then it follows it', (tester) async {
    final positions = StreamController<LatLng>();
    addTearDown(positions.close);
    await pump(tester, twoRoutes, positions: positions.stream);
    expect(find.byKey(TrailheadMapPage.youKey), findsNothing);

    positions.add(const LatLng(55.951, -3.171));
    await tester.pumpAndSettle();
    expect(find.byKey(TrailheadMapPage.youKey), findsOneWidget);
  });

  testWidgets('leaving the page stops following the position', (tester) async {
    final positions = StreamController<LatLng>();
    addTearDown(positions.close);
    await pump(tester, twoRoutes, positions: positions.stream);
    expect(positions.hasListener, isTrue);

    await tester.pumpWidget(const SizedBox());
    expect(positions.hasListener, isFalse);
  });

  testWidgets('a trailhead with no route gets a dotted straight line to the spot', (tester) async {
    await pump(tester, noRoute);
    final line = tester.widget<PolylineLayer>(find.byType(PolylineLayer)).polylines.single;
    expect(line.pattern, const StrokePattern.dotted());
    expect(line.points, [const LatLng(55.948, -3.155), const LatLng(55.9445, -3.1619)]);
    expect(find.textContaining('straight line'), findsOneWidget);
  });

  testWidgets('Navigate to Trailhead hands the trailhead, not the spot, to Maps', (tester) async {
    final opened = <Uri>[];
    await pump(tester, twoRoutes, openMaps: (uri) async {
      opened.add(uri);
      return true;
    });
    await tester.tap(find.text('Navigate to Trailhead'));
    await tester.pumpAndSettle();
    expect(opened, [mapsDirectionsUri(55.95, -3.17)]);
    expect(find.text('Opening Google Maps…'), findsOneWidget);
  });

  testWidgets('a maps app gets the trailhead and its name, and is the one named', (tester) async {
    final launched = <LocationCoords>[];
    await pump(tester, twoRoutes, discoverMaps: (destination, _) async => [
          SupportedMap.launchable(
            map: MapApp.waze,
            isInstalled: true,
            launcher: () async => launched.add(destination),
          ),
        ]);
    await tester.tap(find.text('Navigate to Trailhead'));
    await tester.pumpAndSettle();
    expect(launched.single.lat, 55.95);
    expect(launched.single.lng, -3.17);
    expect(launched.single.title, 'Holyrood Park Main Entrance');
    expect(find.text('Opening Waze…'), findsOneWidget);
  });

  testWidgets('a hand-off that fails says so', (tester) async {
    await pump(tester, twoRoutes, openMaps: (_) async => false);
    await tester.tap(find.text('Navigate to Trailhead'));
    await tester.pumpAndSettle();
    expect(find.text('Could not open Maps'), findsOneWidget);
  });
}
