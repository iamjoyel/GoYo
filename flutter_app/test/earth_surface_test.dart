import 'dart:async';
import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter_app/services/earth_projection.dart';
import 'package:flutter_app/services/earth_tiles.dart';
import 'package:flutter_app/widgets/earth_surface.dart';
import 'package:flutter_test/flutter_test.dart';

const _phone = Size(412, 915);

/// Every triangle of [mesh], as three screen points.
Iterable<(Offset, Offset, Offset)> _triangles(EarthMesh mesh) sync* {
  final p = mesh.positions;
  final idx = EarthMesh.indices;
  Offset at(int i) => Offset(p[i * 2], p[i * 2 + 1]);
  for (var k = 0; k < idx.length; k += 3) {
    yield (at(idx[k]), at(idx[k + 1]), at(idx[k + 2]));
  }
}

bool _inside(Offset q, (Offset, Offset, Offset) t) {
  double cross(Offset a, Offset b, Offset c) =>
      (b.dx - a.dx) * (c.dy - a.dy) - (b.dy - a.dy) * (c.dx - a.dx);
  final d1 = cross(t.$1, t.$2, q);
  final d2 = cross(t.$2, t.$3, q);
  final d3 = cross(t.$3, t.$1, q);
  const e = 1e-6;
  final neg = d1 < -e || d2 < -e || d3 < -e;
  final pos = d1 > e || d2 > e || d3 > e;
  return !(neg && pos);
}

/// Screen points on a grid, the edges a hair inside.
List<Offset> _grid(Size size, [int n = 12]) => [
  for (var i = 0; i <= n; i++)
    for (var j = 0; j <= n; j++)
      Offset((size.width - 1) * i / n + 0.5, (size.height - 1) * j / n + 0.5),
];

AtlasWindow _windowOf(EarthCamera cam) => cameraWindow(cam)!;

/// A fake atlas for [window], every tile a solid colour.
EarthAtlas _atlas(AtlasWindow window) {
  final rec = ui.PictureRecorder();
  final c = Canvas(rec);
  for (final (x, y) in window.tiles) {
    c.drawRect(
      Rect.fromLTWH((x - window.x0) * 256.0, (y - window.y0) * 256.0, 256, 256),
      Paint()..color = Color(0xFF000000 + (x % 16) * 0x100000 + y * 0x10),
    );
  }
  final image = rec.endRecording().toImageSync(window.width, window.height);
  return debugEarthAtlas(window, image);
}

/// A canvas that keeps the paint of each vertex pass and draws nothing.
class _Passes implements Canvas {
  final paints = <Paint>[];

  /// Every paint, vertex passes and circles alike.
  final all = <Paint>[];

  @override
  void drawVertices(ui.Vertices vertices, BlendMode blendMode, Paint paint) {
    paints.add(paint);
    all.add(paint);
  }

  @override
  void drawCircle(Offset c, double radius, Paint paint) => all.add(paint);

  @override
  dynamic noSuchMethod(Invocation invocation) => null;
}

Future<List<int>> _rgba(ui.Image image) async {
  final data = await image.toByteData(format: ui.ImageByteFormat.rawRgba);
  return data!.buffer.asUint8List();
}

