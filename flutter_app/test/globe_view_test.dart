import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter_app/app_theme.dart';
import 'package:flutter_app/services/earth_projection.dart';
import 'package:flutter_app/services/earth_tiles.dart';
import 'package:flutter_app/services/globe_assets.dart';
import 'package:flutter_app/widgets/earth_pins.dart';
import 'package:flutter_app/widgets/earth_surface.dart';
import 'package:flutter_app/widgets/globe_controller.dart';
import 'package:flutter_app/widgets/globe_view.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:latlong2/latlong.dart';

/// Every tile at once, one colour.
class _Tiles implements EarthTileSource {
  @override
  Future<ui.Image> tile(int z, int x, int y) async {
    final rec = ui.PictureRecorder();
    Canvas(rec).drawRect(
      const Rect.fromLTWH(0, 0, 256, 256),
      Paint()..color = const Color(0xFF2A6F97),
    );
    return rec.endRecording().toImageSync(256, 256);
  }
}

final _looks = [
  for (final saved in [false, true])
    for (final pending in [false, true])
      for (final dimmed in [false, true])
        (saved: saved, pending: pending, dimmed: dimmed),
];

Color _colourOf(EarthPinLook l) => Color.fromARGB(
  255,
  l.saved ? 200 : 20,
  l.pending ? 200 : 20,
  l.dimmed ? 200 : 20,
);

