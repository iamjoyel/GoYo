import 'dart:async';
import 'dart:ui' as ui;

import 'package:flutter/painting.dart';
import 'package:flutter_app/services/earth_projection.dart';
import 'package:flutter_app/services/earth_tiles.dart';
import 'package:flutter_test/flutter_test.dart';

/// A tile source whose tiles are solid colours, whose loads finish when the
/// test says, and which counts how many are in flight.
class _FakeTiles implements EarthTileSource {
  final calls = <String>[];
  final _pending = <String, Completer<ui.Image>>{};
  final made = <ui.Image>[];
  int inFlight = 0, mostInFlight = 0;

  /// Tiles that fail this many more times before they load.
  final failuresLeft = <String, int>{};

  static String key(int z, int x, int y) => '$z/$x/$y';

  @override
  Future<ui.Image> tile(int z, int x, int y) {
    final k = key(z, x, y);
    calls.add(k);
    inFlight++;
    if (inFlight > mostInFlight) mostInFlight = inFlight;
    final c = Completer<ui.Image>();
    _pending[k] = c;
    return c.future.whenComplete(() => inFlight--);
  }

  bool isPending(int z, int x, int y) => _pending.containsKey(key(z, x, y));

  /// Finish one load: a solid tile of [colour], or a failure.
  void land(int z, int x, int y, {Color? colour}) {
    final c = _pending.remove(key(z, x, y))!;
    final k = key(z, x, y);
    if ((failuresLeft[k] ?? 0) > 0) {
      failuresLeft[k] = failuresLeft[k]! - 1;
      c.completeError(Exception('offline'));
      return;
    }
    if (colour == null) {
      c.completeError(Exception('offline'));
      return;
    }
    final rec = ui.PictureRecorder();
    ui.Canvas(rec).drawRect(
      const ui.Rect.fromLTWH(0, 0, 256, 256),
      ui.Paint()..color = colour,
    );
    final img = rec.endRecording().toImageSync(256, 256);
    made.add(img);
    c.complete(img);
  }

  List<String> get pendingKeys => _pending.keys.toList();
}

Future<Color> _pixel(ui.Image image, int x, int y) async {
  final data = await image.toByteData(format: ui.ImageByteFormat.rawRgba);
  final i = (y * image.width + x) * 4;
  final b = data!.buffer.asUint8List();
  return Color.fromARGB(b[i + 3], b[i], b[i + 1], b[i + 2]);
}

/// Lets queued microtasks and zero-length timers run.
Future<void> _settle() async {
  for (var i = 0; i < 5; i++) {
    await Future<void>.delayed(Duration.zero);
  }
}

