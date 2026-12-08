import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_app/app_theme.dart';
import 'package:flutter_app/models/place_model.dart';
import 'package:flutter_app/models/trailhead.dart';
import 'package:flutter_app/services/map_chooser.dart';
import 'package:flutter_app/widgets/place_sheet.dart';
import 'package:flutter_app/widgets/slide_to_complete.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:latlong2/latlong.dart';
import 'package:map_launcher/map_launcher.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// The Trailhead card on the spot sheet. A spot with trailheads switched off
/// looks and behaves exactly as before and asks for nothing; a failed load
/// is no card at all, never an error; and the spot's own Navigate and
/// slide-to-complete are untouched either way.
void main() {
  setUpAll(() => GoogleFonts.config.allowRuntimeFetching = false);
  setUp(() => SharedPreferences.setMockInitialValues({}));

  const main = Trailhead(
    id: 1,
    name: 'Holyrood Park Main Entrance',
    description: 'Best starting point for Salisbury Crags.',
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
        path: [LatLng(55.95, -3.17), LatLng(55.9445, -3.1619)],
      ),
    ],
  );
  const loch = Trailhead(
    id: 2,
    name: 'Dunsapie Loch',
    lat: 55.948,
    lon: -3.155,
    isRecommended: false,
    routes: [],
  );

  PlaceModel spot({bool enabled = true}) => PlaceModel(
        id: 7,
        latitude: 55.9445,
        longitude: -3.1619,
        placeName: 'Salisbury Crags',
        description: 'A cliff face of ancient volcanic rock.',
        trailheadsEnabled: enabled,
      );

  PlaceSheetDeps deps(
    Future<List<Trailhead>?> Function(int) fetch, {
    List<int>? calls,
    List<String>? snacks,
    MapDiscovery? discoverMaps,
  }) =>
      PlaceSheetDeps(
        // No maps app unless a test says otherwise, so Navigate takes the
        // browser fallback, which has no platform to open in a test.
        discoverMaps: discoverMaps ?? (_, _) async => [],
        userEmail: 'ada@example.com',
        savedPlaceIds: <int>{},
        completedPlaceIds: <int>{},
        userRatings: <int, double>{},
        userLevel: () => 1,
        fetchPhotos: (_) async => [],
        uploadPhoto: (_) async => false,
        ratePlace: (_, _) async => null,
        claimVisit: (_) async => null,
        toggleSave: (_, _) async {},
        showSnack: (m) => snacks?.add(m),
        fetchHours: (_) async => null,
        fetchTrailheads: (id) {
          calls?.add(id);
          return fetch(id);
        },
      );

  Future<void> open(WidgetTester tester, PlaceModel place, PlaceSheetDeps d) async {
    tester.view.physicalSize = const Size(1080, 2340);
    tester.view.devicePixelRatio = 2.625;
    addTearDown(tester.view.reset);
    late BuildContext host;
    await tester.pumpWidget(MaterialApp(
      theme: buildGoYoTheme(dark: false, systemBars: SystemUiOverlayStyle.dark),
      home: Scaffold(body: Builder(builder: (c) {
        host = c;
        return const SizedBox.expand();
      })),
    ));
    showPlaceSheet(host, place, d);
    await tester.pumpAndSettle();
  }

  void expectTaskUnchanged() {
    expect(find.byType(SlideToComplete), findsOneWidget);
    expect(find.text('SLIDE TO COMPLETE'), findsOneWidget);
    expect(find.byTooltip('Navigate'), findsOneWidget);
    expect(find.text('Get within 150 m of this spot to complete it'), findsOneWidget);
  }

  testWidgets('trailheads off: nothing is asked for and no card is drawn', (tester) async {
    final calls = <int>[];
    await open(tester, spot(enabled: false), deps((_) async => [main], calls: calls));
    expect(calls, isEmpty);
    expect(find.text('Trailhead'), findsNothing);
    expectTaskUnchanged();
  });

  testWidgets('a cave asks for the wide-area 200 m ring', (tester) async {
    final cave = PlaceModel(
      id: 8,
      latitude: 55.9445,
      longitude: -3.1619,
      placeName: 'Smoo Cave',
      trailheadsEnabled: false,
      categories: [CategoryModel(id: 25, name: 'Cave', iconName: 'cave')],
    );
    await open(tester, cave, deps((_) async => []));
    expect(find.text('Get within 200 m of this spot to complete it'), findsOneWidget);
  });

  testWidgets('trailheads on: asked once, and the recommended one is shown first', (tester) async {
    final calls = <int>[];
    // Even listed second, the recommended trailhead is the one the card opens on.
    await open(tester, spot(), deps((_) async => [loch, main], calls: calls));
    expect(calls, [7]);
    expect(find.text('Trailhead'), findsOneWidget);
    expect(find.text('Recommended Trailhead'), findsOneWidget);
    expect(find.text('Holyrood Park Main Entrance'), findsOneWidget);
    expect(find.text('2 trailheads available'), findsOneWidget);
    expectTaskUnchanged();
  });

  testWidgets('a trailhead picked from "See all" replaces the one on the card', (tester) async {
    await open(tester, spot(), deps((_) async => [main, loch]));
    await tester.ensureVisible(find.text('See all trailheads'));
    await tester.tap(find.text('See all trailheads'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Dunsapie Loch'));
    await tester.pumpAndSettle();
    expect(find.text('Dunsapie Loch'), findsOneWidget);
    expect(find.text('Holyrood Park Main Entrance'), findsNothing);
    expect(find.text('Recommended Trailhead'), findsNothing);
  });

  testWidgets('a failed load is no card and no error', (tester) async {
    await open(tester, spot(), deps((_) async => null));
    expect(find.text('Trailhead'), findsNothing);
    expect(find.textContaining("Couldn't"), findsNothing);
    expect(find.textContaining('trailheads'), findsNothing);
    expectTaskUnchanged();
  });

  testWidgets('an empty list is no card either', (tester) async {
    await open(tester, spot(), deps((_) async => []));
    expect(find.text('Trailhead'), findsNothing);
    expectTaskUnchanged();
  });

  testWidgets('Navigate to Trailhead closes the sheet and says how the hand-off went', (tester) async {
    final snacks = <String>[];
    await open(tester, spot(), deps((_) async => [main], snacks: snacks));
    await tester.ensureVisible(find.text('Navigate to Trailhead'));
    await tester.tap(find.text('Navigate to Trailhead'));
    await tester.pumpAndSettle();
    // The platform's answer arrives off the frame clock.
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 50)));
    await tester.pumpAndSettle();
    expect(find.text('Salisbury Crags'), findsNothing); // the sheet is gone
    // No maps app in a test, so the honest second message follows.
    expect(snacks, ['Opening Maps…', 'Could not open Maps']);
  });

  group('with two maps apps installed', () {
    late List<LocationCoords> launched;
    setUp(() => launched = []);

    MapDiscovery twoApps() => (destination, _) async => [
          for (final map in [MapApp.google, MapApp.waze])
            SupportedMap.launchable(
              map: map,
              isInstalled: true,
              launcher: () async => launched.add(destination),
            ),
        ];

    testWidgets('Navigate to Trailhead asks first, and a cancel leaves the sheet open',
        (tester) async {
      final snacks = <String>[];
      await open(tester, spot(),
          deps((_) async => [main], snacks: snacks, discoverMaps: twoApps()));
      await tester.ensureVisible(find.text('Navigate to Trailhead'));
      await tester.tap(find.text('Navigate to Trailhead'));
      await tester.pumpAndSettle();
      expect(find.text('Choose Application'), findsOneWidget);
      expect(find.text('Salisbury Crags'), findsWidgets,
          reason: 'the sheet is still behind the list');

      await tester.tapAt(const Offset(10, 10));
      await tester.pumpAndSettle();
      expect(find.text('Choose Application'), findsNothing);
      expect(find.text('Salisbury Crags'), findsWidgets);
      expect(launched, isEmpty);
      expect(snacks, isEmpty);
    });

    testWidgets('a chosen app closes the sheet, is named, and gets the trailhead',
        (tester) async {
      final snacks = <String>[];
      await open(tester, spot(),
          deps((_) async => [main], snacks: snacks, discoverMaps: twoApps()));
      await tester.ensureVisible(find.text('Navigate to Trailhead'));
      await tester.tap(find.text('Navigate to Trailhead'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Waze'));
      await tester.pumpAndSettle();
      expect(find.text('Salisbury Crags'), findsNothing); // the sheet is gone
      expect(snacks, ['Opening Waze…']);
      expect(launched.single.lat, 55.95);
      expect(launched.single.lng, -3.17);
      expect(launched.single.title, 'Holyrood Park Main Entrance');
    });

    testWidgets("the spot's own Navigate sends the spot and its name", (tester) async {
      final snacks = <String>[];
      await open(tester, spot(enabled: false),
          deps((_) async => null, snacks: snacks, discoverMaps: twoApps()));
      await tester.tap(find.byTooltip('Navigate'));
      await tester.pumpAndSettle();
      expect(find.text('Choose Application'), findsOneWidget);
      await tester.tap(find.text('Google Maps'));
      await tester.pumpAndSettle();
      expect(snacks, ['Opening Google Maps…']);
      expect(launched.single.lat, 55.9445);
      expect(launched.single.lng, -3.1619);
      expect(launched.single.title, 'Salisbury Crags');
    });
  });
}