/// The globe over the page Explore puts it on: a button behind it stands in
/// for the map, which must get every touch the globe does not want.
void main() {
  late GlobeController c;
  late GlobeAssets assets;
  late List<int> taps;
  late List<List<int>> clusterTaps;
  late int behindTaps, creditTaps;
  late List<String> failures;
  late List<EarthPinLook> drawnLooks;

  // A lone spot east of the centre; two spots a hair apart at the centre.
  const lone = EarthPin(id: 1, lat: 0, lon: 30);
  const pairA = EarthPin(id: 2, lat: 0, lon: 0);
  const pairB = EarthPin(id: 3, lat: 0.5, lon: 0.5, saved: true);

  Widget page({
    List<EarthPin> pins = const [lone, pairA, pairB],
    LatLng? here,
    Widget? puck = const ColoredBox(color: Color(0xFFFF0000)),
    ImageProvider? puckImage,
    ValueListenable<double>? listCover,
  }) => MaterialApp(
    home: Scaffold(
      body: Stack(
        children: [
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
              pins: pins,
              here: here,
              pinPicture: (look) {
                drawnLooks.add(look);
                return ColoredBox(color: _colourOf(look));
              },
              puck: puck,
              puckImage: puckImage,
              onMarkerTap: taps.add,
              onClusterTap: clusterTaps.add,
              onCreditTap: () => creditTaps++,
              restTop: 150,
              restBottom: 300,
              listCover: listCover,
            ),
          ),
        ],
      ),
    ),
  );

  /// Frames until the pins' pictures are drawn, one picture a frame.
  Future<void> drawArt(WidgetTester tester) async {
    for (var i = 0; i < 30 && assets.art == null; i++) {
      await tester.pump();
    }
    expect(assets.art, isNotNull);
  }

  Future<void> pumpGlobe(
    WidgetTester tester, {
    List<EarthPin> pins = const [lone, pairA, pairB],
    LatLng? here,
    bool show = true,
    ValueListenable<double>? listCover,
  }) async {
    tester.view.physicalSize = const Size(400, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    taps = [];
    clusterTaps = [];
    behindTaps = 0;
    creditTaps = 0;
    failures = [];
    drawnLooks = [];
    final source = _Tiles();
    assets = GlobeAssets(
      source: source,
      tiles: EarthTiles(source: source, retries: 0),
      onFailure: failures.add,
    );
    addTearDown(assets.dispose);
    final ok = await tester.runAsync(
      () => assets.warm(
        EarthCamera(lat: 0, lon: 0, zoom: 4, size: const Size(400, 800)),
      ),
    );
    expect(ok, isTrue);
    c = GlobeController(vsync: const TestVSync());
    addTearDown(c.dispose);
    await tester.pumpWidget(page(pins: pins, here: here, listCover: listCover));
    await drawArt(tester);
    if (!show) return;
    c.enterAnimated(lat: 0, lon: 0);
    await tester.pumpAndSettle();
    expect(c.phase, GlobePhase.shown);
  }

  EarthCamera cam() => c.cameraFor(const Size(400, 800));

  /// The middle of a pin's head: where a finger taps it.
  Offset head(double lat, double lon) => earthScreen(lat, lon, cam())! + kPinHead;

  testWidgets('lays the controller out before it is ever shown', (
    tester,
  ) async {
    await pumpGlobe(tester, show: false);
    expect(
      c.restRadius,
      closeTo(0.45 * 350, 1e-9),
      reason: 'the take-over needs the viewport while still hidden',
    );
    expect(find.byType(EarthSurface), findsNothing);
  });

  testWidgets('draws the Earth from the tiles, and the pins from Explore\'s '
      'own widgets', (tester) async {
    await pumpGlobe(tester);
    expect(find.byType(EarthSurface), findsOneWidget);
    // Every look, once each, at the box size and the screen's pixel ratio,
    // with room for the shadow.
    expect(drawnLooks.toSet(), _looks.toSet());
    expect(drawnLooks, hasLength(_looks.length));
    final art = assets.art!;
    for (final look in _looks) {
      final image = art.pins[look]!;
      expect(image.width, (kPinBox.width + 2 * art.pad).round());
      expect(image.height, (kPinBox.height + 2 * art.pad).round());
    }
    expect(art.puck!.width, (kPuckBox.width + 2 * art.pad).round());
  });

  testWidgets('the pictures follow the screen\'s pixel ratio', (tester) async {
    await pumpGlobe(tester, show: false);
    tester.view.devicePixelRatio = 3;
    await tester.pump();
    await drawArt(tester);
    for (var i = 0; i < 30; i++) {
      await tester.pump();
    }
    final art = assets.art!;
    expect(
      art.pins[_looks.first]!.width,
      ((kPinBox.width + 2 * art.pad) * 3).round(),
    );
  });

  testWidgets('a puck with a photo is drawn once the photo is in', (
    tester,
  ) async {
    await pumpGlobe(tester, show: false);
    final png = await tester.runAsync(() async {
      final rec = ui.PictureRecorder();
      Canvas(rec).drawRect(
        const Rect.fromLTWH(0, 0, 4, 4),
        Paint()..color = const Color(0xFF00FF00),
      );
      final img = rec.endRecording().toImageSync(4, 4);
      final data = await img.toByteData(format: ui.ImageByteFormat.png);
      img.dispose();
      return data!.buffer.asUint8List();
    });
    final photo = MemoryImage(png!);
    final context = tester.element(find.byType(GlobeView));
    await tester.runAsync(() => precacheImage(photo, context));
    final before = assets.art;
    await tester.pumpWidget(
      page(
        puck: Image(image: photo, width: 58, height: 58, fit: BoxFit.fill),
        puckImage: photo,
      ),
    );
    for (var i = 0; i < 30 && identical(assets.art, before); i++) {
      await tester.runAsync(() => Future<void>.delayed(Duration.zero));
      await tester.pump();
    }
    final puck = assets.art!.puck!;
    final px = await tester.runAsync(() async {
      final d = await puck.toByteData(format: ui.ImageByteFormat.rawRgba);
      return d!.buffer.asUint8List();
    });
    final mid = (puck.height ~/ 2 * puck.width + puck.width ~/ 2) * 4;
    expect(px!.sublist(mid, mid + 4), [0, 255, 0, 255]);
  });

  testWidgets('a tap on a lone spot opens it', (tester) async {
    await pumpGlobe(tester);
    await tester.tapAt(head(lone.lat, lone.lon));
    expect(taps, [1]);
    expect(clusterTaps, isEmpty);
  });

  testWidgets('a tap on a cluster hands over its members', (tester) async {
    await pumpGlobe(tester);
    expect(pinMerge(cam().zoom), 1, reason: 'the whole Earth gathers them');
    await tester.tapAt(head(0, 0));
    expect(clusterTaps.single, unorderedEquals([2, 3]));
    expect(taps, isEmpty);
  });

  testWidgets('a tap on empty globe does nothing, and reaches nothing behind', (
    tester,
  ) async {
    await pumpGlobe(tester);
    await tester.tapAt(earthScreen(-30, 0, cam())!);
    expect(taps, isEmpty);
    expect(clusterTaps, isEmpty);
    await tester.tapAt(const Offset(200, 400));
    expect(behindTaps, 0, reason: 'the globe is opaque while shown');
  });

  testWidgets('a far-side spot cannot be tapped', (tester) async {
    await pumpGlobe(tester, pins: const [EarthPin(id: 9, lat: 0, lon: 180)]);
    await tester.tapAt(c.camera!.centre + kPinHead);
    expect(taps, isEmpty);
  });

  testWidgets('a tap that stops a spinning globe only stops it', (
    tester,
  ) async {
    await pumpGlobe(tester);
    c
      ..grab(c.camera!.centre)
      ..letGo(velocity: const Offset(300, 0));
    await tester.pump(const Duration(milliseconds: 16));
    expect(c.moving, isTrue);
    await tester.tapAt(head(lone.lat, lone.lon));
    expect(
      taps,
      isEmpty,
      reason: 'as a moving list ignores the tap that stops it',
    );
    expect(c.moving, isFalse);
    await tester.tapAt(head(lone.lat, lone.lon));
    expect(taps, [1], reason: 'the next tap on a still globe opens the spot');
  });

  testWidgets('a one-finger drag turns the globe', (tester) async {
    await pumpGlobe(tester);
    // Slow enough that the coast after it stays well short of a wrap.
    await tester.timedDragFrom(
      c.camera!.centre,
      const Offset(80, 0),
      const Duration(milliseconds: 500),
    );
    await tester.pumpAndSettle();
    expect(c.camera!.lon, inExclusiveRange(-120, -20));
  });

  testWidgets('the tiles under the globe are asked for as it turns', (
    tester,
  ) async {
    await pumpGlobe(tester);
    c
      ..grab(c.camera!.centre)
      ..follow(focal: c.camera!.centre + const Offset(120, 40));
    await tester.pump();
    expect(assets.tiles.wanted, cameraWindow(cam()));
  });

  testWidgets('a pinch grows the globe', (tester) async {
    await pumpGlobe(tester);
    final rest = c.camera!.radius;
    final a = await tester.startGesture(const Offset(160, 325));
    final b = await tester.startGesture(const Offset(240, 325), pointer: 2);
    for (var i = 1; i <= 8; i++) {
      await a.moveTo(Offset(160 - 5.0 * i, 325));
      await b.moveTo(Offset(240 + 5.0 * i, 325));
      await tester.pump();
    }
    expect(c.camera!.radius, greaterThan(rest * 1.3));
    await a.up();
    await b.up();
    await tester.pumpAndSettle();
  });

  testWidgets('two fingers lifting together still let go: the surface '
      'settles, and is never left half curled', (tester) async {
    await pumpGlobe(tester, show: false);
    // In the curl, as a pinch from the map leaves it.
    c
      ..takeOver(lat: 0, lon: 0, bearing: 0)
      ..pinchTo(3.4, const Offset(200, 400));
    await tester.pump();
    final a = await tester.startGesture(const Offset(150, 400));
    final b = await tester.startGesture(const Offset(250, 400), pointer: 2);
    for (var i = 1; i <= 6; i++) {
      await a.moveTo(Offset(150 - 5.0 * i, 400));
      await b.moveTo(Offset(250 + 5.0 * i, 400));
      await tester.pump(const Duration(milliseconds: 16));
    }
    expect(c.zoom, inExclusiveRange(3.5, 4));
    // Flutter ends a pinch that loses a finger, and starts the drag after it
    // only once the other finger moves: lifted still, it never says so.
    await a.up();
    await b.up();
    await tester.pumpAndSettle();
    expect(c.zoom, 4, reason: 'opening: on to the map');

    // Closing, the same: on to the globe.
    c.pinchTo(3.6, const Offset(200, 400));
    await tester.pump();
    final d = await tester.startGesture(const Offset(140, 400));
    final e = await tester.startGesture(const Offset(260, 400), pointer: 2);
    for (var i = 1; i <= 6; i++) {
      await d.moveTo(Offset(140 + 4.0 * i, 400));
      await e.moveTo(Offset(260 - 4.0 * i, 400));
      await tester.pump(const Duration(milliseconds: 16));
    }
    expect(c.zoom, inExclusiveRange(3, 3.6));
    await d.up();
    await e.up();
    await tester.pumpAndSettle();
    expect(c.zoom, lessThanOrEqualTo(3), reason: 'closing: on to the globe');
  });

  testWidgets('hidden, the page behind gets the tap', (tester) async {
    await pumpGlobe(tester, show: false);
    await tester.tap(find.text('behind'));
    expect(behindTaps, 1);
  });

  testWidgets('leaving, the page behind gets the tap', (tester) async {
    await pumpGlobe(tester);
    c.handBack();
    await tester.pump(const Duration(milliseconds: 16));
    expect(c.phase, GlobePhase.leaving);
    await tester.tapAt(const Offset(200, 400));
    expect(behindTaps, 1);
    await tester.pumpAndSettle();
  });

  testWidgets('credits OpenStreetMap, as the map does, and names itself to a '
      'screen reader', (tester) async {
    final handle = tester.ensureSemantics();
    await pumpGlobe(tester);
    expect(find.text('© OpenStreetMap contributors'), findsOneWidget);
    expect(find.textContaining('Imagery'), findsNothing);
    expect(find.bySemanticsLabel('Globe'), findsOneWidget);
    await tester.tap(find.text('© OpenStreetMap contributors'));
    expect(creditTaps, 1);
    expect(taps, isEmpty);
    handle.dispose();
  });

  testWidgets('the credit sits at the very bottom of what shows, just above '
      'the list, wherever the list is', (tester) async {
    final list = ValueNotifier<double>(0.2);
    addTearDown(list.dispose);
    await pumpGlobe(tester, listCover: list);
    double creditBottom() =>
        tester.getRect(find.text('© OpenStreetMap contributors')).bottom;
    // 800 tall: the list covers the bottom fifth.
    expect(creditBottom(), 800 - 160 - GoYoSpace.sm);

    list.value = 0.5;
    await tester.pump();
    expect(creditBottom(), 800 - 400 - GoYoSpace.sm,
        reason: 'it moves with the list, not with the resting band');
    expect(c.phase, GlobePhase.shown);
  });

  testWidgets('with no list to follow the credit sits above the resting band',
      (tester) async {
    await pumpGlobe(tester);
    expect(tester.getRect(find.text('© OpenStreetMap contributors')).bottom,
        800 - 300 - GoYoSpace.sm);
  });

  testWidgets('settles with nothing ticking', (tester) async {
    await pumpGlobe(tester, here: const LatLng(10, 10));
    await tester.pumpAndSettle();
    expect(SchedulerBinding.instance.transientCallbackCount, 0);
    expect(tester.binding.hasScheduledFrame, isFalse);
  });

  testWidgets('you are drawn after every pin, on top as on the map', (
    tester,
  ) async {
    // One pin, under you: the matcher takes draws of a kind in order.
    await pumpGlobe(tester, pins: const [pairB], here: const LatLng(0, 0));
    final art = assets.art!;
    final pins = tester.renderObject(
      find.byKey(const ValueKey('globe-pins')),
    );
    final you = earthScreen(0, 0, cam())!;
    expect(
      pins,
      paints
        ..drawImageRect(image: art.pins[pairB.look])
        ..drawImageRect(
          image: art.puck,
          destination: Rect.fromCenter(
            center: you,
            width: kPuckBox.width,
            height: kPuckBox.height,
          ).inflate(art.pad),
        ),
    );
  });

  testWidgets('assets lost while shown fall back to the map', (tester) async {
    await pumpGlobe(tester);
    assets.fail('test: paint threw');
    await tester.pump();
    expect(c.phase, GlobePhase.hidden);
    await tester.tap(find.text('behind'));
    expect(behindTaps, 1);
  });

  testWidgets('a paint that throws is reported once and falls back to the '
      'map', (tester) async {
    await pumpGlobe(tester);
    EarthSurface.debugPaintFailure = StateError('surface lost\nsecond line');
    addTearDown(() => EarthSurface.debugPaintFailure = null);
    final from = c.camera!.centre;
    c
      ..grab(from)
      ..follow(focal: from + const Offset(10, 0));
    await tester.pump();
    c.follow(focal: from + const Offset(20, 0));
    await tester.pump();
    await tester.pump();
    expect(
      failures,
      ['paint: Bad state: surface lost'],
      reason: 'first line only, reported once though it threw twice',
    );
    expect(c.phase, GlobePhase.hidden);
    await tester.tap(find.text('behind'));
    expect(behindTaps, 1);
    expect(tester.takeException(), isNull);
  });

  testWidgets('released, the pictures go; warmed, they are drawn again', (
    tester,
  ) async {
    await pumpGlobe(tester, show: false);
    final art = assets.art!;
    assets.release();
    await tester.pump();
    expect(assets.art, isNull);
    expect(art.pins.values.every((i) => i.debugDisposed), isTrue);
    await tester.runAsync(
      () => assets.warm(
        EarthCamera(lat: 0, lon: 0, zoom: 4, size: const Size(400, 800)),
      ),
    );
    await drawArt(tester);
  });

  testWidgets('a new list of spots is tapped as it is painted', (
    tester,
  ) async {
    await pumpGlobe(tester, pins: const []);
    await tester.tapAt(head(lone.lat, lone.lon));
    expect(taps, isEmpty);
    await tester.pumpWidget(page(pins: const [lone]));
    await tester.tapAt(head(lone.lat, lone.lon));
    expect(taps, [1]);
  });
}
