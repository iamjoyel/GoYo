import 'dart:io';
import 'dart:math';
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_map/flutter_map.dart';
import 'package:http/http.dart' as http;
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

/// On-disk map-tile cache. Tiles are fetched from the network the first time
/// they're shown (and while downloading an area) and written to the app's
/// support directory, so the same tiles render with no connection afterwards.
/// A single flat cache is shared across areas (overlapping regions reuse tiles).
class TileCache {
  TileCache._();
  static final TileCache instance = TileCache._();

  Directory? _dir;
  Future<Directory> get _cacheDir async {
    if (_dir != null) return _dir!;
    final base = await getApplicationSupportDirectory();
    final d = Directory(p.join(base.path, 'map_tiles'));
    if (!await d.exists()) await d.create(recursive: true);
    _dir = d;
    return d;
  }

  File _fileFor(Directory dir, int z, int x, int y) =>
      File(p.join(dir.path, '${z}_${x}_$y.png'));

  /// Cache-first tile bytes: return the saved tile if present, else fetch it,
  /// save it, and return it. Throws when offline and uncached.
  Future<Uint8List> tileBytes(
      String url, int z, int x, int y, Map<String, String> headers) async {
    final dir = await _cacheDir;
    final f = _fileFor(dir, z, x, y);
    if (await f.exists()) return f.readAsBytes();
    final res = await http.get(Uri.parse(url),
        headers: {'User-Agent': 'GoYoApp/1.0 (offline maps)', ...headers});
    if (res.statusCode == 200) {
      await f.writeAsBytes(res.bodyBytes, flush: false);
      return res.bodyBytes;
    }
    throw Exception('tile $z/$x/$y unavailable (${res.statusCode})');
  }

  // ── Slippy-map tile maths ─────────────────────────────────────────────────
  int _lonToX(double lon, int z) =>
      ((lon + 180.0) / 360.0 * (1 << z)).floor().clamp(0, (1 << z) - 1);
  int _latToY(double lat, int z) {
    final r = lat * pi / 180.0;
    return ((1 - log(tan(r) + 1 / cos(r)) / pi) / 2 * (1 << z))
        .floor()
        .clamp(0, (1 << z) - 1);
  }

  /// How many tiles a region would need — shown before a download so the user
  /// knows the rough size (each tile ≈ 15–25 KB).
  int estimateTiles(double south, double north, double west, double east,
      int minZoom, int maxZoom) {
    var total = 0;
    for (var z = minZoom; z <= maxZoom; z++) {
      final xs = (_lonToX(east, z) - _lonToX(west, z)).abs() + 1;
      final ys = (_latToY(south, z) - _latToY(north, z)).abs() + 1;
      total += xs * ys;
    }
    return total;
  }

  /// Download every tile covering [south..north] × [west..east] for each zoom
  /// in [minZoom..maxZoom]. Returns (tilesSaved, bytesSaved).
  Future<({int tiles, int bytes})> downloadRegion({
    required String urlTemplate,
    required double south,
    required double north,
    required double west,
    required double east,
    required int minZoom,
    required int maxZoom,
    void Function(int done, int total)? onProgress,
    bool Function()? isCancelled,
  }) async {
    final dir = await _cacheDir;
    final coords = <List<int>>[];
    for (var z = minZoom; z <= maxZoom; z++) {
      final xa = _lonToX(west, z), xb = _lonToX(east, z);
      final ya = _latToY(north, z), yb = _latToY(south, z);
      for (var x = min(xa, xb); x <= max(xa, xb); x++) {
        for (var y = min(ya, yb); y <= max(ya, yb); y++) {
          coords.add([z, x, y]);
        }
      }
    }
    final total = coords.length;
    var done = 0, bytes = 0;
    for (final c in coords) {
      if (isCancelled?.call() ?? false) break;
      final z = c[0], x = c[1], y = c[2];
      final f = _fileFor(dir, z, x, y);
      if (await f.exists()) {
        bytes += await f.length();
      } else {
        final url = urlTemplate
            .replaceAll('{z}', '$z')
            .replaceAll('{x}', '$x')
            .replaceAll('{y}', '$y');
        try {
          final res = await http.get(Uri.parse(url),
              headers: {'User-Agent': 'GoYoApp/1.0 (offline maps)'});
          if (res.statusCode == 200) {
            await f.writeAsBytes(res.bodyBytes, flush: false);
            bytes += res.bodyBytes.length;
          }
        } catch (_) {/* skip a failed tile; the rest still cache */}
      }
      done++;
      if (onProgress != null && (done % 4 == 0 || done == total)) {
        onProgress(done, total);
      }
    }
    return (tiles: total, bytes: bytes);
  }

  Future<int> cacheSizeBytes() async {
    final dir = await _cacheDir;
    var total = 0;
    if (await dir.exists()) {
      await for (final e in dir.list()) {
        if (e is File) total += await e.length();
      }
    }
    return total;
  }

  Future<void> clearAll() async {
    final dir = await _cacheDir;
    if (await dir.exists()) await dir.delete(recursive: true);
    _dir = null;
  }
}

/// A flutter_map tile provider that serves tiles from [TileCache] (disk-first,
/// network-fallback). Use it as the map's `tileProvider` so panning a
/// downloaded area works with no signal.
class DiskCacheTileProvider extends TileProvider {
  DiskCacheTileProvider({super.headers});

  @override
  ImageProvider getImage(TileCoordinates coordinates, TileLayer options) {
    final url = getTileUrl(coordinates, options);
    return _CachedTileImage(
        url, coordinates.z, coordinates.x, coordinates.y, headers);
  }
}

class _CachedTileImage extends ImageProvider<_CachedTileImage> {
  final String url;
  final int z, x, y;
  final Map<String, String> headers;
  const _CachedTileImage(this.url, this.z, this.x, this.y, this.headers);

  @override
  Future<_CachedTileImage> obtainKey(ImageConfiguration configuration) =>
      SynchronousFuture<_CachedTileImage>(this);

  @override
  ImageStreamCompleter loadImage(
      _CachedTileImage key, ImageDecoderCallback decode) {
    return MultiFrameImageStreamCompleter(
      codec: _load(decode),
      scale: 1.0,
      debugLabel: url,
    );
  }

  Future<ui.Codec> _load(ImageDecoderCallback decode) async {
    final bytes =
        await TileCache.instance.tileBytes(url, z, x, y, headers);
    final buffer = await ui.ImmutableBuffer.fromUint8List(bytes);
    return decode(buffer);
  }

  @override
  bool operator ==(Object other) =>
      other is _CachedTileImage && other.url == url;
  @override
  int get hashCode => url.hashCode;
}