void main() {
  group('the mesh', () {
    test('outer rings are drawn first, the centre last', () {
      final idx = EarthMesh.indices;
      int ringOf(int v) => v == 0 ? 0 : 1 + (v - 1) ~/ (EarthMesh.spokes + 1);
      int deepest(int k) => [
        ringOf(idx[k]),
        ringOf(idx[k + 1]),
        ringOf(idx[k + 2]),
      ].reduce(math.max);
      var last = EarthMesh.rings;
      for (var k = 0; k < idx.length; k += 3) {
        final r = deepest(k);
        expect(r, lessThanOrEqualTo(last), reason: 'triangle ${k ~/ 3}');
        last = r;
      }
      expect(idx.sublist(idx.length - 3), contains(0));
    });

    for (final (name, cam) in [
      (
        'the flat map at the floor',
        EarthCamera(lat: 48.9, lon: 2.3, zoom: 4, size: _phone),
      ),
      (
        'the flat map turned',
        EarthCamera(lat: -33.9, lon: 151.2, zoom: 4, bearing: 37, size: _phone),
      ),
      (
        'mid-curl',
        EarthCamera(lat: 20, lon: 100, zoom: 3.5, bearing: -15, size: _phone),
      ),
      (
        'across the antimeridian',
        EarthCamera(lat: 10, lon: 179, zoom: 3.8, size: _phone),
      ),
      (
        'a globe bigger than the screen, anchored high',
        EarthCamera(
          lat: 0,
          lon: 0,
          zoom: 2.99,
          size: const Size(300, 300),
          anchor: const Offset(150, 100),
        ),
      ),
    ]) {
      test('$name: every point of the surface on screen is covered', () {
        final mesh = buildEarthMesh(cam, _windowOf(cam))!;
        final tris = _triangles(mesh).toList();
        for (final q in _grid(cam.size)) {
          if (placeAt(q, cam) == null) continue; // space: nothing to cover
          expect(tris.any((t) => _inside(q, t)), isTrue, reason: '$q');
        }
      });
    }

    test('at t = 0 the mesh covers the whole viewport', () {
      final cam = EarthCamera(
        lat: 64,
        lon: -20,
        zoom: 4,
        bearing: 12,
        size: _phone,
      );
      final mesh = buildEarthMesh(cam, _windowOf(cam))!;
      final tris = _triangles(mesh).toList();
      for (final q in _grid(cam.size)) {
        expect(tris.any((t) => _inside(q, t)), isTrue, reason: '$q');
      }
    });

    test('each vertex is where earthScreen puts its place', () {
      for (final cam in [
        EarthCamera(lat: 40, lon: -74, zoom: 4, bearing: 20, size: _phone),
        EarthCamera(lat: 40, lon: -74, zoom: 3.4, bearing: 20, size: _phone),
        EarthCamera(lat: 40, lon: -74, zoom: 2.5, size: _phone),
      ]) {
        final mesh = buildEarthMesh(cam, _windowOf(cam))!;
        for (var v = 0; v < EarthMesh.vertexCount; v += 37) {
          final place = mesh.placeOf(v);
          final at = earthScreen(place.lat, place.lon, cam);
          if (at == null) continue; // past the far-side cut
          expect(
            (Offset(mesh.positions[v * 2], mesh.positions[v * 2 + 1]) - at)
                .distance,
            lessThan(0.01),
            reason: 'zoom ${cam.zoom}, vertex $v at $place',
          );
        }
      }
    });

    test('texture coordinates are the places\' pixels in the atlas', () {
      final cam = EarthCamera(lat: 12, lon: 178, zoom: 3.7, size: _phone);
      final w = _windowOf(cam);
      expect(w.wholeWidth, isFalse);
      final mesh = buildEarthMesh(cam, w)!;
      for (var v = 0; v < EarthMesh.vertexCount; v += 29) {
        final place = mesh.placeOf(v);
        if (place.lat.abs() > 85) continue; // clamped to the edge row
        final px = worldPixel(place.lat, place.lon, w.z, nearLon: cam.lon);
        final u = mesh.texCoords[v * 2], vv = mesh.texCoords[v * 2 + 1];
        final worldW = 256.0 * w.tilesAcross;
        var du = (u + w.x0 * 256) - px.dx;
        du -= worldW * (du / worldW).roundToDouble();
        expect(du.abs(), lessThan(0.05), reason: 'vertex $v $place');
        expect((vv + w.y0 * 256 - px.dy).abs(), lessThan(0.05));
      }
    });

    test('no triangle away from a pole stretches across the picture', () {
      // A ring that has just gone round a pole gains a whole turn of
      // longitude; matched to the ring inside on the wrong spoke, half its
      // triangles span the whole world and draw as striped arcs.
      for (final lat in [-70.0, -45.0, 0.0, 45.0, 72.0]) {
        for (final zoom in [3.75, 3.5, 3.0, 2.5]) {
          final cam = EarthCamera(lat: lat, lon: 10, zoom: zoom, size: _phone);
          final w = _windowOf(cam);
          final mesh = buildEarthMesh(cam, w)!;
          final idx = EarthMesh.indices;
          final worldW = 256.0 * w.tilesAcross;
          for (var k = 0; k < idx.length; k += 3) {
            final vs = [idx[k], idx[k + 1], idx[k + 2]];
            if (vs.any((v) => mesh.placeOf(v).lat.abs() > 84)) continue;
            final us = [for (final v in vs) mesh.texCoords[v * 2]];
            final spread = us.reduce(math.max) - us.reduce(math.min);
            expect(
              spread,
              lessThan(worldW / 4),
              reason: 'lat $lat zoom $zoom triangle ${k ~/ 3}',
            );
          }
        }
      }
    });

    test('at t = 1 the outer ring is the disc edge', () {
      final cam = EarthCamera(lat: 30, lon: 10, zoom: 2.2, size: _phone);
      expect(cam.t, 1);
      final mesh = buildEarthMesh(cam, _windowOf(cam))!;
      expect(mesh.reach, closeTo(math.pi / 2, 1e-9));
      final first = 1 + (EarthMesh.rings - 1) * (EarthMesh.spokes + 1);
      for (var j = 0; j <= EarthMesh.spokes; j++) {
        final v = first + j;
        final p = Offset(mesh.positions[v * 2], mesh.positions[v * 2 + 1]);
        expect((p - cam.centre).distance, closeTo(cam.radius, 0.01));
      }
    });

    test('a globe bigger than the screen reaches only past its corners', () {
      final cam = EarthCamera(
        lat: 0,
        lon: 0,
        zoom: 2.99,
        size: const Size(300, 300),
      );
      final mesh = buildEarthMesh(cam, _windowOf(cam))!;
      expect(mesh.reach, lessThan(math.pi / 2));
    });

    test('NaN cameras build no mesh', () {
      final cam = EarthCamera(lat: double.nan, lon: 0, zoom: 4, size: _phone);
      final ok = EarthCamera(lat: 0, lon: 0, zoom: 4, size: _phone);
      expect(buildEarthMesh(cam, _windowOf(ok)), isNull);
    });
  });

  group('the painter', () {
    testWidgets('nothing paints when there is no picture yet', (tester) async {
      final cam = EarthCamera(
        lat: 0,
        lon: 0,
        zoom: 3,
        size: const Size(200, 200),
      );
      final rec = ui.PictureRecorder();
      final painted = paintEarth(Canvas(rec), cam, null);
      expect(painted, isFalse);
      final image = rec.endRecording().toImageSync(200, 200);
      final px = await tester.runAsync(() => _rgba(image));
      expect(px!.every((b) => b == 0), isTrue);
    });

    testWidgets('at t = 0 the surface is the picture, moved and turned', (
      tester,
    ) async {
      const size = Size(300, 400);
      final cam = EarthCamera(lat: 30, lon: 10, zoom: 4, size: size);
      final atlas = _atlas(_windowOf(cam));
      final rec = ui.PictureRecorder();
      expect(paintEarth(Canvas(rec), cam, atlas), isTrue);
      final image = rec.endRecording().toImageSync(300, 400);
      // The centre pixel's colour is its tile's.
      final px = await tester.runAsync(() => _rgba(image));
      final c = worldPixel(30, 10, 4);
      final tx = (c.dx / 256).floor(), ty = (c.dy / 256).floor();
      final i = (200 * 300 + 150) * 4;
      expect(px![i], ((tx % 16) * 0x10) & 0xFF);
      expect(px[i + 2], (ty * 0x10) & 0xFF);
      expect(px[i + 3], 255);
    });

    testWidgets('past the picture\'s window the surface is sea, not the '
        'window\'s edge smeared', (tester) async {
      // − at the floor: the camera is already round the whole Earth while
      // the picture is still the floor's few tiles.
      const size = Size(400, 400);
      final floor = EarthCamera(lat: 0, lon: 0, zoom: 4, size: size);
      final atlas = _atlas(_windowOf(floor));
      final cam = EarthCamera(lat: 0, lon: 0, zoom: 2, size: size);
      final rec = ui.PictureRecorder();
      expect(paintEarth(Canvas(rec), cam, atlas), isTrue);
      final image = rec.endRecording().toImageSync(400, 400);
      final px = (await tester.runAsync(() => _rgba(image)))!;
      int at(Offset p, int channel) =>
          px[(p.dy.round() * 400 + p.dx.round()) * 4 + channel];
      // In the window: the picture, whose tiles have no green.
      expect(at(earthScreen(0, 0, cam)!, 1), 0);
      // Far outside it, east, west, north and south: the sea, bluer than it
      // is red, where the shading's white would be grey.
      for (final (lat, lon) in [(0.0, -60.0), (0.0, 60.0), (55.0, 0.0), (-55.0, 0.0)]) {
        final p = earthScreen(lat, lon, cam)!;
        expect(at(p, 1), greaterThan(60), reason: '$lat, $lon');
        expect(at(p, 2) - at(p, 0), greaterThan(15), reason: '$lat, $lon');
      }
    });

    testWidgets('a vertex pass with no picture takes its colour from its '
        'vertices', (tester) async {
      // The paint's colour is left out when the vertices carry colours, as
      // the globe's shading does: the sea pass came out the shading's white,
      // on the phone and here alike. Opaque white paint is the same either
      // way.
      const size = Size(400, 400);
      final floor = EarthCamera(lat: 0, lon: 0, zoom: 4, size: size);
      final atlas = _atlas(_windowOf(floor));
      final canvas = _Passes();
      for (final zoom in [2.0, 3.5, 4.0]) {
        final cam = EarthCamera(lat: 0, lon: 0, zoom: zoom, size: size);
        expect(paintEarth(canvas, cam, atlas), isTrue);
      }
      final plain = canvas.paints.where((p) => p.shader == null).toList();
      expect(plain, isNotEmpty);
      for (final p in plain) {
        expect(p.color, const Color(0xFFFFFFFF));
      }
    });

    testWidgets('every shader a paint makes is let go once drawn', (
      tester,
    ) async {
      // A shader holds its picture's texture until it is disposed or the
      // garbage collector gets to it: one made each frame and left kept old
      // pictures in graphics memory on the phone, 20 MB and more for each
      // trip to the globe and back.
      const size = Size(400, 400);
      final floor = EarthCamera(lat: 0, lon: 0, zoom: 4, size: size);
      final atlas = _atlas(_windowOf(floor));
      final canvas = _Passes();
      for (final zoom in [2.0, 3.5, 4.0]) {
        final cam = EarthCamera(lat: 0, lon: 0, zoom: zoom, size: size);
        expect(paintEarth(canvas, cam, atlas), isTrue);
      }
      final shaders = [
        for (final p in canvas.all)
          if (p.shader != null) p.shader!,
      ];
      expect(shaders.whereType<ImageShader>(), hasLength(3));
      expect(shaders.length, greaterThan(3), reason: 'the glow too');
      for (final s in shaders) {
        expect(s.debugDisposed, isTrue, reason: '$s');
      }
    });

    test('the sea per vertex is the sea, shaded as the picture is', () {
      final shade = Int32List.fromList([0xFFFFFFFF, 0xFF808080, 0xFF000000]);
      final out = seaShade(shade, Int32List(3));
      expect(Color(out[0]), kOsmSea);
      expect(Color(out[1]), const Color(0xFF556A70));
      expect(Color(out[2]), const Color(0xFF000000));
      // The flat map has no shade: the sea itself.
      expect(Color(seaShade(null, Int32List(2))[1]), kOsmSea);
    });

    testWidgets('a paint that throws reports once and draws nothing', (
      tester,
    ) async {
      final cam = EarthCamera(
        lat: 0,
        lon: 0,
        zoom: 3,
        size: const Size(200, 200),
      );
      final failures = <String>[];
      final tiles = EarthTiles(source: _NeverTiles());
      EarthSurface.debugPaintFailure = StateError('boom');
      addTearDown(() => EarthSurface.debugPaintFailure = null);
      final repaint = ValueNotifier(0);
      await tester.pumpWidget(
        EarthSurface(
          tiles: tiles,
          repaint: repaint,
          camera: (size) => cam,
          onFailed: failures.add,
        ),
      );
      debugSetEarthAtlas(tiles, _atlas(_windowOf(cam)));
      repaint.value++;
      await tester.pump();
      repaint.value++;
      await tester.pump();
      expect(failures, hasLength(1));
      expect(failures.single, contains('boom'));
      tiles.dispose();
    });
  });
}

class _NeverTiles implements EarthTileSource {
  @override
  Future<ui.Image> tile(int z, int x, int y) => Completer<ui.Image>().future;
}