void main() {
  group('tile zoom and window', () {
    test('the top tile zoom is the floor\'s, where the map takes over', () {
      expect(kAtlasMaxZoom.toDouble(), kEarthBandTop);
    });

    test('the tile zoom is flutter_map\'s, held to 0-4', () {
      expect(atlasZoom(3.49), 3);
      expect(atlasZoom(3.5), 4);
      expect(atlasZoom(4.0), 4);
      expect(atlasZoom(4.7), 4);
      expect(atlasZoom(2.2), 2);
      expect(atlasZoom(-1.0), 0);
      expect(atlasZoom(double.nan), isNull);
    });

    test('a window covers its bounds and one tile round them', () {
      // World px at zoom 4: tiles are 256 px, the world 16 tiles.
      final w = windowFor(4, const Rect.fromLTRB(600, 900, 1100, 1400))!;
      expect(w.z, 4);
      expect(w.x0, 1); // tile 2, less the margin
      expect(w.cols, 5); // tiles 1..5
      expect(w.y0, 2);
      expect(w.rows, 5); // tiles 2..6
      expect(w.wholeWidth, isFalse);
    });

    test('across the antimeridian a window keeps going east', () {
      // 3900..4300 px at zoom 4 is tiles 15 and 16 (16 being tile 0 again).
      final w = windowFor(4, const Rect.fromLTRB(3900, 100, 4300, 300))!;
      expect(w.x0, 14);
      expect(w.cols, 4);
      expect(w.tiles.map((t) => t.$1).toSet(), {14, 15, 16, 17});
    });

    test('at zoom 2 and below the window is the whole world', () {
      final w = windowFor(2, const Rect.fromLTRB(10, 10, 20, 20))!;
      expect(w.wholeWidth, isTrue);
      expect((w.x0, w.y0, w.cols, w.rows), (0, 0, 4, 4));
    });

    test('a window as wide as the world wraps; rows stop at the edges', () {
      final w = windowFor(3, const Rect.fromLTRB(-300, -50, 1900, 2100))!;
      expect(w.wholeWidth, isTrue);
      expect((w.x0, w.cols), (0, 8));
      expect((w.y0, w.rows), (0, 8));
    });

    test('a window over the tile budget answers null', () {
      expect(
        windowFor(4, const Rect.fromLTRB(0, 0, 3000, 3000), maxTiles: 64),
        isNull,
      );
    });

    test('NaN bounds have no window', () {
      expect(windowFor(4, const Rect.fromLTRB(double.nan, 0, 10, 10)), isNull);
    });

    /// Places under a grid of screen points, for the camera window tests.
    List<({double lat, double lon})> onScreen(EarthCamera cam) => [
      for (var i = 0; i <= 12; i++)
        for (var j = 0; j <= 12; j++)
          ?placeAt(
            Offset(cam.size.width * i / 12, cam.size.height * j / 12),
            cam,
          ),
    ];

    test(
      'the flat map\'s window is at its own tile zoom and holds the screen',
      () {
        final cam = EarthCamera(
          lat: 51.5,
          lon: -0.1,
          zoom: 4,
          bearing: 30,
          size: const Size(412, 915),
        );
        final w = cameraWindow(cam)!;
        expect(w.z, 4);
        expect(w.wholeWidth, isFalse);
        for (final p in onScreen(cam)) {
          expect(
            w.containsPixel(worldPixel(p.lat, p.lon, 4, nearLon: cam.lon)),
            isTrue,
            reason: '$p',
          );
        }
      },
    );

    test('mid-curl the window still holds every place on screen', () {
      final cam = EarthCamera(
        lat: 35,
        lon: 170,
        zoom: 3.6,
        bearing: -20,
        size: const Size(412, 915),
      );
      final w = cameraWindow(cam)!;
      final places = onScreen(cam);
      expect(places.length, greaterThan(150));
      for (final p in places) {
        expect(
          w.containsPixel(worldPixel(p.lat, p.lon, w.z, nearLon: cam.lon)),
          isTrue,
          reason: '$p',
        );
      }
    });

    test('a globe showing a pole takes every longitude', () {
      final cam = EarthCamera(
        lat: 30,
        lon: 80,
        zoom: 3,
        size: const Size(412, 915),
      );
      final w = cameraWindow(cam)!;
      expect(w.z, 3);
      expect(w.wholeWidth, isTrue);
      expect(w.y0, 0); // up to the top of the map, under the pole
      expect(w.cols * w.rows, lessThanOrEqualTo(kAtlasMaxTiles));
    });

    test('a window too big for its zoom steps down a zoom', () {
      // Mid-curl on an iPad the zoom-4 window would be most of the world.
      final cam = EarthCamera(
        lat: 10,
        lon: 0,
        zoom: 3.5,
        size: const Size(1032, 1376),
      );
      final w = cameraWindow(cam)!;
      expect(w.z, lessThan(4));
      expect(w.cols * w.rows, lessThanOrEqualTo(kAtlasMaxTiles));
    });

    test('a NaN camera has no window', () {
      final cam = EarthCamera(
        lat: double.nan,
        lon: 0,
        zoom: 4,
        size: const Size(412, 915),
      );
      expect(cameraWindow(cam), isNull);
    });
  });

  group('the atlas', () {
    testWidgets('tiles land in their places; missing ones are sea', (
      tester,
    ) async {
      await tester.runAsync(() async {
        final src = _FakeTiles();
        final tiles = EarthTiles(source: src, concurrency: 4, retries: 0);
        final w = windowFor(2, const Rect.fromLTRB(0, 0, 1, 1))!; // 4×4
        tiles.want(w);
        await _settle();
        // Every tile, a few at a time.
        while (src.pendingKeys.isNotEmpty) {
          for (final k in src.pendingKeys) {
            final [z, x, y] = k.split('/').map(int.parse).toList();
            src.land(
              z,
              x,
              y,
              colour: x == 1 && y == 2 ? null : const Color(0xFF102030),
            );
          }
          await _settle();
        }
        final atlas = tiles.atlas!;
        expect(atlas.window, w);
        expect(atlas.complete, isTrue);
        expect(tiles.readyFor(w), isTrue);
        expect(
          await _pixel(atlas.image, 3 * 256 + 100, 100),
          const Color(0xFF102030),
        );
        // Tile 1/2 failed: OpenStreetMap's sea colour fills it.
        expect(await _pixel(atlas.image, 256 + 128, 512 + 128), kOsmSea);
        expect(src.mostInFlight, lessThanOrEqualTo(4));
        tiles.dispose();
      });
    });

    testWidgets('a tile that fails is tried again', (tester) async {
      await tester.runAsync(() async {
        final src = _FakeTiles()..failuresLeft['0/0/0'] = 1;
        final tiles = EarthTiles(
          source: src,
          retries: 2,
          retryDelay: const Duration(milliseconds: 1),
        );
        tiles.want(windowFor(0, const Rect.fromLTRB(0, 0, 1, 1))!);
        await _settle();
        src.land(0, 0, 0, colour: const Color(0xFF00FF00)); // fails
        await Future<void>.delayed(const Duration(milliseconds: 20));
        await _settle();
        expect(src.isPending(0, 0, 0), isTrue);
        src.land(0, 0, 0, colour: const Color(0xFF00FF00));
        await _settle();
        expect(
          await _pixel(tiles.atlas!.image, 10, 10),
          const Color(0xFF00FF00),
        );
        expect(src.calls.where((c) => c == '0/0/0').length, 2);
        tiles.dispose();
      });
    });

    testWidgets('the old atlas stays until the new one is ready', (
      tester,
    ) async {
      await tester.runAsync(() async {
        final src = _FakeTiles();
        final tiles = EarthTiles(
          source: src,
          retries: 0,
          composeInterval: const Duration(seconds: 30),
        );
        final first = windowFor(0, const Rect.fromLTRB(0, 0, 1, 1))!;
        tiles.want(first);
        await _settle();
        src.land(0, 0, 0, colour: const Color(0xFF0000FF));
        await _settle();
        final old = tiles.atlas!;
        final next = windowFor(1, const Rect.fromLTRB(0, 0, 1, 1))!;
        tiles.want(next);
        await _settle();
        expect(tiles.atlas, same(old));
        expect(tiles.readyFor(next), isFalse);
        for (final k in src.pendingKeys) {
          final [z, x, y] = k.split('/').map(int.parse).toList();
          src.land(z, x, y, colour: const Color(0xFFFF0000));
        }
        await _settle();
        expect(tiles.atlas!.window, next);
        expect(tiles.readyFor(next), isTrue);
        expect(old.image.debugDisposed, isTrue);
        tiles.dispose();
      });
    });

    testWidgets('while tiles load, the ones not yet in show the old picture', (
      tester,
    ) async {
      await tester.runAsync(() async {
        final src = _FakeTiles();
        final tiles = EarthTiles(
          source: src,
          retries: 0,
          composeInterval: const Duration(milliseconds: 5),
        );
        tiles.want(windowFor(0, const Rect.fromLTRB(0, 0, 1, 1))!);
        await _settle();
        src.land(0, 0, 0, colour: const Color(0xFF0000FF));
        await _settle();
        final next = windowFor(1, const Rect.fromLTRB(0, 0, 1, 1))!;
        tiles.want(next);
        await _settle();
        src.land(1, 0, 0, colour: const Color(0xFFFF0000));
        await Future<void>.delayed(const Duration(milliseconds: 30));
        await _settle();
        final atlas = tiles.atlas!;
        expect(atlas.window, next);
        expect(atlas.complete, isFalse);
        expect(await _pixel(atlas.image, 100, 100), const Color(0xFFFF0000));
        // Tile 1/1/1 is still on its way: the zoom-0 picture, scaled up.
        expect(await _pixel(atlas.image, 400, 400), const Color(0xFF0000FF));
        tiles.dispose();
      });
    });

    testWidgets('a move by a column fetches only the new column', (
      tester,
    ) async {
      await tester.runAsync(() async {
        final src = _FakeTiles();
        final tiles = EarthTiles(source: src, retries: 0, concurrency: 100);
        final a = windowFor(4, const Rect.fromLTRB(600, 600, 1000, 1000))!;
        tiles.want(a);
        await _settle();
        for (final k in src.pendingKeys) {
          final [z, x, y] = k.split('/').map(int.parse).toList();
          src.land(z, x, y, colour: Color(0xFF000000 + x * 16 + y));
        }
        await _settle();
        expect(tiles.readyFor(a), isTrue);
        src.calls.clear();
        final b = windowFor(4, const Rect.fromLTRB(856, 600, 1256, 1000))!;
        expect(b.x0, a.x0 + 1);
        tiles.want(b);
        await _settle();
        final newColumn = b.x0 + b.cols - 1;
        expect(src.calls.toSet(), {
          for (var y = b.y0; y < b.y0 + b.rows; y++) '4/$newColumn/$y',
        });
        for (final k in src.pendingKeys) {
          final [z, x, y] = k.split('/').map(int.parse).toList();
          src.land(z, x, y, colour: Color(0xFF000000 + x * 16 + y));
        }
        await _settle();
        expect(tiles.readyFor(b), isTrue);
        // A kept tile is where it was on the map, now one column further left.
        final keptX = a.x0 + 2, keptY = a.y0 + 1;
        expect(
          await _pixel(
            tiles.atlas!.image,
            (keptX - b.x0) * 256 + 9,
            (keptY - b.y0) * 256 + 9,
          ),
          Color(0xFF000000 + keptX * 16 + keptY),
        );
        tiles.dispose();
      });
    });

    testWidgets('a load for a window no longer wanted is dropped', (
      tester,
    ) async {
      await tester.runAsync(() async {
        final src = _FakeTiles();
        final tiles = EarthTiles(source: src, retries: 0);
        tiles.want(windowFor(0, const Rect.fromLTRB(0, 0, 1, 1))!);
        await _settle();
        final later = windowFor(1, const Rect.fromLTRB(0, 0, 1, 1))!;
        tiles.want(later);
        await _settle();
        // The zoom-0 tile lands after the window moved on.
        src.land(0, 0, 0, colour: const Color(0xFF0000FF));
        await _settle();
        expect(src.made.single.debugDisposed, isTrue);
        expect(
          tiles.atlas?.window,
          isNot(windowFor(0, const Rect.fromLTRB(0, 0, 1, 1))),
        );
        tiles.dispose();
      });
    });

    testWidgets('offline, a sea picture comes once every tile has been tried', (
      tester,
    ) async {
      await tester.runAsync(() async {
        final src = _FakeTiles();
        final tiles = EarthTiles(
          source: src,
          retries: 1,
          retryDelay: const Duration(milliseconds: 5),
          composeInterval: const Duration(seconds: 30),
        );
        final w = windowFor(1, const Rect.fromLTRB(0, 0, 1, 1))!; // 2×2
        tiles.want(w);
        await _settle();
        for (final k in src.pendingKeys) {
          final [z, x, y] = k.split('/').map(int.parse).toList();
          src.land(z, x, y); // fails
        }
        await _settle();
        // Not waiting out the retries: the globe can show, all sea.
        final atlas = tiles.atlas!;
        expect(atlas.window, w);
        expect(atlas.complete, isFalse);
        expect(await _pixel(atlas.image, 100, 100), kOsmSea);
        // The retries go on, and what they bring is drawn in.
        await Future<void>.delayed(const Duration(milliseconds: 30));
        await _settle();
        for (final k in src.pendingKeys) {
          final [z, x, y] = k.split('/').map(int.parse).toList();
          src.land(z, x, y, colour: const Color(0xFF00FF00));
        }
        await _settle();
        expect(tiles.readyFor(w), isTrue);
        expect(
          await _pixel(tiles.atlas!.image, 100, 100),
          const Color(0xFF00FF00),
        );
        tiles.dispose();
      });
    });

    testWidgets('composeNow draws what has landed, sea for the rest', (
      tester,
    ) async {
      await tester.runAsync(() async {
        final src = _FakeTiles();
        final tiles = EarthTiles(
          source: src,
          retries: 0,
          composeInterval: const Duration(seconds: 30),
        );
        tiles.composeNow(); // nothing wanted: nothing to draw
        expect(tiles.atlas, isNull);
        final w = windowFor(1, const Rect.fromLTRB(0, 0, 1, 1))!;
        tiles.want(w);
        await _settle();
        src.land(1, 0, 0, colour: const Color(0xFFFF0000));
        await _settle();
        expect(tiles.atlas, isNull, reason: 'the partial picture waits');
        tiles.composeNow();
        final atlas = tiles.atlas!;
        expect(atlas.window, w);
        expect(atlas.complete, isFalse);
        expect(await _pixel(atlas.image, 100, 100), const Color(0xFFFF0000));
        expect(await _pixel(atlas.image, 300, 300), kOsmSea);
        tiles.dispose();
      });
    });

    testWidgets('release lets everything go', (tester) async {
      await tester.runAsync(() async {
        final src = _FakeTiles();
        final tiles = EarthTiles(source: src, retries: 0);
        final w = windowFor(0, const Rect.fromLTRB(0, 0, 1, 1))!;
        tiles.want(w);
        await _settle();
        src.land(0, 0, 0, colour: const Color(0xFF0000FF));
        await _settle();
        final image = tiles.atlas!.image;
        tiles.release();
        expect(tiles.atlas, isNull);
        expect(image.debugDisposed, isTrue);
        expect(tiles.readyFor(w), isFalse);
        tiles.dispose();
      });
    });
  });
}
