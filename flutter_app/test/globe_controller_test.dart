import 'dart:math' as math;

import 'package:flutter/scheduler.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_app/services/earth_projection.dart';
import 'package:flutter_app/services/globe_geometry.dart';
import 'package:flutter_app/widgets/globe_config.dart';
import 'package:flutter_app/widgets/globe_controller.dart';
import 'package:flutter_test/flutter_test.dart';

/// The one camera below the map's floor: where it is, how it moves, and when
/// it hands back to the map. Explore and the globe view drive it; these pin
/// down what they can rely on.
void main() {
  const size = Size(400, 800);
  // The visible band between the chips (150) and the list sheet (300 up).
  const rest = 0.45 * 350; // min(width 400, band 350)
  const restAnchor = Offset(200, 325);
  const middle = Offset(200, 400);

  double restZoom(double lat) => zoomForRadius(rest, lat);
  double minZoom(double lat) =>
      zoomForRadius(rest * GlobeConfig.minRadiusFactor, lat);

  late List<({EarthCamera camera, bool flight})> floors;

  GlobeController make({Size at = size, double top = 150, double bottom = 300}) {
    floors = [];
    return GlobeController(
      vsync: const TestVSync(),
      onFloor: (camera, {required flight}) =>
          floors.add((camera: camera, flight: flight)),
    )..layout(at, top: top, bottom: bottom);
  }

  /// The map handed over at the UK, then the whole Earth, settled.
  Future<GlobeController> atRest(WidgetTester tester) async {
    final c = make()..enterAnimated(lat: 54.5, lon: -2);
    await tester.pumpAndSettle();
    expect(c.zoom, closeTo(restZoom(54.5), 1e-6));
    return c;
  }

  void idle() {
    expect(SchedulerBinding.instance.transientCallbackCount, 0,
        reason: 'nothing may tick once it has settled');
  }

  group('the camera', () {
    test('the resting globe sits in the band, never bigger than zoom 3', () {
      final c = make();
      expect(c.restRadius, closeTo(rest, 1e-9));
      expect(c.restAnchor, restAnchor);
      // A tablet with room to spare: capped below the zoom-3 globe at the
      // equator, so resting is never half curled anywhere on Earth.
      final big = make(at: const Size(2000, 2000), top: 0, bottom: 0);
      expect(big.restRadius, closeTo(0.85 * radiusForZoom(3, 0), 1e-9));
    });

    test('taken over from the map, it is the map: same centre, zoom, bearing',
        () {
      final c = make()..takeOver(lat: 54.5, lon: -2, bearing: 30);
      final cam = c.camera!;
      expect((cam.lat, cam.lon, cam.zoom, cam.bearing), (54.5, -2, 4, 30));
      expect(cam.centre, middle, reason: 'flutter_map centres in the viewport');
      expect(c.phase, GlobePhase.shown);
      expect(c.covers, isTrue);
      expect(c.interactive, isTrue);
    });

    test('centred from zoom 3 up; at rest in the band, north up', () {
      final c = make()..takeOver(lat: 54.5, lon: -2, bearing: 40);
      for (final z in [3.9, 3.5, 3.0]) {
        c.debugSet(zoom: z);
        expect(c.camera!.centre, middle, reason: 'zoom $z');
        expect(c.camera!.bearing, 40, reason: 'zoom $z');
      }
      c.debugSet(zoom: restZoom(54.5));
      expect(c.camera!.centre, restAnchor);
      expect(c.camera!.bearing, 0);
      expect(c.camera!.radius, closeTo(rest, 1e-9));
    });

    test('north comes up as the globe forms, and stays up after', () {
      final c = make()..takeOver(lat: 54.5, lon: -2, bearing: 40);
      final half = (3 + restZoom(54.5)) / 2;
      c.debugSet(zoom: half);
      expect(c.camera!.bearing, inExclusiveRange(0, 40));
      expect(c.camera!.centre.dy, inExclusiveRange(restAnchor.dy, middle.dy));
      c.debugSet(zoom: restZoom(54.5));
      c.debugSet(zoom: 3.5);
      expect(c.camera!.bearing, 0,
          reason: 'back from a turned globe, the map comes back north up');
    });

    test('the centre glides into the range the map accepts at its floor', () {
      // Landscape tablet: the map at zoom 4 keeps its centre within ±123.8°.
      const wide = Size(1280, 800);
      final c = make(at: wide, top: 0, bottom: 0)
        ..takeOver(lat: 0, lon: 120, bearing: 0)
        ..debugSet(lat: 10, lon: 170, zoom: 3);
      final limit = floorCentreLimits(wide)!.lon;
      expect(c.camera!.lon, 170, reason: 'a globe is free to face anywhere');
      c.debugSet(zoom: 3.5);
      expect(c.camera!.lon, inExclusiveRange(limit, 170));
      c.debugSet(zoom: 4);
      expect(c.camera!.lon, closeTo(limit, 1e-9));
      expect(c.camera!.lat, 10);
    });

    test('the camera is where it is, not how it got there', () {
      final a = make()
        ..takeOver(lat: 54.5, lon: -2, bearing: 0)
        ..debugSet(zoom: 2.2)
        ..debugSet(zoom: 3.4);
      final b = make()
        ..takeOver(lat: 54.5, lon: -2, bearing: 0)
        ..debugSet(zoom: 3.4);
      final ca = a.camera!, cb = b.camera!;
      expect((ca.lat, ca.lon, ca.zoom, ca.bearing, ca.centre),
          (cb.lat, cb.lon, cb.zoom, cb.bearing, cb.centre));
    });
  });

  group('the pinch from the map', () {
    test('the place under the fingers stays under them through the curl', () {
      final c = make()..takeOver(lat: 54.5, lon: -2, bearing: 20);
      const start = Offset(120, 500);
      final place = placeAt(start, c.camera!)!;
      // The first step is taken as the fingers pass the floor: the place
      // held is the one under them then.
      c.pinchTo(4, start);
      for (final (z, f) in [
        (3.8, const Offset(124, 492)),
        (3.4, const Offset(131, 480)),
        (3.05, const Offset(140, 470)),
      ]) {
        c.pinchTo(z, f);
        expect(c.zoom, closeTo(z, 1e-12));
        final at = earthScreen(place.lat, place.lon, c.camera!)!;
        expect((at - f).distance, lessThan(0.01), reason: 'zoom $z');
      }
    });

    test('4 to 3.2 and back to 4 is the frame it started from', () {
      final c = make()..takeOver(lat: 54.5, lon: -2, bearing: 15);
      final before = c.camera!;
      const f = Offset(150, 420);
      c
        ..pinchTo(3.6, f)
        ..pinchTo(3.2, f)
        ..pinchTo(4, f);
      final after = c.camera!;
      expect(after.lat, closeTo(before.lat, 1e-9));
      expect(after.lon, closeTo(before.lon, 1e-9));
      expect(after.zoom, 4);
      expect(after.bearing, before.bearing);
      expect(after.centre, before.centre);
    });

    test('below the smallest globe it resists', () {
      final c = make()..takeOver(lat: 54.5, lon: -2, bearing: 0);
      final raw = minZoom(54.5) - 1;
      c.pinchTo(raw, middle);
      expect(c.zoom, greaterThan(raw));
      expect(c.zoom, lessThan(minZoom(54.5)));
    });

    testWidgets('let go while closing: the globe; while opening: the map',
        (tester) async {
      final c = make()
        ..takeOver(lat: 54.5, lon: -2, bearing: 0)
        ..pinchTo(3.8, middle)
        ..settle(zoomVelocity: -1);
      await tester.pumpAndSettle();
      expect(c.zoom, lessThanOrEqualTo(3));
      expect(floors, isEmpty);
      idle();

      final d = make()
        ..takeOver(lat: 54.5, lon: -2, bearing: 0)
        ..pinchTo(3.2, middle)
        ..settle(zoomVelocity: 1);
      await tester.pumpAndSettle();
      expect(d.zoom, 4);
      expect(floors, hasLength(1));
      expect(floors.single.flight, isFalse);
      expect(floors.single.camera.zoom, 4);
      idle();
    });

    testWidgets('let go still: whichever is nearer', (tester) async {
      make()
        ..takeOver(lat: 54.5, lon: -2, bearing: 0)
        ..pinchTo(3.7, middle)
        ..settle();
      await tester.pumpAndSettle();
      expect(floors, hasLength(1));

      final d = make()
        ..takeOver(lat: 54.5, lon: -2, bearing: 0)
        ..pinchTo(3.3, middle)
        ..settle();
      await tester.pumpAndSettle();
      expect(d.zoom, closeTo(3, 1e-9));
      expect(floors, isEmpty);
    });

    testWidgets('the settle starts from the value on screen, at its speed',
        (tester) async {
      final c = make()
        ..takeOver(lat: 54.5, lon: -2, bearing: 0)
        ..pinchTo(3.6, middle)
        ..settle(zoomVelocity: -1.5);
      await tester.pump();
      expect(c.zoom, closeTo(3.6, 1e-9), reason: 'no jump on the first frame');
      await tester.pump(const Duration(milliseconds: 16));
      expect(c.zoom, inExclusiveRange(3.6 - 0.06, 3.6));
      await tester.pumpAndSettle();
    });

    test('a non-finite zoom or focal point is refused', () {
      final c = make()..takeOver(lat: 54.5, lon: -2, bearing: 0);
      final before = c.camera!;
      c
        ..pinchTo(double.nan, middle)
        ..pinchTo(3.5, const Offset(double.nan, 0))
        ..takeOver(lat: double.nan, lon: 0, bearing: 0);
      expect((c.camera!.lat, c.camera!.lon, c.zoom),
          (before.lat, before.lon, before.zoom));
      final hidden = make()..takeOver(lat: 0, lon: double.infinity, bearing: 0);
      expect(hidden.phase, GlobePhase.hidden);
    });
  });

  group('the buttons and code', () {
    testWidgets('− at the floor: the whole Earth in one press', (tester) async {
      final c = make()..enterAnimated(lat: 54.5, lon: -2, bearing: 35);
      expect(c.camera!.zoom, 4, reason: 'it starts as the map');
      expect(c.camera!.bearing, 35);
      await tester.pumpAndSettle();
      final cam = c.camera!;
      expect(cam.radius, closeTo(rest, 1e-6));
      expect(cam.centre, restAnchor);
      expect(cam.bearing, 0);
      idle();
    });

    testWidgets('+ steps in a zoom at a time, and the last step is the map',
        (tester) async {
      final c = await atRest(tester);
      var steps = 0;
      while (floors.isEmpty && steps < 6) {
        c.zoomStep(1);
        await tester.pumpAndSettle();
        steps++;
      }
      expect(steps, (4 - restZoom(54.5)).ceil());
      expect(floors.single.camera.zoom, 4);
      idle();
    });

    testWidgets('− stops at the smallest globe', (tester) async {
      final c = await atRest(tester);
      c.zoomStep(-1);
      await tester.pumpAndSettle();
      c.zoomStep(-1);
      await tester.pumpAndSettle();
      expect(c.zoom, closeTo(minZoom(c.camera!.lat), 1e-6));
    });

    testWidgets('a flight turns the short way and climbs to the floor',
        (tester) async {
      final c = await atRest(tester);
      c.flyTo(lat: -33.87, lon: 151.21);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 120));
      // East from the UK, not west across the Atlantic.
      expect(c.camera!.lon, inExclusiveRange(-2, 151.21));
      expect(c.zoom, greaterThan(restZoom(54.5) - 0.5));
      await tester.pumpAndSettle();
      expect(floors, hasLength(1));
      expect(floors.single.flight, isTrue);
      final cam = floors.single.camera;
      expect(cam.zoom, 4);
      expect(cam.lat, closeTo(-33.87, 1e-6));
      expect(cam.lon, closeTo(151.21, 1e-6));
      idle();
    });

    testWidgets('a touch mid-flight takes it from where it is, and drops it',
        (tester) async {
      final c = await atRest(tester);
      c.flyTo(lat: -33.87, lon: 151.21);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));
      final caught = (c.camera!.lat, c.camera!.lon, c.zoom);
      c.interrupt();
      await tester.pump(const Duration(milliseconds: 300));
      expect((c.camera!.lat, c.camera!.lon, c.zoom), caught);
      await tester.pumpAndSettle();
      expect(floors, isEmpty);
      idle();
    });

    testWidgets('a flight to a non-finite place is refused', (tester) async {
      final c = await atRest(tester);
      c.flyTo(lat: double.nan, lon: 0);
      expect(c.moving, isFalse);
    });
  });

  group('motion', () {
    testWidgets('an interrupt stops a settle where it is on screen',
        (tester) async {
      final c = make()..enterAnimated(lat: 54.5, lon: -2, bearing: 0);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 90));
      final z = c.zoom;
      expect(z, inExclusiveRange(restZoom(54.5), 4));
      expect(c.moving, isTrue);
      c.interrupt();
      expect(c.moving, isFalse);
      await tester.pump(const Duration(milliseconds: 300));
      expect(c.zoom, z, reason: 'from the presentation value');
      idle();
    });

    testWidgets('Explore off screen: motion lands at its end, nothing ticks',
        (tester) async {
      final c = make()..enterAnimated(lat: 54.5, lon: -2, bearing: 0);
      await tester.pump(const Duration(milliseconds: 16));
      c.active = false;
      expect(c.zoom, closeTo(restZoom(54.5), 1e-9));
      idle();
      c.zoomStep(1);
      expect(c.moving, isFalse, reason: 'asked for while away: lands at once');
      idle();
    });

    test('hand back: drawn over the map, not covering it, not touchable', () {
      final c = make()
        ..takeOver(lat: 54.5, lon: -2, bearing: 0)
        ..handBack();
      expect(c.phase, GlobePhase.leaving);
      expect(c.visible, isTrue);
      expect(c.covers, isFalse, reason: 'the map is back on stage underneath');
      expect(c.interactive, isFalse, reason: 'a touch belongs to the map');
      c.hide();
      expect(c.phase, GlobePhase.hidden);
      expect(c.visible, isFalse);
    });

    test('the map pinched past its floor again takes it back', () {
      final c = make()
        ..takeOver(lat: 54.5, lon: -2, bearing: 0)
        ..handBack()
        ..takeOver(lat: 50, lon: 3, bearing: 0);
      expect(c.phase, GlobePhase.shown);
      expect((c.camera!.lat, c.camera!.lon), (50, 3));
    });

    testWidgets('reduced motion: the buttons crossfade, already in place',
        (tester) async {
      final c = make()..calm = true;
      c.enterAnimated(lat: 54.5, lon: -2, bearing: 30);
      expect(c.camera!.radius, closeTo(rest, 1e-6),
          reason: 'already where it is going');
      expect(c.camera!.bearing, 0);
      expect(c.alpha, 0);
      expect(c.covers, isFalse, reason: 'the map shows through the fade');
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));
      expect(c.alpha, inExclusiveRange(0, 1));
      await tester.pumpAndSettle();
      expect(c.alpha, 1);
      expect(c.covers, isTrue);

      c.zoomStep(1);
      expect(c.moving, isFalse, reason: 'steps land at once');
      c.handBack();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));
      expect(c.alpha, inExclusiveRange(0, 1));
      await tester.pumpAndSettle();
      expect(c.phase, GlobePhase.hidden);
      idle();
    });
  });

  group('its own gestures', () {
    testWidgets('a drag on the whole Earth turns it and keeps its size',
        (tester) async {
      final c = await atRest(tester);
      final lat0 = c.camera!.lat;
      c
        ..grab(restAnchor)
        ..follow(focal: restAnchor + const Offset(0, -60), scale: 1);
      expect(c.camera!.lat, lessThan(lat0),
          reason: 'dragging up brings the south into view');
      expect(c.camera!.radius, closeTo(rest, 1e-6));
      c.letGo();
    });

    testWidgets('a turned globe drags the way the finger goes', (tester) async {
      // Mid-curl the bearing is not yet unwound: a drag right still brings
      // the places on the finger's left under it.
      final c = make()..takeOver(lat: 0, lon: 0, bearing: 90);
      c.debugSet(zoom: 2.9);
      final before = c.camera!;
      expect(before.bearing, greaterThan(45));
      final place = placeAt(before.centre, before)!;
      c
        ..grab(before.centre)
        ..follow(focal: before.centre + const Offset(30, 0), scale: 1);
      final at = earthScreen(place.lat, place.lon, c.camera!)!;
      expect((at - (before.centre + const Offset(30, 0))).distance,
          lessThan(3));
      c.letGo();
    });

    testWidgets('a flick spins on, then stops by itself', (tester) async {
      final c = await atRest(tester);
      final lon0 = c.camera!.lon;
      c
        ..grab(restAnchor)
        ..follow(focal: restAnchor + const Offset(20, 0), scale: 1)
        ..letGo(velocity: const Offset(600, 0));
      final afterDrag = c.camera!.lon;
      expect(afterDrag, lessThan(lon0));
      await tester.pumpAndSettle();
      expect(wrapLon(c.camera!.lon - afterDrag), lessThan(-10));
      expect(c.camera!.radius, closeTo(rest, 1e-6));
      idle();
    });

    testWidgets('a non-finite flick does not spin forever', (tester) async {
      final c = await atRest(tester);
      final before = c.camera!;
      c
        ..grab(restAnchor)
        ..letGo(velocity: const Offset(double.infinity, 0))
        ..grab(restAnchor)
        ..letGo(velocity: const Offset(double.nan, 0));
      idle();
      expect((c.camera!.lat, c.camera!.lon), (before.lat, before.lon));
    });

    testWidgets('in the band the grabbed place stays under the finger',
        (tester) async {
      final c = make()..takeOver(lat: 54.5, lon: -2, bearing: 10);
      c.debugSet(zoom: 3.5);
      const from = Offset(260, 300);
      final place = placeAt(from, c.camera!)!;
      c.grab(from);
      for (final to in const [Offset(240, 330), Offset(210, 380)]) {
        c.follow(focal: to, scale: 1);
        final at = earthScreen(place.lat, place.lon, c.camera!)!;
        expect((at - to).distance, lessThan(0.01));
      }
      expect(c.zoom, 3.5, reason: 'one finger turns, it does not zoom');
      c.letGo();
      await tester.pumpAndSettle();
    });

    testWidgets('a pinch on the globe follows the map\'s law: 2× is a zoom',
        (tester) async {
      final c = await atRest(tester);
      final z0 = c.zoom;
      c
        ..grab(restAnchor)
        ..follow(focal: restAnchor, scale: 2);
      expect(c.zoom, closeTo(z0 + 1, 1e-9));
      c.letGo();
      await tester.pumpAndSettle();
    });

    testWidgets('opened past 4, the map takes over where the fingers lift',
        (tester) async {
      final c = make()..takeOver(lat: 54.5, lon: -2, bearing: 0);
      c.debugSet(zoom: 3);
      c
        ..grab(middle)
        ..follow(focal: middle, scale: math.pow(2, 1.3).toDouble());
      expect(c.zoom, closeTo(4.3, 1e-9));
      expect(floors, isEmpty, reason: 'not while the fingers are down');
      c.letGo();
      expect(floors, hasLength(1));
      expect(floors.single.camera.zoom, closeTo(4.3, 1e-9));
      expect(floors.single.camera.centre, middle);
    });

    testWidgets('a pinch losing a finger carries on: nothing settles yet',
        (tester) async {
      final c = make()..takeOver(lat: 54.5, lon: -2, bearing: 0);
      c
        ..grab(middle)
        ..follow(focal: middle, scale: 0.7)
        ..letGo(lastFinger: false);
      expect(c.moving, isFalse);
      expect(c.zoom, closeTo(4 + math.log(0.7) / math.ln2, 1e-9));
    });

    testWidgets('the other finger lifting still lets go, as the pinch was '
        'moving', (tester) async {
      final c = make()..takeOver(lat: 54.5, lon: -2, bearing: 0);
      c
        ..grab(middle)
        ..follow(focal: middle, scale: 0.7)
        // Opening at the first lift: on to the map.
        ..letGo(lastFinger: false, scaleVelocity: 2)
        ..fingersUp();
      await tester.pumpAndSettle();
      expect(c.zoom, 4);
      expect(floors, hasLength(1));

      // Closing: on to the globe, and only once.
      c
        ..grab(middle)
        ..follow(focal: middle, scale: 0.7)
        ..letGo(lastFinger: false, scaleVelocity: -2)
        ..fingersUp();
      await tester.pumpAndSettle();
      expect(c.zoom, lessThanOrEqualTo(3));
      final rested = c.zoom;
      c.fingersUp();
      await tester.pumpAndSettle();
      expect(c.zoom, rested);
    });

    testWidgets('a drag carrying on from the pinch lets go for both',
        (tester) async {
      final c = make()..takeOver(lat: 54.5, lon: -2, bearing: 0);
      c
        ..grab(middle)
        ..follow(focal: middle, scale: 0.7)
        ..letGo(lastFinger: false, scaleVelocity: 2)
        // The finger left moved: Flutter starts the drag.
        ..grab(middle)
        ..follow(focal: middle + const Offset(4, 0))
        ..fingersUp();
      expect(c.moving, isFalse, reason: 'the drag is still down');
      c.letGo();
      await tester.pumpAndSettle();
      // The drag's own still release below 3.5, not the pinch's opening.
      expect(c.zoom, 3);
      expect(floors, isEmpty);
    });

    test('nothing moves while hidden', () {
      final c = make()
        ..grab(middle)
        ..follow(focal: middle + const Offset(50, 0), scale: 2)
        ..zoomStep(1);
      expect(c.phase, GlobePhase.hidden);
      expect(c.camera, isNotNull);
      expect(floors, isEmpty);
    });
  });

  test('the status bar sees space once, going out, and loses it once, '
      'coming back', () {
    final c = make()..takeOver(lat: 54.5, lon: -2, bearing: 25);
    final out = <bool>[];
    final steps = [for (var i = 0; i <= 60; i++) 4 - (4 - restZoom(54.5)) * i / 60];
    for (final z in steps) {
      c.debugSet(zoom: z);
      out.add(showsSpaceAlong(c.camera!, 12));
    }
    expect(out.first, isFalse, reason: 'the map: dark icons');
    expect(out.last, isTrue, reason: 'the whole Earth: light icons');
    var flips = 0;
    for (var i = 1; i < out.length; i++) {
      if (out[i] != out[i - 1]) flips++;
    }
    expect(flips, 1);
    final back = <bool>[];
    for (final z in steps.reversed) {
      c.debugSet(zoom: z);
      back.add(showsSpaceAlong(c.camera!, 12));
    }
    flips = 0;
    for (var i = 1; i < back.length; i++) {
      if (back[i] != back[i - 1]) flips++;
    }
    expect(flips, 1);
    expect(back.last, isFalse);
  });

  test('a layout with non-finite insets is ignored, not thrown', () {
    final c = make();
    c.layout(size, top: double.nan, bottom: double.infinity);
    expect(c.restRadius, closeTo(rest, 1e-9));
    expect(c.restAnchor, restAnchor);
  });
}
