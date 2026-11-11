import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_app/app_theme.dart';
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
    expect(tester.getSize(find.byType(TrailThumbnail)), const Size(96, 80));

    await tester.tap(find.byType(TrailThumbnail));
    await tester.pumpAndSettle();
    expect(taps, 1);
  });
}
