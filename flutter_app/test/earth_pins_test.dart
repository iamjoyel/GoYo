import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter_app/app_theme.dart';
import 'package:flutter_app/services/earth_projection.dart';
import 'package:flutter_app/widgets/cluster_bubble.dart';
import 'package:flutter_app/widgets/earth_pins.dart';
import 'package:flutter_test/flutter_test.dart';

const _phone = Size(412, 915);

EarthCamera _cam(double zoom, {double lat = 20, double lon = 10}) =>
    EarthCamera(lat: lat, lon: lon, zoom: zoom, bearing: 17, size: _phone);

/// Spots scattered round the camera's centre, a few of them close together.
List<EarthPin> _pins() {
  final rnd = math.Random(7);
  return [
    for (var i = 0; i < 120; i++)
      EarthPin(
        id: i,
        lat: 20 + (rnd.nextDouble() - 0.5) * 60,
        lon: 10 + (rnd.nextDouble() - 0.5) * 80,
        saved: i % 3 == 1,
        pending: i % 3 == 2 || i % 11 == 0,
        dimmed: i % 7 == 0,
      ),
    // Two pairs a hair apart, clear of the scatter: one cluster each once
    // merged, and nothing else in it.
    const EarthPin(id: 900, lat: -35, lon: 40),
    const EarthPin(id: 901, lat: -35.01, lon: 40.01, saved: true),
    const EarthPin(id: 902, lat: 62, lon: -25),
    const EarthPin(id: 903, lat: 62.01, lon: -25),
  ];
}

