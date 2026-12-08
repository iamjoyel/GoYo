import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter_app/app_theme.dart';
import 'package:flutter_app/widgets/cluster_bubble.dart';
import 'package:flutter_test/flutter_test.dart';

/// The numbered bubble Explore draws for a group of spots.
///
/// What is pinned here is what a traveller sees and feels: the count fits
/// its disc, the bubble answers on pointer-down, a screen reader hears what
/// a tap does, and the painter the globe shares draws a navy disc in a white
/// ring, with the bookmark dot when a saved spot is inside.
void main() {
  tearDown(() => GoYo.dark = false);

  test('counts read as numbers, then thousands', () {
    expect(clusterLabel(2), '2');
    expect(clusterLabel(999), '999');
    expect(clusterLabel(1000), '1k');
    // Truncated, never rounded up: 1,049 spots are not "1.1k".
    expect(clusterLabel(1049), '1k');
    expect(clusterLabel(1234), '1.2k');
    expect(clusterLabel(9949), '9.9k');
    expect(clusterLabel(10000), '10k');
    expect(clusterLabel(12500), '12k');
  });

  test('the disc steps up so the number fits', () {
    for (final n in [2, 9]) {
      expect(clusterDiameter(n), 36, reason: '$n');
    }
    for (final n in [10, 99]) {
      expect(clusterDiameter(n), 42, reason: '$n');
    }
    for (final n in [100, 999]) {
      expect(clusterDiameter(n), 48, reason: '$n');
    }
    for (final n in [1000, 9949, 12500]) {
      expect(clusterDiameter(n), 52, reason: '$n');
    }
  });

  group('ClusterBubble', () {
    Offset? tapped;

    Widget host({bool dimmed = false, bool calm = false}) {
      tapped = null;
      final bubble = ClusterBubble(
        count: 12,
        dimmed: dimmed,
        semanticLabel: '12 spots, zoom in',
        onTap: (at) => tapped = at,
      );
      return MaterialApp(
        home: MediaQuery(
          data: MediaQueryData(disableAnimations: calm),
          child: Scaffold(body: Center(child: bubble)),
        ),
      );
    }

    final paint = find.descendant(
      of: find.byType(ClusterBubble),
      matching: find.byType(CustomPaint),
    );

    // The drawn width over the laid-out width: whatever does the scaling,
    // this is what is on screen.
    double shownScale(WidgetTester tester) =>
        tester.getRect(paint).width / kClusterMarkerBox;

    testWidgets('lays out in its marker box', (tester) async {
      await tester.pumpWidget(host());
      expect(
        tester.getSize(find.byType(ClusterBubble)),
        const Size.square(kClusterMarkerBox),
      );
      expect(kClusterMarkerBox, 56);
    });

    testWidgets('a screen reader hears a button that zooms in', (tester) async {
      final handle = tester.ensureSemantics();
      await tester.pumpWidget(host());
      expect(
        tester.getSemantics(find.byType(ClusterBubble)),
        isSemantics(
          label: '12 spots, zoom in',
          isButton: true,
          hasTapAction: true,
        ),
      );
      handle.dispose();
    });

    testWidgets('a tap hands over where it landed', (tester) async {
      await tester.pumpWidget(host());
      final at =
          tester.getCenter(find.byType(ClusterBubble)) + const Offset(4, -3);
      await tester.tapAt(at);
      await tester.pump();
      expect(tapped, at);
    });

    testWidgets('it shrinks the moment a finger lands, and comes back when '
        'it lifts', (tester) async {
      await tester.pumpWidget(host());
      expect(shownScale(tester), closeTo(1, 1e-9));
      final gesture = await tester.startGesture(
        tester.getCenter(find.byType(ClusterBubble)),
      );
      await tester.pump();
      // Down, with no animation in: the feedback is on pointer-down.
      expect(shownScale(tester), closeTo(0.94, 1e-9));
      await gesture.up();
      await tester.pump();
      await tester.pump(GoYoMotion.press);
      expect(shownScale(tester), closeTo(1, 1e-9));
      await tester.pumpAndSettle();
    });

    testWidgets('with reduced motion it comes back at once', (tester) async {
      await tester.pumpWidget(host(calm: true));
      final gesture = await tester.startGesture(
        tester.getCenter(find.byType(ClusterBubble)),
      );
      await tester.pump();
      expect(shownScale(tester), closeTo(0.94, 1e-9));
      await gesture.up();
      await tester.pump();
      expect(shownScale(tester), closeTo(1, 1e-9));
    });

    testWidgets('a filtered-out bubble is faded as a filtered-out pin is', (
      tester,
    ) async {
      await tester.pumpWidget(host());
      // The painter is private; its opacity is the one thing read here.
      expect((tester.widget<CustomPaint>(paint).painter as dynamic).opacity, 1);
      await tester.pumpWidget(host(dimmed: true));
      expect(
        (tester.widget<CustomPaint>(paint).painter as dynamic).opacity,
        kClusterDimmedOpacity,
      );
      expect(kClusterDimmedOpacity, 0.3);
    });
  });

  group('paintClusterBubble', () {
    const centre = Offset(50, 50);

    Future<Uint8List> painted(
      WidgetTester tester,
      int count, {
      TextPainter? label,
      bool saved = false,
      double opacity = 1,
    }) async {
      final rec = ui.PictureRecorder();
      paintClusterBubble(
        Canvas(rec),
        centre,
        count,
        label: label,
        saved: saved,
        opacity: opacity,
      );
      final image = rec.endRecording().toImageSync(100, 100);
      final px = await tester.runAsync(() async {
        final d = await image.toByteData(format: ui.ImageByteFormat.rawRgba);
        return d!.buffer.asUint8List();
      });
      image.dispose();
      return px!;
    }

    List<int> rgbaAt(Uint8List px, Offset p) {
      final i = (p.dy.floor() * 100 + p.dx.floor()) * 4;
      return px.sublist(i, i + 4);
    }

    List<int> rgbaOf(Color c) => [
      (c.r * 255).round(),
      (c.g * 255).round(),
      (c.b * 255).round(),
      (c.a * 255).round(),
    ];

    bool near(List<int> a, List<int> b, {int tolerance = 3}) {
      for (var i = 0; i < 4; i++) {
        if ((a[i] - b[i]).abs() > tolerance) return false;
      }
      return true;
    }

    TextPainter labelFor(int count) => TextPainter(
      text: clusterLabelSpan(count),
      textDirection: TextDirection.ltr,
      textScaler: clusterLabelScaler(TextScaler.noScaling),
    )..layout();

    testWidgets('the centre is the white count or the navy disc, never '
        'see-through', (tester) async {
      final label = labelFor(12);
      final px = await painted(tester, 12, label: label);
      label.dispose();
      final mid = rgbaAt(px, centre);
      expect(mid[3], 255);
      expect(
        near(mid, rgbaOf(Colors.white)) || near(mid, rgbaOf(GoYo.abyss)),
        isTrue,
        reason: '$mid',
      );
      // With no label, the disc alone.
      final bare = await painted(tester, 12);
      expect(near(rgbaAt(bare, centre), rgbaOf(GoYo.abyss)), isTrue);
    });

    testWidgets('a white ring stands round the disc, as round a pin\'s head', (
      tester,
    ) async {
      final px = await painted(tester, 12);
      final r = clusterDiameter(12) / 2;
      // Inside the 2.5 px ring, on the side away from the drop shadow.
      final ring = rgbaAt(px, centre - Offset(r - 1, 0));
      expect(near(ring, rgbaOf(Colors.white)), isTrue, reason: '$ring');
      // Well clear of the bubble and its shadow: nothing.
      expect(rgbaAt(px, const Offset(2, 2))[3], 0);
    });

    testWidgets('a saved spot inside puts the bookmark dot on its shoulder', (
      tester,
    ) async {
      final r = clusterDiameter(12) / 2;
      final shoulder = centre + Offset(r * 0.72, -r * 0.72);
      // Beside the bookmark glyph, inside the dot: the glyph itself is
      // white and 10 px wide, so its middle is not the dot's colour.
      final dot = shoulder + const Offset(6.4, 0);
      final saved = await painted(tester, 12, saved: true);
      expect(
        near(rgbaAt(saved, dot), rgbaOf(GoYo.accent)),
        isTrue,
        reason: '${rgbaAt(saved, dot)}',
      );
      final plain = await painted(tester, 12);
      expect(near(rgbaAt(plain, dot), rgbaOf(GoYo.accent)), isFalse);
    });

    testWidgets('an opacity fades the whole bubble as one', (tester) async {
      final px = await painted(tester, 12, opacity: kClusterDimmedOpacity);
      expect(rgbaAt(px, centre)[3], closeTo(kClusterDimmedOpacity * 255, 2));
      // Nothing to fade, and nothing that is not a number, paints nothing.
      for (final opacity in [0.0, double.nan]) {
        final none = await painted(tester, 12, opacity: opacity);
        expect(rgbaAt(none, centre)[3], 0, reason: '$opacity');
      }
    });
  });
}
