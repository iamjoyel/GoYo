import 'dart:math' as math;

import 'package:flutter/widgets.dart';
import 'package:flutter_map/flutter_map.dart';

/// Which of the map's tiles are on screen and finished, so the Earth surface
/// drawn over the map at the hand-back is taken away only once the map under
/// it shows the same picture.
///
/// flutter_map fades every new tile in, even one already in Flutter's image
/// cache, so a map moved while it was hidden would show its background
/// through the tiles for a moment if it were uncovered at once. Explore hands
/// [build] to the map's `TileLayer.tileBuilder`, which sees every tile as it
/// is built, and asks [readyFor] each frame of the hand-back.
///
/// It notes tiles only between [start] and [stop]: each tile holds its
/// decoded picture, even after the map has let it go, so a watch left on
/// would keep every tile the traveller ever panned past.
class MapTileWatch {
  final _tiles = <(int, int, int), TileImage>{};
  bool _watching = false;

  /// For `TileLayer.tileBuilder`: notes the tile while watching, and draws
  /// it unchanged.
  Widget build(BuildContext context, Widget tile, TileImage image) {
    if (_watching) {
      final c = image.coordinates;
      _tiles[(c.z, _wrap(c.x, c.z), c.y)] = image;
    }
    return tile;
  }

  /// Forgets what it saw and notes the tiles built from now on: call it
  /// before the move whose tiles are to be waited for.
  void start() {
    _tiles.clear();
    _watching = true;
  }

  /// Forgets what it saw and notes nothing more.
  void stop() {
    _tiles.clear();
    _watching = false;
  }

  /// Whether every tile [camera] shows, at the zoom flutter_map draws its
  /// tiles at, has been built and has loaded and faded in. A tile that
  /// failed counts: the map has nothing better to show there.
  bool readyFor(MapCamera camera) {
    final zoom = camera.zoom;
    if (!zoom.isFinite) return false;
    final z = zoom.round().clamp(0, 19);
    final n = 1 << z;
    // As flutter_map's TileRangeCalculator: the turned viewport's box, at
    // the tile zoom, round the centre.
    final centre = camera.projectAtZoom(camera.center, z.toDouble());
    final scale = math.pow(2, z - zoom).toDouble();
    final halfW = camera.size.width / 2 * scale;
    final halfH = camera.size.height / 2 * scale;
    final x0 = ((centre.dx - halfW) / 256).floor();
    final x1 = ((centre.dx + halfW) / 256).ceil() - 1;
    final y0 = math.max(0, ((centre.dy - halfH) / 256).floor());
    final y1 = math.min(n - 1, ((centre.dy + halfH) / 256).ceil() - 1);
    if ((x1 - x0 + 1) * (y1 - y0 + 1) > 400) return true;
    for (var x = x0; x <= x1; x++) {
      for (var y = y0; y <= y1; y++) {
        final tile = _tiles[(z, _wrap(x, z), y)];
        if (tile == null || !(tile.readyToDisplay || tile.loadError)) {
          return false;
        }
      }
    }
    return true;
  }

  static int _wrap(int x, int z) {
    final n = 1 << z;
    return ((x % n) + n) % n;
  }
}
