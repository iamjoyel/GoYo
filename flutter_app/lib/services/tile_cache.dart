import 'dart:async';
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
    if (await f.exists()) {
      final cached = await f.readAsBytes();
      // A file can exist and still be junk: the app being killed mid-write
      // used to leave a truncated tile that every later load happily returned,
      // so one bad moment blanked that tile for good. Anything that does not
      // look like a PNG is thrown away and re-fetched.
      if (_looksLikePng(cached)) return cached;
      try {
        await f.delete();
      } catch (_) {}
    }

    // A timeout matters more than it looks: without one, a request stalled by
    // a network handover never completes, and the tile stays blank for as long
    // as the map is open.
    final res = await http
        .get(Uri.parse(url),
            headers: {'User-Agent': 'GoYoApp/1.0 (offline maps)', ...headers})
        .timeout(const Duration(seconds: 12));
    if (res.statusCode == 200 && _looksLikePng(res.bodyBytes)) {
      // Written via a temp file and renamed, so a kill mid-write leaves the
      // partial file rather than a half-written tile under the real name.
      // Rename is atomic on the platforms this runs on.
      try {
        final tmp = File('${f.path}.part');
        await tmp.writeAsBytes(res.bodyBytes, flush: true);
        await tmp.rename(f.path);
      } catch (_) {
        // A cache that will not write is not a reason to fail the tile.
      }
      return res.bodyBytes;
    }
    throw Exception('tile $z/$x/$y unavailable (${res.statusCode})');
  }

  /// PNG magic bytes. Tile servers answer errors with HTML often enough that
  /// checking is worth the eight bytes it costs.
  static bool _looksLikePng(Uint8List b) =>
      b.length > 8 &&
      b[0] == 0x89 && b[1] == 0x50 && b[2] == 0x4E && b[3] == 0x47;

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
    try {
      final bytes = await TileCache.instance.tileBytes(url, z, x, y, headers);
      final buffer = await ui.ImmutableBuffer.fromUint8List(bytes);
      return decode(buffer);
    } catch (_) {
      // THE map bug. Flutter's ImageCache remembers a failed load against the
      // provider's key, and this key is the tile URL — so one failure meant
      // that tile stayed blank for the rest of the session no matter how many
      // times it came back into view. Zooming after a while, or a network
      // handover, is exactly how a handful of tiles fail and never recover.
      //
      // Evicting the key on failure is what lets the next pan or zoom try
      // again. Scheduled after this frame because evicting an image while it
      // is being resolved re-enters the cache.
      scheduleMicrotask(() {
        PaintingBinding.instance.imageCache.evict(this, includeLive: true);
      });
      rethrow;
    }
  }

  @override
  bool operator ==(Object other) =>
      other is _CachedTileImage && other.url == url;
  @override
  int get hashCode => url.hashCode;
}
