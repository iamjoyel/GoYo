// The invisible swap: at zoom 4 the Earth surface (t = 0) and flutter_map,
// given the same tiles, put the same colour in every pixel.
import 'dart:async';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_app/services/earth_projection.dart';
import 'package:flutter_app/services/earth_tiles.dart';
import 'package:flutter_app/widgets/earth_surface.dart';
import 'package:flutter_map/flutter_map.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:latlong2/latlong.dart';

const _size = Size(400, 800);

/// A zoom-4 world whose colour runs on smoothly across tile edges (as a real
/// map's does, so flutter_map's per-tile drawing adds no seams of its own),
/// with sharp 2 px lines inside each tile that any misplacement shows up on.
Future<ui.Image> _tile(int x, int y) {
  const n = 256;
  final px = Uint8List(n * n * 4);
  for (var j = 0; j < n; j++) {
    for (var i = 0; i < n; i++) {
      final wx = x * n + i + 0.5, wy = y * n + j + 0.5;
      final line = (i >= 63 && i <= 64) || (j >= 191 && j <= 192);
      final k = (j * n + i) * 4;
      if (line) {
        px[k] = 20;
        px[k + 1] = 30;
        px[k + 2] = 40;
      } else {
        px[k] = (128 + 60 * math.sin(2 * math.pi * wx / 300)).round();
        px[k + 1] = (128 + 60 * math.sin(2 * math.pi * wy / 260)).round();
        px[k + 2] = (128 + 60 * math.sin(2 * math.pi * (wx + wy) / 400))
            .round();
      }
      px[k + 3] = 255;
    }
  }
  final done = Completer<ui.Image>();
  ui.decodeImageFromPixels(px, n, n, ui.PixelFormat.rgba8888, done.complete);
  return done.future;
}

/// Hands flutter_map an already-decoded tile, synchronously.
class _ReadyImage extends ImageProvider<_ReadyImage> {
  const _ReadyImage(this.image, this.key);
  final ui.Image image;
  final String key;

  @override
  Future<_ReadyImage> obtainKey(ImageConfiguration configuration) =>
      SynchronousFuture(this);

  @override
  ImageStreamCompleter loadImage(
    _ReadyImage key,
    ImageDecoderCallback decode,
  ) => OneFrameImageStreamCompleter(
    SynchronousFuture(ImageInfo(image: image.clone())),
  );

  @override
  bool operator ==(Object other) => other is _ReadyImage && other.key == key;

  @override
  int get hashCode => key.hashCode;
}

class _MapTiles extends TileProvider {
  _MapTiles(this.tiles);
  final Map<String, ui.Image> tiles;

  @override
  ImageProvider getImage(TileCoordinates c, TileLayer options) {
    final k = '${c.z}/${c.x % 16}/${c.y}';
    return _ReadyImage(tiles[k]!, k);
  }
}

class _SurfaceTiles implements EarthTileSource {
  _SurfaceTiles(this.tiles);
  final Map<String, ui.Image> tiles;

  @override
  Future<ui.Image> tile(int z, int x, int y) async =>
      tiles['$z/$x/$y']!.clone();
}

Future<Uint8List> _capture(WidgetTester tester, GlobalKey key) async {
  final boundary =
      key.currentContext!.findRenderObject()! as RenderRepaintBoundary;
  final bytes = await tester.runAsync(() async {
    final image = await boundary.toImage();
    final data = await image.toByteData(format: ui.ImageByteFormat.rawRgba);
    image.dispose();
    return data!.buffer.asUint8List();
  });
  return bytes!;
}

void main() {
  for (final (lat, lon, bearing) in [
    (47.37, 8.54, 0.0),
    (-33.87, 151.21, 23.0),
    (35.68, 139.69, -137.0),
  ]) {
    testWidgets('at zoom 4, bearing $bearing, the surface is the map', (
      tester,
    ) async {
      tester.view.physicalSize = _size;
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);

      final cam = EarthCamera(
        lat: lat,
        lon: lon,
        zoom: 4,
        bearing: bearing,
        size: _size,
      );
      final window = cameraWindow(cam)!;
      expect(window.z, 4);
      final images = <String, ui.Image>{};
      await tester.runAsync(() async {
        // Every tile the map or the surface might ask for.
        for (var y = window.y0 - 2; y < window.y0 + window.rows + 2; y++) {
          if (y < 0 || y > 15) continue;
          for (var i = -2; i < window.cols + 2; i++) {
            final x = (window.x0 + i) % 16;
            images['4/$x/$y'] ??= await _tile(x, y);
          }
        }
      });

      // The map, as Explore draws it at the floor.
      final mapKey = GlobalKey();
      await tester.pumpWidget(
        Directionality(
          textDirection: TextDirection.ltr,
          child: RepaintBoundary(
            key: mapKey,
            child: FlutterMap(
              options: MapOptions(
                initialCenter: LatLng(lat, lon),
                initialZoom: 4,
                initialRotation: bearing,
                minZoom: 4,
              ),
              children: [
                TileLayer(
                  urlTemplate: kOsmTileUrl,
                  userAgentPackageName: kMapUserAgentPackage,
                  tileProvider: _MapTiles(images),
                  tileDisplay: const TileDisplay.instantaneous(),
                ),
              ],
            ),
          ),
        ),
      );
      await tester.pump();
      await tester.pump();
      final map = await _capture(tester, mapKey);

      // The surface, from the same tiles.
      final tiles = EarthTiles(source: _SurfaceTiles(images));
      addTearDown(tiles.dispose);
      await tester.runAsync(() async {
        tiles.want(window);
        for (var i = 0; i < 50 && !tiles.readyFor(window); i++) {
          await Future<void>.delayed(const Duration(milliseconds: 5));
        }
      });
      expect(tiles.readyFor(window), isTrue);
      final surfaceKey = GlobalKey();
      await tester.pumpWidget(
        RepaintBoundary(
          key: surfaceKey,
          child: EarthSurface(
            tiles: tiles,
            camera: (size) => EarthCamera(
              lat: lat,
              lon: lon,
              zoom: 4,
              bearing: bearing,
              size: size,
            ),
          ),
        ),
      );
      final surface = await _capture(tester, surfaceKey);

      expect(surface.length, map.length);
      var off = 0, worst = 0;
      for (var k = 0; k < map.length; k += 4) {
        var d = 0;
        for (var c = 0; c < 3; c++) {
          d = math.max(d, (map[k + c] - surface[k + c]).abs());
        }
        if (d > 2) off++;
        worst = math.max(worst, d);
      }
      final share = off / (map.length / 4);
      debugPrint(
        'bearing $bearing: ${(share * 100).toStringAsFixed(3)}% of pixels '
        'differ by more than 2; the most is $worst',
      );
      // Measured: at most 0.01%. The surface moved half a pixel puts 0.5–1.1%
      // over, so a tenth of a percent tells the two apart at every bearing.
      expect(share, lessThan(0.001));
      for (final image in images.values) {
        image.dispose();
      }
    });
  }
}
