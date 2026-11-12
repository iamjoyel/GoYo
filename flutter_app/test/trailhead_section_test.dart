import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_app/app_theme.dart';
import 'package:flutter_app/models/place_model.dart';
import 'package:flutter_app/models/trailhead.dart';
import 'package:flutter_app/widgets/trailhead_section.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:latlong2/latlong.dart';

/// The Trailhead card on the spot sheet: where the walk starts, how far and
/// how long it is, and the way into the route map.
void main() {
  setUpAll(() => GoogleFonts.config.allowRuntimeFetching = false);

  Widget host(Widget child, {double width = 411}) => MaterialApp(
        theme: buildGoYoTheme(dark: false, systemBars: SystemUiOverlayStyle.dark),
        home: Scaffold(
          body: Center(
            child: SizedBox(width: width, child: child),
          ),
        ),
      );

  group('TrailThumbnail.fit', () {
    test('maps the corners of the bounds onto the padded box', () {
      // 0.64 by 0.8 degrees at the equator is the box's own 64 x 80 shape,
      // so both corners land exactly on the padding.
      final out = TrailThumbnail.fit(
        const [LatLng(0, 0), LatLng(0.64, 0.8)],
        const Size(96, 80),
        padding: 8,
      );
      expect(out[0].dx, closeTo(8, 0.01));
      expect(out[0].dy, closeTo(72, 0.01)); // south is down
      expect(out[1].dx, closeTo(88, 0.01));
      expect(out[1].dy, closeTo(8, 0.01)); // north is up
    });

    test('keeps the shape on the ground: a degree of longitude shrinks with latitude', () {
      // At 60 degrees north a degree of longitude is half a degree of
      // latitude, so this box is square on the ground and must stay square.
      final out = TrailThumbnail.fit(
        const [LatLng(60, 10), LatLng(60.01, 10.02)],
        const Size(96, 80),
        padding: 8,
      );
      final w = out[1].dx - out[0].dx, h = out[0].dy - out[1].dy;
      expect(w, closeTo(h, 0.5));
      expect(h, closeTo(64, 0.5)); // the height is what limits it
      expect((out[0].dx + out[1].dx) / 2, closeTo(48, 0.01)); // centred
    });

    test('a path with no extent sits in the middle instead of dividing by zero', () {
      final out = TrailThumbnail.fit(
        const [LatLng(55.95, -3.17), LatLng(55.95, -3.17)],
        const Size(96, 80),
        padding: 8,
      );
      for (final p in out) {
        expect(p, const Offset(48, 40));
      }
    });
  });

  testWidgets('paints, reads as a route map, and opens on a tap', (tester) async {
    var taps = 0;
    await tester.pumpWidget(host(Center(
      child: TrailThumbnail(
        path: const [LatLng(55.95, -3.17), LatLng(55.947, -3.166), LatLng(55.9445, -3.1619)],
        onTap: () => taps++,
      ),
    )));

    expect(find.byType(CustomPaint), findsWidgets);
    expect(find.bySemanticsLabel('Route map'), findsOneWidget);
    // 72 x 60: at 96 x 80 "Holyrood Park Main Entrance" wrapped onto two
    // lines on a 411 dp phone (owner, 2026-11-11).
    expect(tester.getSize(find.byType(TrailThumbnail)), const Size(72, 60));

    await tester.tap(find.byType(TrailThumbnail));
    await tester.pumpAndSettle();
    expect(taps, 1);
  });

  group('TrailheadSection', () {
    final place = PlaceModel(id: 7, latitude: 55.9445, longitude: -3.1619, placeName: 'Salisbury Crags');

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
          elevationGainM: 85,
          path: [LatLng(55.95, -3.17), LatLng(55.947, -3.166), LatLng(55.9445, -3.1619)],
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

    Future<Map<String, List<Trailhead>>> pump(
      WidgetTester tester, {
      List<Trailhead> trailheads = const [main, loch],
      Trailhead selected = main,
      double width = 371,
    }) async {
      final calls = <String, List<Trailhead>>{'select': [], 'navigate': [], 'routes': []};
      await tester.pumpWidget(host(
        SingleChildScrollView(
          child: TrailheadSection(
            place: place,
            trailheads: trailheads,
            selected: selected,
            onSelect: calls['select']!.add,
            onNavigate: calls['navigate']!.add,
            onViewRoutes: calls['routes']!.add,
          ),
        ),
        width: width,
      ));
      await tester.pumpAndSettle();
      return calls;
    }

    testWidgets('shows the heading, the recommended pill, the name and the distance', (tester) async {
      await pump(tester);
      expect(find.text('Trailhead'), findsOneWidget);
      expect(find.byIcon(Icons.hiking_rounded), findsWidgets);
      expect(find.text('Recommended Trailhead'), findsOneWidget);
      expect(find.text('Holyrood Park Main Entrance'), findsOneWidget);
      expect(find.text('Best starting point for Salisbury Crags.'), findsOneWidget);
      expect(find.text('1.1 km to spot'), findsOneWidget);
      expect(find.text('18 min walk'), findsOneWidget);
      // The owner dropped the mock-up's difficulty label.
      expect(find.text('Easy access'), findsNothing);
    });

    testWidgets('a trailhead that is not the recommended one has no pill', (tester) async {
      await pump(tester, selected: loch);
      expect(find.text('Recommended Trailhead'), findsNothing);
      expect(find.text('Dunsapie Loch'), findsOneWidget);
      // No route: the straight line, and no time at all.
      expect(find.textContaining('straight line'), findsOneWidget);
      expect(find.textContaining('walk'), findsNothing);
    });

    testWidgets('one trailhead has no "See all" row', (tester) async {
      await pump(tester, trailheads: const [main]);
      expect(find.text('See all trailheads'), findsNothing);
      expect(find.textContaining('available'), findsNothing);
    });

    testWidgets('"See all" lists every trailhead, and picking one selects it', (tester) async {
      final calls = await pump(tester);
      expect(find.text('2 trailheads available'), findsOneWidget);

      await tester.tap(find.text('See all trailheads'));
      await tester.pumpAndSettle();
      // The selected one is ticked, the other is a place.
      expect(find.byIcon(Icons.check_rounded), findsOneWidget);
      expect(find.byIcon(Icons.place_rounded), findsOneWidget);

      await tester.tap(find.text('Dunsapie Loch'));
      await tester.pumpAndSettle();
      expect(calls['select']!.map((t) => t.id), [2]);
    });

    testWidgets('the buttons and the thumbnail fire their callbacks', (tester) async {
      final calls = await pump(tester);
      await tester.tap(find.text('Navigate to Trailhead'));
      await tester.tap(find.text('View Routes'));
      await tester.tap(find.byType(TrailThumbnail));
      await tester.pumpAndSettle();
      expect(calls['navigate']!.map((t) => t.id), [1]);
      expect(calls['routes']!.map((t) => t.id), [1, 1]);
    });

    testWidgets('fits a 320 dp phone without overflowing', (tester) async {
      tester.view.physicalSize = const Size(320 * 3, 900 * 3);
      tester.view.devicePixelRatio = 3;
      addTearDown(tester.view.reset);
      // The sheet's 20 dp gutters leave 280 dp for the section.
      await pump(tester, width: 280);
      expect(tester.takeException(), isNull);
      expect(find.text('Navigate to Trailhead'), findsOneWidget);
      // Too narrow for the two side by side: they stack, full labels intact.
      final nav = tester.getRect(find.text('Navigate to Trailhead'));
      final routes = tester.getRect(find.text('View Routes'));
      expect(routes.top, greaterThan(nav.bottom));
    });

    testWidgets('side by side when there is room, as in the mock-up', (tester) async {
      // The test font draws every glyph a full em wide, about twice Roboto,
      // so "room" here is a tablet's width rather than a phone's.
      await pump(tester, width: 700);
      final nav = tester.getRect(find.text('Navigate to Trailhead'));
      final routes = tester.getRect(find.text('View Routes'));
      expect(routes.top, lessThan(nav.bottom));
    });
  });
}
