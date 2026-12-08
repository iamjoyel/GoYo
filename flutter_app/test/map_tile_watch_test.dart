import 'dart:async';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter_app/services/map_tile_watch.dart';
import 'package:flutter_map/flutter_map.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:latlong2/latlong.dart';

/// Tiles that arrive when the test says: each tile is its own image, so
/// nothing lands from the image cache before it is let go.
class _Tiles extends TileProvider {
  _Tiles(this.png);

  final Uint8List png;
  final pending = <Completer<void>>[];
  bool fail = false;

  @override
  ImageProvider getImage(TileCoordinates coordinates, TileLayer options) =>
      _Tile(this, coordinates);
}

class _Tile extends ImageProvider<_Tile> {
  _Tile(this.tiles, this.at);

  final _Tiles tiles;
  final TileCoordinates at;

  @override
  Future<_Tile> obtainKey(ImageConfiguration configuration) =>
      Future.value(this);

  @override
  ImageStreamCompleter loadImage(_Tile key, ImageDecoderCallback decode) =>
      OneFrameImageStreamCompleter(_load(decode));

  Future<ImageInfo> _load(ImageDecoderCallback decode) async {
    final gate = Completer<void>();
    tiles.pending.add(gate);
    await gate.future;
    if (tiles.fail) throw Exception('offline');
    final codec = await decode(await ui.ImmutableBuffer.fromUint8List(tiles.png));
    return ImageInfo(image: (await codec.getNextFrame()).image);
  }

  @override
  bool operator ==(Object other) => other is _Tile && other.at == at;

  @override
  int get hashCode => at.hashCode;
}

void main() {
  late _Tiles tiles;
  late MapTileWatch watch;
  late MapController controller;

  Future<void> pumpMap(WidgetTester tester) async {
    tester.view.physicalSize = const Size(400, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final png = await tester.runAsync(() async {
      final rec = ui.PictureRecorder();
      Canvas(rec).drawRect(
        const Rect.fromLTWH(0, 0, 4, 4),
        Paint()..color = const Color(0xFF336699),
      );
      final img = rec.endRecording().toImageSync(4, 4);
      final data = await img.toByteData(format: ui.ImageByteFormat.png);
      img.dispose();
      return data!.buffer.asUint8List();
    });
    tiles = _Tiles(png!);
    watch = MapTileWatch()..start();
    controller = MapController();
    imageCache.clear();
    await tester.pumpWidget(
      MaterialApp(
        home: FlutterMap(
          mapController: controller,
          options: const MapOptions(
            initialCenter: LatLng(54.5, -2),
            initialZoom: 4,
          ),
          children: [
            TileLayer(
              urlTemplate: 'https://tiles.test/{z}/{x}/{y}.png',
              tileProvider: tiles,
              tileBuilder: watch.build,
            ),
          ],
        ),
      ),
    );
  }

  /// Lets every tile asked for so far arrive, and lets it fade in.
  Future<void> land(WidgetTester tester) async {
    for (var round = 0; round < 6; round++) {
      final gates = tiles.pending.toList();
      tiles.pending.clear();
      for (final g in gates) {
        g.complete();
      }
      await tester.runAsync(() => Future<void>.delayed(
            const Duration(milliseconds: 20),
          ));
      await tester.pump();
    }
    await tester.pump(const Duration(milliseconds: 300));
  }

  testWidgets('ready once every tile on screen has landed and faded in', (
    tester,
  ) async {
    await pumpMap(tester);
    expect(tiles.pending, isNotEmpty);
    expect(watch.readyFor(controller.camera), isFalse,
        reason: 'the map shows its background until the tiles come');
    await land(tester);
    expect(watch.readyFor(controller.camera), isTrue);
  });

  testWidgets('moved somewhere new, it waits for the new tiles', (
    tester,
  ) async {
    await pumpMap(tester);
    await land(tester);
    controller.move(const LatLng(-33.9, 151.2), 4);
    await tester.pump();
    expect(watch.readyFor(controller.camera), isFalse);
    await land(tester);
    expect(watch.readyFor(controller.camera), isTrue);
  });

  testWidgets('it keeps nothing while not watching', (tester) async {
    await pumpMap(tester);
    await land(tester);
    watch.stop();
    expect(watch.readyFor(controller.camera), isFalse, reason: 'forgotten');
    controller.move(const LatLng(-33.9, 151.2), 4);
    await tester.pump();
    await land(tester);
    expect(watch.readyFor(controller.camera), isFalse,
        reason: 'each tile holds its picture, so none is kept unasked');
    watch.start();
    controller.move(const LatLng(54.5, -2), 4);
    await tester.pump();
    await land(tester);
    expect(watch.readyFor(controller.camera), isTrue);
  });

  testWidgets('a tile that fails is as finished as it will get', (
    tester,
  ) async {
    await pumpMap(tester);
    tiles.fail = true;
    await land(tester);
    expect(watch.readyFor(controller.camera), isTrue);
  });
}