void main() {
  test('the merge starts at zoom 3 and is whole by 2.5', () {
    expect(pinMerge(4), 0);
    expect(pinMerge(3), 0);
    expect(pinMerge(2.75), closeTo(0.5, 1e-9));
    expect(pinMerge(2.5), 1);
    expect(pinMerge(1), 1);
    expect(pinMerge(double.nan), 0);
  });

  test('in the band every pin stands on its place, as the map\'s does', () {
    for (final zoom in [4.0, 3.7, 3.3, 3.0]) {
      final cam = _cam(zoom);
      final layout = layoutPins(cam, _pins());
      expect(layout.merge, 0);
      expect(layout.drawn, isNotEmpty);
      for (final p in layout.drawn) {
        final at = earthScreen(p.pin.lat, p.pin.lon, cam)!;
        expect((p.at - at).distance, lessThan(1e-9), reason: '${p.pin.id}');
      }
    }
  });

  test('at the floor pins are drawn in the order Explore lists them', () {
    final pins = _pins();
    final layout = layoutPins(_cam(4), pins);
    final order = [for (final p in layout.drawn) p.pin.id];
    final listed = [
      for (final p in pins)
        if (order.contains(p.id)) p.id,
    ];
    expect(order, listed);
  });

  test('a pin all but hidden under a same-looking one above is left out, '
      'as the map leaves it out', () {
    // A heap on one spot, as the UK is at the floor: each pin under the top
    // one still drew its shadow, and hundreds of them made a dark smear.
    final heap = [
      for (var i = 0; i < 50; i++)
        EarthPin(id: 1000 + i, lat: 20 + i * 1e-4, lon: 10, saved: i == 7),
    ];
    for (final zoom in [4.0, 3.5, 3.0]) {
      final layout = layoutPins(_cam(zoom), heap);
      // The plain one on top, and the saved one, which looks different.
      expect([for (final p in layout.drawn) p.pin.id], [1007, 1049],
          reason: 'zoom $zoom');
    }
    // Merged, a cluster's members stand on one point: its lead on top, and
    // one plain pin under it, not 48.
    final merged = layoutPins(_cam(2.5), heap);
    expect(merged.drawn, hasLength(2));
    expect(merged.drawn.last.pin.id, 1007);
  });

  test('pins beyond the horizon or off screen are not drawn', () {
    final cam = _cam(2.5);
    final far = const EarthPin(id: 1, lat: -20, lon: -170); // the far side
    final layout = layoutPins(cam, [far]);
    expect(layout.drawn, isEmpty);
    final offScreen = layoutPins(_cam(4), [
      const EarthPin(id: 2, lat: 20, lon: 60),
    ]);
    expect(offScreen.drawn, isEmpty);
  });

  test('below 3 the pins slide to their cluster\'s centre, and back', () {
    final pins = _pins();
    final merged = layoutPins(_cam(2.5), pins);
    expect(merged.merge, 1);
    final pair = merged.clusters.firstWhere(
      (c) => c.members.any((m) => m.id == 900),
    );
    expect(pair.members.map((m) => m.id), containsAll([900, 901]));
    // The saved one leads.
    expect(pair.members.first.id, 901);
    expect(pair.badge, 1);
    for (final p in merged.drawn.where((p) => p.cluster == pair)) {
      expect((p.at - pair.centre).distance, lessThan(1e-9));
    }
    // Half-way, half-way there; and the same frame on the way back.
    final a = layoutPins(_cam(2.75), pins);
    layoutPins(_cam(2.6), pins);
    final b = layoutPins(_cam(2.75), pins);
    expect(a.merge, closeTo(0.5, 1e-9));
    expect(
      [for (final p in a.drawn) (p.pin.id, p.at)],
      [for (final p in b.drawn) (p.pin.id, p.at)],
    );
    for (final p in a.drawn) {
      final own = earthScreen(p.pin.lat, p.pin.lon, _cam(2.75))!;
      final c = p.cluster.centre;
      expect((p.at - Offset.lerp(own, c, 0.5)!).distance, lessThan(1e-9));
    }
  });

  test('merged, a cluster\'s lead is drawn on top of its members', () {
    final layout = layoutPins(_cam(2.5), _pins());
    for (final c in layout.clusters.where((c) => c.members.length > 1)) {
      final mine = [
        for (final p in layout.drawn)
          if (p.cluster == c) p.pin.id,
      ];
      expect(mine.last, c.members.first.id);
    }
  });

  test('a tap opens the pin on top; on a merged cluster, the cluster', () {
    final pins = _pins();
    final band = layoutPins(_cam(3.5), pins);
    final top = band.drawn.last;
    // The pin's head is 46 × 54 above its point: tap the middle of the head.
    final hit = band.hit(top.at + const Offset(0, -35));
    expect(hit, isNotNull);
    expect(hit!.ids, [top.pin.id]);
    expect(hit.cluster, isFalse);
    expect(band.hit(const Offset(-500, -500)), isNull);

    final merged = layoutPins(_cam(2.5), pins);
    final pair = merged.clusters.firstWhere(
      (c) => c.members.any((m) => m.id == 902),
    );
    final hitPair = merged.hit(pair.centre + const Offset(0, -35))!;
    expect(hitPair.cluster, isTrue);
    expect(hitPair.ids.toSet(), containsAll([902, 903]));
  });

  test('a pin where the surface tucks under itself is hidden', () {
    // Mid-curl, far out from the centre, the surface folds over: the place
    // under the point a hidden pin would stand on is a different one. Seen
    // only on a screen far bigger than any device, out past 55°.
    final cam = EarthCamera(
      lat: 20,
      lon: 0,
      zoom: 3.5,
      size: const Size(3000, 3000),
    );
    final candidates = <EarthPin>[const EarthPin(id: -1, lat: 25, lon: 4)];
    for (var lat = -80.0; lat <= -50; lat += 2) {
      for (var lon = -60.0; lon <= 10; lon += 2) {
        candidates.add(EarthPin(id: candidates.length, lat: lat, lon: lon));
      }
    }
    final tucked = candidates.where((p) {
      final at = earthScreen(p.lat, p.lon, cam);
      if (at == null || !(Offset.zero & cam.size).contains(at)) return false;
      final q = placeAt(at, cam);
      return q == null || (q.lat - p.lat).abs() + (q.lon - p.lon).abs() > 0.5;
    }).toList();
    expect(tucked, isNotEmpty, reason: 'no tuck to test against');
    final layout = layoutPins(cam, candidates);
    final shown = {for (final p in layout.drawn) p.pin.id};
    for (final p in tucked) {
      expect(shown, isNot(contains(p.id)), reason: '${p.lat}, ${p.lon}');
    }
    expect(shown, contains(-1)); // near the centre: shown
  });

  test('you are drawn where the map draws you, above every pin', () {
    final cam = _cam(3.5);
    final layout = layoutPins(cam, _pins(), here: (lat: 20.5, lon: 10.5));
    expect(layout.here, earthScreen(20.5, 10.5, cam));
    final hidden = layoutPins(_cam(2.5), [], here: (lat: -20, lon: -170));
    expect(hidden.here, isNull);
  });

  testWidgets('the painter draws pins, then badges, then you', (tester) async {
    final art = await tester.runAsync(
      () async => EarthPinArt(
        pins: {
          for (final saved in [false, true])
            for (final pending in [false, true])
              for (final dimmed in [false, true])
                (saved: saved, pending: pending, dimmed: dimmed): _solid(
                  const Color(0xFF0000FF),
                  kPinBox,
                ),
        },
        puck: _solid(const Color(0xFFFF0000), kPuckBox),
        pad: 0,
      ),
    );
    final cam = EarthCamera(
      lat: 0,
      lon: 0,
      zoom: 3.5,
      size: const Size(300, 300),
    );
    final layout = layoutPins(
      cam,
      [const EarthPin(id: 1, lat: 0, lon: 0)],
      here: (lat: 0, lon: 0),
    );
    final rec = ui.PictureRecorder();
    paintPins(Canvas(rec), layout, art!, badge: (_) => null);
    final image = rec.endRecording().toImageSync(300, 300);
    final px = await tester.runAsync(() async {
      final d = await image.toByteData(format: ui.ImageByteFormat.rawRgba);
      return d!.buffer.asUint8List();
    });
    int at(int x, int y) => (y * 300 + x) * 4;
    // The centre: you, on top of the pin under you.
    expect(px![at(150, 150)], 255); // red
    expect(px[at(150, 150) + 2], 0);
    // Above you, inside the pin's box but outside yours: the pin.
    expect(px[at(150, 115) + 2], 255); // blue
  });

  testWidgets('each pin is drawn with its own look\'s picture, with room '
      'round it for the shadow', (tester) async {
    const pad = 10.0;
    final looks = [
      for (final saved in [false, true])
        for (final pending in [false, true])
          for (final dimmed in [false, true])
            (saved: saved, pending: pending, dimmed: dimmed),
    ];
    Color colourOf(EarthPinLook l) => Color.fromARGB(
      255,
      l.saved ? 200 : 20,
      l.pending ? 200 : 20,
      l.dimmed ? 200 : 20,
    );
    final art = await tester.runAsync(() async {
      final size = Size(kPinBox.width + 2 * pad, kPinBox.height + 2 * pad);
      return EarthPinArt(
        pins: {for (final l in looks) l: _solid(colourOf(l), size)},
        pad: pad,
      );
    });
    final cam = EarthCamera(
      lat: 0,
      lon: 0,
      zoom: 3.5,
      size: const Size(300, 300),
    );
    for (final l in looks) {
      final pin = EarthPin(
        id: 1,
        lat: 0,
        lon: 0,
        saved: l.saved,
        pending: l.pending,
        dimmed: l.dimmed,
      );
      expect(pin.look, l);
      final layout = layoutPins(cam, [pin]);
      final rec = ui.PictureRecorder();
      paintPins(Canvas(rec), layout, art!, badge: (_) => null);
      final image = rec.endRecording().toImageSync(300, 300);
      final px = await tester.runAsync(() async {
        final d = await image.toByteData(format: ui.ImageByteFormat.rawRgba);
        return d!.buffer.asUint8List();
      });
      int at(int x, int y) => (y * 300 + x) * 4;
      final c = colourOf(l);
      // Inside the box, and in the room round it (left of it by 5 px).
      for (final (x, y) in [(150, 120), (150 - 23 - 5, 150 - 30)]) {
        expect(
          [px![at(x, y)], px[at(x, y) + 1], px[at(x, y) + 2]],
          [(c.r * 255).round(), (c.g * 255).round(), (c.b * 255).round()],
          reason: '$l at ($x, $y)',
        );
      }
      // Past the room: nothing.
      expect(px![at(150 - 23 - 12, 150 - 30) + 3], 0);
    }
  });

  test('a group of spots is a bubble: drawn on its point in the band, and '
      'never left out under a heap of pins', () {
    final bubble = EarthPin(
      id: -5,
      lat: 20,
      lon: 10,
      count: 40,
      members: _ids(100, 40),
    );
    expect(bubble.bubble, isTrue);
    expect(bubble.ids, _ids(100, 40));
    const pin = EarthPin(id: 7, lat: 20, lon: 10);
    expect(pin.bubble, isFalse);
    expect(pin.count, 1);
    expect(pin.ids, [7]);
    // Listed first, so under every pin of the heap, and with their look.
    final heap = [
      bubble,
      for (var i = 0; i < 30; i++)
        EarthPin(id: 1000 + i, lat: 20 + i * 1e-4, lon: 10),
    ];
    for (final zoom in [4.0, 3.7, 3.3, 3.0]) {
      final cam = _cam(zoom);
      final layout = layoutPins(cam, heap);
      final mine = [
        for (final p in layout.drawn)
          if (p.pin.id == -5) p,
      ];
      expect(mine, hasLength(1), reason: 'zoom $zoom');
      final at = earthScreen(20, 10, cam)!;
      expect((mine.single.at - at).distance, lessThan(1e-9));
    }
    // Its box is centred on its point, as the map's bubble Marker is: 20 px
    // above the screen a pin's box is all off it, a bubble's reaches in.
    final cam = _cam(4);
    final above = placeAt(const Offset(206, -20), cam)!;
    expect(
      layoutPins(cam, [EarthPin(id: 1, lat: above.lat, lon: above.lon)]).drawn,
      isEmpty,
    );
    final shown = layoutPins(cam, [
      EarthPin(
        id: -5,
        lat: above.lat,
        lon: above.lon,
        count: 40,
        members: _ids(100, 40),
      ),
    ]);
    expect(shown.drawn, hasLength(1));
  });

  test('a tap anywhere in a bubble\'s box opens its group', () {
    final cam = _cam(3.5);
    final layout = layoutPins(cam, [
      EarthPin(id: -5, lat: 20, lon: 10, count: 40, members: _ids(100, 40)),
    ]);
    final at = earthScreen(20, 10, cam)!;
    // Below its point, where no pin's box reaches: a bubble is centred there.
    for (final d in [
      Offset.zero,
      const Offset(20, 24),
      const Offset(-24, -20),
    ]) {
      final hit = layout.hit(at + d);
      expect(hit, isNotNull, reason: '$d');
      expect(hit!.cluster, isTrue);
      expect(hit.ids, _ids(100, 40));
    }
    // Past half the box and the slop.
    expect(layout.hit(at + const Offset(0, kClusterMarkerBox / 2 + 6)), isNull);
  });

  test('below 3 bubbles gather into a bigger one that counts every spot', () {
    final group = [
      EarthPin(id: -5, lat: 20, lon: 10, count: 40, members: _ids(100, 40)),
      EarthPin(
        id: -6,
        lat: 20.01,
        lon: 10.01,
        count: 7,
        members: _ids(200, 7),
      ),
      const EarthPin(id: 300, lat: 20.01, lon: 10),
    ];
    final layout = layoutPins(_cam(2.5), group);
    expect(layout.merge, 1);
    final c = layout.clusters.single;
    expect(c.members, hasLength(3));
    expect(c.total, 48);
    final hit = layout.hit(c.centre)!;
    expect(hit.cluster, isTrue);
    expect(hit.ids, hasLength(48));
    expect(
      hit.ids,
      unorderedEquals([..._ids(100, 40), ..._ids(200, 7), 300]),
    );
  });

  testWidgets('a bubble is painted as the map paints it: a navy disc in a '
      'white ring, and no pin picture', (tester) async {
    final art = await tester.runAsync(() async => _blueArt());
    final cam = EarthCamera(
      lat: 0,
      lon: 0,
      zoom: 3.5,
      size: const Size(300, 300),
    );
    final layout = layoutPins(cam, [
      EarthPin(id: -5, lat: 0, lon: 0, count: 40, members: _ids(100, 40)),
    ]);
    final px = await _paint(tester, layout, art!);
    int at(int x, int y) => (y * 300 + x) * 4;
    // 40 spots: a 42 px disc, its 2.5 px ring 18.5 to 21 out.
    expect(_rgba(px, at(150, 150)), _argb(GoYo.abyss));
    expect(_rgba(px, at(130, 150)), _argb(Colors.white));
    expect(_rgba(px, at(169, 150)), _argb(Colors.white));
    // Where a pin's head would be: no pin.
    expect(px[at(150, 115) + 2], isNot(255));
  });

  testWidgets('gathered, a cluster\'s pins give way to its bubble', (
    tester,
  ) async {
    final art = await tester.runAsync(() async => _blueArt());
    final cam = EarthCamera(
      lat: 0,
      lon: 0,
      zoom: 2.5,
      size: const Size(300, 300),
    );
    final layout = layoutPins(cam, const [
      EarthPin(id: 1, lat: 0, lon: 0),
      EarthPin(id: 2, lat: 0.01, lon: 0.01),
    ]);
    expect(layout.merge, 1);
    final c = layout.clusters.single;
    expect(c.badge, 1);
    final px = await _paint(tester, layout, art!);
    int at(Offset o) => (o.dy.floor() * 300 + o.dx.floor()) * 4;
    // The head of the pins at the centre: no pin picture there.
    expect(_rgba(px, at(c.centre + kPinHead)), isNot(_argb(_blue)));
    // The bubble of two over the centre.
    expect(_rgba(px, at(c.centre)), _argb(GoYo.abyss));
  });

  testWidgets('a gathered cluster of filtered-out spots is faded, as on the '
      'map', (tester) async {
    final art = await tester.runAsync(() async => _blueArt());
    final cam = EarthCamera(
      lat: 0,
      lon: 0,
      zoom: 2.5,
      size: const Size(300, 300),
    );
    Future<int> alphaAtCentre(List<EarthPin> pins) async {
      final layout = layoutPins(cam, pins);
      final px = await _paint(tester, layout, art!);
      final c = layout.clusters.single.centre;
      return px[(c.dy.floor() * 300 + c.dx.floor()) * 4 + 3];
    }

    final faded = await alphaAtCentre(const [
      EarthPin(id: 1, lat: 0, lon: 0, dimmed: true),
      EarthPin(id: 2, lat: 0.01, lon: 0.01, dimmed: true),
    ]);
    expect(faded, closeTo(kClusterDimmedOpacity * 255, 2));
    // One spot that passes the filters keeps the bubble bright.
    final bright = await alphaAtCentre(const [
      EarthPin(id: 1, lat: 0, lon: 0, dimmed: true),
      EarthPin(id: 2, lat: 0.01, lon: 0.01),
    ]);
    expect(bright, 255);
  });
}

