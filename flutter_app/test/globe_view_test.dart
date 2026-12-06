import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter_app/app_theme.dart';
import 'package:flutter_app/services/globe_assets.dart';
import 'package:flutter_app/services/globe_geometry.dart';
import 'package:flutter_app/widgets/globe_config.dart';
import 'package:flutter_app/widgets/globe_controller.dart';
import 'package:flutter_app/widgets/globe_view.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:latlong2/latlong.dart';

/// The real shader (flutter_tester compiles `shaders:` entries) and a tiny
/// texture, so the painter runs its true code path without decoding 2048 px.
class _Source implements GlobeAssetSource {
  @override
  Future<ui.FragmentProgram> program() =>
      ui.FragmentProgram.fromAsset(GlobeConfig.shaderAsset);

  @override
  Future<ui.Image> texture() {
    final recorder = ui.PictureRecorder();
    Canvas(recorder).drawRect(
        const Rect.fromLTWH(0, 0, 2, 1), Paint()..color = const Color(0xFF0B1F2A));
    return recorder.endRecording().toImage(2, 1);
  }
}

/// The globe over the page Explore puts it on: a button behind it stands in
/// for the map, which must get every touch the globe does not want.
void main() {
  late GlobeController c;
  late GlobeAssets assets;
  late List<int> taps;
  late List<List<int>> clusterTaps;
  late int behindTaps;
  late List<String> failures;

  // Lone spot east of the centre; two spots a few px apart at the centre.
  const lone = GlobeMarker(id: 1, lat: 0, lon: 30);
  const pairA = GlobeMarker(id: 2, lat: 0, lon: 0);
  const pairB = GlobeMarker(id: 3, lat: 0.5, lon: 0.5);

  Widget page({
    List<GlobeMarker> markers = const [lone, pairA, pairB],
    LatLng? here,
  }) =>
      MaterialApp(
        home: Scaffold(
        body: Stack(children: [
          Positioned.fill(
            child: Center(
              child: TextButton(
                onPressed: () => behindTaps++,
                child: const Text('behind'),
              ),
            ),
          ),
          Positioned.fill(
            child: GlobeView(
              controller: c,
              assets: assets,
              markers: markers,
              here: here,
              onMarkerTap: taps.add,
              onClusterTap: clusterTaps.add,
              restTop: 150,
              restBottom: 300,
            ),
          ),
        ]),
        ),
      );

  Future<void> pumpGlobe(WidgetTester tester,
      {List<GlobeMarker> markers = const [lone, pairA, pairB],
      LatLng? here,
      bool show = true}) async {
    tester.view.physicalSize = const Size(400, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    taps = [];
    clusterTaps = [];
    behindTaps = 0;
    failures = [];
    assets = GlobeAssets(source: _Source(), onFailure: failures.add);
    addTearDown(assets.dispose);
    await tester.runAsync(assets.warm);
    expect(assets.ready, isTrue);
    c = GlobeController(vsync: const TestVSync());
    addTearDown(c.dispose);
    await tester.pumpWidget(page(markers: markers, here: here));
    if (!show) return;
    c.enterAnimated(lat: 0, lon: 0, mapZoom: GlobeConfig.floorZoom);
    await tester.pumpAndSettle();
    expect(c.phase, GlobePhase.shown);
  }

  Offset at(double lat, double lon) => project(c.camera, lat, lon)!;

  testWidgets('lays the controller out before it is ever shown',
      (tester) async {
    await pumpGlobe(tester, show: false);
    expect(c.restRadius, closeTo(0.45 * 350, 1e-9),
        reason: 'beginEnter needs a resting size while still hidden');
    expect(find.byType(CustomPaint).evaluate().where((e) {
      return e.widget is CustomPaint &&
          (e.widget as CustomPaint).painter.runtimeType.toString() ==
              '_GlobePainter';
    }), isEmpty, reason: 'nothing is painted while hidden');
  });

  testWidgets('a tap on a lone spot opens it', (tester) async {
    await pumpGlobe(tester);
    await tester.tapAt(at(lone.lat, lone.lon));
    expect(taps, [1]);
    expect(clusterTaps, isEmpty);
  });

  testWidgets('a tap on a cluster hands over its members', (tester) async {
    await pumpGlobe(tester);
    await tester.tapAt(at(0, 0));
    expect(clusterTaps.single, unorderedEquals([2, 3]));
    expect(taps, isEmpty);
  });

  testWidgets('a tap on empty globe does nothing, and reaches nothing behind',
      (tester) async {
    await pumpGlobe(tester);
    await tester.tapAt(at(-30, 0));
    expect(taps, isEmpty);
    expect(clusterTaps, isEmpty);
    await tester.tapAt(const Offset(200, 400));
    expect(behindTaps, 0, reason: 'the globe is opaque while shown');
  });

  testWidgets('a far-side spot cannot be tapped', (tester) async {
    await pumpGlobe(tester,
        markers: const [GlobeMarker(id: 9, lat: 0, lon: 180)]);
    await tester.tapAt(c.camera.disc);
    expect(taps, isEmpty);
  });

  testWidgets('a tap that stops a spinning globe only stops it',
      (tester) async {
    await pumpGlobe(tester);
    c.endDrag(const Offset(300, 0));
    await tester.pump(const Duration(milliseconds: 16));
    expect(c.moving, isTrue);
    await tester.tapAt(at(lone.lat, lone.lon));
    expect(taps, isEmpty, reason: 'as a moving list ignores the tap that stops it');
    expect(c.moving, isFalse);
    await tester.tapAt(at(lone.lat, lone.lon));
    expect(taps, [1], reason: 'the next tap on a still globe opens the spot');
  });

  testWidgets('a one-finger drag turns the globe', (tester) async {
    await pumpGlobe(tester);
    // Slow enough that the coast after it stays well short of a wrap.
    await tester.timedDragFrom(
        c.camera.disc, const Offset(80, 0), const Duration(milliseconds: 500));
    await tester.pumpAndSettle();
    expect(c.camera.lon, inExclusiveRange(-120, -20));
  });

  testWidgets('a pinch grows the globe', (tester) async {
    await pumpGlobe(tester);
    final rest = c.camera.radius;
    final a = await tester.startGesture(const Offset(160, 325));
    final b = await tester.startGesture(const Offset(240, 325), pointer: 2);
    for (var i = 1; i <= 8; i++) {
      await a.moveTo(Offset(160 - 5.0 * i, 325));
      await b.moveTo(Offset(240 + 5.0 * i, 325));
      await tester.pump();
    }
    expect(c.camera.radius, greaterThan(rest * 1.3));
    await a.up();
    await b.up();
    await tester.pumpAndSettle();
  });

  testWidgets('hidden, the page behind gets the tap', (tester) async {
    await pumpGlobe(tester, show: false);
    await tester.tap(find.text('behind'));
    expect(behindTaps, 1);
  });

  testWidgets('leaving, the page behind gets the tap', (tester) async {
    await pumpGlobe(tester);
    c.beginLeave(lat: 0, lon: 0, mapZoom: GlobeConfig.exitZoom);
    await tester.pump(const Duration(milliseconds: 16));
    expect(c.phase, GlobePhase.leaving);
    await tester.tapAt(const Offset(200, 400));
    expect(behindTaps, 1);
    await tester.pumpAndSettle();
  });

  testWidgets('credits the imagery and names itself to a screen reader',
      (tester) async {
    final handle = tester.ensureSemantics();
    await pumpGlobe(tester);
    expect(find.text('Imagery: NASA Earth Observatory'), findsOneWidget);
    expect(find.bySemanticsLabel('Globe'), findsOneWidget);
    handle.dispose();
  });

  testWidgets('paints the location ring and settles with nothing ticking',
      (tester) async {
    await pumpGlobe(tester, here: const LatLng(10, 10));
    await tester.pumpAndSettle();
    expect(SchedulerBinding.instance.transientCallbackCount, 0);
    expect(tester.binding.hasScheduledFrame, isFalse);
  });

  testWidgets('the location ring lies under the spots, never over a count',
      (tester) async {
    // Found on the OnePlus: from a world away "you" and every spot share a
    // point, and a ring painted last covered the cluster's "99+". On the map
    // the pin's head sits above its point, so nothing is hidden there either.
    await pumpGlobe(tester, here: const LatLng(0, 0));
    final globe = tester.renderObject(find.descendant(
        of: find.byType(GlobeView), matching: find.byType(CustomPaint)).first);
    // `paints` matches each drawCircle in turn: the ring's three, then the
    // first spot's white edge and its fill.
    expect(
        globe,
        paints
          ..circle(radius: 13, color: GoYo.verdigris.withValues(alpha: 0.25))
          ..circle(radius: 7.5, color: Colors.white)
          ..circle(radius: 5.5, color: GoYo.verdigris)
          ..circle(color: Colors.white)
          ..circle(color: GoYo.abyss));
  });

  testWidgets('assets lost while shown fall back to the map', (tester) async {
    await pumpGlobe(tester);
    assets.fail('test: paint threw');
    await tester.pump();
    expect(c.phase, GlobePhase.hidden);
    await tester.tap(find.text('behind'));
    expect(behindTaps, 1);
  });

  testWidgets('a paint that throws is reported once and falls back to the map',
      (tester) async {
    await pumpGlobe(tester);
    GlobeView.debugPaintFailure = StateError('shader lost\nsecond line');
    addTearDown(() => GlobeView.debugPaintFailure = null);
    c.dragBy(const Offset(10, 0));
    await tester.pump();
    await tester.pump();
    expect(failures, ['paint: Bad state: shader lost'],
        reason: 'first line only, reported once though it threw twice');
    expect(c.phase, GlobePhase.hidden);
    await tester.tap(find.text('behind'));
    expect(behindTaps, 1);
    expect(tester.takeException(), isNull);
  });

  testWidgets('a new list of spots is tapped as it is painted',
      (tester) async {
    await pumpGlobe(tester, markers: const []);
    await tester.tapAt(at(lone.lat, lone.lon));
    expect(taps, isEmpty);
    await tester.pumpWidget(page(markers: const [lone]));
    await tester.tapAt(at(lone.lat, lone.lon));
    expect(taps, [1]);
  });
}
