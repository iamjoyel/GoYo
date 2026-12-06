import 'package:flutter/scheduler.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_app/services/globe_geometry.dart';
import 'package:flutter_app/widgets/globe_config.dart';
import 'package:flutter_app/widgets/globe_controller.dart';
import 'package:flutter_test/flutter_test.dart';

/// The globe's camera, its morphs to and from the map, and its own gestures.
/// Explore drives it; these pin down what Explore can rely on.
void main() {
  const size = Size(400, 800);
  // The visible band between the chips (150) and the list sheet (300 up).
  const rest = 0.45 * 350; // min(width 400, band 350)
  const restDisc = Offset(200, 325);
  const mapCentre = Offset(200, 400);

  late List<(double, double)> exits;

  GlobeController make() {
    exits = [];
    return GlobeController(
      vsync: const TestVSync(),
      onExitRequested: (lat, lon) => exits.add((lat, lon)),
    )..layout(size, top: 150, bottom: 300);
  }

  Future<GlobeController> shown(WidgetTester tester) async {
    final c = make();
    c.enterAnimated(lat: 54.5, lon: -2, mapZoom: GlobeConfig.floorZoom);
    await tester.pumpAndSettle();
    expect(c.phase, GlobePhase.shown);
    return c;
  }

  test('layout puts the resting globe in the visible band', () {
    final c = make();
    expect(c.restRadius, closeTo(rest, 1e-9));
    expect(c.restDisc, restDisc);
  });

  group('entering', () {
    test('begins where the map is: matched scale, map centre, map twist',
        () {
      final c = make();
      c.beginEnter(lat: 54.5, lon: -2, mapZoom: 4, mapRotation: 0.3);
      expect(c.phase, GlobePhase.entering);
      expect(c.visible, isTrue);
      expect(c.alpha, 0);
      expect(c.covers, isFalse, reason: 'the map is still what is seen');
      expect(c.camera.radius, closeTo(radiusForZoom(4, 54.5), 1e-6));
      expect(c.camera.disc, mapCentre);
      expect(c.camera.roll, 0.3);
      expect((c.camera.lat, c.camera.lon), (54.5, -2));
    });

    test('follows the fingers to rest, and covers once opaque', () {
      final c = make()..beginEnter(lat: 54.5, lon: -2, mapZoom: 4);
      c.setEnterProgress(0.15);
      expect(c.alpha, closeTo(0.5, 1e-9));
      expect(c.covers, isFalse);
      c.setEnterProgress(1);
      expect(c.camera.radius, closeTo(rest, 1e-9));
      expect(c.camera.disc, restDisc);
      expect(c.camera.roll, 0);
      expect(c.alpha, 1);
      expect(c.covers, isTrue);
    });

    testWidgets('settles to shown on release', (tester) async {
      final c = make()
        ..beginEnter(lat: 54.5, lon: -2, mapZoom: 4)
        ..setEnterProgress(0.4)
        ..settleEnter();
      expect(c.interactive, isTrue,
          reason: 'a finger can grab it while it settles');
      await tester.pumpAndSettle();
      expect(c.phase, GlobePhase.shown);
      expect(c.camera.radius, closeTo(rest, 1e-6));
      expect(c.alpha, 1);
    });

    testWidgets('cancel fades it away and the map is all that is left',
        (tester) async {
      final c = make()
        ..beginEnter(lat: 54.5, lon: -2, mapZoom: 4)
        ..setEnterProgress(0.4)
        ..cancelEnter();
      expect(c.covers, isFalse, reason: 'the map must be back on stage first');
      await tester.pumpAndSettle();
      expect(c.phase, GlobePhase.hidden);
      expect(c.alpha, 0);
      expect(c.visible, isFalse);
    });

    testWidgets('a finger mid-settle stops it where it is', (tester) async {
      final c = make()
        ..beginEnter(lat: 54.5, lon: -2, mapZoom: 4, mapRotation: 0.3)
        ..setEnterProgress(0.2)
        ..settleEnter();
      await tester.pump(const Duration(milliseconds: 60));
      final r = c.camera.radius;
      expect(r, greaterThan(rest));
      c.interrupt();
      await tester.pump(const Duration(milliseconds: 300));
      expect(c.camera.radius, r, reason: 'from the presentation value');
      expect(c.phase, GlobePhase.shown);
      expect(c.alpha, 1);
      // The size is the finger's; where it sits and its twist still settle,
      // by themselves rather than by a snap at the next layout.
      await tester.pumpAndSettle();
      expect(c.camera.disc, restDisc);
      expect(c.camera.roll, 0);
      expect(c.camera.radius, r);
      c.layout(size, top: 150, bottom: 300);
      expect(c.camera.disc, restDisc);
    });

    testWidgets('a layout mid-settle does not snap the disc', (tester) async {
      final c = make()
        ..beginEnter(lat: 54.5, lon: -2, mapZoom: 4)
        ..setEnterProgress(0.2)
        ..settleEnter();
      await tester.pump(const Duration(milliseconds: 60));
      c.interrupt();
      await tester.pump(const Duration(milliseconds: 16));
      final disc = c.camera.disc;
      expect(disc, isNot(restDisc));
      c.layout(size, top: 150, bottom: 300);
      expect(c.camera.disc, disc);
      await tester.pumpAndSettle();
    });

    test('a layout with non-finite insets is ignored, not thrown', () {
      final c = make();
      c.layout(size, top: double.nan, bottom: double.infinity);
      expect(c.restRadius, closeTo(rest, 1e-9));
      expect(c.restDisc, restDisc);
    });

    test('a non-finite centre or zoom is refused', () {
      final c = make();
      c.beginEnter(lat: double.nan, lon: 0, mapZoom: 4);
      c.beginEnter(lat: 0, lon: 0, mapZoom: double.infinity);
      expect(c.phase, GlobePhase.hidden);
    });

    testWidgets('reduced motion: a fade, no flight', (tester) async {
      final c = make()..calm = true;
      c.enterAnimated(lat: 54.5, lon: -2, mapZoom: 4);
      await tester.pump(const Duration(milliseconds: 1));
      await tester.pump(const Duration(milliseconds: 100));
      expect(c.camera.radius, closeTo(rest, 1e-9));
      expect(c.alpha, inExclusiveRange(0, 1));
      await tester.pumpAndSettle();
      expect(c.phase, GlobePhase.shown);
    });
  });

  group('leaving', () {
    testWidgets('flies towards the target, grows, fades, and is gone',
        (tester) async {
      final c = await shown(tester);
      c.beginLeave(lat: 48.86, lon: 2.35, mapZoom: GlobeConfig.exitZoom);
      expect(c.phase, GlobePhase.leaving);
      expect(c.interactive, isFalse,
          reason: 'a new touch belongs to the map, already where it will be');
      expect(c.covers, isFalse);
      await tester.pump(const Duration(milliseconds: 1));
      await tester.pump(const Duration(milliseconds: 120));
      expect(c.camera.radius, greaterThan(rest));
      expect(c.camera.lon, greaterThan(-2));
      await tester.pumpAndSettle();
      expect(c.phase, GlobePhase.hidden);
      expect(c.alpha, 0);
    });

    testWidgets('going inactive mid-flight finishes at once and stops ticking',
        (tester) async {
      final c = await shown(tester);
      c.beginLeave(lat: 0, lon: 0, mapZoom: 4.5);
      await tester.pump(const Duration(milliseconds: 1));
      c.active = false;
      expect(c.phase, GlobePhase.hidden);
      expect(SchedulerBinding.instance.transientCallbackCount, 0);
    });
  });

  group('gestures', () {
    testWidgets('a drag turns the globe; nothing moves while hidden',
        (tester) async {
      final hidden = make()..dragBy(const Offset(50, 0));
      expect(hidden.phase, GlobePhase.hidden);

      final c = await shown(tester);
      c.dragBy(const Offset(50, 0));
      expect(c.camera.lon, lessThan(-2));
    });

    testWidgets('a flick spins on, then stops by itself', (tester) async {
      final c = await shown(tester);
      c.dragBy(const Offset(20, 0));
      final afterDrag = c.camera.lon;
      // 600 px/s coasts ~200 px, about 73°: far enough to see, short of
      // the antimeridian wrap a harder flick would cross.
      c.endDrag(const Offset(600, 0));
      await tester.pumpAndSettle();
      expect(wrapLon(c.camera.lon - afterDrag), lessThan(-10));
      expect(SchedulerBinding.instance.transientCallbackCount, 0);
    });

    testWidgets('a non-finite flick does not spin forever', (tester) async {
      final c = await shown(tester);
      final before = c.camera;
      c.endDrag(const Offset(double.infinity, 0));
      c.endDrag(const Offset(double.nan, 0));
      expect(SchedulerBinding.instance.transientCallbackCount, 0);
      expect((c.camera.lat, c.camera.lon), (before.lat, before.lon));
    });

    testWidgets('pinching in past the minimum resists, then springs back',
        (tester) async {
      final c = await shown(tester);
      const min = rest * GlobeConfig.minRadiusFactor;
      c.scaleBy(0.4); // raw 0.4 × rest, below the minimum
      expect(c.camera.radius, greaterThan(rest * 0.4));
      expect(c.camera.radius, lessThan(min));
      c.endScale();
      await tester.pumpAndSettle();
      expect(c.camera.radius, closeTo(min, 1e-6));
    });

    testWidgets('pinching out past the exit size asks for the map, once',
        (tester) async {
      final c = await shown(tester);
      c.scaleBy(2.0);
      expect(exits, isEmpty);
      c.scaleBy(1.3); // 2.6 × rest, past 2.4
      c.scaleBy(1.1);
      expect(exits, hasLength(1));
      expect(exits.single.$1, closeTo(c.camera.lat, 1e-9));
      expect(exits.single.$2, closeTo(c.camera.lon, 1e-9));
    });

    testWidgets('the + button zooms in and hands over; − stops at the minimum',
        (tester) async {
      final c = await shown(tester);
      c.zoomStep(1);
      await tester.pumpAndSettle();
      expect(c.camera.radius, closeTo(rest * 1.6, 1e-6));
      c.zoomStep(1); // 2.56 × rest: past the exit size
      expect(exits, hasLength(1));

      final d = await shown(tester);
      for (var i = 0; i < 4; i++) {
        d.zoomStep(-1);
        await tester.pumpAndSettle();
      }
      expect(d.camera.radius,
          closeTo(rest * GlobeConfig.minRadiusFactor, 1e-6));
    });
  });
}