List<int> _ids(int from, int n) => [for (var i = 0; i < n; i++) from + i];

const _blue = Color(0xFF0000FF);

/// Every look drawn as a blue box, with no room round it.
EarthPinArt _blueArt() => EarthPinArt(
  pins: {
    for (final saved in [false, true])
      for (final pending in [false, true])
        for (final dimmed in [false, true])
          (saved: saved, pending: pending, dimmed: dimmed): _solid(
            _blue,
            kPinBox,
          ),
  },
  pad: 0,
);

/// [layout] painted onto a 300 px square, as RGBA bytes.
Future<List<int>> _paint(
  WidgetTester tester,
  PinLayout layout,
  EarthPinArt art,
) async {
  final rec = ui.PictureRecorder();
  paintPins(Canvas(rec), layout, art, badge: (n) => null);
  final image = rec.endRecording().toImageSync(300, 300);
  final px = await tester.runAsync(() async {
    final d = await image.toByteData(format: ui.ImageByteFormat.rawRgba);
    return d!.buffer.asUint8List();
  });
  return px!;
}

List<int> _rgba(List<int> px, int i) => px.sublist(i, i + 4);

List<int> _argb(Color c) => [
  (c.r * 255).round(),
  (c.g * 255).round(),
  (c.b * 255).round(),
  (c.a * 255).round(),
];

ui.Image _solid(Color c, Size s) {
  final rec = ui.PictureRecorder();
  Canvas(rec).drawRect(Offset.zero & s, Paint()..color = c);
  return rec.endRecording().toImageSync(s.width.toInt(), s.height.toInt());
}
